;; Simple Event Tickets - Ticket Validator Contract
;; Validates ticket authenticity and prevents double-usage
;; Handles entry logging, access control, and validation analytics

;; Error codes
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-TICKET-NOT-FOUND (err u201))
(define-constant ERR-TICKET-ALREADY-USED (err u202))
(define-constant ERR-TICKET-INVALID (err u203))
(define-constant ERR-EVENT-NOT-FOUND (err u204))
(define-constant ERR-VALIDATION-EXPIRED (err u205))
(define-constant ERR-INVALID-VALIDATOR (err u206))
(define-constant ERR-ACCESS-DENIED (err u207))
(define-constant ERR-INVALID-INPUT (err u208))
(define-constant ERR-EVENT-NOT-STARTED (err u209))
(define-constant ERR-EVENT-ENDED (err u210))

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var validation-window uint u3600) ;; 1 hour validation window
(define-data-var next-validation-id uint u1)
(define-data-var total-validations uint u0)

;; Ticket validation status tracking
(define-map ticket-usage
    { ticket-id: uint }
    {
        is-used: bool,
        used-at: uint,
        validated-by: principal,
        validation-id: uint,
        entry-location: (string-ascii 64)
    }
)

;; Event validation permissions
(define-map event-validators
    { event-id: uint, validator: principal }
    {
        authorized: bool,
        permissions: (string-ascii 32),
        added-at: uint,
        added-by: principal
    }
)

;; Validation log entries
(define-map validation-logs
    { validation-id: uint }
    {
        ticket-id: uint,
        event-id: uint,
        validator: principal,
        timestamp: uint,
        status: (string-ascii 16),
        location: (string-ascii 64),
        notes: (string-ascii 128)
    }
)

;; Event validation statistics
(define-map event-stats
    { event-id: uint }
    {
        total-validations: uint,
        successful-entries: uint,
        failed-attempts: uint,
        unique-validators: uint,
        peak-entry-time: uint
    }
)

;; Validator performance tracking
(define-map validator-stats
    { validator: principal }
    {
        total-validations: uint,
        events-managed: uint,
        last-activity: uint,
        accuracy-score: uint
    }
)

;; Real-time entry tracking for events
(define-map event-entries
    { event-id: uint, hour: uint }
    { entry-count: uint }
)

;; Fraud detection tracking
(define-map suspicious-activity
    { ticket-id: uint }
    {
        attempt-count: uint,
        last-attempt: uint,
        flagged: bool,
        flag-reason: (string-ascii 64)
    }
)

;; Public Functions

;; Validate a ticket and mark as used
(define-public (validate-ticket 
    (ticket-id uint)
    (event-id uint)
    (location (string-ascii 64))
    (notes (string-ascii 128)))
    (let (
        (validation-id (var-get next-validation-id))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (existing-usage (map-get? ticket-usage { ticket-id: ticket-id }))
    )
        ;; Check if validator is authorized for this event
        (asserts! (is-authorized-validator tx-sender event-id) ERR-UNAUTHORIZED)
        
        ;; Check if ticket exists and get its details
        (asserts! (is-some existing-usage) ERR-TICKET-NOT-FOUND)
        
        ;; Check if ticket is already used
        (match existing-usage
            usage-data (asserts! (not (get is-used usage-data)) ERR-TICKET-ALREADY-USED)
            (begin
                ;; First time validation - initialize usage tracking
                (asserts! (is-valid-ticket-for-event ticket-id event-id) ERR-TICKET-INVALID)
            )
        )
        
        ;; Perform additional fraud checks
        (try! (check-for-fraud ticket-id current-time))
        
        ;; Mark ticket as used
        (map-set ticket-usage
            { ticket-id: ticket-id }
            {
                is-used: true,
                used-at: current-time,
                validated-by: tx-sender,
                validation-id: validation-id,
                entry-location: location
            }
        )
        
        ;; Log the validation
        (map-set validation-logs
            { validation-id: validation-id }
            {
                ticket-id: ticket-id,
                event-id: event-id,
                validator: tx-sender,
                timestamp: current-time,
                status: "success",
                location: location,
                notes: notes
            }
        )
        
        ;; Update statistics
        (update-event-statistics event-id true current-time)
        (update-validator-statistics tx-sender)
        (update-entry-tracking event-id current-time)
        
        ;; Increment counters
        (var-set next-validation-id (+ validation-id u1))
        (var-set total-validations (+ (var-get total-validations) u1))
        
        (ok validation-id)
    )
)

;; Check ticket validity without marking as used
(define-public (check-ticket-validity (ticket-id uint) (event-id uint))
    (let (
        (usage-data (map-get? ticket-usage { ticket-id: ticket-id }))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        ;; Check if validator is authorized
        (asserts! (is-authorized-validator tx-sender event-id) ERR-UNAUTHORIZED)
        
        ;; Check if ticket exists and is valid for event
        (asserts! (is-valid-ticket-for-event ticket-id event-id) ERR-TICKET-INVALID)
        
        ;; Check usage status and return consistent response type
        (match usage-data
            usage (if (get is-used usage)
                     ERR-TICKET-ALREADY-USED
                     (ok { status: "valid", ticket-id: ticket-id, event-id: event-id }))
            (ok { status: "valid", ticket-id: ticket-id, event-id: event-id })
        )
    )
)

;; Add validator for an event
(define-public (add-event-validator 
    (event-id uint)
    (validator principal)
    (permissions (string-ascii 32)))
    (let (
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        ;; Only contract owner or event organizer can add validators
        (asserts! (or (is-eq tx-sender (var-get contract-owner))
                     (is-event-organizer tx-sender event-id)) ERR-UNAUTHORIZED)
        
        ;; Add validator permissions
        (map-set event-validators
            { event-id: event-id, validator: validator }
            {
                authorized: true,
                permissions: permissions,
                added-at: current-time,
                added-by: tx-sender
            }
        )
        
        (ok true)
    )
)

;; Remove validator access
(define-public (remove-event-validator (event-id uint) (validator principal))
    (begin
        (asserts! (or (is-eq tx-sender (var-get contract-owner))
                     (is-event-organizer tx-sender event-id)) ERR-UNAUTHORIZED)
        
        (map-delete event-validators { event-id: event-id, validator: validator })
        (ok true)
    )
)

;; Log a failed validation attempt
(define-public (log-failed-validation 
    (ticket-id uint)
    (event-id uint)
    (reason (string-ascii 64))
    (location (string-ascii 64)))
    (let (
        (validation-id (var-get next-validation-id))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        ;; Only authorized validators can log failures
        (asserts! (is-authorized-validator tx-sender event-id) ERR-UNAUTHORIZED)
        
        ;; Log the failed attempt
        (map-set validation-logs
            { validation-id: validation-id }
            {
                ticket-id: ticket-id,
                event-id: event-id,
                validator: tx-sender,
                timestamp: current-time,
                status: "failed",
                location: location,
                notes: reason
            }
        )
        
        ;; Update statistics for failed attempt
        (update-event-statistics event-id false current-time)
        
        ;; Track suspicious activity
        (track-suspicious-activity ticket-id current-time reason)
        
        (var-set next-validation-id (+ validation-id u1))
        (ok validation-id)
    )
)

;; Batch validation for multiple tickets
(define-public (batch-validate-tickets 
    (tickets (list 10 { ticket-id: uint, event-id: uint }))
    (location (string-ascii 64)))
    (let (
        (results (map validate-single-ticket tickets))
    )
        (ok results)
    )
)

;; Read-only functions

(define-read-only (get-ticket-usage (ticket-id uint))
    (map-get? ticket-usage { ticket-id: ticket-id })
)

(define-read-only (is-ticket-used (ticket-id uint))
    (match (map-get? ticket-usage { ticket-id: ticket-id })
        usage-data (get is-used usage-data)
        false
    )
)

(define-read-only (get-validation-log (validation-id uint))
    (map-get? validation-logs { validation-id: validation-id })
)

(define-read-only (get-event-validation-stats (event-id uint))
    (map-get? event-stats { event-id: event-id })
)

(define-read-only (get-validator-stats (validator principal))
    (map-get? validator-stats { validator: validator })
)

(define-read-only (is-authorized-validator (validator principal) (event-id uint))
    (match (map-get? event-validators { event-id: event-id, validator: validator })
        permissions (get authorized permissions)
        false
    )
)

(define-read-only (get-event-entry-count (event-id uint) (hour uint))
    (default-to u0 (get entry-count (map-get? event-entries { event-id: event-id, hour: hour })))
)

(define-read-only (get-suspicious-activity (ticket-id uint))
    (map-get? suspicious-activity { ticket-id: ticket-id })
)

(define-read-only (get-contract-stats)
    {
        total-validations: (var-get total-validations),
        next-validation-id: (var-get next-validation-id),
        validation-window: (var-get validation-window),
        contract-owner: (var-get contract-owner)
    }
)

;; Private functions

(define-private (is-valid-ticket-for-event (ticket-id uint) (event-id uint))
    ;; This would typically check against the ticket-issuer contract
    ;; For this implementation, we'll assume tickets exist if they have usage tracking
    true
)

(define-private (is-event-organizer (user principal) (event-id uint))
    ;; This would check against the ticket-issuer contract
    ;; Simplified implementation
    (is-eq user (var-get contract-owner))
)

(define-private (check-for-fraud (ticket-id uint) (current-time uint))
    (let (
        (suspicious-data (map-get? suspicious-activity { ticket-id: ticket-id }))
    )
        (match suspicious-data
            data (if (and (get flagged data) 
                         (< (- current-time (get last-attempt data)) u300)) ;; 5 minutes
                    ERR-ACCESS-DENIED
                    (ok true))
            (ok true)
        )
    )
)

(define-private (update-event-statistics (event-id uint) (success bool) (timestamp uint))
    (let (
        (current-stats (default-to 
            { total-validations: u0, successful-entries: u0, failed-attempts: u0, unique-validators: u0, peak-entry-time: u0 }
            (map-get? event-stats { event-id: event-id })))
    )
        (map-set event-stats
            { event-id: event-id }
            {
                total-validations: (+ (get total-validations current-stats) u1),
                successful-entries: (if success 
                                   (+ (get successful-entries current-stats) u1)
                                   (get successful-entries current-stats)),
                failed-attempts: (if success 
                                (get failed-attempts current-stats)
                                (+ (get failed-attempts current-stats) u1)),
                unique-validators: (get unique-validators current-stats),
                peak-entry-time: timestamp
            }
        )
    )
)

(define-private (update-validator-statistics (validator principal))
    (let (
        (current-stats (default-to 
            { total-validations: u0, events-managed: u0, last-activity: u0, accuracy-score: u100 }
            (map-get? validator-stats { validator: validator })))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (map-set validator-stats
            { validator: validator }
            {
                total-validations: (+ (get total-validations current-stats) u1),
                events-managed: (get events-managed current-stats),
                last-activity: current-time,
                accuracy-score: (get accuracy-score current-stats)
            }
        )
    )
)

(define-private (update-entry-tracking (event-id uint) (timestamp uint))
    (let (
        (hour (/ timestamp u3600)) ;; Convert to hours
        (current-count (get-event-entry-count event-id hour))
    )
        (map-set event-entries
            { event-id: event-id, hour: hour }
            { entry-count: (+ current-count u1) }
        )
    )
)

(define-private (track-suspicious-activity (ticket-id uint) (timestamp uint) (reason (string-ascii 64)))
    (let (
        (current-activity (default-to 
            { attempt-count: u0, last-attempt: u0, flagged: false, flag-reason: "" }
            (map-get? suspicious-activity { ticket-id: ticket-id })))
        (new-attempt-count (+ (get attempt-count current-activity) u1))
    )
        (map-set suspicious-activity
            { ticket-id: ticket-id }
            {
                attempt-count: new-attempt-count,
                last-attempt: timestamp,
                flagged: (>= new-attempt-count u3),
                flag-reason: reason
            }
        )
    )
)

(define-private (validate-single-ticket (ticket-data { ticket-id: uint, event-id: uint }))
    (validate-ticket 
        (get ticket-id ticket-data)
        (get event-id ticket-data)
        "batch-validation"
        "automated-batch-process"
    )
)
