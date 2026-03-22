;; PolicyChain.clar
;; Insurance policy ownership and claims history ledger.
;; Tracks coverage terms, premium payments, and claim outcomes
;; in one verifiable on-chain record.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-POLICY-NOT-FOUND      (err u101))
(define-constant ERR-POLICY-ALREADY-EXISTS (err u102))
(define-constant ERR-POLICY-NOT-ACTIVE     (err u103))
(define-constant ERR-CLAIM-NOT-FOUND       (err u104))
(define-constant ERR-CLAIM-ALREADY-SETTLED (err u105))
(define-constant ERR-INVALID-AMOUNT        (err u106))
(define-constant ERR-INVALID-DATES         (err u107))
(define-constant ERR-PREMIUM-ALREADY-PAID  (err u108))
(define-constant ERR-NOT-POLICYHOLDER      (err u109))
(define-constant ERR-INVALID-STATUS        (err u110))
(define-constant ERR-COVERAGE-EXCEEDED     (err u111))

;; Policy status values
(define-constant STATUS-ACTIVE    u1)
(define-constant STATUS-LAPSED    u2)
(define-constant STATUS-CANCELLED u3)
(define-constant STATUS-EXPIRED   u4)

;; Claim status values
(define-constant CLAIM-PENDING  u1)
(define-constant CLAIM-APPROVED u2)
(define-constant CLAIM-DENIED   u3)
(define-constant CLAIM-PAID     u4)

;; ============================================================
;; Data variables
;; ============================================================

(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id  uint u1)

;; Addresses approved to act as underwriters / adjusters
(define-map authorized-underwriters principal bool)

;; ============================================================
;; Data maps
;; ============================================================

;; Core policy record
(define-map policies
  { policy-id: uint }
  {
    policyholder:       principal,
    underwriter:        principal,
    coverage-type:      (string-ascii 64),   ;; e.g. "auto", "home", "health", "life"
    coverage-amount:    uint,                ;; maximum payout in micro-STX
    premium-amount:     uint,                ;; periodic premium in micro-STX
    premium-period:     uint,                ;; blocks between required premium payments
    start-block:        uint,
    end-block:          uint,
    status:             uint,                ;; STATUS-* constant
    total-paid-in:      uint,               ;; cumulative premiums received
    total-paid-out:     uint,               ;; cumulative claims paid
    last-premium-block: uint,               ;; block of most recent premium payment
    created-at:         uint
  }
)

;; Index: policyholder -> list of policy IDs (up to 20 policies per holder)
(define-map holder-policies
  { holder: principal }
  { ids: (list 20 uint) }
)

;; Claim record
(define-map claims
  { claim-id: uint }
  {
    policy-id:     uint,
    claimant:      principal,
    claim-amount:  uint,
    claimed-block: uint,
    settled-block: uint,
    status:        uint,                   ;; CLAIM-* constant
    description:   (string-ascii 256),
    adjuster:      (optional principal),
    payout-amount: uint,
    denial-reason: (string-ascii 128)
  }
)

;; Index: policy-id -> list of claim IDs (up to 50 claims per policy)
(define-map policy-claims
  { policy-id: uint }
  { ids: (list 50 uint) }
)

;; Premium payment log: one entry per payment
(define-map premium-payments
  { policy-id: uint, payment-index: uint }
  {
    payer:   principal,
    amount:  uint,
    paid-at: uint
  }
)

(define-map premium-payment-count
  { policy-id: uint }
  { count: uint }
)

;; ============================================================
;; Private helpers
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-underwriter (addr principal))
  (default-to false (map-get? authorized-underwriters addr))
)

(define-private (is-policy-underwriter (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (is-eq tx-sender (get underwriter policy))
    false
  )
)

;; Append a policy-id to a holder's list, returning true on success.
(define-private (append-holder-policy (holder principal) (policy-id uint))
  (let (
    (current (default-to { ids: (list) }
               (map-get? holder-policies { holder: holder })))
    (updated  (unwrap-panic (as-max-len? (append (get ids current) policy-id) u20)))
  )
    (map-set holder-policies { holder: holder } { ids: updated })
    true
  )
)

;; Append a claim-id to a policy's claim list, returning true on success.
(define-private (append-policy-claim (policy-id uint) (claim-id uint))
  (let (
    (current (default-to { ids: (list) }
               (map-get? policy-claims { policy-id: policy-id })))
    (updated  (unwrap-panic (as-max-len? (append (get ids current) claim-id) u50)))
  )
    (map-set policy-claims { policy-id: policy-id } { ids: updated })
    true
  )
)

;; ============================================================
;; Admin functions
;; ============================================================

;; Grant underwriter role to an address.
(define-public (add-underwriter (addr principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (map-set authorized-underwriters addr true)
    (ok true)
  )
)

;; Revoke underwriter role from an address.
(define-public (remove-underwriter (addr principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (map-delete authorized-underwriters addr)
    (ok true)
  )
)

;; ============================================================
;; Policy management
;; ============================================================

;; Issue a new insurance policy.
;; Only authorized underwriters may create policies.
(define-public (issue-policy
    (policyholder    principal)
    (coverage-type   (string-ascii 64))
    (coverage-amount uint)
    (premium-amount  uint)
    (premium-period  uint)
    (start-block     uint)
    (end-block       uint)
  )
  (let (
    (caller    tx-sender)
    (policy-id (var-get next-policy-id))
  )
    ;; Caller must be an underwriter
    (asserts! (is-underwriter caller) ERR-NOT-AUTHORIZED)
    ;; Validate amounts
    (asserts! (> coverage-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> premium-amount  u0) ERR-INVALID-AMOUNT)
    (asserts! (> premium-period  u0) ERR-INVALID-AMOUNT)
    ;; Validate block range
    (asserts! (< start-block end-block)           ERR-INVALID-DATES)
    (asserts! (>= start-block stacks-block-height) ERR-INVALID-DATES)

    ;; Write the policy record
    (map-set policies { policy-id: policy-id }
      {
        policyholder:       policyholder,
        underwriter:        caller,
        coverage-type:      coverage-type,
        coverage-amount:    coverage-amount,
        premium-amount:     premium-amount,
        premium-period:     premium-period,
        start-block:        start-block,
        end-block:          end-block,
        status:             STATUS-ACTIVE,
        total-paid-in:      u0,
        total-paid-out:     u0,
        last-premium-block: u0,
        created-at:         stacks-block-height
      }
    )
    ;; Update indexes
    (append-holder-policy policyholder policy-id)
    (map-set policy-claims        { policy-id: policy-id } { ids: (list) })
    (map-set premium-payment-count { policy-id: policy-id } { count: u0 })
    ;; Advance global counter
    (var-set next-policy-id (+ policy-id u1))
    (ok policy-id)
  )
)

;; Pay a premium for an active policy.
;; Anyone may pay (e.g. a beneficiary paying on behalf of the holder),
;; but exactly the configured premium amount is required.
(define-public (pay-premium (policy-id uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id })
                     ERR-POLICY-NOT-FOUND))
    (pcount (get count
              (default-to { count: u0 }
                (map-get? premium-payment-count { policy-id: policy-id }))))
    (amount (get premium-amount policy))
  )
    ;; Policy must be active
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-NOT-ACTIVE)
    ;; Transfer the premium from caller to this contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    ;; Log the payment
    (map-set premium-payments
      { policy-id: policy-id, payment-index: pcount }
      { payer: tx-sender, amount: amount, paid-at: stacks-block-height }
    )
    (map-set premium-payment-count { policy-id: policy-id } { count: (+ pcount u1) })
    ;; Update policy totals and last-premium-block
    (map-set policies { policy-id: policy-id }
      (merge policy
        {
          total-paid-in:      (+ (get total-paid-in policy) amount),
          last-premium-block: stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Underwriter cancels an active policy (e.g. due to non-payment or fraud).
(define-public (cancel-policy (policy-id uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id })
                     ERR-POLICY-NOT-FOUND))
  )
    (asserts! (is-policy-underwriter policy-id) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-NOT-ACTIVE)
    (map-set policies { policy-id: policy-id }
      (merge policy { status: STATUS-CANCELLED })
    )
    (ok true)
  )
)

;; Mark an active policy as lapsed when the premium is overdue.
;; Callable by the underwriter or the contract owner.
(define-public (lapse-policy (policy-id uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id })
                     ERR-POLICY-NOT-FOUND))
  )
    (asserts! (or (is-policy-underwriter policy-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-NOT-ACTIVE)
    ;; Verify the premium period has elapsed since the last payment
    (asserts!
      (> stacks-block-height
         (+ (get last-premium-block policy) (get premium-period policy)))
      ERR-INVALID-STATUS
    )
    (map-set policies { policy-id: policy-id }
      (merge policy { status: STATUS-LAPSED })
    )
    (ok true)
  )
)

;; Expire a policy that has passed its end-block.
;; Callable by anyone as a permissionless administrative action.
(define-public (expire-policy (policy-id uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id })
                     ERR-POLICY-NOT-FOUND))
  )
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-NOT-ACTIVE)
    (asserts! (>= stacks-block-height (get end-block policy)) ERR-INVALID-DATES)
    (map-set policies { policy-id: policy-id }
      (merge policy { status: STATUS-EXPIRED })
    )
    (ok true)
  )
)

;; ============================================================
;; Claims management
;; ============================================================

;; Policyholder submits a new claim against an active policy.
(define-public (file-claim
    (policy-id    uint)
    (claim-amount uint)
    (description  (string-ascii 256))
  )
  (let (
    (policy   (unwrap! (map-get? policies { policy-id: policy-id })
                       ERR-POLICY-NOT-FOUND))
    (claim-id (var-get next-claim-id))
  )
    ;; Only the policyholder may file a claim
    (asserts! (is-eq tx-sender (get policyholder policy)) ERR-NOT-POLICYHOLDER)
    ;; Policy must be active
    (asserts! (is-eq (get status policy) STATUS-ACTIVE) ERR-POLICY-NOT-ACTIVE)
    ;; Claim amount must be positive and within remaining coverage
    (asserts! (> claim-amount u0) ERR-INVALID-AMOUNT)
    (asserts!
      (<= (+ (get total-paid-out policy) claim-amount) (get coverage-amount policy))
      ERR-COVERAGE-EXCEEDED
    )

    ;; Write claim record
    (map-set claims { claim-id: claim-id }
      {
        policy-id:     policy-id,
        claimant:      tx-sender,
        claim-amount:  claim-amount,
        claimed-block: stacks-block-height,
        settled-block: u0,
        status:        CLAIM-PENDING,
        description:   description,
        adjuster:      none,
        payout-amount: u0,
        denial-reason: ""
      }
    )
    ;; Update index
    (append-policy-claim policy-id claim-id)
    ;; Advance counter
    (var-set next-claim-id (+ claim-id u1))
    (ok claim-id)
  )
)

;; Underwriter approves a pending claim and records the agreed payout amount.
(define-public (approve-claim (claim-id uint) (payout-amount uint))
  (let (
    (claim  (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (policy (unwrap! (map-get? policies { policy-id: (get policy-id claim) })
                     ERR-POLICY-NOT-FOUND))
  )
    (asserts! (is-policy-underwriter (get policy-id claim)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status claim) CLAIM-PENDING)      ERR-CLAIM-ALREADY-SETTLED)
    (asserts! (> payout-amount u0)                          ERR-INVALID-AMOUNT)
    (asserts!
      (<= (+ (get total-paid-out policy) payout-amount) (get coverage-amount policy))
      ERR-COVERAGE-EXCEEDED
    )
    (map-set claims { claim-id: claim-id }
      (merge claim
        {
          status:        CLAIM-APPROVED,
          adjuster:      (some tx-sender),
          payout-amount: payout-amount,
          settled-block: stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Underwriter denies a pending claim with a reason.
(define-public (deny-claim (claim-id uint) (reason (string-ascii 128)))
  (let (
    (claim (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
  )
    (asserts! (is-policy-underwriter (get policy-id claim)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status claim) CLAIM-PENDING)      ERR-CLAIM-ALREADY-SETTLED)
    (map-set claims { claim-id: claim-id }
      (merge claim
        {
          status:        CLAIM-DENIED,
          adjuster:      (some tx-sender),
          denial-reason: reason,
          settled-block: stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Execute payout for an approved claim.
;; Transfers STX from the contract to the claimant and updates policy totals.
(define-public (execute-payout (claim-id uint))
  (let (
    (claim  (unwrap! (map-get? claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (policy (unwrap! (map-get? policies { policy-id: (get policy-id claim) })
                     ERR-POLICY-NOT-FOUND))
    (payout (get payout-amount claim))
    (target (get claimant claim))
  )
    ;; Only the underwriter or owner may trigger payout
    (asserts!
      (or (is-policy-underwriter (get policy-id claim)) (is-owner))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (is-eq (get status claim) CLAIM-APPROVED) ERR-CLAIM-ALREADY-SETTLED)
    (asserts! (> payout u0)                             ERR-INVALID-AMOUNT)

    ;; Transfer payout from contract balance to claimant
    (try! (as-contract (stx-transfer? payout tx-sender target)))

    ;; Mark claim as paid
    (map-set claims { claim-id: claim-id }
      (merge claim { status: CLAIM-PAID })
    )
    ;; Accumulate paid-out total on the policy
    (map-set policies { policy-id: (get policy-id claim) }
      (merge policy
        { total-paid-out: (+ (get total-paid-out policy) payout) }
      )
    )
    (ok payout)
  )
)

;; ============================================================
;; Read-only queries
;; ============================================================

;; Fetch full policy details by ID.
(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

;; Fetch a specific claim by ID.
(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; List all policy IDs held by a given principal.
(define-read-only (get-holder-policies (holder principal))
  (default-to { ids: (list) } (map-get? holder-policies { holder: holder }))
)

;; List all claim IDs filed against a given policy.
(define-read-only (get-policy-claims (policy-id uint))
  (default-to { ids: (list) } (map-get? policy-claims { policy-id: policy-id }))
)

;; Fetch a specific premium payment record.
(define-read-only (get-premium-payment (policy-id uint) (payment-index uint))
  (map-get? premium-payments { policy-id: policy-id, payment-index: payment-index })
)

;; Return total number of premium payments made for a policy.
(define-read-only (get-premium-payment-count (policy-id uint))
  (get count
    (default-to { count: u0 }
      (map-get? premium-payment-count { policy-id: policy-id }))
  )
)

;; Return the next policy ID that will be assigned.
(define-read-only (get-next-policy-id)
  (var-get next-policy-id)
)

;; Return the next claim ID that will be assigned.
(define-read-only (get-next-claim-id)
  (var-get next-claim-id)
)

;; Check whether a principal holds an underwriter role.
(define-read-only (check-underwriter (addr principal))
  (default-to false (map-get? authorized-underwriters addr))
)

;; Return current remaining coverage capacity for a policy.
(define-read-only (get-remaining-coverage (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (ok (- (get coverage-amount policy) (get total-paid-out policy)))
    ERR-POLICY-NOT-FOUND
  )
)

;; Determine whether a policy's premium payment is currently overdue.
(define-read-only (is-premium-overdue (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy
      (ok (> stacks-block-height
             (+ (get last-premium-block policy) (get premium-period policy))))
    ERR-POLICY-NOT-FOUND
  )
)

;; Return a concise policy summary suitable for an insurance certificate.
(define-read-only (get-policy-summary (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy
      (ok {
        policy-id:       policy-id,
        policyholder:    (get policyholder policy),
        underwriter:     (get underwriter policy),
        coverage-type:   (get coverage-type policy),
        coverage-amount: (get coverage-amount policy),
        start-block:     (get start-block policy),
        end-block:       (get end-block policy),
        status:          (get status policy),
        total-paid-in:   (get total-paid-in policy),
        total-paid-out:  (get total-paid-out policy),
        claim-count:     (len (get ids (default-to { ids: (list) }
                           (map-get? policy-claims { policy-id: policy-id }))))
      })
    ERR-POLICY-NOT-FOUND
  )
)
