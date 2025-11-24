;; title: SuretyFund
;; version: 1.0.0
;; summary: A protocol securing tokenized performance bonds and surety payments
;; description: This contract manages performance bonds that are released upon fulfillment
;;              of contractual obligations or forfeited in case of breach

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-bond-expired (err u106))
(define-constant err-bond-not-expired (err u107))
(define-constant err-invalid-amount (err u108))

;; Bond status enum
(define-constant status-active u1)
(define-constant status-fulfilled u2)
(define-constant status-forfeited u3)
(define-constant status-released u4)

;; Data Variables
(define-data-var bond-nonce uint u0)

;; Data Maps
(define-map bonds
  { bond-id: uint }
  {
    obligor: principal,           ;; Party posting the bond
    obligee: principal,           ;; Beneficiary of the bond
    amount: uint,                 ;; Bond amount in micro-STX
    status: uint,                 ;; Current status of the bond
    created-at: uint,             ;; Block height when created
    expiry: uint,                 ;; Block height when bond expires
    description: (string-ascii 256) ;; Description of obligation
  }
)

(define-map bond-balances
  { bond-id: uint }
  { balance: uint }
)

;; Track bonds by obligor for easy lookup
(define-map obligor-bonds
  { obligor: principal, index: uint }
  { bond-id: uint }
)

(define-map obligor-bond-count
  { obligor: principal }
  { count: uint }
)

;; Track bonds by obligee for easy lookup
(define-map obligee-bonds
  { obligee: principal, index: uint }
  { bond-id: uint }
)

(define-map obligee-bond-count
  { obligee: principal }
  { count: uint }
)

;; Private Functions

(define-private (get-next-bond-id)
  (let ((current-nonce (var-get bond-nonce)))
    (var-set bond-nonce (+ current-nonce u1))
    current-nonce
  )
)

(define-private (add-obligor-bond (obligor principal) (bond-id uint))
  (let (
    (count (default-to u0 (get count (map-get? obligor-bond-count { obligor: obligor }))))
  )
    (map-set obligor-bonds { obligor: obligor, index: count } { bond-id: bond-id })
    (map-set obligor-bond-count { obligor: obligor } { count: (+ count u1) })
    true
  )
)

(define-private (add-obligee-bond (obligee principal) (bond-id uint))
  (let (
    (count (default-to u0 (get count (map-get? obligee-bond-count { obligee: obligee }))))
  )
    (map-set obligee-bonds { obligee: obligee, index: count } { bond-id: bond-id })
    (map-set obligee-bond-count { obligee: obligee } { count: (+ count u1) })
    true
  )
)

;; Public Functions

;; Create a new performance bond
;; @param obligee: The beneficiary of the bond
;; @param expiry-blocks: Number of blocks until expiry (from current block)
;; @param description: Description of the contractual obligation
;; @returns: The bond ID
(define-public (create-bond (obligee principal) (amount uint) (expiry-blocks uint) (description (string-ascii 256)))
  (let (
    (bond-id (get-next-bond-id))
    (obligor tx-sender)
    (current-height stacks-block-height)
  )
    ;; Validate inputs
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> expiry-blocks u0) err-invalid-amount)

    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    ;; Create bond record
    (map-set bonds
      { bond-id: bond-id }
      {
        obligor: obligor,
        obligee: obligee,
        amount: amount,
        status: status-active,
        created-at: current-height,
        expiry: (+ current-height expiry-blocks),
        description: description
      }
    )

    ;; Set bond balance
    (map-set bond-balances { bond-id: bond-id } { balance: amount })

    ;; Track bond for obligor and obligee
    (add-obligor-bond obligor bond-id)
    (add-obligee-bond obligee bond-id)

    (ok bond-id)
  )
)

;; Mark obligation as fulfilled and release bond to obligor
;; Can only be called by obligee
;; @param bond-id: The ID of the bond to release
(define-public (release-bond (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds { bond-id: bond-id }) err-not-found))
    (balance-info (unwrap! (map-get? bond-balances { bond-id: bond-id }) err-not-found))
    (balance (get balance balance-info))
  )
    ;; Only obligee can release the bond
    (asserts! (is-eq tx-sender (get obligee bond)) err-unauthorized)

    ;; Bond must be active
    (asserts! (is-eq (get status bond) status-active) err-invalid-status)

    ;; Transfer funds back to obligor
    (try! (as-contract (stx-transfer? balance tx-sender (get obligor bond))))

    ;; Update bond status
    (map-set bonds
      { bond-id: bond-id }
      (merge bond { status: status-released })
    )

    ;; Update balance
    (map-set bond-balances { bond-id: bond-id } { balance: u0 })

    (ok true)
  )
)

;; Forfeit bond due to breach of contract
;; Transfers bond amount to obligee
;; Can only be called by obligee
;; @param bond-id: The ID of the bond to forfeit
(define-public (forfeit-bond (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds { bond-id: bond-id }) err-not-found))
    (balance-info (unwrap! (map-get? bond-balances { bond-id: bond-id }) err-not-found))
    (balance (get balance balance-info))
  )
    ;; Only obligee can forfeit the bond
    (asserts! (is-eq tx-sender (get obligee bond)) err-unauthorized)

    ;; Bond must be active
    (asserts! (is-eq (get status bond) status-active) err-invalid-status)

    ;; Transfer funds to obligee
    (try! (as-contract (stx-transfer? balance tx-sender (get obligee bond))))

    ;; Update bond status
    (map-set bonds
      { bond-id: bond-id }
      (merge bond { status: status-forfeited })
    )

    ;; Update balance
    (map-set bond-balances { bond-id: bond-id } { balance: u0 })

    (ok true)
  )
)

;; Allow obligor to reclaim bond after expiry if not forfeited
;; @param bond-id: The ID of the bond to reclaim
(define-public (reclaim-expired-bond (bond-id uint))
  (let (
    (bond (unwrap! (map-get? bonds { bond-id: bond-id }) err-not-found))
    (balance-info (unwrap! (map-get? bond-balances { bond-id: bond-id }) err-not-found))
    (balance (get balance balance-info))
  )
    ;; Only obligor can reclaim
    (asserts! (is-eq tx-sender (get obligor bond)) err-unauthorized)

    ;; Bond must be active
    (asserts! (is-eq (get status bond) status-active) err-invalid-status)

    ;; Must be past expiry
    (asserts! (>= stacks-block-height (get expiry bond)) err-bond-not-expired)

    ;; Transfer funds back to obligor
    (try! (as-contract (stx-transfer? balance tx-sender (get obligor bond))))

    ;; Update bond status
    (map-set bonds
      { bond-id: bond-id }
      (merge bond { status: status-released })
    )

    ;; Update balance
    (map-set bond-balances { bond-id: bond-id } { balance: u0 })

    (ok true)
  )
)

;; Read-Only Functions

;; Get bond details
;; @param bond-id: The ID of the bond
;; @returns: Bond information
(define-read-only (get-bond (bond-id uint))
  (map-get? bonds { bond-id: bond-id })
)

;; Get bond balance
;; @param bond-id: The ID of the bond
;; @returns: Current balance held in the bond
(define-read-only (get-bond-balance (bond-id uint))
  (map-get? bond-balances { bond-id: bond-id })
)

;; Get count of bonds for an obligor
;; @param obligor: The principal to check
;; @returns: Number of bonds created by obligor
(define-read-only (get-obligor-bond-count (obligor principal))
  (default-to u0 (get count (map-get? obligor-bond-count { obligor: obligor })))
)

;; Get count of bonds for an obligee
;; @param obligee: The principal to check
;; @returns: Number of bonds where principal is beneficiary
(define-read-only (get-obligee-bond-count (obligee principal))
  (default-to u0 (get count (map-get? obligee-bond-count { obligee: obligee })))
)

;; Get bond ID for obligor by index
;; @param obligor: The principal to check
;; @param index: The index in the obligor's bond list
;; @returns: Bond ID
(define-read-only (get-obligor-bond-at-index (obligor principal) (index uint))
  (map-get? obligor-bonds { obligor: obligor, index: index })
)

;; Get bond ID for obligee by index
;; @param obligee: The principal to check
;; @param index: The index in the obligee's bond list
;; @returns: Bond ID
(define-read-only (get-obligee-bond-at-index (obligee principal) (index uint))
  (map-get? obligee-bonds { obligee: obligee, index: index })
)

;; Check if bond is expired
;; @param bond-id: The ID of the bond
;; @returns: True if bond is expired
(define-read-only (is-bond-expired (bond-id uint))
  (match (map-get? bonds { bond-id: bond-id })
    bond (>= stacks-block-height (get expiry bond))
    false
  )
)

;; Get current bond nonce (total bonds created)
;; @returns: Current bond nonce
(define-read-only (get-bond-nonce)
  (var-get bond-nonce)
)
