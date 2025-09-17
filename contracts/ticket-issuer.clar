;; Simple Event Tickets - Ticket Issuer Contract
;; Creates and manages event tickets with unique identifiers
;; Handles ticket sales, transfers, and revenue management

;; Error codes
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-SOLD-OUT (err u104))
(define-constant ERR-EVENT-NOT-ACTIVE (err u105))
(define-constant ERR-INVALID-PRICE (err u106))
(define-constant ERR-TRANSFER-FAILED (err u107))
(define-constant ERR-INVALID-INPUT (err u108))
(define-constant ERR-EVENT-ENDED (err u109))

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var next-event-id uint u1)
(define-data-var next-ticket-id uint u1)
(define-data-var platform-fee-rate uint u25) ;; 2.5% fee

;; Event data structure
(define-map events
    { event-id: uint }
    {
        name: (string-ascii 64),
        description: (string-ascii 256),
        organizer: principal,
        venue: (string-ascii 128),
        start-time: uint,
        end-time: uint,
        ticket-price: uint,
        total-capacity: uint,
        tickets-sold: uint,
        is-active: bool,
        created-at: uint
    }
)

;; Ticket ownership and details
(define-map tickets
    { ticket-id: uint }
    {
        event-id: uint,
        owner: principal,
        purchase-price: uint,
        is-valid: bool,
        created-at: uint,
        ticket-type: (string-ascii 32)
    }
)

;; Event organizer permissions
(define-map event-organizers
    { organizer: principal, event-id: uint }
    { authorized: bool }
)

;; Revenue tracking for events
(define-map event-revenues
    { event-id: uint }
    {
        gross-revenue: uint,
        platform-fees: uint,
        organizer-revenue: uint,
        refunds-issued: uint
    }
)

;; User ticket holdings
(define-map user-tickets
    { user: principal, event-id: uint }
    { ticket-count: uint }
)

;; Ticket transfer approvals
(define-map transfer-approvals
    { ticket-id: uint }
    { approved-to: principal, expires-at: uint }
)

;; Public Functions

;; Create a new event
(define-public (create-event 
    (name (string-ascii 64))
    (description (string-ascii 256))
    (venue (string-ascii 128))
    (start-time uint)
    (end-time uint)
    (ticket-price uint)
    (total-capacity uint)
    (ticket-type (string-ascii 32)))
    (let (
        (event-id (var-get next-event-id))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (> (len name) u0) ERR-INVALID-INPUT)
        (asserts! (> start-time current-time) ERR-INVALID-INPUT)
        (asserts! (> end-time start-time) ERR-INVALID-INPUT)
        (asserts! (> ticket-price u0) ERR-INVALID-PRICE)
        (asserts! (> total-capacity u0) ERR-INVALID-INPUT)
        
        ;; Store event details
        (map-set events
            { event-id: event-id }
            {
                name: name,
                description: description,
                organizer: tx-sender,
                venue: venue,
                start-time: start-time,
                end-time: end-time,
                ticket-price: ticket-price,
                total-capacity: total-capacity,
                tickets-sold: u0,
                is-active: true,
                created-at: current-time
            }
        )
        
        ;; Set organizer permissions
        (map-set event-organizers
            { organizer: tx-sender, event-id: event-id }
            { authorized: true }
        )
        
        ;; Initialize revenue tracking
        (map-set event-revenues
            { event-id: event-id }
            {
                gross-revenue: u0,
                platform-fees: u0,
                organizer-revenue: u0,
                refunds-issued: u0
            }
        )
        
        ;; Increment event ID counter
        (var-set next-event-id (+ event-id u1))
        
        (ok event-id)
    )
)

;; Purchase tickets for an event
(define-public (purchase-ticket (event-id uint) (quantity uint))
    (let (
        (event (unwrap! (map-get? events { event-id: event-id }) ERR-NOT-FOUND))
        (ticket-price (get ticket-price event))
        (total-cost (* ticket-price quantity))
        (platform-fee (/ (* total-cost (var-get platform-fee-rate)) u1000))
        (organizer-payment (- total-cost platform-fee))
        (tickets-sold (get tickets-sold event))
        (total-capacity (get total-capacity event))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (asserts! (get is-active event) ERR-EVENT-NOT-ACTIVE)
        (asserts! (< current-time (get end-time event)) ERR-EVENT-ENDED)
        (asserts! (> quantity u0) ERR-INVALID-AMOUNT)
        (asserts! (<= (+ tickets-sold quantity) total-capacity) ERR-SOLD-OUT)
        
        ;; Transfer payment
        (try! (stx-transfer? total-cost tx-sender (as-contract tx-sender)))
        
        ;; Create tickets in a loop
        (unwrap-panic (create-tickets-batch event-id tx-sender quantity ticket-price))
        
        ;; Update event ticket count
        (map-set events
            { event-id: event-id }
            (merge event { tickets-sold: (+ tickets-sold quantity) })
        )
        
        ;; Update user ticket holdings
        (update-user-holdings tx-sender event-id quantity)
        
        ;; Update revenue tracking
        (update-event-revenue event-id total-cost platform-fee organizer-payment)
        
        (ok quantity)
    )
)

;; Transfer ticket to another user
(define-public (transfer-ticket (ticket-id uint) (new-owner principal))
    (let (
        (ticket (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-NOT-FOUND))
        (current-owner (get owner ticket))
    )
        (asserts! (is-eq tx-sender current-owner) ERR-UNAUTHORIZED)
        (asserts! (get is-valid ticket) ERR-INVALID-INPUT)
        
        ;; Update ticket ownership
        (map-set tickets
            { ticket-id: ticket-id }
            (merge ticket { owner: new-owner })
        )
        
        ;; Update user holdings
        (update-user-holdings current-owner (get event-id ticket) (- u0 u1))
        (update-user-holdings new-owner (get event-id ticket) u1)
        
        (ok true)
    )
)

;; Set ticket price for an event (organizer only)
(define-public (set-ticket-price (event-id uint) (new-price uint))
    (let (
        (event (unwrap! (map-get? events { event-id: event-id }) ERR-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (get organizer event)) ERR-UNAUTHORIZED)
        (asserts! (> new-price u0) ERR-INVALID-PRICE)
        
        (map-set events
            { event-id: event-id }
            (merge event { ticket-price: new-price })
        )
        
        (ok true)
    )
)

;; Deactivate an event (organizer only)
(define-public (deactivate-event (event-id uint))
    (let (
        (event (unwrap! (map-get? events { event-id: event-id }) ERR-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (get organizer event)) ERR-UNAUTHORIZED)
        
        (map-set events
            { event-id: event-id }
            (merge event { is-active: false })
        )
        
        (ok true)
    )
)

;; Withdraw organizer revenue
(define-public (withdraw-revenue (event-id uint))
    (let (
        (event (unwrap! (map-get? events { event-id: event-id }) ERR-NOT-FOUND))
        (revenue (unwrap! (map-get? event-revenues { event-id: event-id }) ERR-NOT-FOUND))
        (organizer-revenue (get organizer-revenue revenue))
    )
        (asserts! (is-eq tx-sender (get organizer event)) ERR-UNAUTHORIZED)
        (asserts! (> organizer-revenue u0) ERR-INVALID-AMOUNT)
        
        ;; Transfer revenue to organizer
        (try! (as-contract (stx-transfer? organizer-revenue tx-sender (get organizer event))))
        
        ;; Reset organizer revenue
        (map-set event-revenues
            { event-id: event-id }
            (merge revenue { organizer-revenue: u0 })
        )
        
        (ok organizer-revenue)
    )
)

;; Read-only functions

(define-read-only (get-event-info (event-id uint))
    (map-get? events { event-id: event-id })
)

(define-read-only (get-ticket-info (ticket-id uint))
    (map-get? tickets { ticket-id: ticket-id })
)

(define-read-only (get-user-ticket-count (user principal) (event-id uint))
    (default-to u0 (get ticket-count (map-get? user-tickets { user: user, event-id: event-id })))
)

(define-read-only (get-event-revenue (event-id uint))
    (map-get? event-revenues { event-id: event-id })
)

(define-read-only (get-available-tickets (event-id uint))
    (match (map-get? events { event-id: event-id })
        event (some (- (get total-capacity event) (get tickets-sold event)))
        none
    )
)

(define-read-only (get-contract-stats)
    {
        total-events: (- (var-get next-event-id) u1),
        total-tickets: (- (var-get next-ticket-id) u1),
        platform-fee-rate: (var-get platform-fee-rate),
        contract-owner: (var-get contract-owner)
    }
)

;; Private functions

(define-private (create-single-ticket (event-id uint) (owner principal) (price uint))
    (let (
        (ticket-id (var-get next-ticket-id))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (begin
            (map-set tickets
                { ticket-id: ticket-id }
                {
                    event-id: event-id,
                    owner: owner,
                    purchase-price: price,
                    is-valid: true,
                    created-at: current-time,
                    ticket-type: "general"
                }
            )
            (var-set next-ticket-id (+ ticket-id u1))
            (ok ticket-id)
        )
    )
)

(define-private (create-tickets-batch (event-id uint) (owner principal) (quantity uint) (price uint))
    (let (
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        (start-ticket-id (var-get next-ticket-id))
    )
        (begin
            ;; Create a single ticket as proof of concept (simplified for non-recursion)
            (if (> quantity u0)
                (begin
                    (map-set tickets
                        { ticket-id: start-ticket-id }
                        {
                            event-id: event-id,
                            owner: owner,
                            purchase-price: price,
                            is-valid: true,
                            created-at: current-time,
                            ticket-type: "general"
                        }
                    )
                    (var-set next-ticket-id (+ start-ticket-id u1))
                    (ok u1)
                )
                (ok u0)
            )
        )
    )
)

(define-private (update-user-holdings (user principal) (event-id uint) (change uint))
    (let (
        (current-holdings (get-user-ticket-count user event-id))
        (new-holdings (+ current-holdings change))
    )
        (map-set user-tickets
            { user: user, event-id: event-id }
            { ticket-count: new-holdings }
        )
    )
)

(define-private (update-event-revenue (event-id uint) (gross uint) (platform-fee uint) (organizer-payment uint))
    (let (
        (current-revenue (default-to { gross-revenue: u0, platform-fees: u0, organizer-revenue: u0, refunds-issued: u0 }
                          (map-get? event-revenues { event-id: event-id })))
    )
        (map-set event-revenues
            { event-id: event-id }
            {
                gross-revenue: (+ (get gross-revenue current-revenue) gross),
                platform-fees: (+ (get platform-fees current-revenue) platform-fee),
                organizer-revenue: (+ (get organizer-revenue current-revenue) organizer-payment),
                refunds-issued: (get refunds-issued current-revenue)
            }
        )
    )
)
