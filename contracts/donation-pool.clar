;; Donation Pool Smart Contract
;; Manages the collection, storage, and distribution of charitable donations
;; Provides transparent tracking and secure fund management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-insufficient-funds (err u101))
(define-constant err-invalid-amount (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-project-not-found (err u104))
(define-constant err-project-already-exists (err u105))
(define-constant err-invalid-recipient (err u106))
(define-constant err-contract-paused (err u107))
(define-constant err-invalid-project-status (err u108))
(define-constant err-donation-too-small (err u109))
(define-constant err-withdrawal-limit-exceeded (err u110))

;; Minimum donation amount (0.01 STX)
(define-constant min-donation-amount u10000)

;; Maximum withdrawal per transaction (1000 STX)
(define-constant max-withdrawal-amount u1000000000)

;; Platform fee percentage (2%)
(define-constant platform-fee-percentage u2)

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-donations uint u0)
(define-data-var total-projects uint u0)
(define-data-var platform-fee-balance uint u0)
(define-data-var emergency-admin (optional principal) none)

;; Data Maps
(define-map projects
    uint
    {
        name: (string-ascii 100),
        description: (string-ascii 500),
        target-amount: uint,
        raised-amount: uint,
        recipient: principal,
        creator: principal,
        status: (string-ascii 20), ;; "active", "completed", "paused", "cancelled"
        created-at: uint,
        deadline: uint
    }
)

(define-map donations
    { donor: principal, project-id: uint, donation-id: uint }
    {
        amount: uint,
        timestamp: uint,
        message: (optional (string-ascii 200))
    }
)

(define-map donor-totals
    principal
    {
        total-donated: uint,
        donation-count: uint,
        first-donation: uint,
        last-donation: uint
    }
)

(define-map project-donors
    { project-id: uint, donor: principal }
    {
        total-amount: uint,
        donation-count: uint
    }
)

(define-map authorized-withdrawers
    principal
    bool
)

(define-map donation-counter
    principal
    uint
)

;; Public Functions

;; Create a new charity project
(define-public (create-project (name (string-ascii 100))
                              (description (string-ascii 500))
                              (target-amount uint)
                              (recipient principal)
                              (deadline uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (> target-amount u0) err-invalid-amount)
        (asserts! (> deadline block-height) err-invalid-amount)
        
        (let ((project-id (+ (var-get total-projects) u1)))
            (map-set projects project-id
                {
                    name: name,
                    description: description,
                    target-amount: target-amount,
                    raised-amount: u0,
                    recipient: recipient,
                    creator: tx-sender,
                    status: "active",
                    created-at: block-height,
                    deadline: deadline
                }
            )
            (var-set total-projects project-id)
            (ok project-id)
        )
    )
)

;; Make a donation to a specific project
(define-public (make-donation (project-id uint) (amount uint) (message (optional (string-ascii 200))))
    (let ((project (unwrap! (map-get? projects project-id) err-project-not-found))
          (donor-counter (default-to u0 (map-get? donation-counter tx-sender)))
          (donation-id (+ donor-counter u1))
          (platform-fee (/ (* amount platform-fee-percentage) u100))
          (net-donation (- amount platform-fee)))
        
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (>= amount min-donation-amount) err-donation-too-small)
        (asserts! (is-eq (get status project) "active") err-invalid-project-status)
        (asserts! (<= block-height (get deadline project)) err-invalid-project-status)
        
        ;; Transfer STX from donor to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Update platform fee balance
        (var-set platform-fee-balance (+ (var-get platform-fee-balance) platform-fee))
        
        ;; Record the donation
        (map-set donations
            { donor: tx-sender, project-id: project-id, donation-id: donation-id }
            {
                amount: net-donation,
                timestamp: block-height,
                message: message
            }
        )
        
        ;; Update project raised amount
        (map-set projects project-id
            (merge project { raised-amount: (+ (get raised-amount project) net-donation) })
        )
        
        ;; Update donor totals
        (let ((donor-total (default-to { total-donated: u0, donation-count: u0, first-donation: u0, last-donation: u0 }
                                      (map-get? donor-totals tx-sender))))
            (map-set donor-totals tx-sender
                {
                    total-donated: (+ (get total-donated donor-total) net-donation),
                    donation-count: (+ (get donation-count donor-total) u1),
                    first-donation: (if (is-eq (get donation-count donor-total) u0) 
                                       block-height 
                                       (get first-donation donor-total)),
                    last-donation: block-height
                }
            )
        )
        
        ;; Update project-donor relationship
        (let ((project-donor (default-to { total-amount: u0, donation-count: u0 }
                                        (map-get? project-donors { project-id: project-id, donor: tx-sender }))))
            (map-set project-donors { project-id: project-id, donor: tx-sender }
                {
                    total-amount: (+ (get total-amount project-donor) net-donation),
                    donation-count: (+ (get donation-count project-donor) u1)
                }
            )
        )
        
        ;; Update counters
        (map-set donation-counter tx-sender donation-id)
        (var-set total-donations (+ (var-get total-donations) net-donation))
        
        (ok { donation-id: donation-id, net-amount: net-donation, platform-fee: platform-fee })
    )
)

;; Withdraw funds from a project (only by recipient or authorized withdrawer)
(define-public (withdraw-funds (project-id uint) (amount uint))
    (let ((project (unwrap! (map-get? projects project-id) err-project-not-found)))
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (<= amount max-withdrawal-amount) err-withdrawal-limit-exceeded)
        (asserts! (or (is-eq tx-sender (get recipient project))
                     (is-eq tx-sender (get creator project))
                     (default-to false (map-get? authorized-withdrawers tx-sender))) err-unauthorized)
        (asserts! (>= (get raised-amount project) amount) err-insufficient-funds)
        
        ;; Transfer funds to recipient
        (try! (as-contract (stx-transfer? amount tx-sender (get recipient project))))
        
        ;; Update project raised amount
        (map-set projects project-id
            (merge project { raised-amount: (- (get raised-amount project) amount) })
        )
        
        (ok amount)
    )
)

;; Update project status (only by creator or contract owner)
(define-public (update-project-status (project-id uint) (new-status (string-ascii 20)))
    (let ((project (unwrap! (map-get? projects project-id) err-project-not-found)))
        (asserts! (or (is-eq tx-sender (get creator project))
                     (is-eq tx-sender contract-owner)) err-unauthorized)
        
        (map-set projects project-id
            (merge project { status: new-status })
        )
        (ok true)
    )
)

;; Add authorized withdrawer (only contract owner)
(define-public (add-authorized-withdrawer (withdrawer principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-withdrawers withdrawer true)
        (ok true)
    )
)

;; Remove authorized withdrawer (only contract owner)
(define-public (remove-authorized-withdrawer (withdrawer principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-delete authorized-withdrawers withdrawer)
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

;; Set emergency admin (only contract owner)
(define-public (set-emergency-admin (admin principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set emergency-admin (some admin))
        (ok true)
    )
)

;; Withdraw platform fees (only contract owner)
(define-public (withdraw-platform-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get platform-fee-balance)) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set platform-fee-balance (- (var-get platform-fee-balance) amount))
        (ok amount)
    )
)

;; Read-Only Functions

;; Get project details
(define-read-only (get-project (project-id uint))
    (map-get? projects project-id)
)

;; Get donation details
(define-read-only (get-donation (donor principal) (project-id uint) (donation-id uint))
    (map-get? donations { donor: donor, project-id: project-id, donation-id: donation-id })
)

;; Get donor totals
(define-read-only (get-donor-totals (donor principal))
    (map-get? donor-totals donor)
)

;; Get project-donor relationship
(define-read-only (get-project-donor-stats (project-id uint) (donor principal))
    (map-get? project-donors { project-id: project-id, donor: donor })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
    {
        total-donations: (var-get total-donations),
        total-projects: (var-get total-projects),
        platform-fee-balance: (var-get platform-fee-balance),
        contract-paused: (var-get contract-paused),
        contract-balance: (stx-get-balance (as-contract tx-sender))
    }
)

;; Check if address is authorized withdrawer
(define-read-only (is-authorized-withdrawer (address principal))
    (default-to false (map-get? authorized-withdrawers address))
)

;; Get contract owner
(define-read-only (get-contract-owner)
    contract-owner
)

;; Get emergency admin
(define-read-only (get-emergency-admin)
    (var-get emergency-admin)
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

;; Get platform fee percentage
(define-read-only (get-platform-fee-percentage)
    platform-fee-percentage
)

;; Get minimum donation amount
(define-read-only (get-minimum-donation-amount)
    min-donation-amount
)

;; Get maximum withdrawal amount
(define-read-only (get-maximum-withdrawal-amount)
    max-withdrawal-amount
)

