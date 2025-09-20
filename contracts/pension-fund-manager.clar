;; Pension Fund Manager Contract - Freelancer Retirement System
;; Manages individual retirement accounts and fund pooling for gig workers

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_ACCOUNT_NOT_FOUND (err u101))
(define-constant ERR_ACCOUNT_ALREADY_EXISTS (err u102))
(define-constant ERR_INSUFFICIENT_FUNDS (err u103))
(define-constant ERR_EARLY_WITHDRAWAL (err u104))
(define-constant ERR_INVALID_AMOUNT (err u105))
(define-constant ERR_VESTING_PERIOD_ACTIVE (err u106))
(define-constant ERR_PENALTY_CALCULATION_FAILED (err u107))
(define-constant ERR_TRANSFER_FAILED (err u108))
(define-constant ERR_ACCOUNT_FROZEN (err u109))

;; Data Variables
(define-data-var account-id-counter uint u1)
(define-data-var total-fund-balance uint u0)
(define-data-var minimum-retirement-age uint u59) ;; 59 years in blocks (approximately)
(define-data-var minimum-contribution uint u10000000) ;; 10 STX minimum contribution
(define-data-var early-withdrawal-penalty-rate uint u25) ;; 25% penalty for early withdrawal
(define-data-var platform-fee-rate uint u1) ;; 1% platform fee
(define-data-var vesting-period uint u52560) ;; 1 year in blocks (approximately 10 min blocks)

;; Data Maps
(define-map pension-accounts
    { account-id: uint }
    {
        owner: principal,
        total-contributed: uint,
        total-matched: uint,
        current-balance: uint,
        account-created: uint,
        last-contribution: uint,
        retirement-age: uint,
        vesting-start: uint,
        emergency-withdrawals: uint,
        account-status: (string-ascii 20)
    }
)

(define-map user-account-mapping
    { user: principal }
    { account-id: uint }
)

(define-map withdrawal-history
    { account-id: uint, withdrawal-id: uint }
    {
        amount: uint,
        withdrawal-type: (string-ascii 20),
        penalty-applied: uint,
        timestamp: uint,
        reason: (string-ascii 100)
    }
)

(define-map account-settings
    { account-id: uint }
    {
        auto-contribution: bool,
        contribution-frequency: uint,
        target-retirement-amount: uint,
        risk-tolerance: uint
    }
)

(define-map fund-performance
    { period: uint }
    {
        total-contributions: uint,
        total-withdrawals: uint,
        net-growth: uint,
        active-accounts: uint
    }
)

;; Public Functions

;; Create a new pension account
(define-public (create-pension-account 
    (retirement-age uint)
    (target-retirement-amount uint)
)
    (let 
        (
            (account-id (var-get account-id-counter))
            (caller tx-sender)
            (current-time stacks-block-height)
        )
        ;; Check if user already has an account
        (asserts! (is-none (map-get? user-account-mapping { user: caller })) ERR_ACCOUNT_ALREADY_EXISTS)
        
        ;; Validate input parameters
        (asserts! (>= retirement-age (var-get minimum-retirement-age)) ERR_INVALID_AMOUNT)
        (asserts! (> target-retirement-amount u0) ERR_INVALID_AMOUNT)
        
        ;; Create account
        (map-set pension-accounts
            { account-id: account-id }
            {
                owner: caller,
                total-contributed: u0,
                total-matched: u0,
                current-balance: u0,
                account-created: current-time,
                last-contribution: u0,
                retirement-age: retirement-age,
                vesting-start: current-time,
                emergency-withdrawals: u0,
                account-status: "active"
            }
        )
        
        ;; Create user mapping
        (map-set user-account-mapping
            { user: caller }
            { account-id: account-id }
        )
        
        ;; Set account settings
        (map-set account-settings
            { account-id: account-id }
            {
                auto-contribution: false,
                contribution-frequency: u0,
                target-retirement-amount: target-retirement-amount,
                risk-tolerance: u50 ;; Default moderate risk tolerance
            }
        )
        
        ;; Increment counter
        (var-set account-id-counter (+ account-id u1))
        
        (ok account-id)
    )
)

;; Make a contribution to pension account
(define-public (contribute-to-pension (amount uint))
    (let 
        (
            (caller tx-sender)
            (account-mapping (unwrap! (map-get? user-account-mapping { user: caller }) ERR_ACCOUNT_NOT_FOUND))
            (account-id (get account-id account-mapping))
            (account-data (unwrap! (map-get? pension-accounts { account-id: account-id }) ERR_ACCOUNT_NOT_FOUND))
            (platform-fee (/ (* amount (var-get platform-fee-rate)) u100))
            (net-contribution (- amount platform-fee))
            (current-time stacks-block-height)
        )
        ;; Validate contribution amount
        (asserts! (>= amount (var-get minimum-contribution)) ERR_INVALID_AMOUNT)
        
        ;; Check account status
        (asserts! (is-eq (get account-status account-data) "active") ERR_ACCOUNT_FROZEN)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount caller (as-contract tx-sender)))
        
        ;; Update account balance and contribution tracking
        (map-set pension-accounts
            { account-id: account-id }
            (merge account-data {
                total-contributed: (+ (get total-contributed account-data) net-contribution),
                current-balance: (+ (get current-balance account-data) net-contribution),
                last-contribution: current-time
            })
        )
        
        ;; Update total fund balance
        (var-set total-fund-balance (+ (var-get total-fund-balance) net-contribution))
        
        (ok net-contribution)
    )
)

;; Withdraw from pension (with age verification)
(define-public (withdraw-from-pension (amount uint) (withdrawal-type (string-ascii 20)))
    (let 
        (
            (caller tx-sender)
            (account-mapping (unwrap! (map-get? user-account-mapping { user: caller }) ERR_ACCOUNT_NOT_FOUND))
            (account-id (get account-id account-mapping))
            (account-data (unwrap! (map-get? pension-accounts { account-id: account-id }) ERR_ACCOUNT_NOT_FOUND))
            (current-time stacks-block-height)
            (account-age (- current-time (get account-created account-data)))
            (is-retirement-eligible (>= account-age (* (get retirement-age account-data) u52560)))
            (penalty-amount (if is-retirement-eligible u0 (/ (* amount (var-get early-withdrawal-penalty-rate)) u100)))
            (withdrawal-amount (- amount penalty-amount))
        )
        ;; Validate withdrawal amount
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        (asserts! (<= amount (get current-balance account-data)) ERR_INSUFFICIENT_FUNDS)
        
        ;; Check account status
        (asserts! (is-eq (get account-status account-data) "active") ERR_ACCOUNT_FROZEN)
        
        ;; Apply vesting period check for early withdrawals
        (if (not is-retirement-eligible)
            (asserts! (>= (- current-time (get vesting-start account-data)) (var-get vesting-period)) ERR_VESTING_PERIOD_ACTIVE)
            true
        )
        
        ;; Transfer withdrawal amount to user
        (try! (as-contract (stx-transfer? withdrawal-amount tx-sender caller)))
        
        ;; Update account balance
        (map-set pension-accounts
            { account-id: account-id }
            (merge account-data {
                current-balance: (- (get current-balance account-data) amount),
                emergency-withdrawals: (if is-retirement-eligible 
                                          (get emergency-withdrawals account-data)
                                          (+ (get emergency-withdrawals account-data) u1))
            })
        )
        
        ;; Record withdrawal history
        (map-set withdrawal-history
            { account-id: account-id, withdrawal-id: (get emergency-withdrawals account-data) }
            {
                amount: amount,
                withdrawal-type: withdrawal-type,
                penalty-applied: penalty-amount,
                timestamp: current-time,
                reason: "user-requested"
            }
        )
        
        ;; Update total fund balance
        (var-set total-fund-balance (- (var-get total-fund-balance) amount))
        
        (ok { withdrawal-amount: withdrawal-amount, penalty-amount: penalty-amount })
    )
)

;; Update account settings
(define-public (update-account-settings
    (auto-contribution bool)
    (contribution-frequency uint)
    (target-retirement-amount uint)
    (risk-tolerance uint)
)
    (let 
        (
            (caller tx-sender)
            (account-mapping (unwrap! (map-get? user-account-mapping { user: caller }) ERR_ACCOUNT_NOT_FOUND))
            (account-id (get account-id account-mapping))
        )
        ;; Validate risk tolerance (0-100)
        (asserts! (<= risk-tolerance u100) ERR_INVALID_AMOUNT)
        
        ;; Update settings
        (map-set account-settings
            { account-id: account-id }
            {
                auto-contribution: auto-contribution,
                contribution-frequency: contribution-frequency,
                target-retirement-amount: target-retirement-amount,
                risk-tolerance: risk-tolerance
            }
        )
        
        (ok true)
    )
)

;; Freeze account (admin only)
(define-public (freeze-account (user principal))
    (let 
        (
            (account-mapping (unwrap! (map-get? user-account-mapping { user: user }) ERR_ACCOUNT_NOT_FOUND))
            (account-id (get account-id account-mapping))
            (account-data (unwrap! (map-get? pension-accounts { account-id: account-id }) ERR_ACCOUNT_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        
        (map-set pension-accounts
            { account-id: account-id }
            (merge account-data { account-status: "frozen" })
        )
        
        (ok true)
    )
)

;; Update platform settings (admin only)
(define-public (update-platform-settings
    (new-min-retirement-age uint)
    (new-min-contribution uint)
    (new-penalty-rate uint)
    (new-fee-rate uint)
)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (asserts! (< new-penalty-rate u100) ERR_INVALID_AMOUNT)
        (asserts! (< new-fee-rate u100) ERR_INVALID_AMOUNT)
        
        (var-set minimum-retirement-age new-min-retirement-age)
        (var-set minimum-contribution new-min-contribution)
        (var-set early-withdrawal-penalty-rate new-penalty-rate)
        (var-set platform-fee-rate new-fee-rate)
        
        (ok true)
    )
)

;; Read-only Functions

;; Get account information
(define-read-only (get-account-info (user principal))
    (match (map-get? user-account-mapping { user: user })
        account-mapping 
        (let ((account-id (get account-id account-mapping)))
            (map-get? pension-accounts { account-id: account-id })
        )
        none
    )
)

;; Get account settings
(define-read-only (get-account-settings (user principal))
    (match (map-get? user-account-mapping { user: user })
        account-mapping
        (let ((account-id (get account-id account-mapping)))
            (map-get? account-settings { account-id: account-id })
        )
        none
    )
)

;; Get withdrawal history
(define-read-only (get-withdrawal-history (user principal) (withdrawal-id uint))
    (match (map-get? user-account-mapping { user: user })
        account-mapping
        (let ((account-id (get account-id account-mapping)))
            (map-get? withdrawal-history { account-id: account-id, withdrawal-id: withdrawal-id })
        )
        none
    )
)

;; Calculate retirement projection
(define-read-only (calculate-retirement-projection (user principal) (years-to-retirement uint))
    (match (get-account-info user)
        account-data
        (let 
            (
                (current-balance (get current-balance account-data))
                (annual-growth-rate u7) ;; 7% annual growth assumption
                (projected-balance (+ current-balance 
                    (* current-balance 
                       (* years-to-retirement annual-growth-rate)
                       (/ u1 u100))))
            )
            (some projected-balance)
        )
        none
    )
)

;; Get platform statistics
(define-read-only (get-platform-stats)
    {
        total-fund-balance: (var-get total-fund-balance),
        total-accounts: (- (var-get account-id-counter) u1),
        minimum-retirement-age: (var-get minimum-retirement-age),
        minimum-contribution: (var-get minimum-contribution),
        platform-fee-rate: (var-get platform-fee-rate)
    }
)

;; Check if user has account
(define-read-only (has-pension-account (user principal))
    (is-some (map-get? user-account-mapping { user: user }))
)

;; Get early withdrawal penalty for amount
(define-read-only (calculate-early-withdrawal-penalty (amount uint))
    (/ (* amount (var-get early-withdrawal-penalty-rate)) u100)
)

