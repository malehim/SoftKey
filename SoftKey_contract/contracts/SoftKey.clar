;; SoftKey - Software License Management
;; Tracks seats, entitlements, and transfer rights for an immutable audit trail.
;; Piracy disputes can be resolved by querying on-chain license history.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-AUTHORIZED        (err u101))
(define-constant ERR-LICENSE-NOT-FOUND     (err u102))
(define-constant ERR-PRODUCT-NOT-FOUND     (err u103))
(define-constant ERR-ALREADY-EXISTS        (err u104))
(define-constant ERR-NO-SEATS-AVAILABLE    (err u105))
(define-constant ERR-SEAT-NOT-ASSIGNED     (err u106))
(define-constant ERR-SEAT-ALREADY-ACTIVE   (err u107))
(define-constant ERR-LICENSE-EXPIRED       (err u108))
(define-constant ERR-LICENSE-REVOKED       (err u109))
(define-constant ERR-TRANSFER-NOT-ALLOWED  (err u110))
(define-constant ERR-TRANSFER-NOT-FOUND    (err u111))
(define-constant ERR-INVALID-PARAMS        (err u112))
(define-constant ERR-SELF-TRANSFER         (err u113))
(define-constant ERR-PRODUCT-INACTIVE      (err u114))

;; License status codes
(define-constant STATUS-ACTIVE   u1)
(define-constant STATUS-EXPIRED  u2)
(define-constant STATUS-REVOKED  u3)
(define-constant STATUS-PENDING  u4)  ;; awaiting seat assignment

;; Transfer status codes
(define-constant TRANSFER-PENDING   u1)
(define-constant TRANSFER-ACCEPTED  u2)
(define-constant TRANSFER-REJECTED  u3)
(define-constant TRANSFER-CANCELLED u4)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var next-product-id  uint u1)
(define-data-var next-license-id  uint u1)
(define-data-var next-transfer-id uint u1)
(define-data-var next-event-id    uint u1)

;; ============================================================
;; Data Maps
;; ============================================================

;; Product catalog -- created by vendors (any principal can register as a vendor)
(define-map products
  { product-id: uint }
  {
    vendor:        principal,
    name:          (string-ascii 128),
    description:   (string-ascii 256),
    max-seats:     uint,          ;; 0 = unlimited seats per license
    price-ustx:    uint,          ;; price in micro-STX per license
    transferable:  bool,          ;; can seats/licenses be transferred?
    active:        bool,
    created-at:    uint           ;; stacks-block-height
  }
)

;; Reverse lookup: vendor -> list of product IDs (up to 64 products per vendor)
(define-map vendor-products
  { vendor: principal, index: uint }
  { product-id: uint }
)
(define-map vendor-product-count
  { vendor: principal }
  { count: uint }
)

;; License records -- one record per purchase
(define-map licenses
  { license-id: uint }
  {
    product-id:     uint,
    owner:          principal,
    seats-total:    uint,         ;; total seats purchased
    seats-used:     uint,         ;; seats currently assigned
    status:         uint,         ;; STATUS-* constant
    expires-at:     uint,         ;; 0 = perpetual; otherwise stacks-block-height
    issued-at:      uint,
    last-modified:  uint,
    transferable:   bool          ;; inherits from product but can be overridden by vendor
  }
)

;; Seat assignments -- tracks which principal holds which seat on a license
(define-map seat-assignments
  { license-id: uint, seat-index: uint }
  {
    assignee:    principal,
    assigned-at: uint,
    assigned-by: principal
  }
)

;; Reverse lookup: assignee -> active seat info (one active seat per user per product)
(define-map user-seat
  { user: principal, product-id: uint }
  {
    license-id:  uint,
    seat-index:  uint
  }
)

;; Transfer requests -- pending, accepted, rejected
(define-map transfer-requests
  { transfer-id: uint }
  {
    license-id:   uint,
    from:         principal,
    to:           principal,
    status:       uint,           ;; TRANSFER-* constant
    initiated-at: uint,
    resolved-at:  uint            ;; 0 if still pending
  }
)

;; Audit event log -- immutable record of every significant action
(define-map audit-log
  { event-id: uint }
  {
    event-type:   (string-ascii 32),
    license-id:   uint,
    actor:        principal,
    detail:       (string-ascii 128),
    block-height: uint
  }
)

;; Per-license event index for efficient querying
(define-map license-event-count
  { license-id: uint }
  { count: uint }
)
(define-map license-events
  { license-id: uint, index: uint }
  { event-id: uint }
)

;; ============================================================
;; Private Helpers
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-product-vendor (product-id uint))
  (match (map-get? products { product-id: product-id })
    prod (is-eq tx-sender (get vendor prod))
    false
  )
)

(define-private (is-license-owner (license-id uint))
  (match (map-get? licenses { license-id: license-id })
    lic (is-eq tx-sender (get owner lic))
    false
  )
)

;; Check whether a license is currently valid (active + not expired)
(define-private (license-valid (lic { product-id: uint, owner: principal,
                                       seats-total: uint, seats-used: uint,
                                       status: uint, expires-at: uint,
                                       issued-at: uint, last-modified: uint,
                                       transferable: bool }))
  (and
    (is-eq (get status lic) STATUS-ACTIVE)
    (or (is-eq (get expires-at lic) u0)
        (< stacks-block-height (get expires-at lic)))
  )
)

;; Append an entry to the audit log and link it to the license
(define-private (log-event (event-type (string-ascii 32))
                            (license-id uint)
                            (detail (string-ascii 128)))
  (let (
    (eid   (var-get next-event-id))
    (ecnt  (default-to { count: u0 }
              (map-get? license-event-count { license-id: license-id })))
    (idx   (get count ecnt))
  )
    (map-set audit-log
      { event-id: eid }
      {
        event-type:   event-type,
        license-id:   license-id,
        actor:        tx-sender,
        detail:       detail,
        block-height: stacks-block-height
      }
    )
    (map-set license-events
      { license-id: license-id, index: idx }
      { event-id: eid }
    )
    (map-set license-event-count
      { license-id: license-id }
      { count: (+ idx u1) }
    )
    (var-set next-event-id (+ eid u1))
  )
)

;; ============================================================
;; Product Management (Vendors)
;; ============================================================

;; Register a new software product
(define-public (register-product
                 (name        (string-ascii 128))
                 (description (string-ascii 256))
                 (max-seats   uint)
                 (price-ustx  uint)
                 (transferable bool))
  (let (
    (pid   (var-get next-product-id))
    (vcnt  (default-to { count: u0 }
              (map-get? vendor-product-count { vendor: tx-sender })))
    (vidx  (get count vcnt))
  )
    (asserts! (> (len name) u0) ERR-INVALID-PARAMS)
    (map-set products
      { product-id: pid }
      {
        vendor:       tx-sender,
        name:         name,
        description:  description,
        max-seats:    max-seats,
        price-ustx:   price-ustx,
        transferable: transferable,
        active:       true,
        created-at:   stacks-block-height
      }
    )
    (map-set vendor-products
      { vendor: tx-sender, index: vidx }
      { product-id: pid }
    )
    (map-set vendor-product-count
      { vendor: tx-sender }
      { count: (+ vidx u1) }
    )
    (var-set next-product-id (+ pid u1))
    (ok pid)
  )
)

;; Update product metadata (vendor only)
(define-public (update-product
                 (product-id   uint)
                 (description  (string-ascii 256))
                 (price-ustx   uint)
                 (transferable bool))
  (let (
    (prod (unwrap! (map-get? products { product-id: product-id })
                   ERR-PRODUCT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (map-set products
      { product-id: product-id }
      (merge prod {
        description:  description,
        price-ustx:   price-ustx,
        transferable: transferable
      })
    )
    (ok true)
  )
)

;; Deactivate or reactivate a product (vendor only)
(define-public (set-product-active (product-id uint) (active bool))
  (let (
    (prod (unwrap! (map-get? products { product-id: product-id })
                   ERR-PRODUCT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (map-set products
      { product-id: product-id }
      (merge prod { active: active })
    )
    (ok true)
  )
)

;; ============================================================
;; License Issuance
;; ============================================================

;; Purchase a license -- buyer pays vendor; license is issued on-chain
(define-public (purchase-license
                 (product-id  uint)
                 (seats       uint)
                 (expires-at  uint))   ;; 0 = perpetual
  (let (
    (prod    (unwrap! (map-get? products { product-id: product-id })
                      ERR-PRODUCT-NOT-FOUND))
    (lid     (var-get next-license-id))
    (price   (* (get price-ustx prod) seats))
  )
    (asserts! (get active prod) ERR-PRODUCT-INACTIVE)
    (asserts! (> seats u0) ERR-INVALID-PARAMS)
    ;; If max-seats is set, enforce it
    (asserts! (or (is-eq (get max-seats prod) u0)
                  (<= seats (get max-seats prod)))
              ERR-INVALID-PARAMS)
    ;; Collect payment (STX transfer from buyer to vendor)
    (if (> price u0)
      (try! (stx-transfer? price tx-sender (get vendor prod)))
      true
    )
    (map-set licenses
      { license-id: lid }
      {
        product-id:    product-id,
        owner:         tx-sender,
        seats-total:   seats,
        seats-used:    u0,
        status:        STATUS-ACTIVE,
        expires-at:    expires-at,
        issued-at:     stacks-block-height,
        last-modified: stacks-block-height,
        transferable:  (get transferable prod)
      }
    )
    (var-set next-license-id (+ lid u1))
    (log-event "LICENSE-ISSUED" lid "license purchased")
    (ok lid)
  )
)

;; Vendor issues a complimentary or manual license (no payment required)
(define-public (issue-license
                 (product-id   uint)
                 (recipient    principal)
                 (seats        uint)
                 (expires-at   uint)
                 (transferable bool))
  (let (
    (prod (unwrap! (map-get? products { product-id: product-id })
                   ERR-PRODUCT-NOT-FOUND))
    (lid  (var-get next-license-id))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (asserts! (get active prod) ERR-PRODUCT-INACTIVE)
    (asserts! (> seats u0) ERR-INVALID-PARAMS)
    (map-set licenses
      { license-id: lid }
      {
        product-id:    product-id,
        owner:         recipient,
        seats-total:   seats,
        seats-used:    u0,
        status:        STATUS-ACTIVE,
        expires-at:    expires-at,
        issued-at:     stacks-block-height,
        last-modified: stacks-block-height,
        transferable:  transferable
      }
    )
    (var-set next-license-id (+ lid u1))
    (log-event "LICENSE-ISSUED" lid "vendor-issued license")
    (ok lid)
  )
)

;; Vendor revokes a license (e.g. refund, ToS violation)
(define-public (revoke-license (license-id uint) (reason (string-ascii 128)))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (prod (unwrap! (map-get? products { product-id: (get product-id lic) })
                   ERR-PRODUCT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        status:        STATUS-REVOKED,
        last-modified: stacks-block-height
      })
    )
    (log-event "LICENSE-REVOKED" license-id reason)
    (ok true)
  )
)

;; Vendor reinstates a previously revoked license
(define-public (reinstate-license (license-id uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (prod (unwrap! (map-get? products { product-id: (get product-id lic) })
                   ERR-PRODUCT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status lic) STATUS-REVOKED) ERR-NOT-AUTHORIZED)
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        status:        STATUS-ACTIVE,
        last-modified: stacks-block-height
      })
    )
    (log-event "LICENSE-REINSTATED" license-id "reinstated by vendor")
    (ok true)
  )
)

;; Extend the expiry of an existing license (vendor only)
(define-public (extend-license (license-id uint) (new-expires-at uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (prod (unwrap! (map-get? products { product-id: (get product-id lic) })
                   ERR-PRODUCT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor prod)) ERR-NOT-AUTHORIZED)
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        expires-at:    new-expires-at,
        last-modified: stacks-block-height
      })
    )
    (log-event "LICENSE-EXTENDED" license-id "expiry updated by vendor")
    (ok true)
  )
)

;; Add seats to an existing license (buyer pays the pro-rated cost)
(define-public (add-seats (license-id uint) (additional-seats uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (prod (unwrap! (map-get? products { product-id: (get product-id lic) })
                   ERR-PRODUCT-NOT-FOUND))
    (price (* (get price-ustx prod) additional-seats))
  )
    (asserts! (is-eq tx-sender (get owner lic)) ERR-NOT-AUTHORIZED)
    (asserts! (license-valid lic) ERR-LICENSE-EXPIRED)
    (asserts! (> additional-seats u0) ERR-INVALID-PARAMS)
    (if (> price u0)
      (try! (stx-transfer? price tx-sender (get vendor prod)))
      true
    )
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        seats-total:   (+ (get seats-total lic) additional-seats),
        last-modified: stacks-block-height
      })
    )
    (log-event "SEATS-ADDED" license-id "seats added to license")
    (ok true)
  )
)

;; ============================================================
;; Seat Assignment
;; ============================================================

;; License owner assigns a seat to a user
(define-public (assign-seat (license-id uint) (assignee principal))
  (let (
    (lic     (unwrap! (map-get? licenses { license-id: license-id })
                      ERR-LICENSE-NOT-FOUND))
    (prod-id (get product-id lic))
    (used    (get seats-used lic))
    (total   (get seats-total lic))
    (sidx    used)   ;; next available seat index = current used count
  )
    (asserts! (is-eq tx-sender (get owner lic)) ERR-NOT-AUTHORIZED)
    (asserts! (license-valid lic) ERR-LICENSE-EXPIRED)
    (asserts! (< used total) ERR-NO-SEATS-AVAILABLE)
    ;; Prevent double-assignment of the same user on same product
    (asserts! (is-none (map-get? user-seat { user: assignee, product-id: prod-id }))
              ERR-SEAT-ALREADY-ACTIVE)
    (map-set seat-assignments
      { license-id: license-id, seat-index: sidx }
      {
        assignee:    assignee,
        assigned-at: stacks-block-height,
        assigned-by: tx-sender
      }
    )
    (map-set user-seat
      { user: assignee, product-id: prod-id }
      { license-id: license-id, seat-index: sidx }
    )
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        seats-used:    (+ used u1),
        last-modified: stacks-block-height
      })
    )
    (log-event "SEAT-ASSIGNED" license-id "seat assigned to user")
    (ok sidx)
  )
)

;; License owner revokes a specific seat assignment
(define-public (revoke-seat (license-id uint) (seat-index uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (seat (unwrap! (map-get? seat-assignments
                    { license-id: license-id, seat-index: seat-index })
                   ERR-SEAT-NOT-ASSIGNED))
    (prod-id (get product-id lic))
  )
    ;; Only license owner OR the seat holder can revoke
    (asserts! (or (is-eq tx-sender (get owner lic))
                  (is-eq tx-sender (get assignee seat)))
              ERR-NOT-AUTHORIZED)
    (map-delete seat-assignments { license-id: license-id, seat-index: seat-index })
    (map-delete user-seat { user: (get assignee seat), product-id: prod-id })
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        seats-used:    (- (get seats-used lic) u1),
        last-modified: stacks-block-height
      })
    )
    (log-event "SEAT-REVOKED" license-id "seat revoked")
    (ok true)
  )
)

;; Self-service: a user releases their own seat
(define-public (release-seat (license-id uint) (seat-index uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id })
                   ERR-LICENSE-NOT-FOUND))
    (seat (unwrap! (map-get? seat-assignments
                    { license-id: license-id, seat-index: seat-index })
                   ERR-SEAT-NOT-ASSIGNED))
    (prod-id (get product-id lic))
  )
    (asserts! (is-eq tx-sender (get assignee seat)) ERR-NOT-AUTHORIZED)
    (map-delete seat-assignments { license-id: license-id, seat-index: seat-index })
    (map-delete user-seat { user: tx-sender, product-id: prod-id })
    (map-set licenses
      { license-id: license-id }
      (merge lic {
        seats-used:    (- (get seats-used lic) u1),
        last-modified: stacks-block-height
      })
    )
    (log-event "SEAT-RELEASED" license-id "user released seat")
    (ok true)
  )
)

;; ============================================================
;; License Transfer (ownership change)
;; ============================================================

;; Initiate a transfer of an entire license to another principal
(define-public (initiate-transfer (license-id uint) (recipient principal))
  (let (
    (lic (unwrap! (map-get? licenses { license-id: license-id })
                  ERR-LICENSE-NOT-FOUND))
    (tid (var-get next-transfer-id))
  )
    (asserts! (is-eq tx-sender (get owner lic)) ERR-NOT-AUTHORIZED)
    (asserts! (license-valid lic) ERR-LICENSE-EXPIRED)
    (asserts! (get transferable lic) ERR-TRANSFER-NOT-ALLOWED)
    (asserts! (not (is-eq tx-sender recipient)) ERR-SELF-TRANSFER)
    (map-set transfer-requests
      { transfer-id: tid }
      {
        license-id:   license-id,
        from:         tx-sender,
        to:           recipient,
        status:       TRANSFER-PENDING,
        initiated-at: stacks-block-height,
        resolved-at:  u0
      }
    )
    (var-set next-transfer-id (+ tid u1))
    (log-event "TRANSFER-INITIATED" license-id "transfer request created")
    (ok tid)
  )
)

;; Recipient accepts the transfer; ownership changes on-chain
(define-public (accept-transfer (transfer-id uint))
  (let (
    (req (unwrap! (map-get? transfer-requests { transfer-id: transfer-id })
                  ERR-TRANSFER-NOT-FOUND))
    (lic (unwrap! (map-get? licenses { license-id: (get license-id req) })
                  ERR-LICENSE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get to req)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status req) TRANSFER-PENDING) ERR-NOT-AUTHORIZED)
    (asserts! (license-valid lic) ERR-LICENSE-EXPIRED)
    ;; Update transfer record
    (map-set transfer-requests
      { transfer-id: transfer-id }
      (merge req {
        status:      TRANSFER-ACCEPTED,
        resolved-at: stacks-block-height
      })
    )
    ;; Change license owner
    (map-set licenses
      { license-id: (get license-id req) }
      (merge lic {
        owner:         tx-sender,
        last-modified: stacks-block-height
      })
    )
    (log-event "TRANSFER-ACCEPTED" (get license-id req) "license ownership transferred")
    (ok true)
  )
)

;; Recipient rejects the transfer
(define-public (reject-transfer (transfer-id uint))
  (let (
    (req (unwrap! (map-get? transfer-requests { transfer-id: transfer-id })
                  ERR-TRANSFER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get to req)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status req) TRANSFER-PENDING) ERR-NOT-AUTHORIZED)
    (map-set transfer-requests
      { transfer-id: transfer-id }
      (merge req {
        status:      TRANSFER-REJECTED,
        resolved-at: stacks-block-height
      })
    )
    (log-event "TRANSFER-REJECTED" (get license-id req) "transfer rejected by recipient")
    (ok true)
  )
)

;; Initiator cancels a pending transfer
(define-public (cancel-transfer (transfer-id uint))
  (let (
    (req (unwrap! (map-get? transfer-requests { transfer-id: transfer-id })
                  ERR-TRANSFER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get from req)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status req) TRANSFER-PENDING) ERR-NOT-AUTHORIZED)
    (map-set transfer-requests
      { transfer-id: transfer-id }
      (merge req {
        status:      TRANSFER-CANCELLED,
        resolved-at: stacks-block-height
      })
    )
    (log-event "TRANSFER-CANCELLED" (get license-id req) "transfer cancelled by owner")
    (ok true)
  )
)

;; ============================================================
;; Entitlement Verification (read-only)
;; ============================================================

;; Check whether a user currently holds a valid seat for a product
(define-read-only (is-entitled (user principal) (product-id uint))
  (match (map-get? user-seat { user: user, product-id: product-id })
    seat-info
      (match (map-get? licenses { license-id: (get license-id seat-info) })
        lic (license-valid lic)
        false
      )
    false
  )
)

;; Return full entitlement detail for a user + product
(define-read-only (get-entitlement (user principal) (product-id uint))
  (match (map-get? user-seat { user: user, product-id: product-id })
    seat-info
      (match (map-get? licenses { license-id: (get license-id seat-info) })
        lic (some {
              license-id:  (get license-id seat-info),
              seat-index:  (get seat-index seat-info),
              product-id:  product-id,
              valid:       (license-valid lic),
              expires-at:  (get expires-at lic),
              status:      (get status lic)
            })
        none
      )
    none
  )
)

;; ============================================================
;; Read-Only Getters
;; ============================================================

(define-read-only (get-product (product-id uint))
  (map-get? products { product-id: product-id })
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses { license-id: license-id })
)

(define-read-only (get-seat-assignment (license-id uint) (seat-index uint))
  (map-get? seat-assignments { license-id: license-id, seat-index: seat-index })
)

(define-read-only (get-transfer-request (transfer-id uint))
  (map-get? transfer-requests { transfer-id: transfer-id })
)

(define-read-only (get-audit-event (event-id uint))
  (map-get? audit-log { event-id: event-id })
)

(define-read-only (get-license-event-count (license-id uint))
  (default-to u0
    (get count (map-get? license-event-count { license-id: license-id })))
)

(define-read-only (get-license-event-at (license-id uint) (index uint))
  (match (map-get? license-events { license-id: license-id, index: index })
    entry (map-get? audit-log { event-id: (get event-id entry) })
    none
  )
)

(define-read-only (get-next-product-id)  (var-get next-product-id))
(define-read-only (get-next-license-id)  (var-get next-license-id))
(define-read-only (get-next-transfer-id) (var-get next-transfer-id))
(define-read-only (get-next-event-id)    (var-get next-event-id))

(define-read-only (get-vendor-product-count (vendor principal))
  (default-to u0
    (get count (map-get? vendor-product-count { vendor: vendor })))
)

(define-read-only (get-vendor-product-at (vendor principal) (index uint))
  (match (map-get? vendor-products { vendor: vendor, index: index })
    entry (map-get? products { product-id: (get product-id entry) })
    none
  )
)
