# SoftKey

A Clarity smart contract for on-chain software license management, deployed on the Stacks blockchain. SoftKey tracks seats, entitlements, and transfer rights so that every license lifecycle event — purchase, assignment, revocation, transfer — is recorded immutably on-chain. Piracy disputes and compliance audits can be resolved by querying the canonical on-chain history.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Data Structures](#data-structures)
  - [Status Codes](#status-codes)
- [Contract Functions](#contract-functions)
  - [Product Management](#product-management)
  - [License Issuance](#license-issuance)
  - [Seat Assignment](#seat-assignment)
  - [License Transfer](#license-transfer)
  - [Entitlement Verification](#entitlement-verification)
  - [Read-Only Getters](#read-only-getters)
- [Error Reference](#error-reference)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

SoftKey replaces traditional, off-chain software license databases with a transparent, tamper-proof ledger. Any principal on the Stacks network can register as a vendor, publish software products, and issue licenses. License holders manage seat assignments for their users. Every significant action — from purchase to seat revocation to ownership transfer — is appended to an immutable audit log stored directly in contract state.

Because all state lives on-chain, entitlement checks are trustless and audit trails are publicly verifiable without relying on a vendor's proprietary records.

---

## Features

- **Vendor self-registration** — Any Stacks principal can register as a vendor and publish products without requiring contract-owner approval.
- **Paid and complimentary licenses** — Vendors accept STX payments at license purchase, or issue complimentary licenses manually at no cost.
- **Seat-based entitlements** — Licenses carry a configurable seat count; license owners assign and revoke individual seats per user.
- **Perpetual and time-boxed licenses** — Licenses can be perpetual (`expires-at = 0`) or expire at a specific Stacks block height.
- **Seat scaling** — License owners can purchase additional seats on existing licenses at any time.
- **Transferable ownership** — Licenses flagged as transferable support a two-step ownership transfer workflow with explicit recipient acceptance.
- **Immutable audit log** — Every meaningful action is appended to an on-chain audit log indexed by both global event ID and per-license event sequence.
- **Trustless entitlement checks** — Read-only functions allow any party to verify whether a user holds a valid seat without trusting vendor claims.
- **Vendor lifecycle controls** — Vendors can revoke, reinstate, and extend licenses, and can deactivate or reactivate products.

---

## Architecture

### Data Structures

| Map | Key | Purpose |
|---|---|---|
| `products` | `product-id` | Product catalog; one entry per registered product |
| `vendor-products` | `vendor`, `index` | Ordered list of product IDs per vendor |
| `vendor-product-count` | `vendor` | How many products a vendor has registered |
| `licenses` | `license-id` | License records; one entry per purchase or manual issuance |
| `seat-assignments` | `license-id`, `seat-index` | Maps a seat slot to the assigned user principal |
| `user-seat` | `user`, `product-id` | Reverse lookup — which license and seat slot a user holds for a product |
| `transfer-requests` | `transfer-id` | Pending and resolved license ownership transfer records |
| `audit-log` | `event-id` | Global immutable event log |
| `license-event-count` | `license-id` | Number of audit events recorded against a license |
| `license-events` | `license-id`, `index` | Per-license event index mapping index position to global event ID |

Auto-incrementing data variables (`next-product-id`, `next-license-id`, `next-transfer-id`, `next-event-id`) generate unique IDs for each entity.

### Status Codes

**License status**

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-ACTIVE` | `u1` | License is valid and in use |
| `STATUS-EXPIRED` | `u2` | License has passed its expiry block |
| `STATUS-REVOKED` | `u3` | Vendor has explicitly revoked the license |
| `STATUS-PENDING` | `u4` | Reserved; license issued but no seats yet assigned |

**Transfer status**

| Constant | Value | Meaning |
|---|---|---|
| `TRANSFER-PENDING` | `u1` | Transfer initiated, awaiting recipient response |
| `TRANSFER-ACCEPTED` | `u2` | Recipient accepted; ownership has changed |
| `TRANSFER-REJECTED` | `u3` | Recipient declined |
| `TRANSFER-CANCELLED` | `u4` | Initiating owner cancelled the request |

---

## Contract Functions

### Product Management

#### `register-product`

```
(register-product (name (string-ascii 128))
                  (description (string-ascii 256))
                  (max-seats uint)
                  (price-ustx uint)
                  (transferable bool))
=> (ok uint) | (err uint)
```

Registers a new software product under the calling principal (the vendor). Returns the new `product-id` on success.

| Parameter | Description |
|---|---|
| `name` | Human-readable product name. Must be non-empty. |
| `description` | Short product description. |
| `max-seats` | Maximum seats allowed per license. Pass `u0` for unlimited. |
| `price-ustx` | Price per seat in micro-STX. Pass `u0` for free products. |
| `transferable` | Whether licenses for this product may be transferred between owners. |

---

#### `update-product`

```
(update-product (product-id uint)
                (description (string-ascii 256))
                (price-ustx uint)
                (transferable bool))
=> (ok true) | (err uint)
```

Updates the description, price, and transferability flag of an existing product. Callable only by the product's vendor. The product name and `max-seats` cannot be changed after registration.

---

#### `set-product-active`

```
(set-product-active (product-id uint) (active bool))
=> (ok true) | (err uint)
```

Activates or deactivates a product. Deactivated products cannot be used to issue new licenses. Callable only by the product's vendor. Existing licenses are not affected.

---

### License Issuance

#### `purchase-license`

```
(purchase-license (product-id uint)
                  (seats uint)
                  (expires-at uint))
=> (ok uint) | (err uint)
```

Purchases a license for the calling principal. STX equal to `price-ustx * seats` is transferred from the caller to the vendor automatically. Returns the new `license-id`.

| Parameter | Description |
|---|---|
| `product-id` | The product being licensed. |
| `seats` | Number of seats to purchase. Must be greater than `u0` and must not exceed `max-seats` if that constraint is set. |
| `expires-at` | Block height at which the license expires. Pass `u0` for a perpetual license. |

---

#### `issue-license`

```
(issue-license (product-id uint)
               (recipient principal)
               (seats uint)
               (expires-at uint)
               (transferable bool))
=> (ok uint) | (err uint)
```

Allows a vendor to issue a license directly to any recipient without collecting payment. Useful for trial licenses, promotional grants, or enterprise agreements settled off-chain. Callable only by the product's vendor.

| Parameter | Description |
|---|---|
| `recipient` | Principal who will own the issued license. |
| `transferable` | Overrides the product-level transferability setting for this specific license. |

---

#### `revoke-license`

```
(revoke-license (license-id uint) (reason (string-ascii 128)))
=> (ok true) | (err uint)
```

Revokes a license and records the supplied reason in the audit log. Callable only by the vendor of the associated product. A revoked license can be reinstated with `reinstate-license`.

---

#### `reinstate-license`

```
(reinstate-license (license-id uint))
=> (ok true) | (err uint)
```

Reinstates a previously revoked license, setting its status back to `STATUS-ACTIVE`. Only a revoked license can be reinstated; active or expired licenses will return an error. Callable only by the vendor.

---

#### `extend-license`

```
(extend-license (license-id uint) (new-expires-at uint))
=> (ok true) | (err uint)
```

Updates the expiry block height on an existing license. Can be used to renew a license that is about to expire or to convert a time-boxed license to perpetual by passing `u0`. Callable only by the vendor.

---

#### `add-seats`

```
(add-seats (license-id uint) (additional-seats uint))
=> (ok true) | (err uint)
```

Adds seats to an existing active license. STX equal to `price-ustx * additional-seats` is transferred from the license owner to the vendor. Callable only by the license owner.

---

### Seat Assignment

#### `assign-seat`

```
(assign-seat (license-id uint) (assignee principal))
=> (ok uint) | (err uint)
```

Assigns the next available seat on a license to the specified `assignee`. Returns the seat index on success. A user may hold at most one seat per product across all licenses. Callable only by the license owner.

---

#### `revoke-seat`

```
(revoke-seat (license-id uint) (seat-index uint))
=> (ok true) | (err uint)
```

Removes the seat assignment at the given index, freeing that seat back to the license's available pool. Callable by the license owner or by the seat holder themselves.

---

#### `release-seat`

```
(release-seat (license-id uint) (seat-index uint))
=> (ok true) | (err uint)
```

Allows a seat holder to voluntarily release their own seat. Equivalent to self-service deactivation. Callable only by the principal currently occupying the seat.

---

### License Transfer

Transfer of license ownership is a two-step process requiring explicit acceptance by the recipient.

#### `initiate-transfer`

```
(initiate-transfer (license-id uint) (recipient principal))
=> (ok uint) | (err uint)
```

Creates a pending transfer request targeting `recipient`. Returns the new `transfer-id`. The license must be active, transferable, and the caller must be the current owner. Self-transfers are rejected.

---

#### `accept-transfer`

```
(accept-transfer (transfer-id uint))
=> (ok true) | (err uint)
```

Called by the designated recipient to accept ownership. On success, the license `owner` field is updated to the caller and the transfer record is marked `TRANSFER-ACCEPTED`. The license must still be valid at the time of acceptance.

---

#### `reject-transfer`

```
(reject-transfer (transfer-id uint))
=> (ok true) | (err uint)
```

Called by the designated recipient to decline ownership. The transfer record is marked `TRANSFER-REJECTED` and the license owner remains unchanged.

---

#### `cancel-transfer`

```
(cancel-transfer (transfer-id uint))
=> (ok true) | (err uint)
```

Called by the initiating owner to withdraw a pending transfer request. The transfer record is marked `TRANSFER-CANCELLED`. Only pending transfers can be cancelled.

---

### Entitlement Verification

#### `is-entitled`

```
(is-entitled (user principal) (product-id uint))
=> bool
```

Returns `true` if the given `user` currently holds an active, non-expired seat for `product-id`. Returns `false` in all other cases, including when no seat is found. This is the primary function for integration into application-layer authorization flows.

---

#### `get-entitlement`

```
(get-entitlement (user principal) (product-id uint))
=> (optional { license-id: uint, seat-index: uint, product-id: uint,
               valid: bool, expires-at: uint, status: uint })
```

Returns full entitlement detail for a user and product, or `none` if no seat record exists. The `valid` field reflects the current active and expiry state of the underlying license.

---

### Read-Only Getters

| Function | Parameters | Returns |
|---|---|---|
| `get-product` | `product-id` | Full product record or `none` |
| `get-license` | `license-id` | Full license record or `none` |
| `get-seat-assignment` | `license-id`, `seat-index` | Seat assignment record or `none` |
| `get-transfer-request` | `transfer-id` | Transfer request record or `none` |
| `get-audit-event` | `event-id` | Audit log entry or `none` |
| `get-license-event-count` | `license-id` | Number of audit events for a license |
| `get-license-event-at` | `license-id`, `index` | Audit log entry at position `index` for a license, or `none` |
| `get-next-product-id` | — | Next product ID to be assigned |
| `get-next-license-id` | — | Next license ID to be assigned |
| `get-next-transfer-id` | — | Next transfer ID to be assigned |
| `get-next-event-id` | — | Next audit event ID to be assigned |
| `get-vendor-product-count` | `vendor` | Number of products registered by `vendor` |
| `get-vendor-product-at` | `vendor`, `index` | Product record at position `index` for `vendor`, or `none` |

---

## Error Reference

| Constant | Code | Condition |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-AUTHORIZED` | `u101` | Caller lacks permission for this action |
| `ERR-LICENSE-NOT-FOUND` | `u102` | No license exists with the given ID |
| `ERR-PRODUCT-NOT-FOUND` | `u103` | No product exists with the given ID |
| `ERR-ALREADY-EXISTS` | `u104` | Entity already exists |
| `ERR-NO-SEATS-AVAILABLE` | `u105` | All seats on the license are occupied |
| `ERR-SEAT-NOT-ASSIGNED` | `u106` | No seat assignment found at the given index |
| `ERR-SEAT-ALREADY-ACTIVE` | `u107` | The assignee already holds a seat for this product |
| `ERR-LICENSE-EXPIRED` | `u108` | License is expired or not in an active state |
| `ERR-LICENSE-REVOKED` | `u109` | License has been revoked |
| `ERR-TRANSFER-NOT-ALLOWED` | `u110` | License is not marked as transferable |
| `ERR-TRANSFER-NOT-FOUND` | `u111` | No transfer request exists with the given ID |
| `ERR-INVALID-PARAMS` | `u112` | One or more parameters failed validation |
| `ERR-SELF-TRANSFER` | `u113` | Initiator and recipient are the same principal |
| `ERR-PRODUCT-INACTIVE` | `u114` | Product has been deactivated by the vendor |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test tooling)
- A Stacks wallet with testnet STX for deployment ([Stacks faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet))

### Clone and initialize

```bash
git clone https://github.com/your-org/softkey.git
cd softkey
clarinet check
```

`clarinet check` parses and type-checks the Clarity source. A clean run produces no errors or warnings.

### Project layout

```
softkey/
  contracts/
    softkey.clar        # Main contract
  tests/
    softkey.test.ts     # Clarinet test suite
  Clarinet.toml         # Project manifest
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

---

## Running Tests

```bash
clarinet test
```

Tests execute against the Clarinet local simnet. Each test file uses `@hirosystems/clarinet-sdk` and `vitest` to exercise contract functions and assert on return values, state changes, and emitted events.

To run a single test file:

```bash
clarinet test tests/softkey.test.ts
```

To run with verbose output:

```bash
clarinet test --reporter verbose
```

---

## Deployment

### 1. Configure your deployer account

Add your deployer wallet mnemonic to the appropriate settings file. For testnet, edit `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase here"
```

Do not commit mnemonics to source control. Use environment variable substitution or a secrets manager in CI pipelines.

### 2. Verify the contract

```bash
clarinet check
```

### 3. Deploy to testnet

```bash
clarinet deployments apply --devnet   # local devnet
clarinet deployments apply --testnet  # public testnet
```

Clarinet generates a deployment plan from `deployments/` that sets the correct contract name, deployer address, and fee. Inspect the plan before applying:

```bash
clarinet deployments generate --testnet
```

### 4. Deploy to mainnet

```bash
clarinet deployments apply --mainnet
```

Mainnet deployment requires real STX for transaction fees. Confirm the deployment plan carefully before applying.

### 5. Verify deployment

After deployment, confirm the contract is live using the Hiro Explorer or the Stacks CLI:

```bash
stacks-cli get-contract-source \
  --contract-address ST1YOURADDRESS \
  --contract-name softkey \
  --testnet
```

Or visit:

```
https://explorer.hiro.so/txid/<deploy-txid>?chain=testnet
```

---

## Usage Examples

### Register a product

```bash
clarinet console
```

```clarity
(contract-call? .softkey register-product
  "DesignPro"
  "Professional vector graphics editor"
  u5          ;; max 5 seats per license
  u1000000    ;; 1 STX per seat
  true)       ;; licenses are transferable
```

### Purchase a license (3 seats, perpetual)

```clarity
(contract-call? .softkey purchase-license u1 u3 u0)
```

### Assign a seat to a user

```clarity
(contract-call? .softkey assign-seat u1 'ST2USER...)
```

### Check whether a user is entitled

```clarity
(contract-call? .softkey is-entitled 'ST2USER... u1)
```

### Initiate a license transfer

```clarity
(contract-call? .softkey initiate-transfer u1 'ST3NEWOWNER...)
```

### Query the audit log for a license

```clarity
;; How many events are recorded?
(contract-call? .softkey get-license-event-count u1)

;; Fetch the first event
(contract-call? .softkey get-license-event-at u1 u0)
```

---

## Security Considerations

**Access control.** All state-mutating functions assert the caller's identity (`tx-sender`) before proceeding. Vendor operations verify the caller matches the `vendor` field on the product record. License operations verify the caller matches the `owner` field on the license record.

**Payment atomicity.** STX transfers in `purchase-license` and `add-seats` use `stx-transfer?` wrapped in `try!`, meaning the entire transaction reverts if the payment fails. There is no partial state update.

**Seat double-assignment prevention.** The `user-seat` map enforces that each user holds at most one active seat per product across all licenses. Attempting to assign a second seat to the same user on the same product returns `ERR-SEAT-ALREADY-ACTIVE`.

**Transfer recipient confirmation.** License ownership does not change until the designated recipient explicitly calls `accept-transfer`. This prevents licenses from being pushed to unwilling recipients.

**Expiry is checked at runtime.** The `license-valid` helper checks `stacks-block-height` at the time of each call. There is no background job or cron that marks licenses expired; expiry is enforced lazily on every action that requires a valid license.

**Immutable audit log.** Audit entries are written with `map-set` and are never deleted. The log cannot be altered after the fact, providing a trustless record for dispute resolution.

**Vendor product limit.** The `vendor-products` index supports up to `u64` entries per vendor due to the design of the index map. Vendors registering more than 64 products should deploy additional contract instances or extend the index capacity.

---

## License

This project is released under the MIT License. See [LICENSE](LICENSE) for full terms.