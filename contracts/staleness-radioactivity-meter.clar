;; title: staleness-radioactivity-meter
;; version: 1.0.0
;; summary: Measures decay via last-mention half-life
;; description: Tracks issue activity and calculates staleness scores based on time elapsed using a radioactive decay model

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-issue-not-found (err u101))
(define-constant err-issue-already-exists (err u102))
(define-constant err-invalid-issue-id (err u103))
(define-constant err-invalid-timestamp (err u104))
(define-constant err-unauthorized (err u105))

;; Staleness threshold in blocks (approximately 30 days at 10 min/block)
(define-constant staleness-threshold u4320)

;; Half-life constant for decay calculation (in blocks)
(define-constant half-life-blocks u2160)

;; Maximum staleness score
(define-constant max-staleness-score u10000)

;; Data Variables
(define-data-var total-issues-tracked uint u0)
(define-data-var next-issue-id uint u1)

;; Data Maps
(define-map issues
  { issue-id: uint }
  {
    creator: principal,
    title: (string-ascii 256),
    created-at: uint,
    last-activity: uint,
    activity-count: uint,
    staleness-score: uint,
    is-active: bool
  }
)

(define-map issue-owners
  { issue-id: uint }
  { owner: principal }
)

(define-map user-issue-count
  { user: principal }
  { count: uint }
)

;; Private Functions

(define-private (calculate-time-decay (blocks-elapsed uint))
  (let
    (
      (half-lives (/ blocks-elapsed half-life-blocks))
      (decay-factor (if (> half-lives u10)
        u1024
        (pow u2 half-lives)
      ))
      (raw-score (* u100 decay-factor))
    )
    (if (> raw-score max-staleness-score)
      max-staleness-score
      raw-score
    )
  )
)

(define-private (is-issue-owner (issue-id uint) (user principal))
  (match (map-get? issue-owners { issue-id: issue-id })
    owner-data (is-eq (get owner owner-data) user)
    false
  )
)

(define-private (update-user-count (user principal) (increment bool))
  (let
    (
      (current-count (default-to { count: u0 } (map-get? user-issue-count { user: user })))
      (new-count (if increment
        (+ (get count current-count) u1)
        (- (get count current-count) u1)
      ))
    )
    (map-set user-issue-count { user: user } { count: new-count })
    (ok new-count)
  )
)

;; Public Functions

(define-public (track-issue (title (string-ascii 256)))
  (let
    (
      (issue-id (var-get next-issue-id))
      (current-block stacks-block-height)
    )
    (asserts! (> (len title) u0) err-invalid-issue-id)
    (map-set issues
      { issue-id: issue-id }
      {
        creator: tx-sender,
        title: title,
        created-at: current-block,
        last-activity: current-block,
        activity-count: u1,
        staleness-score: u0,
        is-active: true
      }
    )
    (map-set issue-owners { issue-id: issue-id } { owner: tx-sender })
    (var-set next-issue-id (+ issue-id u1))
    (var-set total-issues-tracked (+ (var-get total-issues-tracked) u1))
    (unwrap-panic (update-user-count tx-sender true))
    (ok issue-id)
  )
)

(define-public (update-activity (issue-id uint))
  (let
    (
      (issue (unwrap! (map-get? issues { issue-id: issue-id }) err-issue-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (get is-active issue) err-issue-not-found)
    (asserts! (or (is-eq tx-sender (get creator issue)) (is-issue-owner issue-id tx-sender)) err-unauthorized)
    (map-set issues
      { issue-id: issue-id }
      (merge issue {
        last-activity: current-block,
        activity-count: (+ (get activity-count issue) u1),
        staleness-score: u0
      })
    )
    (ok true)
  )
)

(define-public (calculate-staleness (issue-id uint))
  (let
    (
      (issue (unwrap! (map-get? issues { issue-id: issue-id }) err-issue-not-found))
      (current-block stacks-block-height)
      (blocks-elapsed (- current-block (get last-activity issue)))
      (new-staleness (calculate-time-decay blocks-elapsed))
    )
    (map-set issues
      { issue-id: issue-id }
      (merge issue { staleness-score: new-staleness })
    )
    (ok new-staleness)
  )
)

(define-public (deactivate-issue (issue-id uint))
  (let
    (
      (issue (unwrap! (map-get? issues { issue-id: issue-id }) err-issue-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get is-active issue) err-issue-not-found)
    (map-set issues
      { issue-id: issue-id }
      (merge issue { is-active: false })
    )
    (ok true)
  )
)

(define-public (reactivate-issue (issue-id uint))
  (let
    (
      (issue (unwrap! (map-get? issues { issue-id: issue-id }) err-issue-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-issue-owner issue-id tx-sender)) err-unauthorized)
    (asserts! (not (get is-active issue)) err-issue-already-exists)
    (map-set issues
      { issue-id: issue-id }
      (merge issue { is-active: true, last-activity: stacks-block-height })
    )
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-issue-status (issue-id uint))
  (ok (map-get? issues { issue-id: issue-id }))
)

(define-read-only (get-current-staleness (issue-id uint))
  (match (map-get? issues { issue-id: issue-id })
    issue
      (let
        (
          (blocks-elapsed (- stacks-block-height (get last-activity issue)))
          (staleness (calculate-time-decay blocks-elapsed))
        )
        (ok staleness)
      )
    err-issue-not-found
  )
)

(define-read-only (is-stale (issue-id uint))
  (match (map-get? issues { issue-id: issue-id })
    issue
      (ok (> (- stacks-block-height (get last-activity issue)) staleness-threshold))
    err-issue-not-found
  )
)

(define-read-only (get-total-issues)
  (ok (var-get total-issues-tracked))
)

(define-read-only (get-user-issue-count (user principal))
  (ok (default-to { count: u0 } (map-get? user-issue-count { user: user })))
)

(define-read-only (get-issue-age (issue-id uint))
  (match (map-get? issues { issue-id: issue-id })
    issue (ok (- stacks-block-height (get created-at issue)))
    err-issue-not-found
  )
)

(define-read-only (get-blocks-since-activity (issue-id uint))
  (match (map-get? issues { issue-id: issue-id })
    issue (ok (- stacks-block-height (get last-activity issue)))
    err-issue-not-found
  )
)

