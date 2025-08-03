;; Free Lunch Eligibility Verification Contract
;; Streamlines qualification process for students needing meal assistance

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u500))
(define-constant ERR-INVALID-INPUT (err u501))
(define-constant ERR-APPLICATION-NOT-FOUND (err u502))
(define-constant ERR-ALREADY-PROCESSED (err u503))

;; Data Variables
(define-data-var next-application-id uint u1)
(define-data-var federal-poverty-level uint u30000) ;; Annual income threshold

;; Data Maps
(define-map eligibility-applications
  { application-id: uint }
  {
    student-name: (string-ascii 100),
    student-id: (string-ascii 50),
    household-size: uint,
    annual-income: uint,
    snap-benefits: bool,
    tanf-benefits: bool,
    foster-child: bool,
    homeless: bool,
    migrant: bool,
    submitted-by: principal,
    submitted-at: uint,
    status: (string-ascii 20)
  }
)

(define-map eligibility-decisions
  { application-id: uint }
  {
    approved: bool,
    eligibility-type: (string-ascii 20), ;; "free", "reduced", "paid"
    reason: (string-ascii 200),
    valid-until: uint,
    reviewed-by: principal,
    reviewed-at: uint
  }
)

(define-map student-benefits
  { student-id: (string-ascii 50) }
  {
    benefit-type: (string-ascii 20),
    start-date: uint,
    end-date: uint,
    meals-remaining: uint,
    active: bool,
    last-updated: uint
  }
)

(define-map income-guidelines
  { household-size: uint }
  {
    free-lunch-threshold: uint,
    reduced-lunch-threshold: uint,
    updated-by: principal,
    updated-at: uint
  }
)

;; Public Functions

;; Submit eligibility application
(define-public (submit-application
  (student-name (string-ascii 100))
  (student-id (string-ascii 50))
  (household-size uint)
  (annual-income uint)
  (snap-benefits bool)
  (tanf-benefits bool)
  (foster-child bool)
  (homeless bool)
  (migrant bool))
  (let ((application-id (var-get next-application-id)))
    (asserts! (> (len student-name) u0) ERR-INVALID-INPUT)
    (asserts! (> (len student-id) u0) ERR-INVALID-INPUT)
    (asserts! (> household-size u0) ERR-INVALID-INPUT)
    (map-set eligibility-applications
      { application-id: application-id }
      {
        student-name: student-name,
        student-id: student-id,
        household-size: household-size,
        annual-income: annual-income,
        snap-benefits: snap-benefits,
        tanf-benefits: tanf-benefits,
        foster-child: foster-child,
        homeless: homeless,
        migrant: migrant,
        submitted-by: tx-sender,
        submitted-at: block-height,
        status: "pending"
      }
    )
    (var-set next-application-id (+ application-id u1))
    (ok application-id)
  )
)

;; Process eligibility application
(define-public (process-application (application-id uint))
  (let (
    (app-data (unwrap! (map-get? eligibility-applications { application-id: application-id }) ERR-APPLICATION-NOT-FOUND))
    (current-status (get status app-data))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq current-status "pending") ERR-ALREADY-PROCESSED)
    (let (
      (household-size (get household-size app-data))
      (annual-income (get annual-income app-data))
      (snap-benefits (get snap-benefits app-data))
      (tanf-benefits (get tanf-benefits app-data))
      (foster-child (get foster-child app-data))
      (homeless (get homeless app-data))
      (migrant (get migrant app-data))
      (guidelines (map-get? income-guidelines { household-size: household-size }))
    )
      (let (
        (auto-qualify (or snap-benefits (or tanf-benefits (or foster-child (or homeless migrant)))))
        (eligibility-result (if auto-qualify
          { approved: true, type: "free", reason: "Categorical eligibility" }
          (determine-income-eligibility annual-income household-size guidelines)
        ))
      )
        ;; Update application status
        (map-set eligibility-applications
          { application-id: application-id }
          (merge app-data { status: "processed" })
        )
        ;; Record decision
        (map-set eligibility-decisions
          { application-id: application-id }
          {
            approved: (get approved eligibility-result),
            eligibility-type: (get type eligibility-result),
            reason: (get reason eligibility-result),
            valid-until: (+ block-height u52560), ;; ~1 year in blocks
            reviewed-by: tx-sender,
            reviewed-at: block-height
          }
        )
        ;; Update student benefits if approved
        (if (get approved eligibility-result)
          (map-set student-benefits
            { student-id: (get student-id app-data) }
            {
              benefit-type: (get type eligibility-result),
              start-date: block-height,
              end-date: (+ block-height u52560),
              meals-remaining: u180, ;; School year worth of meals
              active: true,
              last-updated: block-height
            }
          )
          true
        )
        (ok eligibility-result)
      )
    )
  )
)

;; Update income guidelines
(define-public (update-income-guidelines
  (household-size uint)
  (free-lunch-threshold uint)
  (reduced-lunch-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> household-size u0) ERR-INVALID-INPUT)
    (asserts! (< free-lunch-threshold reduced-lunch-threshold) ERR-INVALID-INPUT)
    (map-set income-guidelines
      { household-size: household-size }
      {
        free-lunch-threshold: free-lunch-threshold,
        reduced-lunch-threshold: reduced-lunch-threshold,
        updated-by: tx-sender,
        updated-at: block-height
      }
    )
    (ok true)
  )
)

;; Use meal benefit
(define-public (use-meal-benefit (student-id (string-ascii 50)))
  (let ((benefit-data (unwrap! (map-get? student-benefits { student-id: student-id }) ERR-APPLICATION-NOT-FOUND)))
    (asserts! (get active benefit-data) ERR-NOT-AUTHORIZED)
    (asserts! (> (get meals-remaining benefit-data) u0) ERR-INVALID-INPUT)
    (asserts! (< block-height (get end-date benefit-data)) ERR-NOT-AUTHORIZED)
    (map-set student-benefits
      { student-id: student-id }
      (merge benefit-data
        {
          meals-remaining: (- (get meals-remaining benefit-data) u1),
          last-updated: block-height
        }
      )
    )
    (ok true)
  )
)

;; Private Functions

;; Determine eligibility based on income
(define-private (determine-income-eligibility
  (annual-income uint)
  (household-size uint)
  (guidelines (optional { free-lunch-threshold: uint, reduced-lunch-threshold: uint, updated-by: principal, updated-at: uint })))
  (match guidelines
    guideline-data
      (let (
        (free-threshold (get free-lunch-threshold guideline-data))
        (reduced-threshold (get reduced-lunch-threshold guideline-data))
      )
        (if (<= annual-income free-threshold)
          { approved: true, type: "free", reason: "Income qualified for free meals" }
          (if (<= annual-income reduced-threshold)
            { approved: true, type: "reduced", reason: "Income qualified for reduced-price meals" }
            { approved: false, type: "paid", reason: "Income exceeds eligibility thresholds" }
          )
        )
      )
    { approved: false, type: "paid", reason: "No income guidelines found for household size" }
  )
)

;; Read-only Functions

;; Get application details
(define-read-only (get-application (application-id uint))
  (map-get? eligibility-applications { application-id: application-id })
)

;; Get eligibility decision
(define-read-only (get-eligibility-decision (application-id uint))
  (map-get? eligibility-decisions { application-id: application-id })
)

;; Get student benefits
(define-read-only (get-student-benefits (student-id (string-ascii 50)))
  (map-get? student-benefits { student-id: student-id })
)

;; Get income guidelines
(define-read-only (get-income-guidelines (household-size uint))
  (map-get? income-guidelines { household-size: household-size })
)

;; Check if student is eligible for free/reduced meals
(define-read-only (check-meal-eligibility (student-id (string-ascii 50)))
  (match (map-get? student-benefits { student-id: student-id })
    benefit-data
      (and
        (get active benefit-data)
        (> (get meals-remaining benefit-data) u0)
        (< block-height (get end-date benefit-data))
      )
    false
  )
)

;; Get benefit type for student
(define-read-only (get-student-benefit-type (student-id (string-ascii 50)))
  (match (map-get? student-benefits { student-id: student-id })
    benefit-data (some (get benefit-type benefit-data))
    none
  )
)
