;; Contribution Tracker Contract - Freelancer Contribution Management
;; Tracks and manages flexible contribution schedules for gig workers

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u200))
(define-constant ERR_CONTRIBUTION_NOT_FOUND (err u201))
(define-constant ERR_INVALID_SCHEDULE (err u202))
(define-constant ERR_INSUFFICIENT_BALANCE (err u203))
(define-constant ERR_SCHEDULE_ALREADY_EXISTS (err u204))
(define-constant ERR_INVALID_FREQUENCY (err u205))
(define-constant ERR_MATCHING_FUNDS_DEPLETED (err u206))
(define-constant ERR_PROJECT_NOT_FOUND (err u207))
(define-constant ERR_BONUS_CALCULATION_FAILED (err u208))
(define-constant ERR_INVALID_CONTRIBUTION_TYPE (err u209))

;; Data Variables
(define-data-var contribution-id-counter uint u1)
(define-data-var total-contributions uint u0)
(define-data-var total-matched-contributions uint u0)
(define-data-var matching-fund-pool uint u0)
(define-data-var platform-matching-rate uint u50) ;; 50% matching up to certain limits
(define-data-var max-annual-match uint u50000000) ;; 50 STX maximum annual match per user
(define-data-var performance-bonus-pool uint u0)
(define-data-var minimum-project-contribution uint u1000000) ;; 1 STX minimum per project

;; Data Maps
(define-map contribution-records
    { contribution-id: uint }
    {
        contributor: principal,
        amount: uint,
        contribution-type: (string-ascii 20),
        project-id: (optional uint),
        timestamp: uint,
        matching-amount: uint,
        bonus-applied: uint,
        source: (string-ascii 50)
    }
)

(define-map user-contribution-schedules
    { user: principal, schedule-id: uint }
    {
        frequency: uint, ;; in blocks
        amount: uint,
        next-contribution: uint,
        active: bool,
        total-executed: uint,
        schedule-type: (string-ascii 20)
    }
)

(define-map project-contribution-tracking
    { project-id: uint }
    {
        project-name: (string-ascii 100),
        total-earnings: uint,
        contribution-percentage: uint,
        auto-deduct: bool,
        freelancer: principal,
        contributions-made: uint
    }
)

(define-map user-contribution-stats
    { user: principal }
    {
        total-contributed: uint,
        total-matched: uint,
        total-bonuses: uint,
        contribution-streak: uint,
        last-contribution: uint,
        annual-contributions: uint,
        annual-match-used: uint
    }
)

(define-map contribution-incentives
    { incentive-id: uint }
    {
        incentive-type: (string-ascii 30),
        bonus-percentage: uint,
        minimum-amount: uint,
        maximum-bonus: uint,
        active: bool,
        total-awarded: uint
    }
)

(define-map partner-matching-programs
    { partner-id: uint }
    {
        partner-name: (string-ascii 50),
        matching-rate: uint,
        fund-available: uint,
        eligibility-requirements: (string-ascii 100),
        active: bool
    }
)

;; Public Functions

;; Record a manual contribution
(define-public (record-manual-contribution (amount uint) (source (string-ascii 50)))
    (let 
        (
            (contribution-id (var-get contribution-id-counter))
            (caller tx-sender)
            (current-time stacks-block-height)
            (user-stats (default-to 
                {
                    total-contributed: u0,
                    total-matched: u0,
                    total-bonuses: u0,
                    contribution-streak: u0,
                    last-contribution: u0,
                    annual-contributions: u0,
                    annual-match-used: u0
                }
                (map-get? user-contribution-stats { user: caller })
            ))
            (matching-amount (calculate-matching-contribution caller amount))
            (bonus-amount (calculate-performance-bonus caller amount))
        )
        ;; Validate contribution amount
        (asserts! (> amount u0) ERR_INSUFFICIENT_BALANCE)
        
        ;; Record the contribution
        (map-set contribution-records
            { contribution-id: contribution-id }
            {
                contributor: caller,
                amount: amount,
                contribution-type: "manual",
                project-id: none,
                timestamp: current-time,
                matching-amount: matching-amount,
                bonus-applied: bonus-amount,
                source: source
            }
        )
        
        ;; Update user contribution stats
        (map-set user-contribution-stats
            { user: caller }
            {
                total-contributed: (+ (get total-contributed user-stats) amount),
                total-matched: (+ (get total-matched user-stats) matching-amount),
                total-bonuses: (+ (get total-bonuses user-stats) bonus-amount),
                contribution-streak: (calculate-contribution-streak caller current-time),
                last-contribution: current-time,
                annual-contributions: (+ (get annual-contributions user-stats) amount),
                annual-match-used: (+ (get annual-match-used user-stats) matching-amount)
            }
        )
        
        ;; Update global counters
        (var-set contribution-id-counter (+ contribution-id u1))
        (var-set total-contributions (+ (var-get total-contributions) amount))
        (var-set total-matched-contributions (+ (var-get total-matched-contributions) matching-amount))
        
        ;; Deduct from matching fund pool
        (if (> matching-amount u0)
            (var-set matching-fund-pool (- (var-get matching-fund-pool) matching-amount))
            true
        )
        
        (ok { contribution-id: contribution-id, matching-amount: matching-amount, bonus-amount: bonus-amount })
    )
)

;; Set up automatic contribution schedule
(define-public (setup-contribution-schedule
    (frequency uint)
    (amount uint)
    (schedule-type (string-ascii 20))
)
    (let 
        (
            (caller tx-sender)
            (current-time stacks-block-height)
            (schedule-id (get-user-schedule-count caller))
        )
        ;; Validate schedule parameters
        (asserts! (> frequency u0) ERR_INVALID_FREQUENCY)
        (asserts! (> amount u0) ERR_INSUFFICIENT_BALANCE)
        (asserts! (>= frequency u1440) ERR_INVALID_FREQUENCY) ;; Minimum daily frequency
        
        ;; Create schedule
        (map-set user-contribution-schedules
            { user: caller, schedule-id: schedule-id }
            {
                frequency: frequency,
                amount: amount,
                next-contribution: (+ current-time frequency),
                active: true,
                total-executed: u0,
                schedule-type: schedule-type
            }
        )
        
        (ok schedule-id)
    )
)

;; Record project-based contribution
(define-public (record-project-contribution
    (project-id uint)
    (project-earnings uint)
    (contribution-percentage uint)
)
    (let 
        (
            (caller tx-sender)
            (contribution-amount (/ (* project-earnings contribution-percentage) u100))
            (current-time stacks-block-height)
        )
        ;; Validate parameters
        (asserts! (> project-earnings u0) ERR_INSUFFICIENT_BALANCE)
        (asserts! (<= contribution-percentage u100) ERR_INVALID_SCHEDULE)
        (asserts! (>= contribution-amount (var-get minimum-project-contribution)) ERR_INSUFFICIENT_BALANCE)
        
        ;; Update or create project tracking
        (let ((existing-project (map-get? project-contribution-tracking { project-id: project-id })))
            (map-set project-contribution-tracking
                { project-id: project-id }
                (if (is-some existing-project)
                    (let ((project-data (unwrap-panic existing-project)))
                        (merge project-data {
                            total-earnings: (+ (get total-earnings project-data) project-earnings),
                            contributions-made: (+ (get contributions-made project-data) contribution-amount)
                        })
                    )
                    {
                        project-name: "New Project",
                        total-earnings: project-earnings,
                        contribution-percentage: contribution-percentage,
                        auto-deduct: false,
                        freelancer: caller,
                        contributions-made: contribution-amount
                    }
                )
            )
        )
        
        ;; Record the contribution with project reference
        (record-contribution-with-project caller contribution-amount (some project-id) "project-based")
    )
)

;; Execute scheduled contribution
(define-public (execute-scheduled-contribution (user principal) (schedule-id uint))
    (let 
        (
            (schedule-data (unwrap! (map-get? user-contribution-schedules { user: user, schedule-id: schedule-id }) ERR_CONTRIBUTION_NOT_FOUND))
            (current-time stacks-block-height)
        )
        ;; Check if schedule is active and due
        (asserts! (get active schedule-data) ERR_INVALID_SCHEDULE)
        (asserts! (>= current-time (get next-contribution schedule-data)) ERR_INVALID_SCHEDULE)
        
        ;; Update schedule for next execution
        (map-set user-contribution-schedules
            { user: user, schedule-id: schedule-id }
            (merge schedule-data {
                next-contribution: (+ current-time (get frequency schedule-data)),
                total-executed: (+ (get total-executed schedule-data) u1)
            })
        )
        
        ;; Execute the contribution
        (record-contribution-with-project 
            user 
            (get amount schedule-data) 
            none 
            "scheduled"
        )
    )
)

;; Add funds to matching pool (admin or partners)
(define-public (add-matching-funds (amount uint))
    (begin
        ;; For simplicity, allow anyone to add to matching pool
        ;; In production, this would be restricted to authorized partners
        (var-set matching-fund-pool (+ (var-get matching-fund-pool) amount))
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (ok (var-get matching-fund-pool))
    )
)

;; Update contribution incentives (admin only)
(define-public (create-contribution-incentive
    (incentive-type (string-ascii 30))
    (bonus-percentage uint)
    (minimum-amount uint)
    (maximum-bonus uint)
)
    (let ((incentive-id (var-get contribution-id-counter)))
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (asserts! (<= bonus-percentage u100) ERR_INVALID_SCHEDULE)
        
        (map-set contribution-incentives
            { incentive-id: incentive-id }
            {
                incentive-type: incentive-type,
                bonus-percentage: bonus-percentage,
                minimum-amount: minimum-amount,
                maximum-bonus: maximum-bonus,
                active: true,
                total-awarded: u0
            }
        )
        
        (ok incentive-id)
    )
)

;; Update platform settings (admin only)
(define-public (update-platform-settings
    (new-matching-rate uint)
    (new-max-annual-match uint)
    (new-min-project-contribution uint)
)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (asserts! (<= new-matching-rate u100) ERR_INVALID_SCHEDULE)
        
        (var-set platform-matching-rate new-matching-rate)
        (var-set max-annual-match new-max-annual-match)
        (var-set minimum-project-contribution new-min-project-contribution)
        
        (ok true)
    )
)

;; Read-only Functions

;; Get contribution record
(define-read-only (get-contribution-record (contribution-id uint))
    (map-get? contribution-records { contribution-id: contribution-id })
)

;; Get user contribution statistics
(define-read-only (get-user-contribution-stats (user principal))
    (map-get? user-contribution-stats { user: user })
)

;; Get user contribution schedule
(define-read-only (get-contribution-schedule (user principal) (schedule-id uint))
    (map-get? user-contribution-schedules { user: user, schedule-id: schedule-id })
)

;; Get project contribution tracking
(define-read-only (get-project-tracking (project-id uint))
    (map-get? project-contribution-tracking { project-id: project-id })
)

;; Get platform contribution statistics
(define-read-only (get-platform-contribution-stats)
    {
        total-contributions: (var-get total-contributions),
        total-matched-contributions: (var-get total-matched-contributions),
        matching-fund-pool: (var-get matching-fund-pool),
        platform-matching-rate: (var-get platform-matching-rate),
        max-annual-match: (var-get max-annual-match)
    }
)

;; Calculate potential matching for user
(define-read-only (calculate-potential-matching (user principal) (amount uint))
    (let 
        (
            (user-stats (map-get? user-contribution-stats { user: user }))
            (annual-match-used (default-to u0 
                (match user-stats stats (some (get annual-match-used stats)) none)
            ))
            (remaining-annual-match (- (var-get max-annual-match) annual-match-used))
            (calculated-match (/ (* amount (var-get platform-matching-rate)) u100))
        )
        (if (<= calculated-match remaining-annual-match)
            calculated-match
            remaining-annual-match
        )
    )
)

;; Get contribution history summary for user
(define-read-only (get-contribution-summary (user principal))
    (match (map-get? user-contribution-stats { user: user })
        stats
        {
            total-contributed: (get total-contributed stats),
            total-matched: (get total-matched stats),
            contribution-streak: (get contribution-streak stats),
            last-contribution: (get last-contribution stats)
        }
        {
            total-contributed: u0,
            total-matched: u0,
            contribution-streak: u0,
            last-contribution: u0
        }
    )
)

;; Private Functions

;; Calculate matching contribution for user
(define-private (calculate-matching-contribution (user principal) (amount uint))
    (let 
        (
            (user-stats (map-get? user-contribution-stats { user: user }))
            (annual-match-used (match user-stats 
                stats (get annual-match-used stats) 
                u0
            ))
            (remaining-match (- (var-get max-annual-match) annual-match-used))
            (calculated-match (/ (* amount (var-get platform-matching-rate)) u100))
            (available-pool (var-get matching-fund-pool))
        )
        (if (and (> available-pool u0) (> remaining-match u0))
            (if (<= calculated-match remaining-match)
                (if (<= calculated-match available-pool)
                    calculated-match
                    available-pool
                )
                (if (<= remaining-match available-pool)
                    remaining-match
                    available-pool
                )
            )
            u0
        )
    )
)

;; Calculate performance bonus
(define-private (calculate-performance-bonus (user principal) (amount uint))
    ;; Simplified bonus calculation - 1% bonus for contributions over minimum
    (if (>= amount (var-get minimum-project-contribution))
        (/ amount u100) ;; 1% bonus
        u0
    )
)

;; Calculate contribution streak
(define-private (calculate-contribution-streak (user principal) (current-time uint))
    (match (map-get? user-contribution-stats { user: user })
        stats 
        (let 
            (
                (last-contribution (get last-contribution stats))
                (time-difference (- current-time last-contribution))
            )
            ;; If less than 30 days (approximately 4320 blocks) since last contribution, increment streak
            (if (<= time-difference u4320)
                (+ (get contribution-streak stats) u1)
                u1 ;; Reset streak to 1
            )
        )
        u1 ;; First contribution
    )
)

;; Record contribution with project reference
(define-private (record-contribution-with-project 
    (user principal) 
    (amount uint) 
    (project-id (optional uint)) 
    (contribution-type (string-ascii 20))
)
    (let 
        (
            (contribution-id (var-get contribution-id-counter))
            (current-time stacks-block-height)
            (matching-amount (calculate-matching-contribution user amount))
            (bonus-amount (calculate-performance-bonus user amount))
        )
        (map-set contribution-records
            { contribution-id: contribution-id }
            {
                contributor: user,
                amount: amount,
                contribution-type: contribution-type,
                project-id: project-id,
                timestamp: current-time,
                matching-amount: matching-amount,
                bonus-applied: bonus-amount,
                source: "platform"
            }
        )
        
        (var-set contribution-id-counter (+ contribution-id u1))
        (ok contribution-id)
    )
)

;; Get user schedule count
(define-private (get-user-schedule-count (user principal))
    ;; Simplified - in production would track actual schedule count per user
    u1
)

