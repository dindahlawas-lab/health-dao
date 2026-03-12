;; HealthDAO - Blockchain Health Insurance Pool Smart Contract
;; A decentralized health insurance pool with transparent claims processing

;; ===================================
;; CONSTANTS & ERROR CODES
;; ===================================

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-MEMBER (err u101))
(define-constant ERR-NOT-MEMBER (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-CLAIM-NOT-FOUND (err u105))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u106))
(define-constant ERR-MONTHLY-CLAIM-LIMIT-EXCEEDED (err u107))
(define-constant ERR-ANNUAL-CLAIM-LIMIT-EXCEEDED (err u108))
(define-constant ERR-INACTIVE-MEMBER (err u109))
(define-constant ERR-INSUFFICIENT-POOL-FUNDS (err u110))
(define-constant ERR-CLAIM-TOO-LARGE (err u111))
(define-constant ERR-INVALID-CLAIM-DATA (err u112))

;; Pool parameters
(define-constant REGISTRATION-FEE u10000000000)  ;; 100 STX
(define-constant MONTHLY-PREMIUM u5000000000)    ;; 50 STX
(define-constant MIN-POOL-RESERVE u100000000000) ;; 10,000 STX
(define-constant MAX-CLAIM-AMOUNT u500000000000)  ;; 5,000 STX per claim
(define-constant MONTHLY-CLAIM-LIMIT u2)         ;; 2 claims per month
(define-constant ANNUAL-CLAIM-LIMIT u2000000000000) ;; 20,000 STX per year
(define-constant RESERVE-RATIO u20)              ;; 20% reserve ratio
(define-constant MIN-MEMBERS u10)                ;; Minimum 10 active members

;; Contract deployer as admin
(define-constant CONTRACT-ADMIN tx-sender)

;; ===================================
;; DATA STRUCTURES
;; ===================================

;; Member information structure
(define-map members
  { member: principal }
  {
    active: bool,
    registration-date: uint,
    last-premium-payment: uint,
    total-premiums-paid: uint,
    total-claims-amount: uint,
    annual-claims-amount: uint,
    claims-this-month: uint,
    monthly-reset-block: uint
  }
)

;; Claims tracking structure  
(define-map claims
  { claim-id: uint }
  {
    member: principal,
    amount: uint,
    description: (string-ascii 256),
    provider: (string-ascii 128),
    submission-date: uint,
    status: (string-ascii 16),
    processed-date: (optional uint),
    approved-by: (optional principal)
  }
)

;; Pool statistics and management
(define-data-var pool-balance uint u0)
(define-data-var total-members uint u0)
(define-data-var active-members uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-claims-paid uint u0)
(define-data-var next-claim-id uint u1)
(define-data-var pool-reserve uint u0)
(define-data-var total-claims-submitted uint u0)

;; ===================================
;; PRIVATE HELPER FUNCTIONS
;; ===================================

;; Check if caller is admin
(define-private (is-admin (caller principal))
  (is-eq caller CONTRACT-ADMIN)
)

;; Check if member is active
(define-private (is-active-member (member principal))
  (match (map-get? members { member: member })
    member-data (get active member-data)
    false
  )
)

;; Reset monthly claims if needed
(define-private (reset-monthly-claims (member principal))
  (let (
    (current-block burn-block-height)
    (member-data (unwrap! (map-get? members { member: member }) false))
    (blocks-per-month u4320) ;; Approximately 30 days
  )
    (if (>= (- current-block (get monthly-reset-block member-data)) blocks-per-month)
      (map-set members
        { member: member }
        (merge member-data {
          claims-this-month: u0,
          monthly-reset-block: current-block
        })
      )
      true
    )
  )
)

;; Reset annual claims if needed
(define-private (reset-annual-claims (member principal))
  (let (
    (current-block burn-block-height)
    (member-data (unwrap! (map-get? members { member: member }) false))
    (blocks-per-year u52560) ;; Approximately 365 days
  )
    (if (>= (- current-block (get registration-date member-data)) blocks-per-year)
      (map-set members
        { member: member }
        (merge member-data {
          annual-claims-amount: u0
        })
      )
      true
    )
  )
)

;; Validate claim data
(define-private (validate-claim-data (amount uint) (description (string-ascii 256)) (provider (string-ascii 128)))
  (and
    (> amount u0)
    (<= amount MAX-CLAIM-AMOUNT)
    (> (len description) u0)
    (> (len provider) u0)
  )
)

;; Calculate available pool funds for claims
(define-private (get-available-pool-funds)
  (let (
    (current-balance (var-get pool-balance))
    (required-reserve (/ (* (var-get total-premiums-collected) RESERVE-RATIO) u100))
  )
    (if (> current-balance required-reserve)
      (- current-balance required-reserve)
      u0
    )
  )
)

;; ===================================
;; PUBLIC FUNCTIONS - MEMBER MANAGEMENT
;; ===================================

;; Register as a new member
(define-public (register-member)
  (let (
    (member tx-sender)
    (existing-member (map-get? members { member: member }))
  )
    (if (is-some existing-member)
      ERR-ALREADY-MEMBER
      (begin
        (try! (stx-transfer? REGISTRATION-FEE tx-sender (as-contract tx-sender)))
        (map-set members
          { member: member }
          {
            active: true,
            registration-date: burn-block-height,
            last-premium-payment: burn-block-height,
            total-premiums-paid: REGISTRATION-FEE,
            total-claims-amount: u0,
            annual-claims-amount: u0,
            claims-this-month: u0,
            monthly-reset-block: burn-block-height
          }
        )
        (var-set pool-balance (+ (var-get pool-balance) REGISTRATION-FEE))
        (var-set total-members (+ (var-get total-members) u1))
        (var-set active-members (+ (var-get active-members) u1))
        (var-set total-premiums-collected (+ (var-get total-premiums-collected) REGISTRATION-FEE))
        (ok true)
      )
    )
  )
)

;; Pay monthly premium
(define-public (pay-premium (amount uint))
  (let (
    (member tx-sender)
    (member-data (unwrap! (map-get? members { member: member }) ERR-NOT-MEMBER))
  )
    (if (< amount MONTHLY-PREMIUM)
      ERR-INVALID-AMOUNT
      (begin
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set members
          { member: member }
          (merge member-data {
            active: true,
            last-premium-payment: burn-block-height,
            total-premiums-paid: (+ (get total-premiums-paid member-data) amount)
          })
        )
        (var-set pool-balance (+ (var-get pool-balance) amount))
        (var-set total-premiums-collected (+ (var-get total-premiums-collected) amount))
        (ok true)
      )
    )
  )
)

;; ===================================
;; PUBLIC FUNCTIONS - CLAIMS MANAGEMENT
;; ===================================

;; Submit a medical claim
(define-public (submit-claim (amount uint) (description (string-ascii 256)) (provider (string-ascii 128)))
  (let (
    (member tx-sender)
    (claim-id (var-get next-claim-id))
    (member-data (unwrap! (map-get? members { member: member }) ERR-NOT-MEMBER))
  )
    ;; Validate member is active
    (if (not (get active member-data))
      ERR-INACTIVE-MEMBER
      (if (not (validate-claim-data amount description provider))
        ERR-INVALID-CLAIM-DATA
        (begin
          ;; Reset counters if needed
          (reset-monthly-claims member)
          (reset-annual-claims member)
          
          (let (
            (updated-member-data (unwrap! (map-get? members { member: member }) ERR-NOT-MEMBER))
          )
            ;; Check claim limits
            (if (>= (get claims-this-month updated-member-data) MONTHLY-CLAIM-LIMIT)
              ERR-MONTHLY-CLAIM-LIMIT-EXCEEDED
              (if (> (+ (get annual-claims-amount updated-member-data) amount) ANNUAL-CLAIM-LIMIT)
                ERR-ANNUAL-CLAIM-LIMIT-EXCEEDED
                (begin
                  ;; Create the claim
                  (map-set claims
                    { claim-id: claim-id }
                    {
                      member: member,
                      amount: amount,
                      description: description,
                      provider: provider,
                      submission-date: burn-block-height,
                      status: "pending",
                      processed-date: none,
                      approved-by: none
                    }
                  )
                  
                  ;; Update member statistics
                  (map-set members
                    { member: member }
                    (merge updated-member-data {
                      claims-this-month: (+ (get claims-this-month updated-member-data) u1)
                    })
                  )
                  
                  ;; Update global statistics
                  (var-set next-claim-id (+ claim-id u1))
                  (var-set total-claims-submitted (+ (var-get total-claims-submitted) u1))
                  
                  (ok claim-id)
                )
              )
            )
          )
        )
      )
    )
  )
)

;; Process a claim (admin function)
(define-public (process-claim (claim-id uint) (approved bool))
  (let (
    (admin tx-sender)
    (claim-data (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (member (get member claim-data))
    (amount (get amount claim-data))
  )
    ;; Check admin authorization
    (if (not (is-admin admin))
      ERR-NOT-AUTHORIZED
      (if (not (is-eq (get status claim-data) "pending"))
        ERR-CLAIM-ALREADY-PROCESSED
        (if approved
          ;; Approve claim
          (let (
            (available-funds (get-available-pool-funds))
            (member-data (unwrap! (map-get? members { member: member }) ERR-NOT-MEMBER))
          )
            (if (< available-funds amount)
              ERR-INSUFFICIENT-POOL-FUNDS
              (begin
                ;; Transfer funds to member
                (try! (as-contract (stx-transfer? amount tx-sender member)))
                
                ;; Update claim status
                (map-set claims
                  { claim-id: claim-id }
                  (merge claim-data {
                    status: "approved",
                    processed-date: (some burn-block-height),
                    approved-by: (some admin)
                  })
                )
                
                ;; Update member statistics
                (map-set members
                  { member: member }
                  (merge member-data {
                    total-claims-amount: (+ (get total-claims-amount member-data) amount),
                    annual-claims-amount: (+ (get annual-claims-amount member-data) amount)
                  })
                )
                
                ;; Update pool statistics
                (var-set pool-balance (- (var-get pool-balance) amount))
                (var-set total-claims-paid (+ (var-get total-claims-paid) amount))
                
                (ok true)
              )
            )
          )
          ;; Reject claim
          (begin
            (map-set claims
              { claim-id: claim-id }
              (merge claim-data {
                status: "rejected",
                processed-date: (some burn-block-height),
                approved-by: (some admin)
              })
            )
            (ok false)
          )
        )
      )
    )
  )
)

;; ===================================
;; READ-ONLY FUNCTIONS - GETTERS
;; ===================================

;; Get member information
(define-read-only (get-member-info (member principal))
  (map-get? members { member: member })
)

;; Get claim information
(define-read-only (get-claim-info (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; Get pool statistics
(define-read-only (get-pool-stats)
  {
    pool-balance: (var-get pool-balance),
    total-members: (var-get total-members),
    active-members: (var-get active-members),
    total-premiums-collected: (var-get total-premiums-collected),
    total-claims-paid: (var-get total-claims-paid),
    total-claims-submitted: (var-get total-claims-submitted),
    pool-reserve: (var-get pool-reserve),
    available-funds: (get-available-pool-funds),
    next-claim-id: (var-get next-claim-id)
  }
)

;; Get pool health metrics
(define-read-only (get-pool-health)
  (let (
    (total-premiums (var-get total-premiums-collected))
    (total-claims (var-get total-claims-paid))
  )
    {
      claims-ratio: (if (> total-premiums u0) (/ (* total-claims u100) total-premiums) u0),
      reserve-ratio: (if (> (var-get pool-balance) u0) 
                      (/ (* (var-get pool-reserve) u100) (var-get pool-balance)) 
                      u0),
      sustainability-score: (if (and (>= (var-get active-members) MIN-MEMBERS)
                                   (>= (var-get pool-balance) MIN-POOL-RESERVE))
                             u100 u0)
    }
  )
)

;; Check if member can submit claim
(define-read-only (can-submit-claim (member principal) (amount uint))
  (match (map-get? members { member: member })
    member-data
    (let (
      (is-active (get active member-data))
      (monthly-claims (get claims-this-month member-data))
      (annual-claims (get annual-claims-amount member-data))
    )
      {
        eligible: (and is-active 
                      (< monthly-claims MONTHLY-CLAIM-LIMIT)
                      (<= (+ annual-claims amount) ANNUAL-CLAIM-LIMIT)
                      (<= amount MAX-CLAIM-AMOUNT)),
        reasons: {
          active: is-active,
          within-monthly-limit: (< monthly-claims MONTHLY-CLAIM-LIMIT),
          within-annual-limit: (<= (+ annual-claims amount) ANNUAL-CLAIM-LIMIT),
          amount-valid: (<= amount MAX-CLAIM-AMOUNT)
        }
      }
    )
    { eligible: false, reasons: { active: false, within-monthly-limit: false, within-annual-limit: false, amount-valid: false } }
  )
)

;; ===================================
;; ADMIN FUNCTIONS
;; ===================================

;; Emergency withdrawal (admin only)
(define-public (emergency-withdraw (amount uint) (recipient principal))
  (let (
    (admin tx-sender)
  )
    (if (not (is-admin admin))
      ERR-NOT-AUTHORIZED
      (if (> amount (var-get pool-balance))
        ERR-INSUFFICIENT-BALANCE
        (begin
          (try! (as-contract (stx-transfer? amount tx-sender recipient)))
          (var-set pool-balance (- (var-get pool-balance) amount))
          (ok true)
        )
      )
    )
  )
)

