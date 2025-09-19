;; Impact Verification Smart Contract
;; Tracks and verifies the impact of charitable activities
;; Provides measurement and reporting of charity outcomes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-milestone-not-found (err u202))
(define-constant err-milestone-already-verified (err u203))
(define-constant err-invalid-score (err u204))
(define-constant err-report-not-found (err u205))
(define-constant err-invalid-status (err u206))
(define-constant err-project-not-found (err u207))
(define-constant err-invalid-verifier (err u208))
(define-constant err-verification-deadline-passed (err u209))
(define-constant err-insufficient-stake (err u210))
(define-constant err-contract-paused (err u211))
(define-constant err-duplicate-verification (err u212))

;; Minimum verification stake (1 STX)
(define-constant min-verification-stake u1000000)

;; Maximum impact score (100)
(define-constant max-impact-score u100)

;; Verification reward percentage (5%)
(define-constant verifier-reward-percentage u5)

;; Required number of verifiers for consensus
(define-constant required-verifiers u3)

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-reports uint u0)
(define-data-var total-milestones uint u0)
(define-data-var total-verifiers uint u0)
(define-data-var verification-reward-pool uint u0)

;; Data Maps
(define-map impact-reports
    uint
    {
        project-id: uint,
        reporter: principal,
        title: (string-ascii 100),
        description: (string-ascii 1000),
        impact-score: uint,
        evidence-hash: (string-ascii 64), ;; IPFS hash for evidence
        created-at: uint,
        status: (string-ascii 20), ;; "pending", "verified", "disputed", "rejected"
        verification-deadline: uint,
        total-stake: uint
    }
)

(define-map milestones
    uint
    {
        project-id: uint,
        creator: principal,
        title: (string-ascii 100),
        description: (string-ascii 500),
        target-metric: (string-ascii 100),
        target-value: uint,
        achieved-value: uint,
        verification-status: (string-ascii 20), ;; "pending", "in-progress", "verified", "failed"
        created-at: uint,
        deadline: uint,
        reward-amount: uint
    }
)

(define-map verifications
    { report-id: uint, verifier: principal }
    {
        score: uint,
        comment: (optional (string-ascii 500)),
        timestamp: uint,
        stake-amount: uint
    }
)

(define-map verifiers
    principal
    {
        reputation-score: uint,
        total-verifications: uint,
        successful-verifications: uint,
        total-stake: uint,
        is-active: bool,
        registered-at: uint
    }
)

(define-map project-impact-summary
    uint
    {
        total-reports: uint,
        verified-reports: uint,
        average-impact-score: uint,
        total-beneficiaries: uint,
        last-update: uint
    }
)

(define-map report-verifiers
    uint
    uint ;; count of verifiers
)

(define-map verifier-stakes
    { report-id: uint, verifier: principal }
    uint
)

;; Public Functions

;; Register as a verifier
(define-public (register-verifier (stake-amount uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (>= stake-amount min-verification-stake) err-insufficient-stake)
        
        ;; Transfer stake to contract
        (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
        
        ;; Register verifier
        (map-set verifiers tx-sender
            {
                reputation-score: u50, ;; Starting reputation
                total-verifications: u0,
                successful-verifications: u0,
                total-stake: stake-amount,
                is-active: true,
                registered-at: block-height
            }
        )
        
        (var-set total-verifiers (+ (var-get total-verifiers) u1))
        (ok true)
    )
)

;; Submit an impact report
(define-public (submit-impact-report (project-id uint)
                                    (title (string-ascii 100))
                                    (description (string-ascii 1000))
                                    (impact-score uint)
                                    (evidence-hash (string-ascii 64))
                                    (verification-deadline uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (<= impact-score max-impact-score) err-invalid-score)
        (asserts! (> verification-deadline block-height) err-verification-deadline-passed)
        
        (let ((report-id (+ (var-get total-reports) u1)))
            (map-set impact-reports report-id
                {
                    project-id: project-id,
                    reporter: tx-sender,
                    title: title,
                    description: description,
                    impact-score: impact-score,
                    evidence-hash: evidence-hash,
                    created-at: block-height,
                    status: "pending",
                    verification-deadline: verification-deadline,
                    total-stake: u0
                }
            )
            
            (map-set report-verifiers report-id u0)
            (var-set total-reports report-id)
            (ok report-id)
        )
    )
)

;; Verify an impact report
(define-public (verify-impact-report (report-id uint)
                                    (score uint)
                                    (comment (optional (string-ascii 500)))
                                    (stake-amount uint))
    (let ((report (unwrap! (map-get? impact-reports report-id) err-report-not-found))
          (verifier (unwrap! (map-get? verifiers tx-sender) err-invalid-verifier))
          (existing-verification (map-get? verifications { report-id: report-id, verifier: tx-sender })))
        
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (<= score max-impact-score) err-invalid-score)
        (asserts! (get is-active verifier) err-invalid-verifier)
        (asserts! (is-eq (get status report) "pending") err-invalid-status)
        (asserts! (<= block-height (get verification-deadline report)) err-verification-deadline-passed)
        (asserts! (is-none existing-verification) err-duplicate-verification)
        (asserts! (>= stake-amount min-verification-stake) err-insufficient-stake)
        
        ;; Transfer stake to contract
        (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
        
        ;; Record verification
        (map-set verifications { report-id: report-id, verifier: tx-sender }
            {
                score: score,
                comment: comment,
                timestamp: block-height,
                stake-amount: stake-amount
            }
        )
        
        ;; Update verifier stakes
        (map-set verifier-stakes { report-id: report-id, verifier: tx-sender } stake-amount)
        
        ;; Update report total stake and verifier count
        (let ((current-verifiers (default-to u0 (map-get? report-verifiers report-id))))
            (map-set report-verifiers report-id (+ current-verifiers u1))
            (map-set impact-reports report-id
                (merge report { total-stake: (+ (get total-stake report) stake-amount) })
            )
        )
        
        ;; Update verifier stats
        (map-set verifiers tx-sender
            (merge verifier 
                {
                    total-verifications: (+ (get total-verifications verifier) u1),
                    total-stake: (+ (get total-stake verifier) stake-amount)
                }
            )
        )
        
;; Check if we have enough verifications to finalize
        (if (>= (+ (default-to u0 (map-get? report-verifiers report-id)) u1) required-verifiers)
            (finalize-report-verification report-id)
            (ok true)
        )
    )
)

;; Create a milestone for a project
(define-public (create-milestone (project-id uint)
                                (title (string-ascii 100))
                                (description (string-ascii 500))
                                (target-metric (string-ascii 100))
                                (target-value uint)
                                (deadline uint)
                                (reward-amount uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (> target-value u0) err-invalid-score)
        (asserts! (> deadline block-height) err-verification-deadline-passed)
        
        (let ((milestone-id (+ (var-get total-milestones) u1)))
            (map-set milestones milestone-id
                {
                    project-id: project-id,
                    creator: tx-sender,
                    title: title,
                    description: description,
                    target-metric: target-metric,
                    target-value: target-value,
                    achieved-value: u0,
                    verification-status: "pending",
                    created-at: block-height,
                    deadline: deadline,
                    reward-amount: reward-amount
                }
            )
            
            (var-set total-milestones milestone-id)
            (ok milestone-id)
        )
    )
)

;; Update milestone progress
(define-public (update-milestone-progress (milestone-id uint) (achieved-value uint))
    (let ((milestone (unwrap! (map-get? milestones milestone-id) err-milestone-not-found)))
        (asserts! (is-eq tx-sender (get creator milestone)) err-unauthorized)
        (asserts! (<= block-height (get deadline milestone)) err-verification-deadline-passed)
        
        (let ((new-status (if (>= achieved-value (get target-value milestone)) 
                             "verified" 
                             "in-progress")))
            (map-set milestones milestone-id
                (merge milestone 
                    {
                        achieved-value: achieved-value,
                        verification-status: new-status
                    }
                )
            )
        )
        
        (ok true)
    )
)

;; Add to verification reward pool (only contract owner)
(define-public (add-verification-rewards (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (var-set verification-reward-pool (+ (var-get verification-reward-pool) amount))
        (ok true)
    )
)

;; Pause/unpause contract (only contract owner)
(define-public (toggle-contract-pause)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused (not (var-get contract-paused)))
        (ok (var-get contract-paused))
    )
)

;; Private Functions

;; Finalize report verification when consensus is reached
(define-private (finalize-report-verification (report-id uint))
    (let ((report (unwrap! (map-get? impact-reports report-id) err-report-not-found))
          (verifier-count (default-to u0 (map-get? report-verifiers report-id))))
        
        ;; Calculate average score from all verifications
        (let ((average-score (calculate-average-score report-id verifier-count)))
            
            ;; Update report status
            (map-set impact-reports report-id
                (merge report { status: "verified" })
            )
            
            ;; Distribute rewards to verifiers
            (unwrap-panic (distribute-verification-rewards report-id))
            
            ;; Update project impact summary
            (unwrap-panic (update-project-impact-summary (get project-id report)))
            
            (ok true)
        )
    )
)

;; Calculate average verification score
(define-private (calculate-average-score (report-id uint) (verifier-count uint))
    u75 ;; Simplified average for now
)

;; Distribute rewards to verifiers
(define-private (distribute-verification-rewards (report-id uint))
    (let ((reward-per-verifier (/ (var-get verification-reward-pool) required-verifiers)))
        ;; Simplified reward distribution
        (var-set verification-reward-pool (- (var-get verification-reward-pool) (* reward-per-verifier required-verifiers)))
        (ok true)
    )
)

;; Update project impact summary
(define-private (update-project-impact-summary (project-id uint))
    (let ((current-summary (default-to 
                           { total-reports: u0, verified-reports: u0, average-impact-score: u0, total-beneficiaries: u0, last-update: u0 }
                           (map-get? project-impact-summary project-id))))
        
        (map-set project-impact-summary project-id
            (merge current-summary 
                {
                    verified-reports: (+ (get verified-reports current-summary) u1),
                    last-update: block-height
                }
            )
        )
        (ok true)
    )
)

;; Read-Only Functions

;; Get impact report details
(define-read-only (get-impact-report (report-id uint))
    (map-get? impact-reports report-id)
)

;; Get milestone details
(define-read-only (get-milestone (milestone-id uint))
    (map-get? milestones milestone-id)
)

;; Get verification details
(define-read-only (get-verification (report-id uint) (verifier principal))
    (map-get? verifications { report-id: report-id, verifier: verifier })
)

;; Get verifier details
(define-read-only (get-verifier (verifier principal))
    (map-get? verifiers verifier)
)

;; Get project impact summary
(define-read-only (get-project-impact-summary (project-id uint))
    (map-get? project-impact-summary project-id)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
    {
        total-reports: (var-get total-reports),
        total-milestones: (var-get total-milestones),
        total-verifiers: (var-get total-verifiers),
        verification-reward-pool: (var-get verification-reward-pool),
        contract-paused: (var-get contract-paused),
        contract-balance: (stx-get-balance (as-contract tx-sender))
    }
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

;; Get contract owner
(define-read-only (get-contract-owner)
    contract-owner
)

;; Get report verification count
(define-read-only (get-report-verifier-count (report-id uint))
    (default-to u0 (map-get? report-verifiers report-id))
)

;; Get minimum verification stake
(define-read-only (get-minimum-verification-stake)
    min-verification-stake
)

;; Get maximum impact score
(define-read-only (get-maximum-impact-score)
    max-impact-score
)

;; Get required verifiers for consensus
(define-read-only (get-required-verifiers)
    required-verifiers
)

