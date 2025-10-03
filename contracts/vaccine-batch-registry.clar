;; Vaccine Batch Registry Contract
;; Smart contract to track vaccine batch origins and movement
;; Provides immutable provenance, storage condition logs, and chain of custody

;; ============================================
;; CONSTANTS
;; ============================================

(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_BATCH_NOT_FOUND (err u301))
(define-constant ERR_BATCH_EXISTS (err u302))
(define-constant ERR_INVALID_INPUT (err u303))
(define-constant ERR_CAPACITY_EXCEEDED (err u304))
(define-constant ERR_INVALID_STATUS (err u305))

(define-constant MAX_TYPE_LEN u64)
(define-constant MAX_LOCATION_LEN u128)
(define-constant MAX_STATUS_LEN u32)

;; ============================================
;; DATA MAPS AND VARIABLES
;; ============================================

(define-data-var batch-counter uint u0)

(define-map batches
  { batch-id: uint }
  {
    manufacturer: principal,
    vaccine-type: (string-ascii 64),
    quantity: uint,
    manufacturing-block: uint,
    expiration-block: uint,
    current-location: (string-ascii 128),
    quality-status: (string-ascii 32),
    is-active: bool
  }
)

(define-map batch-temperatures
  { batch-id: uint }
  {
    temperature-log: (list 100 int),
    last-recorded-block: uint
  }
)

(define-map batch-locations
  { batch-id: uint }
  {
    location-log: (list 50 (string-ascii 128)),
    last-update-block: uint
  }
)

(define-map custody-log
  { batch-id: uint }
  {
    transfer-count: uint,
    last-custodian: principal,
    last-transfer-block: uint
  }
)

(define-map manufacturer-batches
  { manufacturer: principal }
  { batch-ids: (list 100 uint) }
)

;; ============================================
;; PRIVATE HELPERS
;; ============================================

(define-private (next-batch-id)
  (let ((id (var-get batch-counter)))
    (var-set batch-counter (+ id u1))
    id
  )
)

(define-private (append-batch-to-manufacturer (who principal) (id uint))
  (let ((current (default-to { batch-ids: (list) } (map-get? manufacturer-batches { manufacturer: who }))))
    (map-set manufacturer-batches
      { manufacturer: who }
      { batch-ids: (unwrap! (as-max-len? (append (get batch-ids current) id) u100) ERR_CAPACITY_EXCEEDED) }
    )
    (ok true)
  )
)

;; ============================================
;; READ-ONLY FUNCTIONS
;; ============================================

(define-read-only (get-batch-info (batch-id uint))
  (map-get? batches { batch-id: batch-id })
)

(define-read-only (get-batch-temps (batch-id uint))
  (map-get? batch-temperatures { batch-id: batch-id })
)

(define-read-only (get-batch-locations (batch-id uint))
  (map-get? batch-locations { batch-id: batch-id })
)

(define-read-only (get-custody (batch-id uint))
  (map-get? custody-log { batch-id: batch-id })
)

(define-read-only (get-manufacturer-batches (who principal))
  (map-get? manufacturer-batches { manufacturer: who })
)

;; ============================================
;; PUBLIC FUNCTIONS
;; ============================================

(define-public (register-batch
  (vaccine-type (string-ascii 64))
  (quantity uint)
  (expiration-block uint)
  (initial-location (string-ascii 128))
  (quality-status (string-ascii 32))
)
  (let (
    (id (next-batch-id))
    (now stacks-block-height)
  )
    (asserts! (> quantity u0) ERR_INVALID_INPUT)
    (asserts! (> expiration-block now) ERR_INVALID_INPUT)
    
    ;; save batch
    (map-set batches
      { batch-id: id }
      {
        manufacturer: tx-sender,
        vaccine-type: vaccine-type,
        quantity: quantity,
        manufacturing-block: now,
        expiration-block: expiration-block,
        current-location: initial-location,
        quality-status: quality-status,
        is-active: true
      }
    )

    ;; initialize logs
    (map-set batch-temperatures { batch-id: id } { temperature-log: (list), last-recorded-block: now })
    (map-set batch-locations { batch-id: id } { location-log: (list initial-location), last-update-block: now })
    (map-set custody-log { batch-id: id } { transfer-count: u0, last-custodian: tx-sender, last-transfer-block: now })

    ;; index by manufacturer
    (unwrap-panic (append-batch-to-manufacturer tx-sender id))
    
    (ok id)
  )
)

(define-public (update-location (batch-id uint) (new-location (string-ascii 128)))
  (let ((now stacks-block-height))
    (let ((b (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND)))
      (asserts! (get is-active b) ERR_INVALID_STATUS)
      (map-set batches { batch-id: batch-id } (merge b { current-location: new-location }))
      (let ((loc (default-to { location-log: (list), last-update-block: u0 } (map-get? batch-locations { batch-id: batch-id }))))
        (map-set batch-locations { batch-id: batch-id }
          { location-log: (unwrap! (as-max-len? (append (get location-log loc) new-location) u50) ERR_CAPACITY_EXCEEDED),
            last-update-block: now })
      )
      (ok true)
    )
  )
)

(define-public (record-temperature (batch-id uint) (celsius int))
  (let ((now stacks-block-height))
    (let ((b (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND)))
      (asserts! (get is-active b) ERR_INVALID_STATUS)
      (let ((tmp (default-to { temperature-log: (list), last-recorded-block: u0 } (map-get? batch-temperatures { batch-id: batch-id }))))
        (map-set batch-temperatures { batch-id: batch-id }
          { temperature-log: (unwrap! (as-max-len? (append (get temperature-log tmp) celsius) u100) ERR_CAPACITY_EXCEEDED),
            last-recorded-block: now })
      )
      (ok true)
    )
  )
)

(define-public (transfer-custody (batch-id uint) (new-custodian principal))
  (let ((now stacks-block-height))
    (let ((b (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND)))
      (asserts! (is-eq tx-sender (get manufacturer b)) ERR_UNAUTHORIZED)
      (let ((c (default-to { transfer-count: u0, last-custodian: tx-sender, last-transfer-block: u0 } (map-get? custody-log { batch-id: batch-id }))))
        (map-set custody-log { batch-id: batch-id }
          { transfer-count: (+ (get transfer-count c) u1),
            last-custodian: new-custodian,
            last-transfer-block: now })
      )
      (ok true)
    )
  )
)

(define-public (update-quality-status (batch-id uint) (new-status (string-ascii 32)))
  (let ((b (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get manufacturer b)) ERR_UNAUTHORIZED)
    (map-set batches { batch-id: batch-id } (merge b { quality-status: new-status }))
    (ok true)
  )
)

(define-public (deactivate-batch (batch-id uint))
  (let ((b (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get manufacturer b)) ERR_UNAUTHORIZED)
    (map-set batches { batch-id: batch-id } (merge b { is-active: false }))
    (ok true)
  )
)
