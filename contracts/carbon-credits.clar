;; Carbon Credits Contract
;; Handles carbon credit tokenization, issuance, verification, retirement, and transfer
;; Provides comprehensive lifecycle management for carbon credits with audit trails

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u1001))
(define-constant ERR-ALREADY-EXISTS (err u1002))
(define-constant ERR-NOT-FOUND (err u1003))
(define-constant ERR-INVALID-AMOUNT (err u1004))
(define-constant ERR-INSUFFICIENT-BALANCE (err u1005))
(define-constant ERR-ALREADY-RETIRED (err u1006))
(define-constant ERR-NOT-VERIFIED (err u1007))
(define-constant ERR-INVALID-PROJECT (err u1008))
(define-constant ERR-INVALID-VINTAGE (err u1009))
(define-constant ERR-VERIFICATION-FAILED (err u1010))
(define-constant ERR-TRANSFER-FAILED (err u1011))
(define-constant ERR-RETIREMENT-FAILED (err u1012))
(define-constant ERR-INVALID-VERIFIER (err u1013))
(define-constant ERR-PROJECT-SUSPENDED (err u1014))
(define-constant ERR-CREDIT-LOCKED (err u1015))

;; Status constants
(define-constant STATUS-PENDING "pending")
(define-constant STATUS-VERIFIED "verified")
(define-constant STATUS-ACTIVE "active")
(define-constant STATUS-RETIRED "retired")
(define-constant STATUS-SUSPENDED "suspended")
(define-constant STATUS-LOCKED "locked")

;; Project types
(define-constant PROJECT-FORESTRY "forestry")
(define-constant PROJECT-RENEWABLE "renewable")
(define-constant PROJECT-EFFICIENCY "efficiency")
(define-constant PROJECT-INDUSTRIAL "industrial")
(define-constant PROJECT-AGRICULTURE "agriculture")
(define-constant PROJECT-TRANSPORTATION "transportation")

;; Data Variables
(define-data-var next-project-id uint u1)
(define-data-var next-credit-id uint u1)
(define-data-var next-verification-id uint u1)
(define-data-var total-credits-issued uint u0)
(define-data-var total-credits-retired uint u0)
(define-data-var contract-paused bool false)

;; Data Maps

;; Carbon Projects Registry
(define-map carbon-projects
  { project-id: uint }
  {
    developer: principal,
    project-name: (string-ascii 200),
    project-type: (string-ascii 20),
    location: (string-ascii 100),
    description: (string-ascii 1000),
    methodology: (string-ascii 100),
    validation-standard: (string-ascii 50),
    estimated-annual-credits: uint,
    project-start-date: uint,
    project-end-date: uint,
    status: (string-ascii 20),
    total-credits-issued: uint,
    verification-count: uint,
    created-at: uint,
    updated-at: uint
  }
)

;; Carbon Credits Registry  
(define-map carbon-credits
  { credit-id: uint }
  {
    project-id: uint,
    owner: principal,
    amount: uint,
    vintage-year: uint,
    issuance-date: uint,
    verification-status: (string-ascii 20),
    retirement-status: (string-ascii 20),
    retirement-date: (optional uint),
    retirement-beneficiary: (optional principal),
    retirement-reason: (optional (string-ascii 200)),
    serial-number: (string-ascii 100),
    metadata-uri: (optional (string-ascii 200)),
    locked-until: (optional uint),
    transfer-history-count: uint,
    created-at: uint
  }
)

;; Credit Balances
(define-map credit-balances
  { owner: principal, project-id: uint, vintage-year: uint }
  { balance: uint }
)

;; Total Supply by Project and Vintage
(define-map total-supply
  { project-id: uint, vintage-year: uint }
  { supply: uint }
)

;; Verification Records
(define-map verifications
  { verification-id: uint }
  {
    project-id: uint,
    verifier: principal,
    verification-type: (string-ascii 50),
    verification-standard: (string-ascii 50),
    credits-verified: uint,
    vintage-year: uint,
    verification-date: uint,
    expiry-date: uint,
    verification-status: (string-ascii 20),
    report-uri: (optional (string-ascii 200)),
    notes: (optional (string-ascii 500)),
    created-at: uint
  }
)

;; Authorized Verifiers
(define-map authorized-verifiers
  { verifier: principal }
  {
    organization-name: (string-ascii 100),
    accreditation: (string-ascii 100),
    authorized-by: principal,
    authorized-at: uint,
    status: (string-ascii 20),
    verification-count: uint
  }
)

;; Transfer History
(define-map transfer-history
  { credit-id: uint, transfer-id: uint }
  {
    from: principal,
    to: principal,
    amount: uint,
    transfer-date: uint,
    transfer-type: (string-ascii 20),
    notes: (optional (string-ascii 200))
  }
)

;; Retirement Records
(define-map retirement-records
  { credit-id: uint }
  {
    retired-by: principal,
    beneficiary: principal,
    amount: uint,
    retirement-date: uint,
    retirement-reason: (string-ascii 200),
    certificate-uri: (optional (string-ascii 200)),
    offset-claim: (string-ascii 500)
  }
)

;; Private Functions

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-verifier (caller principal))
  (is-some (map-get? authorized-verifiers {verifier: caller}))
)

(define-private (update-credit-balance (owner principal) (project-id uint) (vintage-year uint) (amount-change int))
  (let ((current-balance (default-to u0 (get balance (map-get? credit-balances {owner: owner, project-id: project-id, vintage-year: vintage-year})))))
    (if (>= (+ current-balance (if (< amount-change 0) (to-uint (- 0 amount-change)) (to-uint amount-change))) u0)
      (ok (map-set credit-balances 
        {owner: owner, project-id: project-id, vintage-year: vintage-year} 
        {balance: (if (< amount-change 0) 
                   (- current-balance (to-uint (- 0 amount-change)))
                   (+ current-balance (to-uint amount-change)))}))
      (err ERR-INSUFFICIENT-BALANCE)
    )
  )
)

(define-private (increment-transfer-count (credit-id uint))
  (match (map-get? carbon-credits {credit-id: credit-id})
    credit-data
    (ok (map-set carbon-credits
      {credit-id: credit-id}
      (merge credit-data {transfer-history-count: (+ (get transfer-history-count credit-data) u1)})
    ))
    (err ERR-NOT-FOUND)
  )
)

(define-private (is-project-active (project-id uint))
  (match (map-get? carbon-projects {project-id: project-id})
    project-data
    (is-eq (get status project-data) STATUS-ACTIVE)
    false
  )
)

(define-private (validate-vintage-year (vintage-year uint))
  (and (>= vintage-year u2000) (<= vintage-year u2100))
)

(define-private (generate-serial-number (project-id uint) (vintage-year uint) (sequence uint))
  "CC-SERIAL-NUMBER"
)

;; Public Functions

;; Project Management

(define-public (register-project 
  (project-name (string-ascii 200))
  (project-type (string-ascii 20))
  (location (string-ascii 100))
  (description (string-ascii 1000))
  (methodology (string-ascii 100))
  (validation-standard (string-ascii 50))
  (estimated-annual-credits uint)
  (project-start-date uint)
  (project-end-date uint)
)
  (let ((project-id (var-get next-project-id)))
    (if (> estimated-annual-credits u0)
      (begin
        (map-set carbon-projects
          {project-id: project-id}
          {
            developer: tx-sender,
            project-name: project-name,
            project-type: project-type,
            location: location,
            description: description,
            methodology: methodology,
            validation-standard: validation-standard,
            estimated-annual-credits: estimated-annual-credits,
            project-start-date: project-start-date,
            project-end-date: project-end-date,
            status: STATUS-PENDING,
            total-credits-issued: u0,
            verification-count: u0,
            created-at: stacks-block-height,
            updated-at: stacks-block-height
          }
        )
        (var-set next-project-id (+ project-id u1))
        (ok project-id)
      )
      (err ERR-INVALID-AMOUNT)
    )
  )
)

(define-public (verify-project (project-id uint) (verification-standard (string-ascii 50)) (credits-verified uint) (vintage-year uint) (expiry-date uint) (report-uri (optional (string-ascii 200))) (notes (optional (string-ascii 500))))
  (let ((verification-id (var-get next-verification-id))
        (project-data (unwrap! (map-get? carbon-projects {project-id: project-id}) (err ERR-NOT-FOUND))))
    (if (and 
          (is-authorized-verifier tx-sender)
          (> credits-verified u0)
          (validate-vintage-year vintage-year)
        )
      (begin
        (map-set verifications
          {verification-id: verification-id}
          {
            project-id: project-id,
            verifier: tx-sender,
            verification-type: "project-verification",
            verification-standard: verification-standard,
            credits-verified: credits-verified,
            vintage-year: vintage-year,
            verification-date: stacks-block-height,
            expiry-date: expiry-date,
            verification-status: STATUS-VERIFIED,
            report-uri: report-uri,
            notes: notes,
            created-at: stacks-block-height
          }
        )
        (map-set carbon-projects
          {project-id: project-id}
          (merge project-data {
            status: STATUS-VERIFIED,
            verification-count: (+ (get verification-count project-data) u1),
            updated-at: stacks-block-height
          })
        )
        (var-set next-verification-id (+ verification-id u1))
        (ok verification-id)
      )
      (err ERR-NOT-AUTHORIZED)
    )
  )
)

(define-public (activate-project (project-id uint))
  (let ((project-data (unwrap! (map-get? carbon-projects {project-id: project-id}) (err ERR-NOT-FOUND))))
    (if (and 
          (is-contract-owner tx-sender)
          (is-eq (get status project-data) STATUS-VERIFIED)
        )
      (begin
        (map-set carbon-projects
          {project-id: project-id}
          (merge project-data {
            status: STATUS-ACTIVE,
            updated-at: stacks-block-height
          })
        )
        (ok true)
      )
      (err ERR-NOT-AUTHORIZED)
    )
  )
)

;; Credit Issuance

(define-public (issue-credits (project-id uint) (amount uint) (vintage-year uint) (metadata-uri (optional (string-ascii 200))))
  (let ((credit-id (var-get next-credit-id))
        (project-data (unwrap! (map-get? carbon-projects {project-id: project-id}) (err ERR-NOT-FOUND)))
        (serial-number (generate-serial-number project-id vintage-year credit-id)))
    (if (and
          (is-eq (get developer project-data) tx-sender)
          (is-project-active project-id)
          (> amount u0)
          (validate-vintage-year vintage-year)
        )
      (begin
        (map-set carbon-credits
          {credit-id: credit-id}
          {
            project-id: project-id,
            owner: tx-sender,
            amount: amount,
            vintage-year: vintage-year,
            issuance-date: stacks-block-height,
            verification-status: STATUS-VERIFIED,
            retirement-status: STATUS-ACTIVE,
            retirement-date: none,
            retirement-beneficiary: none,
            retirement-reason: none,
            serial-number: serial-number,
            metadata-uri: metadata-uri,
            locked-until: none,
            transfer-history-count: u0,
            created-at: stacks-block-height
          }
        )
        (try! (update-credit-balance tx-sender project-id vintage-year (to-int amount)))
        (map-set total-supply
          {project-id: project-id, vintage-year: vintage-year}
          {supply: (+ (default-to u0 (get supply (map-get? total-supply {project-id: project-id, vintage-year: vintage-year}))) amount)}
        )
        (map-set carbon-projects
          {project-id: project-id}
          (merge project-data {
            total-credits-issued: (+ (get total-credits-issued project-data) amount),
            updated-at: stacks-block-height
          })
        )
        (var-set next-credit-id (+ credit-id u1))
        (var-set total-credits-issued (+ (var-get total-credits-issued) amount))
        (ok credit-id)
      )
      (err ERR-NOT-AUTHORIZED)
    )
  )
)

;; Credit Transfer

(define-public (transfer-credits (credit-id uint) (recipient principal) (amount uint) (notes (optional (string-ascii 200))))
  (let ((credit-data (unwrap! (map-get? carbon-credits {credit-id: credit-id}) (err ERR-NOT-FOUND)))
        (project-id (get project-id credit-data))
        (vintage-year (get vintage-year credit-data)))
    (if (and
          (is-eq (get owner credit-data) tx-sender)
          (is-eq (get retirement-status credit-data) STATUS-ACTIVE)
          (> amount u0)
          (<= amount (get amount credit-data))
          (is-none (get locked-until credit-data))
        )
      (begin
        ;; Update sender balance
        (try! (update-credit-balance tx-sender project-id vintage-year (- 0 (to-int amount))))
        ;; Update recipient balance  
        (try! (update-credit-balance recipient project-id vintage-year (to-int amount)))
        ;; Update credit ownership if full transfer
        (if (is-eq amount (get amount credit-data))
          (map-set carbon-credits
            {credit-id: credit-id}
            (merge credit-data {
              owner: recipient,
              transfer-history-count: (+ (get transfer-history-count credit-data) u1)
            })
          )
          ;; For partial transfers, keep original owner but update balances
          (map-set carbon-credits
            {credit-id: credit-id}
            (merge credit-data {
              transfer-history-count: (+ (get transfer-history-count credit-data) u1)
            })
          )
        )
        ;; Record transfer history
        (map-set transfer-history
          {credit-id: credit-id, transfer-id: (get transfer-history-count credit-data)}
          {
            from: tx-sender,
            to: recipient,
            amount: amount,
            transfer-date: stacks-block-height,
            transfer-type: "transfer",
            notes: notes
          }
        )
        (try! (increment-transfer-count credit-id))
        (ok true)
      )
      (err ERR-TRANSFER-FAILED)
    )
  )
)

;; Credit Retirement

(define-public (retire-credits (credit-id uint) (amount uint) (beneficiary principal) (retirement-reason (string-ascii 200)) (offset-claim (string-ascii 500)))
  (let ((credit-data (unwrap! (map-get? carbon-credits {credit-id: credit-id}) (err ERR-NOT-FOUND)))
        (project-id (get project-id credit-data))
        (vintage-year (get vintage-year credit-data)))
    (if (and
          (is-eq (get owner credit-data) tx-sender)
          (is-eq (get retirement-status credit-data) STATUS-ACTIVE)
          (> amount u0)
          (<= amount (get amount credit-data))
        )
      (begin
        (map-set carbon-credits
          {credit-id: credit-id}
          (merge credit-data {
            retirement-status: STATUS-RETIRED,
            retirement-date: (some stacks-block-height),
            retirement-beneficiary: (some beneficiary),
            retirement-reason: (some retirement-reason)
          })
        )
        (map-set retirement-records
          {credit-id: credit-id}
          {
            retired-by: tx-sender,
            beneficiary: beneficiary,
            amount: amount,
            retirement-date: stacks-block-height,
            retirement-reason: retirement-reason,
            certificate-uri: none,
            offset-claim: offset-claim
          }
        )
        (try! (update-credit-balance tx-sender project-id vintage-year (- 0 (to-int amount))))
        (var-set total-credits-retired (+ (var-get total-credits-retired) amount))
        (ok true)
      )
      (err ERR-RETIREMENT-FAILED)
    )
  )
)

;; Verifier Management

(define-public (authorize-verifier (verifier principal) (organization-name (string-ascii 100)) (accreditation (string-ascii 100)))
  (if (is-contract-owner tx-sender)
    (begin
      (map-set authorized-verifiers
        {verifier: verifier}
        {
          organization-name: organization-name,
          accreditation: accreditation,
          authorized-by: tx-sender,
          authorized-at: stacks-block-height,
          status: STATUS-ACTIVE,
          verification-count: u0
        }
      )
      (ok true)
    )
    (err ERR-NOT-AUTHORIZED)
  )
)

(define-public (revoke-verifier (verifier principal))
  (let ((verifier-data (unwrap! (map-get? authorized-verifiers {verifier: verifier}) (err ERR-NOT-FOUND))))
    (if (is-contract-owner tx-sender)
      (begin
        (map-set authorized-verifiers
          {verifier: verifier}
          (merge verifier-data {
            status: STATUS-SUSPENDED
          })
        )
        (ok true)
      )
      (err ERR-NOT-AUTHORIZED)
    )
  )
)

;; Read-only Functions

(define-read-only (get-project (project-id uint))
  (map-get? carbon-projects {project-id: project-id})
)

(define-read-only (get-credit (credit-id uint))
  (map-get? carbon-credits {credit-id: credit-id})
)

(define-read-only (get-credit-balance (owner principal) (project-id uint) (vintage-year uint))
  (default-to u0 (get balance (map-get? credit-balances {owner: owner, project-id: project-id, vintage-year: vintage-year})))
)

(define-read-only (get-total-supply (project-id uint) (vintage-year uint))
  (default-to u0 (get supply (map-get? total-supply {project-id: project-id, vintage-year: vintage-year})))
)

(define-read-only (get-verification (verification-id uint))
  (map-get? verifications {verification-id: verification-id})
)

(define-read-only (get-verifier (verifier principal))
  (map-get? authorized-verifiers {verifier: verifier})
)

(define-read-only (get-retirement-record (credit-id uint))
  (map-get? retirement-records {credit-id: credit-id})
)

(define-read-only (get-transfer-history (credit-id uint) (transfer-id uint))
  (map-get? transfer-history {credit-id: credit-id, transfer-id: transfer-id})
)

(define-read-only (get-contract-stats)
  {
    total-projects: (var-get next-project-id),
    total-credits: (var-get next-credit-id),
    total-credits-issued: (var-get total-credits-issued),
    total-credits-retired: (var-get total-credits-retired),
    total-verifications: (var-get next-verification-id),
    contract-paused: (var-get contract-paused)
  }
)

