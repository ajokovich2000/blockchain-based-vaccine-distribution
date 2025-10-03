;; Distribution Tracker Contract
;; Smart contract to verify proper allocation to health centers
;; Manages vaccine distribution, administration tracking, and reporting

;; ============================================
;; CONSTANTS
;; ============================================

(define-constant ERR_UNAUTHORIZED (err u400))
(define-constant ERR_CENTER_NOT_FOUND (err u401))
(define-constant ERR_CENTER_EXISTS (err u402))
(define-constant ERR_DISTRIBUTION_NOT_FOUND (err u403))
(define-constant ERR_INSUFFICIENT_QUANTITY (err u404))
(define-constant ERR_INVALID_INPUT (err u405))
(define-constant ERR_CAPACITY_EXCEEDED (err u406))
(define-constant ERR_ALREADY_COMPLETED (err u407))

(define-constant MAX_NAME_LEN u256)
(define-constant MAX_LOCATION_LEN u256)

;; ============================================
;; DATA MAPS AND VARIABLES
;; ============================================

(define-data-var center-counter uint u0)
(define-data-var distribution-counter uint u0)
(define-data-var admin principal tx-sender)

(define-map health-centers
  { center-id: uint }
  {
    name: (string-ascii 256),
    location: (string-ascii 256),
    capacity: uint,
    administrator: principal,
    population-served: uint,
    is-verified: bool,
    registration-block: uint
  }
)

(define-map distributions
  { distribution-id: uint }
  {
    batch-id: uint,
    health-center-id: uint,
    quantity-allocated: uint,
    quantity-administered: uint,
    allocation-block: uint,
    completion-status: bool,
    allocator: principal
  }
)

(define-map center-allocations
  { health-center-id: uint }
  { distribution-ids: (list 100 uint) }
)

(define-map batch-distributions
  { batch-id: uint }
  { distribution-ids: (list 50 uint) }
)

(define-map administration-log
  { distribution-id: uint }
  {
    administered-count: uint,
    last-administration: uint,
    completion-rate: uint
  }
)

;; ============================================
;; PRIVATE HELPERS
;; ============================================

(define-private (next-center-id)
  (let ((id (var-get center-counter)))
    (var-set center-counter (+ id u1))
    id
  )
)

(define-private (next-distribution-id)
  (let ((id (var-get distribution-counter)))
    (var-set distribution-counter (+ id u1))
    id
  )
)

(define-private (append-distribution-to-center (center-id uint) (dist-id uint))
  (let ((current (default-to { distribution-ids: (list) } (map-get? center-allocations { health-center-id: center-id }))))
    (map-set center-allocations
      { health-center-id: center-id }
      { distribution-ids: (unwrap! (as-max-len? (append (get distribution-ids current) dist-id) u100) ERR_CAPACITY_EXCEEDED) }
    )
    (ok true)
  )
)

(define-private (append-distribution-to-batch (batch-id uint) (dist-id uint))
  (let ((current (default-to { distribution-ids: (list) } (map-get? batch-distributions { batch-id: batch-id }))))
    (map-set batch-distributions
      { batch-id: batch-id }
      { distribution-ids: (unwrap! (as-max-len? (append (get distribution-ids current) dist-id) u50) ERR_CAPACITY_EXCEEDED) }
    )
    (ok true)
  )
)

;; ============================================
;; READ-ONLY FUNCTIONS
;; ============================================

(define-read-only (get-health-center (center-id uint))
  (map-get? health-centers { center-id: center-id })
)

(define-read-only (get-distribution (distribution-id uint))
  (map-get? distributions { distribution-id: distribution-id })
)

(define-read-only (get-center-distributions (center-id uint))
  (map-get? center-allocations { health-center-id: center-id })
)

(define-read-only (get-batch-distributions (batch-id uint))
  (map-get? batch-distributions { batch-id: batch-id })
)

(define-read-only (get-administration-stats (distribution-id uint))
  (map-get? administration-log { distribution-id: distribution-id })
)

(define-read-only (get-total-centers)
  (var-get center-counter)
)

(define-read-only (get-total-distributions)
  (var-get distribution-counter)
)

;; ============================================
;; PUBLIC FUNCTIONS
;; ============================================

(define-public (register-health-center
  (name (string-ascii 256))
  (location (string-ascii 256))
  (capacity uint)
  (population-served uint)
  (administrator principal)
)
  (let (
    (id (next-center-id))
    (now stacks-block-height)
  )
    (asserts! (> capacity u0) ERR_INVALID_INPUT)
    (asserts! (> population-served u0) ERR_INVALID_INPUT)
    
    (map-set health-centers
      { center-id: id }
      {
        name: name,
        location: location,
        capacity: capacity,
        administrator: administrator,
        population-served: population-served,
        is-verified: false,
        registration-block: now
      }
    )
    
    ;; Initialize allocations list
    (map-set center-allocations { health-center-id: id } { distribution-ids: (list) })
    
    (ok id)
  )
)

(define-public (verify-health-center (center-id uint))
  (let ((center (unwrap! (map-get? health-centers { center-id: center-id }) ERR_CENTER_NOT_FOUND)))
    (asserts! (is-eq tx-sender (var-get admin)) ERR_UNAUTHORIZED)
    (map-set health-centers { center-id: center-id } (merge center { is-verified: true }))
    (ok true)
  )
)

(define-public (allocate-vaccines
  (batch-id uint)
  (health-center-id uint)
  (quantity uint)
)
  (let (
    (id (next-distribution-id))
    (now stacks-block-height)
  )
    (let ((center (unwrap! (map-get? health-centers { center-id: health-center-id }) ERR_CENTER_NOT_FOUND)))
      (asserts! (get is-verified center) ERR_UNAUTHORIZED)
      (asserts! (> quantity u0) ERR_INVALID_INPUT)
      
      ;; Create distribution record
      (map-set distributions
        { distribution-id: id }
        {
          batch-id: batch-id,
          health-center-id: health-center-id,
          quantity-allocated: quantity,
          quantity-administered: u0,
          allocation-block: now,
          completion-status: false,
          allocator: tx-sender
        }
      )
      
      ;; Initialize administration log
      (map-set administration-log
        { distribution-id: id }
        {
          administered-count: u0,
          last-administration: now,
          completion-rate: u0
        }
      )
      
      ;; Index by center and batch
      (unwrap-panic (append-distribution-to-center health-center-id id))
      (unwrap-panic (append-distribution-to-batch batch-id id))
      
      (ok id)
    )
  )
)

(define-public (record-administration (distribution-id uint) (administered-quantity uint))
  (let (
    (dist (unwrap! (map-get? distributions { distribution-id: distribution-id }) ERR_DISTRIBUTION_NOT_FOUND))
    (now stacks-block-height)
  )
    (let ((center (unwrap! (map-get? health-centers { center-id: (get health-center-id dist) }) ERR_CENTER_NOT_FOUND)))
      ;; Only center administrator can record
      (asserts! (is-eq tx-sender (get administrator center)) ERR_UNAUTHORIZED)
      (asserts! (not (get completion-status dist)) ERR_ALREADY_COMPLETED)
      
      (let (
        (new-total (+ (get quantity-administered dist) administered-quantity))
        (allocated (get quantity-allocated dist))
      )
        (asserts! (<= new-total allocated) ERR_INSUFFICIENT_QUANTITY)
        
        (let ((is-complete (>= new-total allocated)))
          ;; Update distribution
          (map-set distributions
            { distribution-id: distribution-id }
            (merge dist 
              { quantity-administered: new-total,
                completion-status: is-complete })
          )
          
          ;; Update administration log
          (let ((completion-rate (/ (* new-total u100) allocated)))
            (map-set administration-log
              { distribution-id: distribution-id }
              {
                administered-count: new-total,
                last-administration: now,
                completion-rate: completion-rate
              }
            )
          )
          
          (ok new-total)
        )
      )
    )
  )
)

(define-public (update-center-info
  (center-id uint)
  (new-capacity uint)
  (new-population uint)
)
  (let ((center (unwrap! (map-get? health-centers { center-id: center-id }) ERR_CENTER_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get administrator center)) ERR_UNAUTHORIZED)
    
    (map-set health-centers
      { center-id: center-id }
      (merge center 
        { capacity: new-capacity,
          population-served: new-population })
    )
    
    (ok true)
  )
)

(define-public (transfer-center-admin (center-id uint) (new-admin principal))
  (let ((center (unwrap! (map-get? health-centers { center-id: center-id }) ERR_CENTER_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get administrator center)) ERR_UNAUTHORIZED)
    
    (map-set health-centers
      { center-id: center-id }
      (merge center { administrator: new-admin })
    )
    
    (ok true)
  )
)

(define-public (set-admin (new-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get admin)) ERR_UNAUTHORIZED)
    (var-set admin new-admin)
    (ok true)
  )
)
