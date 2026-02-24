# MeatTrace

MeatTrace is a Clarity smart contract deployed on the Stacks blockchain that creates a verifiable on-chain digital twin for every meat product. It anchors provenance, custody, and quality records across the full supply-chain lifecycle — from slaughterhouse to point of sale — providing end-to-end food safety assurance.

---

## Features

- **Digital twin per product** — Each meat batch receives a unique on-chain record keyed by a numeric product ID and a human-readable batch code.
- **Role-based actor registry** — Supply-chain participants (farms, slaughterhouses, processors, packagers, transporters, retailers, inspectors, admins) are registered with explicit roles. Only active, registered actors may interact with products.
- **Custody transfer with status enforcement** — Product status advances through a strict forward-only state machine: Slaughtered → Processing → Packaged → In-Transit → At-Retailer → Sold. Recalled products are a terminal state.
- **Checkpoint logging** — Every custody transfer or scan event writes an immutable checkpoint storing actor, role, location, action, temperature (integer × 10 to avoid floats), block height, and timestamp.
- **Quality and lab records** — Inspectors attach test results (salmonella, E. coli, pH, etc.) to any product. Up to 20 quality records per product are indexed on-chain.
- **Product recall** — Admins or inspectors can halt a product at any stage by issuing a recall with a reason string. Recalled status is permanent and blocks all further operations.
- **Batch-code lookup** — Products can be queried by numeric ID or by their human-readable batch code.
- **Full read-only query surface** — All maps and counters are exposed through read-only functions for off-chain indexers and front-ends.

---

## Product Status Codes

| Code | Constant | Meaning |
|------|----------|---------|
| 1 | STATUS-SLAUGHTERED | Animal processed at slaughterhouse |
| 2 | STATUS-PROCESSING | Undergoing butchery or further processing |
| 3 | STATUS-PACKAGED | Packaged and ready for distribution |
| 4 | STATUS-IN-TRANSIT | In transit to retailer or distribution center |
| 5 | STATUS-AT-RETAILER | Received by retailer |
| 6 | STATUS-SOLD | Sold to end consumer |
| 7 | STATUS-RECALLED | Product recalled — terminal state |

---

## Actor Role Codes

| Code | Constant | Description |
|------|----------|-------------|
| 1 | ROLE-ADMIN | Contract administrator |
| 2 | ROLE-FARM | Origin farm |
| 3 | ROLE-SLAUGHTER | Slaughterhouse — registers products |
| 4 | ROLE-PROCESSOR | Meat processor |
| 5 | ROLE-PACKAGER | Packaging facility |
| 6 | ROLE-TRANSPORTER | Logistics / cold-chain carrier |
| 7 | ROLE-RETAILER | Retail outlet — marks products sold |
| 8 | ROLE-INSPECTOR | Quality / regulatory inspector |

---

## Contract Functions

### Actor Management

#### `register-actor`
Registers a new supply-chain participant.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Stacks address to register |
| `role` | `uint` | Role code (1–8) |
| `name` | `string-ascii 64` | Display name |
| `location` | `string-ascii 128` | Physical location |

- Caller must be the contract owner or an active admin.
- Returns `(ok principal)` on success.

---

#### `update-actor`
Updates an existing actor's name, location, and active status.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Actor to update |
| `name` | `string-ascii 64` | New display name |
| `location` | `string-ascii 128` | New location |
| `active` | `bool` | Whether the actor is active |

- Caller must be the contract owner or an active admin.
- Returns `(ok principal)`.

---

#### `deactivate-actor`
Deactivates an actor, preventing them from performing further contract actions.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Actor to deactivate |

- Caller must be the contract owner or an active admin.
- Returns `(ok principal)`.

---

### Product Registration

#### `register-product`
Creates an on-chain digital twin for a new meat product. Sets status to `STATUS-SLAUGHTERED` and assigns the caller as initial custodian.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-code` | `string-ascii 32` | Unique human-readable batch identifier |
| `species` | `string-ascii 32` | Species (e.g. `"BEEF"`, `"PORK"`) |
| `cut` | `string-ascii 64` | Cut description (e.g. `"RIBEYE"`) |
| `weight-grams` | `uint` | Weight in grams, must be greater than 0 |
| `origin-farm` | `string-ascii 128` | Name or identifier of origin farm |
| `slaughter-date` | `uint` | Unix timestamp of slaughter |

- Caller must have `ROLE-SLAUGHTER`.
- Batch code must be unique.
- Returns `(ok product-id)`.

---

### Custody and Status

#### `transfer-custody`
Transfers product custody to a new actor and advances the product status. Writes a checkpoint recording the transfer event.

| Parameter | Type | Description |
|-----------|------|-------------|
| `product-id` | `uint` | Target product |
| `new-custodian` | `principal` | Principal receiving custody |
| `new-status` | `uint` | New status code — must be forward-advancing |
| `location` | `string-ascii 128` | Location of transfer |
| `action` | `string-ascii 64` | Action label (e.g. `"SHIPPED"`) |
| `notes` | `string-ascii 256` | Free-text notes |
| `temperature-celsius-x10` | `int` | Temperature × 10 (e.g. `-185` for −18.5 °C) |
| `timestamp` | `uint` | Unix timestamp supplied by the actor |

- Caller must be the current custodian and an active registered actor.
- Product must not be recalled.
- New custodian must be an active registered actor.
- Returns `(ok checkpoint-id)`.

---

#### `add-checkpoint`
Adds a custody event without transferring ownership (e.g. a temperature scan mid-transit).

| Parameter | Type | Description |
|-----------|------|-------------|
| `product-id` | `uint` | Target product |
| `location` | `string-ascii 128` | Current location |
| `action` | `string-ascii 64` | Action label |
| `notes` | `string-ascii 256` | Free-text notes |
| `temperature-celsius-x10` | `int` | Temperature × 10 |
| `timestamp` | `uint` | Unix timestamp |

- Caller must be the current custodian, an active inspector, or an admin/owner.
- Product must not be recalled.
- Returns `(ok checkpoint-id)`.

---

### Quality Records

#### `add-quality-record`
Attaches a lab or quality inspection result to a product.

| Parameter | Type | Description |
|-----------|------|-------------|
| `product-id` | `uint` | Target product |
| `test-type` | `string-ascii 64` | Test category (e.g. `"SALMONELLA"`, `"PH-LEVEL"`) |
| `result` | `string-ascii 32` | Outcome (e.g. `"PASS"`, `"FAIL"`, `"PENDING"`) |
| `value-x100` | `(optional int)` | Numeric reading × 100, if applicable |
| `notes` | `string-ascii 256` | Free-text notes |
| `timestamp` | `uint` | Unix timestamp |

- Caller must have `ROLE-INSPECTOR`.
- Product must not be recalled.
- Maximum 20 quality records per product.
- Returns `(ok record-id)`.

---

### Recall

#### `recall-product`
Issues a product recall, setting status to `STATUS-RECALLED`. This is irreversible. Writes a checkpoint logging the recall event.

| Parameter | Type | Description |
|-----------|------|-------------|
| `product-id` | `uint` | Product to recall |
| `reason` | `string-ascii 256` | Reason for the recall |

- Caller must be an active inspector or an admin/owner.
- Returns `(ok checkpoint-id)`.

---

### Sale

#### `mark-sold`
Records the final point-of-sale event and advances status to `STATUS-SOLD`.

| Parameter | Type | Description |
|-----------|------|-------------|
| `product-id` | `uint` | Product being sold |
| `notes` | `string-ascii 256` | Sale notes |
| `timestamp` | `uint` | Unix timestamp of sale |

- Caller must have `ROLE-RETAILER` and be the current custodian.
- Product must be in `STATUS-AT-RETAILER`.
- Returns `(ok checkpoint-id)`.

---

### Read-Only Queries

| Function | Parameters | Returns |
|----------|-----------|---------|
| `get-product` | `product-id uint` | Full product record or `none` |
| `get-product-by-batch` | `batch-code string-ascii 32` | Full product record or `none` |
| `get-product-id-by-batch` | `batch-code string-ascii 32` | `{ product-id }` map entry or `none` |
| `get-checkpoint` | `checkpoint-id uint` | Full checkpoint record or `none` |
| `get-product-checkpoint-ids` | `product-id uint` | `{ ids: (list 50 uint) }` |
| `get-quality-record` | `record-id uint` | Full quality record or `none` |
| `get-product-quality-record-ids` | `product-id uint` | `{ ids: (list 20 uint) }` |
| `get-actor` | `actor principal` | Full actor record or `none` |
| `get-product-nonce` | — | Current product count as `uint` |
| `get-checkpoint-nonce` | — | Current checkpoint count as `uint` |
| `get-quality-record-nonce` | — | Current quality record count as `uint` |
| `is-recalled` | `product-id uint` | `bool` |
| `get-product-status` | `product-id uint` | `(some uint)` or `none` |
| `get-current-custodian` | `product-id uint` | `(some principal)` or `none` |

---

## Error Codes

| Code | Constant | Meaning |
|------|----------|---------|
| u100 | ERR-NOT-AUTHORIZED | Caller lacks permission |
| u101 | ERR-PRODUCT-NOT-FOUND | No product with given ID |
| u102 | ERR-PRODUCT-EXISTS | Batch code already registered |
| u103 | ERR-INVALID-STATUS | Illegal status value or transition |
| u104 | ERR-ACTOR-NOT-FOUND | Principal not in actor registry |
| u105 | ERR-ACTOR-EXISTS | Principal already registered |
| u106 | ERR-INVALID-ROLE | Role code out of range |
| u107 | ERR-PRODUCT-RECALLED | Operation blocked — product recalled |
| u108 | ERR-INVALID-TEMP | Reserved for temperature validation |
| u109 | ERR-CHECKPOINT-NOT-FOUND | No checkpoint with given ID |
| u110 | ERR-INVALID-PARAM | General parameter validation failure |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2 or later
- Node.js 18+ (optional, for off-chain scripts)
- Git

### Setup

```bash
git clone https://github.com/your-org/meattrace.git
cd meattrace
clarinet check
```

`clarinet check` performs static analysis on the contract. No errors should be reported.

### Run Tests

Place your test files under `tests/` as TypeScript files using the Clarinet SDK.

```bash
clarinet test
```

### Launch Console

Interact with the contract in a local REPL:

```bash
clarinet console
```

---

## Deployment

### Local Devnet

Start a local Stacks devnet and deploy all contracts defined in `Clarinet.toml`:

```bash
clarinet devnet start
```

The contract is deployed automatically. The deployer address is set as `CONTRACT-OWNER`.

### Testnet

1. Add your testnet account to `settings/Testnet.toml` (use environment variables or a secrets manager — never commit private keys).
2. Deploy using the Stacks CLI or Hiro Platform:

```bash
stx deploy_contract meattrace.clar meattrace \
  --testnet \
  --fee 10000 \
  --nonce <nonce> \
  --privateKey <your-private-key>
```

Or using the Clarinet deployment plan feature:

```bash
clarinet deployments apply --testnet
```

### Mainnet

1. Audit the contract thoroughly before mainnet deployment.
2. Confirm the deploying address holds sufficient STX to cover the contract deployment fee.
3. Apply the deployment plan targeting mainnet:

```bash
clarinet deployments apply --mainnet
```

The deploying principal becomes `CONTRACT-OWNER` and is the only address that can register the first admin actors without itself being in the actor registry.

---

## Usage Example

The following sequence demonstrates a typical product lifecycle using the Clarinet console or a Stacks client library.

```clarity
;; 1. Register a slaughterhouse actor (called by CONTRACT-OWNER)
(contract-call? .meattrace register-actor
  'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ
  u3
  "Apex Slaughterhouse"
  "Kansas City, MO")

;; 2. Register a product (called by the slaughterhouse principal)
(contract-call? .meattrace register-product
  "BATCH-2026-001"
  "BEEF"
  "RIBEYE"
  u2500
  "Green Valley Ranch"
  u1740000000)

;; 3. Transfer custody to a processor (called by slaughterhouse)
(contract-call? .meattrace transfer-custody
  u1
  'SP3FBR2AGK5H9QBDH3EEN6DF8EK8JY7RX8QJ5SVTE
  u2
  "Springfield Processing Plant"
  "RECEIVED"
  "Cold chain intact on arrival."
  -20
  u1740001000)

;; 4. Query product by batch code
(contract-call? .meattrace get-product-by-batch "BATCH-2026-001")
```

---

## License

MIT