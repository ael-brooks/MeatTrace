;; MeatTrace - On-chain digital twin for meat product provenance and quality assurance
;; Each product gets a unique on-chain record anchoring its full supply-chain lifecycle.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-PRODUCT-NOT-FOUND     (err u101))
(define-constant ERR-PRODUCT-EXISTS        (err u102))
(define-constant ERR-INVALID-STATUS        (err u103))
(define-constant ERR-ACTOR-NOT-FOUND       (err u104))
(define-constant ERR-ACTOR-EXISTS          (err u105))
(define-constant ERR-INVALID-ROLE          (err u106))
(define-constant ERR-PRODUCT-RECALLED      (err u107))
(define-constant ERR-INVALID-TEMP          (err u108))
(define-constant ERR-CHECKPOINT-NOT-FOUND  (err u109))
(define-constant ERR-INVALID-PARAM         (err u110))

;; Product status codes
(define-constant STATUS-SLAUGHTERED  u1)
(define-constant STATUS-PROCESSING   u2)
(define-constant STATUS-PACKAGED     u3)
(define-constant STATUS-IN-TRANSIT   u4)
(define-constant STATUS-AT-RETAILER  u5)
(define-constant STATUS-SOLD         u6)
(define-constant STATUS-RECALLED     u7)

;; Actor role codes
(define-constant ROLE-ADMIN       u1)
(define-constant ROLE-FARM        u2)
(define-constant ROLE-SLAUGHTER   u3)
(define-constant ROLE-PROCESSOR   u4)
(define-constant ROLE-PACKAGER    u5)
(define-constant ROLE-TRANSPORTER u6)
(define-constant ROLE-RETAILER    u7)
(define-constant ROLE-INSPECTOR   u8)

;; Max items per product
(define-constant MAX-CHECKPOINTS u50)
(define-constant MAX-QUALITY-RECORDS u20)

;; ============================================================
;; Data vars
;; ============================================================

(define-data-var product-nonce uint u0)
(define-data-var checkpoint-nonce uint u0)
(define-data-var quality-record-nonce uint u0)

;; ============================================================
;; Data maps
;; ============================================================

;; Registered supply-chain actors
(define-map actors
  { actor: principal }
  {
    role: uint,
    name: (string-ascii 64),
    location: (string-ascii 128),
    registered-at: uint,
    active: bool
  }
)

;; Core product digital twin
(define-map products
  { product-id: uint }
  {
    batch-code: (string-ascii 32),
    species: (string-ascii 32),       ;; e.g. "BEEF", "PORK", "LAMB"
    cut: (string-ascii 64),           ;; e.g. "RIBEYE", "SHOULDER"
    weight-grams: uint,
    origin-farm: (string-ascii 128),
    slaughter-date: uint,             ;; Unix timestamp (seconds)
    slaughter-block: uint,
    status: uint,
    current-custodian: principal,
    owner: principal,
    recall-reason: (optional (string-ascii 256)),
    created-at: uint,
    updated-at: uint
  }
)

;; Maps batch-code to product-id for lookup
(define-map batch-to-product
  { batch-code: (string-ascii 32) }
  { product-id: uint }
)

;; Custody / supply-chain checkpoints
(define-map checkpoints
  { checkpoint-id: uint }
  {
    product-id: uint,
    actor: principal,
    role: uint,
    location: (string-ascii 128),
    action: (string-ascii 64),        ;; e.g. "RECEIVED", "PROCESSED", "SHIPPED"
    notes: (string-ascii 256),
    temperature-celsius-x10: int,     ;; temp * 10 to avoid floats, e.g. -18.5 -> -185
    block-height: uint,
    timestamp: uint                   ;; Unix timestamp supplied by actor
  }
)

;; Index: product-id -> list of checkpoint-ids
(define-map product-checkpoints
  { product-id: uint }
  { ids: (list 50 uint) }
)

;; Quality / lab test records
(define-map quality-records
  { record-id: uint }
  {
    product-id: uint,
    inspector: principal,
    test-type: (string-ascii 64),     ;; e.g. "SALMONELLA", "E-COLI", "PH-LEVEL"
    result: (string-ascii 32),        ;; e.g. "PASS", "FAIL", "PENDING"
    value-x100: (optional int),       ;; optional numeric reading * 100
    notes: (string-ascii 256),
    block-height: uint,
    timestamp: uint
  }
)

;; Index: product-id -> list of quality-record-ids
(define-map product-quality-records
  { product-id: uint }
  { ids: (list 20 uint) }
)

;; ============================================================
;; Private helpers
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-admin-or-owner (caller principal))
  (or
    (is-eq caller CONTRACT-OWNER)
    (match (map-get? actors { actor: caller })
      actor-data (and (is-eq (get role actor-data) ROLE-ADMIN) (get active actor-data))
      false
    )
  )
)

(define-private (actor-has-role (caller principal) (required-role uint))
  (match (map-get? actors { actor: caller })
    actor-data (and (is-eq (get role actor-data) required-role) (get active actor-data))
    false
  )
)

(define-private (actor-is-active (caller principal))
  (match (map-get? actors { actor: caller })
    actor-data (get active actor-data)
    false
  )
)

(define-private (valid-status (s uint))
  (and (>= s u1) (<= s u7))
)

(define-private (valid-role (r uint))
  (and (>= r u1) (<= r u8))
)

(define-private (status-transition-ok (current uint) (next uint))
  ;; Recalled products are terminal; sold products cannot go back.
  ;; Otherwise allow forward progression or inspector recall from any state.
  (if (is-eq current STATUS-RECALLED)
    false
    (if (is-eq next STATUS-RECALLED)
      true  ;; Any authorized actor can trigger recall
      (if (is-eq current STATUS-SOLD)
        false
        (> next current)  ;; Status must move forward
      )
    )
  )
)

(define-private (append-checkpoint-id (product-id uint) (checkpoint-id uint))
  (let ((current (default-to { ids: (list) } (map-get? product-checkpoints { product-id: product-id }))))
    (map-set product-checkpoints
      { product-id: product-id }
      { ids: (unwrap-panic (as-max-len? (append (get ids current) checkpoint-id) u50)) }
    )
  )
)

(define-private (append-quality-record-id (product-id uint) (record-id uint))
  (let ((current (default-to { ids: (list) } (map-get? product-quality-records { product-id: product-id }))))
    (map-set product-quality-records
      { product-id: product-id }
      { ids: (unwrap-panic (as-max-len? (append (get ids current) record-id) u20)) }
    )
  )
)

;; ============================================================
;; Actor management (admin only)
;; ============================================================

;; Register a new supply-chain actor
(define-public (register-actor
    (actor principal)
    (role uint)
    (name (string-ascii 64))
    (location (string-ascii 128)))
  (begin
    (asserts! (is-admin-or-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (valid-role role) ERR-INVALID-ROLE)
    (asserts! (is-none (map-get? actors { actor: actor })) ERR-ACTOR-EXISTS)
    (map-set actors
      { actor: actor }
      {
        role: role,
        name: name,
        location: location,
        registered-at: stacks-block-height,
        active: true
      }
    )
    (ok actor)
  )
)

;; Update an existing actor's details
(define-public (update-actor
    (actor principal)
    (name (string-ascii 64))
    (location (string-ascii 128))
    (active bool))
  (let ((actor-data (unwrap! (map-get? actors { actor: actor }) ERR-ACTOR-NOT-FOUND)))
    (asserts! (is-admin-or-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set actors
      { actor: actor }
      (merge actor-data { name: name, location: location, active: active })
    )
    (ok actor)
  )
)

;; Deactivate an actor
(define-public (deactivate-actor (actor principal))
  (let ((actor-data (unwrap! (map-get? actors { actor: actor }) ERR-ACTOR-NOT-FOUND)))
    (asserts! (is-admin-or-owner tx-sender) ERR-NOT-AUTHORIZED)
    (map-set actors { actor: actor } (merge actor-data { active: false }))
    (ok actor)
  )
)

;; ============================================================
;; Product registration
;; ============================================================

;; Register a new meat product digital twin (slaughterhouse role required)
(define-public (register-product
    (batch-code (string-ascii 32))
    (species (string-ascii 32))
    (cut (string-ascii 64))
    (weight-grams uint)
    (origin-farm (string-ascii 128))
    (slaughter-date uint))
  (let
    (
      (product-id (+ (var-get product-nonce) u1))
    )
    (asserts! (actor-has-role tx-sender ROLE-SLAUGHTER) ERR-NOT-AUTHORIZED)
    (asserts! (> weight-grams u0) ERR-INVALID-PARAM)
    (asserts! (is-none (map-get? batch-to-product { batch-code: batch-code })) ERR-PRODUCT-EXISTS)
    (var-set product-nonce product-id)
    (map-set products
      { product-id: product-id }
      {
        batch-code: batch-code,
        species: species,
        cut: cut,
        weight-grams: weight-grams,
        origin-farm: origin-farm,
        slaughter-date: slaughter-date,
        slaughter-block: stacks-block-height,
        status: STATUS-SLAUGHTERED,
        current-custodian: tx-sender,
        owner: tx-sender,
        recall-reason: none,
        created-at: stacks-block-height,
        updated-at: stacks-block-height
      }
    )
    (map-set batch-to-product { batch-code: batch-code } { product-id: product-id })
    (ok product-id)
  )
)

;; ============================================================
;; Custody transfer & status update
;; ============================================================

;; Transfer custody to a new actor and advance status
(define-public (transfer-custody
    (product-id uint)
    (new-custodian principal)
    (new-status uint)
    (location (string-ascii 128))
    (action (string-ascii 64))
    (notes (string-ascii 256))
    (temperature-celsius-x10 int)
    (timestamp uint))
  (let
    (
      (product (unwrap! (map-get? products { product-id: product-id }) ERR-PRODUCT-NOT-FOUND))
      (checkpoint-id (+ (var-get checkpoint-nonce) u1))
      (caller-actor (unwrap! (map-get? actors { actor: tx-sender }) ERR-ACTOR-NOT-FOUND))
    )
    (asserts! (actor-is-active tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get current-custodian product) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status product) STATUS-RECALLED)) ERR-PRODUCT-RECALLED)
    (asserts! (valid-status new-status) ERR-INVALID-STATUS)
    (asserts! (status-transition-ok (get status product) new-status) ERR-INVALID-STATUS)
    (asserts! (actor-is-active new-custodian) ERR-ACTOR-NOT-FOUND)
    ;; Record checkpoint
    (var-set checkpoint-nonce checkpoint-id)
    (map-set checkpoints
      { checkpoint-id: checkpoint-id }
      {
        product-id: product-id,
        actor: tx-sender,
        role: (get role caller-actor),
        location: location,
        action: action,
        notes: notes,
        temperature-celsius-x10: temperature-celsius-x10,
        block-height: stacks-block-height,
        timestamp: timestamp
      }
    )
    (append-checkpoint-id product-id checkpoint-id)
    ;; Update product
    (map-set products
      { product-id: product-id }
      (merge product
        {
          status: new-status,
          current-custodian: new-custodian,
          updated-at: stacks-block-height
        }
      )
    )
    (ok checkpoint-id)
  )
)

;; Add a checkpoint without changing custody (e.g. in-transit scan)
(define-public (add-checkpoint
    (product-id uint)
    (location (string-ascii 128))
    (action (string-ascii 64))
    (notes (string-ascii 256))
    (temperature-celsius-x10 int)
    (timestamp uint))
  (let
    (
      (product (unwrap! (map-get? products { product-id: product-id }) ERR-PRODUCT-NOT-FOUND))
      (checkpoint-id (+ (var-get checkpoint-nonce) u1))
      (caller-actor (unwrap! (map-get? actors { actor: tx-sender }) ERR-ACTOR-NOT-FOUND))
    )
    (asserts! (actor-is-active tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status product) STATUS-RECALLED)) ERR-PRODUCT-RECALLED)
    ;; Must be current custodian or inspector
    (asserts!
      (or
        (is-eq (get current-custodian product) tx-sender)
        (is-eq (get role caller-actor) ROLE-INSPECTOR)
        (is-admin-or-owner tx-sender)
      )
      ERR-NOT-AUTHORIZED
    )
    (var-set checkpoint-nonce checkpoint-id)
    (map-set checkpoints
      { checkpoint-id: checkpoint-id }
      {
        product-id: product-id,
        actor: tx-sender,
        role: (get role caller-actor),
        location: location,
        action: action,
        notes: notes,
        temperature-celsius-x10: temperature-celsius-x10,
        block-height: stacks-block-height,
        timestamp: timestamp
      }
    )
    (append-checkpoint-id product-id checkpoint-id)
    (map-set products { product-id: product-id }
      (merge product { updated-at: stacks-block-height })
    )
    (ok checkpoint-id)
  )
)

;; ============================================================
;; Quality records
;; ============================================================

;; Add a quality / lab test record (inspector role required)
(define-public (add-quality-record
    (product-id uint)
    (test-type (string-ascii 64))
    (result (string-ascii 32))
    (value-x100 (optional int))
    (notes (string-ascii 256))
    (timestamp uint))
  (let
    (
      (product (unwrap! (map-get? products { product-id: product-id }) ERR-PRODUCT-NOT-FOUND))
      (record-id (+ (var-get quality-record-nonce) u1))
    )
    (asserts! (actor-has-role tx-sender ROLE-INSPECTOR) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status product) STATUS-RECALLED)) ERR-PRODUCT-RECALLED)
    (var-set quality-record-nonce record-id)
    (map-set quality-records
      { record-id: record-id }
      {
        product-id: product-id,
        inspector: tx-sender,
        test-type: test-type,
        result: result,
        value-x100: value-x100,
        notes: notes,
        block-height: stacks-block-height,
        timestamp: timestamp
      }
    )
    (append-quality-record-id product-id record-id)
    (map-set products { product-id: product-id }
      (merge product { updated-at: stacks-block-height })
    )
    (ok record-id)
  )
)

;; ============================================================
;; Recall
;; ============================================================

;; Issue a product recall (inspector or admin/owner)
(define-public (recall-product
    (product-id uint)
    (reason (string-ascii 256)))
  (let
    (
      (product (unwrap! (map-get? products { product-id: product-id }) ERR-PRODUCT-NOT-FOUND))
      (checkpoint-id (+ (var-get checkpoint-nonce) u1))
      (caller-role
        (match (map-get? actors { actor: tx-sender })
          a (get role a)
          u0
        )
      )
    )
    (asserts!
      (or
        (is-admin-or-owner tx-sender)
        (actor-has-role tx-sender ROLE-INSPECTOR)
      )
      ERR-NOT-AUTHORIZED
    )
    (asserts! (not (is-eq (get status product) STATUS-RECALLED)) ERR-PRODUCT-RECALLED)
    ;; Log recall checkpoint
    (var-set checkpoint-nonce checkpoint-id)
    (map-set checkpoints
      { checkpoint-id: checkpoint-id }
      {
        product-id: product-id,
        actor: tx-sender,
        role: caller-role,
        location: "RECALL-ISSUED",
        action: "RECALLED",
        notes: reason,
        temperature-celsius-x10: 0,
        block-height: stacks-block-height,
        timestamp: stacks-block-height
      }
    )
    (append-checkpoint-id product-id checkpoint-id)
    (map-set products
      { product-id: product-id }
      (merge product
        {
          status: STATUS-RECALLED,
          recall-reason: (some reason),
          updated-at: stacks-block-height
        }
      )
    )
    (ok checkpoint-id)
  )
)

;; ============================================================
;; Mark as sold (retailer only)
;; ============================================================

(define-public (mark-sold (product-id uint) (notes (string-ascii 256)) (timestamp uint))
  (let
    (
      (product (unwrap! (map-get? products { product-id: product-id }) ERR-PRODUCT-NOT-FOUND))
      (checkpoint-id (+ (var-get checkpoint-nonce) u1))
    )
    (asserts! (actor-has-role tx-sender ROLE-RETAILER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get current-custodian product) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status product) STATUS-RECALLED)) ERR-PRODUCT-RECALLED)
    (asserts! (is-eq (get status product) STATUS-AT-RETAILER) ERR-INVALID-STATUS)
    (var-set checkpoint-nonce checkpoint-id)
    (map-set checkpoints
      { checkpoint-id: checkpoint-id }
      {
        product-id: product-id,
        actor: tx-sender,
        role: ROLE-RETAILER,
        location: "POINT-OF-SALE",
        action: "SOLD",
        notes: notes,
        temperature-celsius-x10: 0,
        block-height: stacks-block-height,
        timestamp: timestamp
      }
    )
    (append-checkpoint-id product-id checkpoint-id)
    (map-set products
      { product-id: product-id }
      (merge product { status: STATUS-SOLD, updated-at: stacks-block-height })
    )
    (ok checkpoint-id)
  )
)

;; ============================================================
;; Read-only queries
;; ============================================================

(define-read-only (get-product (product-id uint))
  (map-get? products { product-id: product-id })
)

(define-read-only (get-product-by-batch (batch-code (string-ascii 32)))
  (match (map-get? batch-to-product { batch-code: batch-code })
    ref (map-get? products { product-id: (get product-id ref) })
    none
  )
)

(define-read-only (get-product-id-by-batch (batch-code (string-ascii 32)))
  (map-get? batch-to-product { batch-code: batch-code })
)

(define-read-only (get-checkpoint (checkpoint-id uint))
  (map-get? checkpoints { checkpoint-id: checkpoint-id })
)

(define-read-only (get-product-checkpoint-ids (product-id uint))
  (default-to { ids: (list) } (map-get? product-checkpoints { product-id: product-id }))
)

(define-read-only (get-quality-record (record-id uint))
  (map-get? quality-records { record-id: record-id })
)

(define-read-only (get-product-quality-record-ids (product-id uint))
  (default-to { ids: (list) } (map-get? product-quality-records { product-id: product-id }))
)

(define-read-only (get-actor (actor principal))
  (map-get? actors { actor: actor })
)

(define-read-only (get-product-nonce)
  (var-get product-nonce)
)

(define-read-only (get-checkpoint-nonce)
  (var-get checkpoint-nonce)
)

(define-read-only (get-quality-record-nonce)
  (var-get quality-record-nonce)
)

(define-read-only (is-recalled (product-id uint))
  (match (map-get? products { product-id: product-id })
    product (is-eq (get status product) STATUS-RECALLED)
    false
  )
)

(define-read-only (get-product-status (product-id uint))
  (match (map-get? products { product-id: product-id })
    product (some (get status product))
    none
  )
)

(define-read-only (get-current-custodian (product-id uint))
  (match (map-get? products { product-id: product-id })
    product (some (get current-custodian product))
    none
  )
)
