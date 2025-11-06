;; title: closure-ritual-engine
;; version: 1.0.0
;; summary: Performs respectful burials for irrelevant issues
;; description: Manages the lifecycle termination of stale issues through a structured closure process with complete audit trails

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-issue-not-found (err u201))
(define-constant err-already-closed (err u202))
(define-constant err-not-closed (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-invalid-reason (err u205))
(define-constant err-closure-pending (err u206))
(define-constant err-no-pending-closure (err u207))

;; Closure reasons enum
(define-constant reason-stale u1)
(define-constant reason-duplicate u2)
(define-constant reason-wont-fix u3)
(define-constant reason-completed u4)
(define-constant reason-invalid u5)
(define-constant reason-other u6)

;; Minimum blocks before closure can be finalized (cooling-off period)
(define-constant closure-delay u144) ;; ~1 day

;; Data Variables
(define-data-var total-closures uint u0)
(define-data-var total-reopens uint u0)
(define-data-var next-closure-id uint u1)

;; Data Maps
(define-map closures
  { closure-id: uint }
  {
    issue-id: uint,
    closed-by: principal,
    closed-at: uint,
    reason-code: uint,
    reason-text: (string-ascii 512),
    is-finalized: bool
  }
)

(define-map issue-closure-status
  { issue-id: uint }
  {
    is-closed: bool,
    closure-id: (optional uint),
    closed-at: (optional uint),
    reopened-count: uint
  }
)

(define-map pending-closures
  { issue-id: uint }
  {
    closure-id: uint,
    initiated-at: uint,
    initiated-by: principal
  }
)

(define-map closure-history
  { issue-id: uint, index: uint }
  { closure-id: uint }
)

(define-map user-closure-stats
  { user: principal }
  {
    closures-performed: uint,
    reopens-performed: uint
  }
)

;; Private Functions

(define-private (is-valid-reason (reason-code uint))
  (and (>= reason-code reason-stale) (<= reason-code reason-other))
)

(define-private (update-user-stats (user principal) (is-closure bool))
  (let
    (
      (current-stats (default-to 
        { closures-performed: u0, reopens-performed: u0 } 
        (map-get? user-closure-stats { user: user })
      ))
      (new-stats (if is-closure
        (merge current-stats { closures-performed: (+ (get closures-performed current-stats) u1) })
        (merge current-stats { reopens-performed: (+ (get reopens-performed current-stats) u1) })
      ))
    )
    (map-set user-closure-stats { user: user } new-stats)
    (ok true)
  )
)

(define-private (record-closure-history (issue-id uint) (closure-id uint))
  (let
    (
      (status (default-to 
        { is-closed: false, closure-id: none, closed-at: none, reopened-count: u0 }
        (map-get? issue-closure-status { issue-id: issue-id })
      ))
      (history-index (get reopened-count status))
    )
    (map-set closure-history 
      { issue-id: issue-id, index: history-index } 
      { closure-id: closure-id }
    )
    (ok true)
  )
)

;; Public Functions

(define-public (initiate-closure (issue-id uint) (reason-code uint) (reason-text (string-ascii 512)))
  (let
    (
      (closure-id (var-get next-closure-id))
      (status (default-to 
        { is-closed: false, closure-id: none, closed-at: none, reopened-count: u0 }
        (map-get? issue-closure-status { issue-id: issue-id })
      ))
    )
    (asserts! (not (get is-closed status)) err-already-closed)
    (asserts! (is-valid-reason reason-code) err-invalid-reason)
    (asserts! (> (len reason-text) u0) err-invalid-reason)
    (asserts! (is-none (map-get? pending-closures { issue-id: issue-id })) err-closure-pending)
    
    (map-set closures
      { closure-id: closure-id }
      {
        issue-id: issue-id,
        closed-by: tx-sender,
        closed-at: stacks-block-height,
        reason-code: reason-code,
        reason-text: reason-text,
        is-finalized: false
      }
    )
    
    (map-set pending-closures
      { issue-id: issue-id }
      {
        closure-id: closure-id,
        initiated-at: stacks-block-height,
        initiated-by: tx-sender
      }
    )
    
    (var-set next-closure-id (+ closure-id u1))
    (ok closure-id)
  )
)

(define-public (execute-closure (issue-id uint))
  (let
    (
      (pending (unwrap! (map-get? pending-closures { issue-id: issue-id }) err-no-pending-closure))
      (closure-id (get closure-id pending))
      (closure (unwrap! (map-get? closures { closure-id: closure-id }) err-issue-not-found))
      (blocks-elapsed (- stacks-block-height (get initiated-at pending)))
    )
    (asserts! (>= blocks-elapsed closure-delay) err-closure-pending)
    (asserts! (or 
      (is-eq tx-sender (get initiated-by pending)) 
      (is-eq tx-sender contract-owner)
    ) err-unauthorized)
    
    (map-set closures
      { closure-id: closure-id }
      (merge closure { is-finalized: true })
    )
    
    (map-set issue-closure-status
      { issue-id: issue-id }
      {
        is-closed: true,
        closure-id: (some closure-id),
        closed-at: (some stacks-block-height),
        reopened-count: u0
      }
    )
    
    (map-delete pending-closures { issue-id: issue-id })
    (var-set total-closures (+ (var-get total-closures) u1))
    (unwrap-panic (update-user-stats tx-sender true))
    (unwrap-panic (record-closure-history issue-id closure-id))
    (ok true)
  )
)

(define-public (cancel-pending-closure (issue-id uint))
  (let
    (
      (pending (unwrap! (map-get? pending-closures { issue-id: issue-id }) err-no-pending-closure))
    )
    (asserts! (or 
      (is-eq tx-sender (get initiated-by pending)) 
      (is-eq tx-sender contract-owner)
    ) err-unauthorized)
    
    (map-delete pending-closures { issue-id: issue-id })
    (ok true)
  )
)

(define-public (reopen-issue (issue-id uint) (reopen-reason (string-ascii 256)))
  (let
    (
      (status (unwrap! (map-get? issue-closure-status { issue-id: issue-id }) err-issue-not-found))
    )
    (asserts! (get is-closed status) err-not-closed)
    (asserts! (> (len reopen-reason) u0) err-invalid-reason)
    
    (map-set issue-closure-status
      { issue-id: issue-id }
      (merge status {
        is-closed: false,
        closure-id: none,
        closed-at: none,
        reopened-count: (+ (get reopened-count status) u1)
      })
    )
    
    (var-set total-reopens (+ (var-get total-reopens) u1))
    (unwrap-panic (update-user-stats tx-sender false))
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-closure-details (closure-id uint))
  (ok (map-get? closures { closure-id: closure-id }))
)

(define-read-only (get-issue-closure-status (issue-id uint))
  (ok (map-get? issue-closure-status { issue-id: issue-id }))
)

(define-read-only (get-pending-closure (issue-id uint))
  (ok (map-get? pending-closures { issue-id: issue-id }))
)

(define-read-only (is-issue-closed (issue-id uint))
  (match (map-get? issue-closure-status { issue-id: issue-id })
    status (ok (get is-closed status))
    (ok false)
  )
)

(define-read-only (get-closure-history (issue-id uint) (index uint))
  (ok (map-get? closure-history { issue-id: issue-id, index: index }))
)

(define-read-only (get-user-stats (user principal))
  (ok (default-to 
    { closures-performed: u0, reopens-performed: u0 } 
    (map-get? user-closure-stats { user: user })
  ))
)

(define-read-only (get-total-closures)
  (ok (var-get total-closures))
)

(define-read-only (get-total-reopens)
  (ok (var-get total-reopens))
)

(define-read-only (can-finalize-closure (issue-id uint))
  (match (map-get? pending-closures { issue-id: issue-id })
    pending
      (ok (>= (- stacks-block-height (get initiated-at pending)) closure-delay))
    (ok false)
  )
)

(define-read-only (get-blocks-until-finalization (issue-id uint))
  (match (map-get? pending-closures { issue-id: issue-id })
    pending
      (let
        (
          (blocks-elapsed (- stacks-block-height (get initiated-at pending)))
        )
        (if (>= blocks-elapsed closure-delay)
          (ok u0)
          (ok (- closure-delay blocks-elapsed))
        )
      )
    err-no-pending-closure
  )
)

