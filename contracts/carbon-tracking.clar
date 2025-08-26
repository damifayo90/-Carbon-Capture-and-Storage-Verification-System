;; Carbon Tracking Contract
;; Tracks CO2 from capture through permanent storage with full chain of custody

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-BATCH-NOT-FOUND (err u102))
(define-constant ERR-INVALID-STATUS (err u103))
(define-constant ERR-ALREADY-EXISTS (err u104))
(define-constant ERR-INVALID-TIMESTAMP (err u105))

;; Data Variables
(define-data-var next-batch-id uint u1)
(define-data-var total-captured uint u0)
(define-data-var total-stored uint u0)

;; Carbon Batch Status
(define-constant STATUS-CAPTURED u1)
(define-constant STATUS-IN-TRANSPORT u2)
(define-constant STATUS-INJECTED u3)
(define-constant STATUS-VERIFIED-STORED u4)

;; Carbon Batch Data Structure
(define-map carbon-batches
  { batch-id: uint }
  {
    capture-source: (string-ascii 100),
    capture-amount: uint,
    capture-timestamp: uint,
    capture-location: (string-ascii 100),
    transport-method: (string-ascii 50),
    transport-timestamp: (optional uint),
    storage-site-id: (optional uint),
    injection-timestamp: (optional uint),
    verification-timestamp: (optional uint),
    status: uint,
    operator: principal,
    verifier: (optional principal)
  }
)

;; Authorized Operators
(define-map authorized-operators principal bool)

;; Capture Source Registry
(define-map capture-sources
  { source-id: (string-ascii 100) }
  {
    operator: principal,
    location: (string-ascii 100),
    capacity: uint,
    active: bool
  }
)

;; Transport Records
(define-map transport-records
  { batch-id: uint }
  {
    route: (string-ascii 200),
    vehicle-id: (string-ascii 50),
    start-timestamp: uint,
    end-timestamp: (optional uint),
    amount-transported: uint
  }
)

;; Authorization Functions
(define-public (authorize-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-operators operator true))
  )
)

(define-public (revoke-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-operators operator false))
  )
)

(define-read-only (is-authorized-operator (operator principal))
  (default-to false (map-get? authorized-operators operator))
)

;; Capture Source Management
(define-public (register-capture-source
  (source-id (string-ascii 100))
  (location (string-ascii 100))
  (capacity uint))
  (begin
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> capacity u0) ERR-INVALID-AMOUNT)
    (asserts! (is-none (map-get? capture-sources { source-id: source-id })) ERR-ALREADY-EXISTS)
    (ok (map-set capture-sources
      { source-id: source-id }
      {
        operator: tx-sender,
        location: location,
        capacity: capacity,
        active: true
      }
    ))
  )
)

;; Carbon Capture Recording
(define-public (record-capture
  (source-id (string-ascii 100))
  (amount uint)
  (location (string-ascii 100))
  (timestamp uint))
  (let
    (
      (batch-id (var-get next-batch-id))
      (source-data (map-get? capture-sources { source-id: source-id }))
    )
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> timestamp u0) ERR-INVALID-TIMESTAMP)
    (asserts! (is-some source-data) ERR-BATCH-NOT-FOUND)

    ;; Record the carbon batch
    (map-set carbon-batches
      { batch-id: batch-id }
      {
        capture-source: source-id,
        capture-amount: amount,
        capture-timestamp: timestamp,
        capture-location: location,
        transport-method: "",
        transport-timestamp: none,
        storage-site-id: none,
        injection-timestamp: none,
        verification-timestamp: none,
        status: STATUS-CAPTURED,
        operator: tx-sender,
        verifier: none
      }
    )

    ;; Update counters
    (var-set next-batch-id (+ batch-id u1))
    (var-set total-captured (+ (var-get total-captured) amount))

    (ok batch-id)
  )
)

;; Transport Recording
(define-public (record-transport
  (batch-id uint)
  (transport-method (string-ascii 50))
  (route (string-ascii 200))
  (vehicle-id (string-ascii 50))
  (timestamp uint))
  (let
    (
      (batch-data (unwrap! (map-get? carbon-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
    )
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status batch-data) STATUS-CAPTURED) ERR-INVALID-STATUS)
    (asserts! (> timestamp (get capture-timestamp batch-data)) ERR-INVALID-TIMESTAMP)

    ;; Update batch status
    (map-set carbon-batches
      { batch-id: batch-id }
      (merge batch-data {
        transport-method: transport-method,
        transport-timestamp: (some timestamp),
        status: STATUS-IN-TRANSPORT
      })
    )

    ;; Record transport details
    (map-set transport-records
      { batch-id: batch-id }
      {
        route: route,
        vehicle-id: vehicle-id,
        start-timestamp: timestamp,
        end-timestamp: none,
        amount-transported: (get capture-amount batch-data)
      }
    )

    (ok true)
  )
)

;; Storage Injection Recording
(define-public (record-injection
  (batch-id uint)
  (storage-site-id uint)
  (timestamp uint))
  (let
    (
      (batch-data (unwrap! (map-get? carbon-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
      (transport-timestamp (unwrap! (get transport-timestamp batch-data) ERR-INVALID-STATUS))
    )
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status batch-data) STATUS-IN-TRANSPORT) ERR-INVALID-STATUS)
    (asserts! (> timestamp transport-timestamp) ERR-INVALID-TIMESTAMP)

    ;; Update batch with injection details
    (map-set carbon-batches
      { batch-id: batch-id }
      (merge batch-data {
        storage-site-id: (some storage-site-id),
        injection-timestamp: (some timestamp),
        status: STATUS-INJECTED
      })
    )

    ;; Update transport record end time
    (let
      (
        (transport-data (unwrap! (map-get? transport-records { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
      )
      (map-set transport-records
        { batch-id: batch-id }
        (merge transport-data { end-timestamp: (some timestamp) })
      )
    )

    (ok true)
  )
)

;; Verification Recording
(define-public (record-verification
  (batch-id uint)
  (verifier principal)
  (timestamp uint))
  (let
    (
      (batch-data (unwrap! (map-get? carbon-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
      (injection-timestamp (unwrap! (get injection-timestamp batch-data) ERR-INVALID-STATUS))
    )
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status batch-data) STATUS-INJECTED) ERR-INVALID-STATUS)
    (asserts! (> timestamp injection-timestamp) ERR-INVALID-TIMESTAMP)

    ;; Update batch with verification
    (map-set carbon-batches
      { batch-id: batch-id }
      (merge batch-data {
        verification-timestamp: (some timestamp),
        verifier: (some verifier),
        status: STATUS-VERIFIED-STORED
      })
    )

    ;; Update total stored amount
    (var-set total-stored (+ (var-get total-stored) (get capture-amount batch-data)))

    (ok true)
  )
)

;; Read-only Functions
(define-read-only (get-batch-details (batch-id uint))
  (map-get? carbon-batches { batch-id: batch-id })
)

(define-read-only (get-transport-details (batch-id uint))
  (map-get? transport-records { batch-id: batch-id })
)

(define-read-only (get-capture-source (source-id (string-ascii 100)))
  (map-get? capture-sources { source-id: source-id })
)

(define-read-only (get-total-captured)
  (var-get total-captured)
)

(define-read-only (get-total-stored)
  (var-get total-stored)
)

(define-read-only (get-next-batch-id)
  (var-get next-batch-id)
)

(define-read-only (get-batch-status (batch-id uint))
  (match (map-get? carbon-batches { batch-id: batch-id })
    batch-data (some (get status batch-data))
    none
  )
)

;; Utility Functions
(define-read-only (is-batch-verified (batch-id uint))
  (match (get-batch-status batch-id)
    status (is-eq status STATUS-VERIFIED-STORED)
    false
  )
)

(define-read-only (get-batches-by-status (status uint))
  ;; This would require iteration in a real implementation
  ;; For now, returns success to indicate the function exists
  (ok true)
)
