;; Microcredit Platform Contract
;; Provides small loans to unbanked populations with blockchain identity verification

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-LOAN-NOT-FOUND (err u101))
(define-constant ERR-INVALID-AMOUNT (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-LOAN-ACTIVE (err u104))
(define-constant ERR-NOT-BORROWER (err u105))
(define-constant ERR-ALREADY-REGISTERED (err u106))
(define-constant ERR-NOT-REGISTERED (err u107))
(define-constant ERR-LOAN-DEFAULTED (err u108))

;; Loan status
(define-constant STATUS-PENDING u0)
(define-constant STATUS-APPROVED u1)
(define-constant STATUS-ACTIVE u2)
(define-constant STATUS-REPAID u3)
(define-constant STATUS-DEFAULTED u4)

;; Data Variables
(define-data-var loan-nonce uint u0)
(define-data-var min-credit-score uint u300)
(define-data-var max-loan-amount uint u100000000) ;; 100 STX
(define-data-var interest-rate uint u1000) ;; 10% = 1000 basis points
(define-data-var platform-pool uint u0)

;; Data Maps

;; Borrower registry
(define-map borrowers
  { borrower: principal }
  {
    identity-hash: (string-ascii 64),
    credit-score: uint,
    total-borrowed: uint,
    total-repaid: uint,
    active-loans: uint,
    registration-date: uint,
    is-verified: bool
  }
)

;; Loans
(define-map loans
  { loan-id: uint }
  {
    borrower: principal,
    amount: uint,
    interest: uint,
    total-due: uint,
    repaid: uint,
    term-months: uint,
    monthly-payment: uint,
    status: uint,
    created-at: uint,
    due-date: uint,
    last-payment: uint
  }
)

;; Repayment history
(define-map repayments
  { loan-id: uint, payment-id: uint }
  {
    amount: uint,
    paid-at: uint,
    remaining: uint
  }
)

;; Payment counter per loan
(define-map payment-count
  { loan-id: uint }
  { count: uint }
)

;; Lender pool
(define-map lenders
  { lender: principal }
  {
    contributed: uint,
    earned: uint,
    active: bool
  }
)

;; Read-only functions

(define-read-only (get-borrower (borrower principal))
  (map-get? borrowers { borrower: borrower })
)

(define-read-only (get-loan (loan-id uint))
  (map-get? loans { loan-id: loan-id })
)

(define-read-only (get-repayment (loan-id uint) (payment-id uint))
  (map-get? repayments { loan-id: loan-id, payment-id: payment-id })
)

(define-read-only (get-payment-count (loan-id uint))
  (default-to { count: u0 }
    (map-get? payment-count { loan-id: loan-id })
  )
)

(define-read-only (get-lender (lender principal))
  (map-get? lenders { lender: lender })
)

(define-read-only (get-platform-pool)
  (ok (var-get platform-pool))
)

(define-read-only (calculate-interest (amount uint))
  (ok (/ (* amount (var-get interest-rate)) u10000))
)

(define-read-only (calculate-monthly-payment (amount uint) (term-months uint))
  (let
    (
      (interest (unwrap! (calculate-interest amount) (err u0)))
      (total-due (+ amount interest))
    )
    (ok (/ total-due term-months))
  )
)

;; Public functions

;; Register as borrower
(define-public (register-borrower (identity-hash (string-ascii 64)))
  (begin
    (asserts! (is-none (get-borrower tx-sender)) ERR-ALREADY-REGISTERED)
    (map-set borrowers
      { borrower: tx-sender }
      {
        identity-hash: identity-hash,
        credit-score: u500,
        total-borrowed: u0,
        total-repaid: u0,
        active-loans: u0,
        registration-date: block-height,
        is-verified: false
      }
    )
    (ok true)
  )
)

;; Verify borrower (admin only)
(define-public (verify-borrower (borrower principal))
  (let
    (
      (borrower-data (unwrap! (get-borrower borrower) ERR-NOT-REGISTERED))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set borrowers
      { borrower: borrower }
      (merge borrower-data { is-verified: true })
    )
    (ok true)
  )
)

;; Apply for loan
(define-public (apply-loan (amount uint) (term-months uint))
  (let
    (
      (borrower-data (unwrap! (get-borrower tx-sender) ERR-NOT-REGISTERED))
      (new-loan-id (+ (var-get loan-nonce) u1))
      (interest (unwrap! (calculate-interest amount) ERR-INVALID-AMOUNT))
      (total-due (+ amount interest))
      (monthly-payment (unwrap! (calculate-monthly-payment amount term-months) ERR-INVALID-AMOUNT))
    )
    (asserts! (get is-verified borrower-data) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount (var-get max-loan-amount)) ERR-INVALID-AMOUNT)
    (asserts! (>= (get credit-score borrower-data) (var-get min-credit-score)) ERR-NOT-AUTHORIZED)
    (asserts! (> term-months u0) ERR-INVALID-AMOUNT)
    
    (map-set loans
      { loan-id: new-loan-id }
      {
        borrower: tx-sender,
        amount: amount,
        interest: interest,
        total-due: total-due,
        repaid: u0,
        term-months: term-months,
        monthly-payment: monthly-payment,
        status: STATUS-PENDING,
        created-at: block-height,
        due-date: (+ block-height (* term-months u720)), ;; ~30 days per month
        last-payment: u0
      }
    )
    
    (map-set payment-count
      { loan-id: new-loan-id }
      { count: u0 }
    )
    
    (var-set loan-nonce new-loan-id)
    (ok new-loan-id)
  )
)

;; Approve loan (admin)
(define-public (approve-loan (loan-id uint))
  (let
    (
      (loan-data (unwrap! (get-loan loan-id) ERR-LOAN-NOT-FOUND))
      (borrower-data (unwrap! (get-borrower (get borrower loan-data)) ERR-NOT-REGISTERED))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status loan-data) STATUS-PENDING) ERR-LOAN-ACTIVE)
    (asserts! (>= (var-get platform-pool) (get amount loan-data)) ERR-INSUFFICIENT-FUNDS)
    
    ;; Update loan status
    (map-set loans
      { loan-id: loan-id }
      (merge loan-data { status: STATUS-ACTIVE })
    )
    
    ;; Update borrower stats
    (map-set borrowers
      { borrower: (get borrower loan-data) }
      (merge borrower-data {
        total-borrowed: (+ (get total-borrowed borrower-data) (get amount loan-data)),
        active-loans: (+ (get active-loans borrower-data) u1)
      })
    )
    
    ;; Deduct from pool
    (var-set platform-pool (- (var-get platform-pool) (get amount loan-data)))
    
    (ok true)
  )
)

;; Make repayment
(define-public (make-repayment (loan-id uint) (amount uint))
  (let
    (
      (loan-data (unwrap! (get-loan loan-id) ERR-LOAN-NOT-FOUND))
      (borrower-data (unwrap! (get-borrower tx-sender) ERR-NOT-REGISTERED))
      (payment-counter (get count (get-payment-count loan-id)))
      (new-payment-id (+ payment-counter u1))
      (new-repaid (+ (get repaid loan-data) amount))
      (remaining (- (get total-due loan-data) new-repaid))
    )
    (asserts! (is-eq tx-sender (get borrower loan-data)) ERR-NOT-BORROWER)
    (asserts! (is-eq (get status loan-data) STATUS-ACTIVE) ERR-LOAN-ACTIVE)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= new-repaid (get total-due loan-data)) ERR-INVALID-AMOUNT)
    
    ;; Record repayment
    (map-set repayments
      { loan-id: loan-id, payment-id: new-payment-id }
      {
        amount: amount,
        paid-at: block-height,
        remaining: remaining
      }
    )
    
    ;; Update payment count
    (map-set payment-count
      { loan-id: loan-id }
      { count: new-payment-id }
    )
    
    ;; Update loan
    (map-set loans
      { loan-id: loan-id }
      (merge loan-data {
        repaid: new-repaid,
        last-payment: block-height,
        status: (if (is-eq new-repaid (get total-due loan-data)) STATUS-REPAID STATUS-ACTIVE)
      })
    )
    
    ;; Update borrower stats
    (map-set borrowers
      { borrower: tx-sender }
      (merge borrower-data {
        total-repaid: (+ (get total-repaid borrower-data) amount),
        active-loans: (if (is-eq new-repaid (get total-due loan-data)) 
                        (- (get active-loans borrower-data) u1)
                        (get active-loans borrower-data)),
        credit-score: (if (is-eq new-repaid (get total-due loan-data))
                        (+ (get credit-score borrower-data) u50)
                        (get credit-score borrower-data))
      })
    )
    
    ;; Add to pool
    (var-set platform-pool (+ (var-get platform-pool) amount))
    
    (ok true)
  )
)

;; Lender contributes to pool
(define-public (contribute-to-pool (amount uint))
  (let
    (
      (lender-data (default-to 
        { contributed: u0, earned: u0, active: true }
        (get-lender tx-sender)))
    )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    (map-set lenders
      { lender: tx-sender }
      {
        contributed: (+ (get contributed lender-data) amount),
        earned: (get earned lender-data),
        active: true
      }
    )
    
    (var-set platform-pool (+ (var-get platform-pool) amount))
    (ok true)
  )
)

;; Mark loan as defaulted
(define-public (mark-default (loan-id uint))
  (let
    (
      (loan-data (unwrap! (get-loan loan-id) ERR-LOAN-NOT-FOUND))
      (borrower-data (unwrap! (get-borrower (get borrower loan-data)) ERR-NOT-REGISTERED))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status loan-data) STATUS-ACTIVE) ERR-LOAN-ACTIVE)
    (asserts! (> block-height (get due-date loan-data)) ERR-NOT-AUTHORIZED)
    
    (map-set loans
      { loan-id: loan-id }
      (merge loan-data { status: STATUS-DEFAULTED })
    )
    
    ;; Penalize credit score
    (map-set borrowers
      { borrower: (get borrower loan-data) }
      (merge borrower-data {
        credit-score: (if (> (get credit-score borrower-data) u200)
                        (- (get credit-score borrower-data) u200)
                        u0),
        active-loans: (- (get active-loans borrower-data) u1)
      })
    )
    
    (ok true)
  )
)

;; Admin: Set interest rate
(define-public (set-interest-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-rate u5000) ERR-INVALID-AMOUNT) ;; Max 50%
    (var-set interest-rate new-rate)
    (ok true)
  )
)

;; Admin: Set min credit score
(define-public (set-min-credit-score (new-score uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set min-credit-score new-score)
    (ok true)
  )
)


;; title: microcredit-platform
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

