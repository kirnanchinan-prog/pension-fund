;; title: pension-core
;; version: 1.0.0
;; summary: Decentralized pension fund for informal workers with daily contribution tracking
;; description: A pension system enabling informal workers to build retirement savings through
;;              flexible daily contributions with time-locked withdrawals and maturity verification

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-already-registered (err u101))
(define-constant err-not-registered (err u102))
(define-constant err-invalid-age (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-insufficient-balance (err u105))
(define-constant err-not-mature (err u106))
(define-constant err-invalid-penalty (err u107))
(define-constant err-contribution-paused (err u108))
(define-constant err-same-day-contribution (err u109))
(define-constant err-transfer-failed (err u110))
(define-constant err-invalid-retirement-age (err u111))

(define-constant minimum-age u18)
(define-constant blocks-per-day u144)
(define-constant blocks-per-year u52560)
(define-constant percentage-base u10000)

;; data vars
;;
(define-data-var retirement-age uint u60)
(define-data-var early-withdrawal-penalty-rate uint u2000)
(define-data-var total-workers uint u0)
(define-data-var total-fund-balance uint u0)
(define-data-var contributions-paused bool false)
(define-data-var total-contributions-count uint u0)
(define-data-var total-withdrawals-count uint u0)
(define-data-var penalty-fund uint u0)

;; data maps
;;
(define-map workers
  principal
  {
    age-at-registration: uint,
    registration-block: uint,
    balance: uint,
    total-contributed: uint,
    contribution-count: uint,
    last-contribution-block: uint,
    total-withdrawn: uint,
    withdrawal-count: uint,
    is-active: bool
  }
)

(define-map daily-contributions
  { worker: principal, day: uint }
  { amount: uint, block-height: uint }
)

(define-map worker-contribution-history
  { worker: principal, contribution-index: uint }
  { amount: uint, block-height: uint, day-number: uint }
)

;; private functions
;;
(define-private (calculate-years-since-registration (registration-block uint) (current-block uint))
  (/ (- current-block registration-block) blocks-per-year)
)

(define-private (calculate-current-age (age-at-registration uint) (registration-block uint) (current-block uint))
  (+ age-at-registration (calculate-years-since-registration registration-block current-block))
)

(define-private (calculate-day-number (current-block uint))
  (/ current-block blocks-per-day)
)

(define-private (has-reached-retirement (worker-principal principal) (current-block uint))
  (match (map-get? workers worker-principal)
    worker-data
      (let
        (
          (current-age (calculate-current-age 
            (get age-at-registration worker-data)
            (get registration-block worker-data)
            current-block
          ))
        )
        (>= current-age (var-get retirement-age))
      )
    false
  )
)

(define-private (calculate-penalty (amount uint))
  (/ (* amount (var-get early-withdrawal-penalty-rate)) percentage-base)
)

(define-private (update-fund-balance (amount int))
  (if (>= amount 0)
    (var-set total-fund-balance (+ (var-get total-fund-balance) (to-uint amount)))
    (var-set total-fund-balance (- (var-get total-fund-balance) (to-uint (* amount -1))))
  )
)

;; public functions
;;
(define-public (register-worker (current-age uint))
  (let
    (
      (caller tx-sender)
      (current-block burn-block-height)
    )
    (asserts! (is-none (map-get? workers caller)) err-already-registered)
    (asserts! (>= current-age minimum-age) err-invalid-age)
    (asserts! (<= current-age u100) err-invalid-age)
    
    (map-set workers caller {
      age-at-registration: current-age,
      registration-block: current-block,
      balance: u0,
      total-contributed: u0,
      contribution-count: u0,
      last-contribution-block: u0,
      total-withdrawn: u0,
      withdrawal-count: u0,
      is-active: true
    })
    
    (var-set total-workers (+ (var-get total-workers) u1))
    (ok true)
  )
)

(define-public (contribute (amount uint))
  (let
    (
      (caller tx-sender)
      (current-block burn-block-height)
      (current-day (calculate-day-number current-block))
    )
    (asserts! (not (var-get contributions-paused)) err-contribution-paused)
    (asserts! (> amount u0) err-invalid-amount)
    
    (match (map-get? workers caller)
      worker-data
        (begin
          (asserts! (get is-active worker-data) err-not-registered)
          
          (let
            (
              (last-contrib-day (calculate-day-number (get last-contribution-block worker-data)))
            )
            (asserts! (not (is-eq current-day last-contrib-day)) err-same-day-contribution)
          )
          
          (try! (stx-transfer? amount caller (as-contract tx-sender)))
          
          (map-set daily-contributions
            { worker: caller, day: current-day }
            { amount: amount, block-height: current-block }
          )
          
          (map-set worker-contribution-history
            { worker: caller, contribution-index: (get contribution-count worker-data) }
            { amount: amount, block-height: current-block, day-number: current-day }
          )
          
          (map-set workers caller
            (merge worker-data {
              balance: (+ (get balance worker-data) amount),
              total-contributed: (+ (get total-contributed worker-data) amount),
              contribution-count: (+ (get contribution-count worker-data) u1),
              last-contribution-block: current-block
            })
          )
          
          (update-fund-balance (to-int amount))
          (var-set total-contributions-count (+ (var-get total-contributions-count) u1))
          (ok true)
        )
      err-not-registered
    )
  )
)

(define-public (withdraw (amount uint))
  (let
    (
      (caller tx-sender)
      (current-block burn-block-height)
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    (match (map-get? workers caller)
      worker-data
        (begin
          (asserts! (get is-active worker-data) err-not-registered)
          (asserts! (>= (get balance worker-data) amount) err-insufficient-balance)
          (asserts! (has-reached-retirement caller current-block) err-not-mature)
          
          (try! (as-contract (stx-transfer? amount tx-sender caller)))
          
          (map-set workers caller
            (merge worker-data {
              balance: (- (get balance worker-data) amount),
              total-withdrawn: (+ (get total-withdrawn worker-data) amount),
              withdrawal-count: (+ (get withdrawal-count worker-data) u1)
            })
          )
          
          (update-fund-balance (* -1 (to-int amount)))
          (var-set total-withdrawals-count (+ (var-get total-withdrawals-count) u1))
          (ok amount)
        )
      err-not-registered
    )
  )
)

(define-public (emergency-withdraw (amount uint))
  (let
    (
      (caller tx-sender)
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    (match (map-get? workers caller)
      worker-data
        (begin
          (asserts! (get is-active worker-data) err-not-registered)
          (asserts! (>= (get balance worker-data) amount) err-insufficient-balance)
          
          (let
            (
              (penalty-amount (calculate-penalty amount))
              (net-amount (- amount penalty-amount))
            )
            (try! (as-contract (stx-transfer? net-amount tx-sender caller)))
            
            (map-set workers caller
              (merge worker-data {
                balance: (- (get balance worker-data) amount),
                total-withdrawn: (+ (get total-withdrawn worker-data) net-amount),
                withdrawal-count: (+ (get withdrawal-count worker-data) u1)
              })
            )
            
            (update-fund-balance (* -1 (to-int amount)))
            (var-set penalty-fund (+ (var-get penalty-fund) penalty-amount))
            (var-set total-withdrawals-count (+ (var-get total-withdrawals-count) u1))
            (ok net-amount)
          )
        )
      err-not-registered
    )
  )
)

(define-public (deactivate-account)
  (let
    (
      (caller tx-sender)
    )
    (match (map-get? workers caller)
      worker-data
        (begin
          (asserts! (get is-active worker-data) err-not-registered)
          (asserts! (is-eq (get balance worker-data) u0) err-insufficient-balance)
          
          (map-set workers caller
            (merge worker-data { is-active: false })
          )
          (ok true)
        )
      err-not-registered
    )
  )
)

;; admin functions
;;
(define-public (update-penalty-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-rate percentage-base) err-invalid-penalty)
    (var-set early-withdrawal-penalty-rate new-rate)
    (ok true)
  )
)

(define-public (update-retirement-age (new-age uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (>= new-age minimum-age) err-invalid-retirement-age)
    (asserts! (<= new-age u100) err-invalid-retirement-age)
    (var-set retirement-age new-age)
    (ok true)
  )
)

(define-public (toggle-contributions)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contributions-paused (not (var-get contributions-paused)))
    (ok (var-get contributions-paused))
  )
)

(define-public (withdraw-penalty-fund (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount (var-get penalty-fund)) err-insufficient-balance)
    
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (var-set penalty-fund (- (var-get penalty-fund) amount))
    (ok amount)
  )
)

;; read only functions
;;
(define-read-only (get-worker-info (worker-principal principal))
  (map-get? workers worker-principal)
)

(define-read-only (get-worker-balance (worker-principal principal))
  (match (map-get? workers worker-principal)
    worker-data (ok (get balance worker-data))
    err-not-registered
  )
)

(define-read-only (is-worker-registered (worker-principal principal))
  (is-some (map-get? workers worker-principal))
)

(define-read-only (check-maturity (worker-principal principal))
  (ok (has-reached-retirement worker-principal burn-block-height))
)

(define-read-only (calculate-maturity-blocks (worker-principal principal))
  (match (map-get? workers worker-principal)
    worker-data
      (let
        (
          (current-block burn-block-height)
          (age-at-reg (get age-at-registration worker-data))
          (reg-block (get registration-block worker-data))
          (years-until-retirement (- (var-get retirement-age) age-at-reg))
          (blocks-until-retirement (* years-until-retirement blocks-per-year))
          (maturity-block (+ reg-block blocks-until-retirement))
        )
        (ok {
          maturity-block: maturity-block,
          blocks-remaining: (if (> maturity-block current-block)
                              (- maturity-block current-block)
                              u0),
          is-mature: (has-reached-retirement worker-principal current-block)
        })
      )
    err-not-registered
  )
)

(define-read-only (get-contribution-history (worker-principal principal) (index uint))
  (map-get? worker-contribution-history { worker: worker-principal, contribution-index: index })
)

(define-read-only (get-daily-contribution (worker-principal principal) (day uint))
  (map-get? daily-contributions { worker: worker-principal, day: day })
)

(define-read-only (get-system-stats)
  (ok {
    total-workers: (var-get total-workers),
    total-fund-balance: (var-get total-fund-balance),
    retirement-age: (var-get retirement-age),
    penalty-rate: (var-get early-withdrawal-penalty-rate),
    contributions-paused: (var-get contributions-paused),
    total-contributions: (var-get total-contributions-count),
    total-withdrawals: (var-get total-withdrawals-count),
    penalty-fund: (var-get penalty-fund)
  })
)

(define-read-only (calculate-emergency-withdrawal (worker-principal principal) (amount uint))
  (match (map-get? workers worker-principal)
    worker-data
      (if (>= (get balance worker-data) amount)
        (let
          (
            (penalty-amount (calculate-penalty amount))
            (net-amount (- amount penalty-amount))
          )
          (ok {
            requested-amount: amount,
            penalty-amount: penalty-amount,
            net-amount: net-amount,
            penalty-rate: (var-get early-withdrawal-penalty-rate)
          })
        )
        err-insufficient-balance
      )
    err-not-registered
  )
)

(define-read-only (get-retirement-age)
  (ok (var-get retirement-age))
)

(define-read-only (get-penalty-rate)
  (ok (var-get early-withdrawal-penalty-rate))
)

(define-read-only (get-total-workers)
  (ok (var-get total-workers))
)

(define-read-only (get-total-fund-balance)
  (ok (var-get total-fund-balance))
)

(define-read-only (are-contributions-paused)
  (ok (var-get contributions-paused))
)

(define-read-only (get-contract-owner)
  (ok contract-owner)
)

