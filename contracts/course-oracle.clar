;; course-oracle
;; Feeds and aggregates off-chain data for course

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-not-found (err u102))
(define-constant err-invalid-data (err u103))
(define-constant err-stale-data (err u104))
(define-constant err-insufficient-sources (err u105))
(define-constant err-already-registered (err u106))
(define-constant err-source-disabled (err u107))

;; Data Variables
(define-data-var min-sources-required uint u3)
(define-data-var max-data-age uint u144) ;; ~24 hours in blocks
(define-data-var data-feed-counter uint u0)

;; Data Maps
(define-map authorized-sources principal bool)

(define-map source-reputation
  principal
  {
    accuracy-score: uint,
    total-submissions: uint,
    failed-submissions: uint,
    active: bool
  }
)

(define-map course-data
  { course-id: (string-ascii 50) }
  {
    value: uint,
    last-updated: uint,
    submitter: principal,
    verified: bool
  }
)

(define-map aggregated-data
  { course-id: (string-ascii 50), block-height: uint }
  {
    median-value: uint,
    source-count: uint,
    confidence-score: uint
  }
)

(define-map course-submissions
  { course-id: (string-ascii 50), source: principal, block-height: uint }
  { value: uint, timestamp: uint }
)

(define-map data-request-log
  uint
  {
    course-id: (string-ascii 50),
    requester: principal,
    timestamp: uint,
    fulfilled: bool
  }
)

;; Private Functions
(define-private (calculate-confidence-score (source-count uint) (accuracy-avg uint))
  (/ (* source-count accuracy-avg) u100)
)

(define-private (is-data-fresh (last-update uint))
  (<= (- stacks-block-height last-update) (var-get max-data-age))
)

;; Read Only Functions
(define-read-only (get-course-data (course-id (string-ascii 50)))
  (map-get? course-data { course-id: course-id })
)

(define-read-only (get-aggregated-data (course-id (string-ascii 50)) (height uint))
  (map-get? aggregated-data { course-id: course-id, block-height: height })
)

(define-read-only (get-source-reputation (source principal))
  (map-get? source-reputation source)
)

(define-read-only (is-source-authorized (source principal))
  (default-to false (map-get? authorized-sources source))
)

(define-read-only (get-submission (course-id (string-ascii 50)) (source principal) (height uint))
  (map-get? course-submissions { 
    course-id: course-id, 
    source: source, 
    block-height: height 
  })
)

(define-read-only (get-min-sources)
  (var-get min-sources-required)
)

(define-read-only (get-max-data-age)
  (var-get max-data-age)
)

(define-read-only (get-data-feed-count)
  (var-get data-feed-counter)
)

(define-read-only (is-data-verified (course-id (string-ascii 50)))
  (match (get-course-data course-id)
    data-entry (get verified data-entry)
    false
  )
)

;; Public Functions
(define-public (register-source (source principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? authorized-sources source)) err-already-registered)
    
    (map-set authorized-sources source true)
    (map-set source-reputation source {
      accuracy-score: u100,
      total-submissions: u0,
      failed-submissions: u0,
      active: true
    })
    
    (ok true)
  )
)

(define-public (deactivate-source (source principal))
  (let
    (
      (reputation (unwrap! (get-source-reputation source) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set source-reputation source
      (merge reputation { active: false })
    )
    (map-set authorized-sources source false)
    
    (ok true)
  )
)

(define-public (submit-course-data 
  (course-id (string-ascii 50))
  (value uint)
)
  (let
    (
      (reputation (unwrap! (get-source-reputation tx-sender) err-not-authorized))
    )
    (asserts! (is-source-authorized tx-sender) err-not-authorized)
    (asserts! (get active reputation) err-source-disabled)
    (asserts! (> value u0) err-invalid-data)
    
    ;; Record submission
    (map-set course-submissions
      {
        course-id: course-id,
        source: tx-sender,
        block-height: stacks-block-height
      }
      {
        value: value,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update course data
    (map-set course-data
      { course-id: course-id }
      {
        value: value,
        last-updated: stacks-block-height,
        submitter: tx-sender,
        verified: false
      }
    )
    
    ;; Update reputation
    (map-set source-reputation tx-sender
      (merge reputation {
        total-submissions: (+ (get total-submissions reputation) u1)
      })
    )
    
    (ok true)
  )
)

(define-public (verify-course-data (course-id (string-ascii 50)) (source-count uint))
  (let
    (
      (course-info (unwrap! (get-course-data course-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (>= source-count (var-get min-sources-required)) err-insufficient-sources)
    (asserts! (is-data-fresh (get last-updated course-info)) err-stale-data)
    
    (map-set course-data
      { course-id: course-id }
      (merge course-info { verified: true })
    )
    
    (ok true)
  )
)

(define-public (aggregate-data 
  (course-id (string-ascii 50))
  (median-value uint)
  (source-count uint)
)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (>= source-count (var-get min-sources-required)) err-insufficient-sources)
    
    (map-set aggregated-data
      {
        course-id: course-id,
        block-height: stacks-block-height
      }
      {
        median-value: median-value,
        source-count: source-count,
        confidence-score: (calculate-confidence-score source-count u95)
      }
    )
    
    (var-set data-feed-counter (+ (var-get data-feed-counter) u1))
    
    (ok true)
  )
)

(define-public (request-data (course-id (string-ascii 50)))
  (let
    (
      (request-id (+ (var-get data-feed-counter) u1))
    )
    (map-set data-request-log request-id {
      course-id: course-id,
      requester: tx-sender,
      timestamp: stacks-block-height,
      fulfilled: false
    })
    
    (var-set data-feed-counter request-id)
    
    (ok request-id)
  )
)

(define-public (update-source-accuracy (source principal) (new-score uint))
  (let
    (
      (reputation (unwrap! (get-source-reputation source) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-score u100) err-invalid-data)
    
    (map-set source-reputation source
      (merge reputation { accuracy-score: new-score })
    )
    
    (ok true)
  )
)

(define-public (update-min-sources (new-min uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (> new-min u0) (<= new-min u10)) err-invalid-data)
    (var-set min-sources-required new-min)
    (ok true)
  )
)

(define-public (update-max-data-age (new-age uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-age u0) err-invalid-data)
    (var-set max-data-age new-age)
    (ok true)
  )
)

;; title: course-oracle
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

