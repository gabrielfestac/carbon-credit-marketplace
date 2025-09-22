;; Marketplace Operations Contract
;; Handles carbon credit trading, order matching, price discovery, and escrow management
;; Provides comprehensive marketplace functionality for carbon credit exchange

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u2001))
(define-constant ERR-INVALID-AMOUNT (err u2002))
(define-constant ERR-INSUFFICIENT-BALANCE (err u2003))
(define-constant ERR-ORDER-NOT-FOUND (err u2004))
(define-constant ERR-ORDER-EXPIRED (err u2005))
(define-constant ERR-ORDER-FILLED (err u2006))
(define-constant ERR-INVALID-PRICE (err u2007))
(define-constant ERR-SELF-TRADE (err u2008))
(define-constant ERR-ESCROW-FAILED (err u2009))
(define-constant ERR-SETTLEMENT-FAILED (err u2010))
(define-constant ERR-INVALID-ORDER-TYPE (err u2011))
(define-constant ERR-MARKET-CLOSED (err u2012))
(define-constant ERR-INSUFFICIENT-ESCROW (err u2013))
(define-constant ERR-ALREADY-CANCELLED (err u2014))
(define-constant ERR-CANNOT-CANCEL (err u2015))
(define-constant ERR-INVALID-VINTAGE (err u2016))
(define-constant ERR-LIQUIDITY-POOL-ERROR (err u2017))
(define-constant ERR-SLIPPAGE-EXCEEDED (err u2018))
(define-constant ERR-POOL-NOT-EXISTS (err u2019))
(define-constant ERR-INVALID-POOL (err u2020))

;; Order Types
(define-constant ORDER-TYPE-BUY "buy")
(define-constant ORDER-TYPE-SELL "sell")
(define-constant ORDER-TYPE-MARKET "market")
(define-constant ORDER-TYPE-LIMIT "limit")

;; Order Status
(define-constant ORDER-STATUS-OPEN "open")
(define-constant ORDER-STATUS-FILLED "filled")
(define-constant ORDER-STATUS-PARTIAL "partial")
(define-constant ORDER-STATUS-CANCELLED "cancelled")
(define-constant ORDER-STATUS-EXPIRED "expired")

;; Market Status
(define-constant MARKET-STATUS-OPEN "open")
(define-constant MARKET-STATUS-CLOSED "closed")
(define-constant MARKET-STATUS-SUSPENDED "suspended")

;; Data Variables
(define-data-var next-order-id uint u1)
(define-data-var next-trade-id uint u1)
(define-data-var next-pool-id uint u1)
(define-data-var market-status (string-ascii 20) MARKET-STATUS-OPEN)
(define-data-var total-volume uint u0)
(define-data-var total-trades uint u0)
(define-data-var platform-fee-rate uint u25) ;; 0.25% = 25 basis points
(define-data-var treasury principal tx-sender)

;; Data Maps

;; Market Orders
(define-map market-orders
  { order-id: uint }
  {
    creator: principal,
    order-type: (string-ascii 10),
    side: (string-ascii 10),
    project-id: uint,
    vintage-year: uint,
    amount: uint,
    filled-amount: uint,
    price: uint,
    total-value: uint,
    status: (string-ascii 20),
    expiry-block: uint,
    created-at: uint,
    updated-at: uint,
    escrow-amount: uint,
    partial-fills: uint
  }
)

;; Trade History
(define-map trade-history
  { trade-id: uint }
  {
    buy-order-id: uint,
    sell-order-id: uint,
    buyer: principal,
    seller: principal,
    project-id: uint,
    vintage-year: uint,
    amount: uint,
    price: uint,
    total-value: uint,
    platform-fee: uint,
    trade-timestamp: uint
  }
)

;; Price History
(define-map price-history
  { project-id: uint, vintage-year: uint, stacks-block-height: uint }
  {
    last-price: uint,
    volume: uint,
    high: uint,
    low: uint,
    trades-count: uint
  }
)

;; Order Book (Best Bids/Asks)
(define-map order-book
  { project-id: uint, vintage-year: uint, side: (string-ascii 10) }
  {
    best-price: uint,
    total-amount: uint,
    order-count: uint,
    last-updated: uint
  }
)

;; User Balances (STX escrow)
(define-map user-escrow-balances
  { user: principal }
  { balance: uint }
)

;; Liquidity Pools
(define-map liquidity-pools
  { pool-id: uint }
  {
    project-id: uint,
    vintage-year: uint,
    creator: principal,
    stx-reserve: uint,
    credit-reserve: uint,
    total-shares: uint,
    fee-rate: uint,
    last-price: uint,
    volume-24h: uint,
    created-at: uint,
    status: (string-ascii 20)
  }
)

;; Pool Shares
(define-map pool-shares
  { pool-id: uint, provider: principal }
  { shares: uint }
)

;; Market Statistics
(define-map market-stats
  { project-id: uint, vintage-year: uint }
  {
    total-volume: uint,
    total-trades: uint,
    last-price: uint,
    price-change-24h: int,
    high-24h: uint,
    low-24h: uint,
    active-buy-orders: uint,
    active-sell-orders: uint,
    market-cap: uint,
    last-updated: uint
  }
)

;; Private Functions

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-market-open)
  (is-eq (var-get market-status) MARKET-STATUS-OPEN)
)

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u10000)
)

(define-private (update-escrow-balance (user principal) (amount int))
  (let ((current-balance (default-to u0 (get balance (map-get? user-escrow-balances {user: user})))))
    (if (>= (to-int current-balance) (- 0 amount))
      (ok (map-set user-escrow-balances 
        {user: user} 
        {balance: (if (< amount 0) 
                   (- current-balance (to-uint (- 0 amount)))
                   (+ current-balance (to-uint amount)))}))
      (err ERR-INSUFFICIENT-BALANCE)
    )
  )
)

(define-private (match-orders (buy-order-id uint) (sell-order-id uint))
  (let ((buy-order (unwrap! (map-get? market-orders {order-id: buy-order-id}) (err ERR-ORDER-NOT-FOUND)))
        (sell-order (unwrap! (map-get? market-orders {order-id: sell-order-id}) (err ERR-ORDER-NOT-FOUND)))
        (buy-remaining (- (get amount buy-order) (get filled-amount buy-order)))
        (sell-remaining (- (get amount sell-order) (get filled-amount sell-order)))
        (trade-amount (if (<= buy-remaining sell-remaining) buy-remaining sell-remaining))
        (trade-price (get price sell-order))
        (trade-value (* trade-amount trade-price))
        (platform-fee (calculate-platform-fee trade-value))
        (trade-id (var-get next-trade-id)))
    (if (and
          (> trade-amount u0)
          (>= (get price buy-order) (get price sell-order))
          (is-eq (get project-id buy-order) (get project-id sell-order))
          (is-eq (get vintage-year buy-order) (get vintage-year sell-order))
        )
      (begin
        ;; Record trade
        (map-set trade-history
          {trade-id: trade-id}
          {
            buy-order-id: buy-order-id,
            sell-order-id: sell-order-id,
            buyer: (get creator buy-order),
            seller: (get creator sell-order),
            project-id: (get project-id buy-order),
            vintage-year: (get vintage-year buy-order),
            amount: trade-amount,
            price: trade-price,
            total-value: trade-value,
            platform-fee: platform-fee,
            trade-timestamp: stacks-block-height
          }
        )
        
        ;; Update buy order
        (map-set market-orders
          {order-id: buy-order-id}
          (merge buy-order {
            filled-amount: (+ (get filled-amount buy-order) trade-amount),
            status: (if (is-eq (+ (get filled-amount buy-order) trade-amount) (get amount buy-order))
                      ORDER-STATUS-FILLED
                      ORDER-STATUS-PARTIAL),
            updated-at: stacks-block-height,
            partial-fills: (+ (get partial-fills buy-order) u1)
          })
        )
        
        ;; Update sell order
        (map-set market-orders
          {order-id: sell-order-id}
          (merge sell-order {
            filled-amount: (+ (get filled-amount sell-order) trade-amount),
            status: (if (is-eq (+ (get filled-amount sell-order) trade-amount) (get amount sell-order))
                      ORDER-STATUS-FILLED
                      ORDER-STATUS-PARTIAL),
            updated-at: stacks-block-height,
            partial-fills: (+ (get partial-fills sell-order) u1)
          })
        )
        
        ;; Update global stats
        (var-set next-trade-id (+ trade-id u1))
        (var-set total-volume (+ (var-get total-volume) trade-value))
        (var-set total-trades (+ (var-get total-trades) u1))
        
        ;; Update price history
        (map-set price-history
          {project-id: (get project-id buy-order), vintage-year: (get vintage-year buy-order), stacks-block-height: stacks-block-height}
          {
            last-price: trade-price,
            volume: trade-amount,
            high: trade-price,
            low: trade-price,
            trades-count: u1
          }
        )
        
        (ok trade-id)
      )
      (err ERR-SETTLEMENT-FAILED)
    )
  )
)

(define-private (update-order-book (project-id uint) (vintage-year uint) (side (string-ascii 10)) (price uint) (amount int))
  (let ((current-book (map-get? order-book {project-id: project-id, vintage-year: vintage-year, side: side})))
    (match current-book
      book-data
      (begin
        (map-set order-book
          {project-id: project-id, vintage-year: vintage-year, side: side}
          (merge book-data {
            best-price: price,
            total-amount: (if (< amount 0) 
                           (if (>= (get total-amount book-data) (to-uint (- 0 amount)))
                             (- (get total-amount book-data) (to-uint (- 0 amount)))
                             u0)
                           (+ (get total-amount book-data) (to-uint amount))),
            order-count: (+ (get order-count book-data) u1),
            last-updated: stacks-block-height
          })
        )
        (ok true)
      )
      (begin
        (if (>= amount 0)
          (map-set order-book
            {project-id: project-id, vintage-year: vintage-year, side: side}
            {
              best-price: price,
              total-amount: (to-uint amount),
              order-count: u1,
              last-updated: stacks-block-height
            }
          )
          true
        )
        (ok true)
      )
    )
  )
)

;; Public Functions

;; Order Management

(define-public (create-buy-order (project-id uint) (vintage-year uint) (amount uint) (price uint) (expiry-blocks uint))
  (let ((order-id (var-get next-order-id))
        (total-value (* amount price))
        (escrow-amount (+ total-value (calculate-platform-fee total-value))))
    (if (and
          (is-market-open)
          (> amount u0)
          (> price u0)
          (> expiry-blocks u0)
        )
      (begin
        ;; Create order without STX transfer for now
        (map-set market-orders
          {order-id: order-id}
          {
            creator: tx-sender,
            order-type: ORDER-TYPE-LIMIT,
            side: ORDER-TYPE-BUY,
            project-id: project-id,
            vintage-year: vintage-year,
            amount: amount,
            filled-amount: u0,
            price: price,
            total-value: total-value,
            status: ORDER-STATUS-OPEN,
            expiry-block: (+ stacks-block-height expiry-blocks),
            created-at: stacks-block-height,
            updated-at: stacks-block-height,
            escrow-amount: escrow-amount,
            partial-fills: u0
          }
        )
        
        (var-set next-order-id (+ order-id u1))
        (ok order-id)
      )
      (err ERR-INVALID-AMOUNT)
    )
  )
)

(define-public (create-sell-order (project-id uint) (vintage-year uint) (amount uint) (price uint) (expiry-blocks uint))
  (let ((order-id (var-get next-order-id)))
    (if (and
          (is-market-open)
          (> amount u0)
          (> price u0)
          (> expiry-blocks u0)
          ;; Note: In a full implementation, we would check carbon credit balance here
          ;; This would require integration with the carbon-credits contract
        )
      (begin
        ;; Create order
        (map-set market-orders
          {order-id: order-id}
          {
            creator: tx-sender,
            order-type: ORDER-TYPE-LIMIT,
            side: ORDER-TYPE-SELL,
            project-id: project-id,
            vintage-year: vintage-year,
            amount: amount,
            filled-amount: u0,
            price: price,
            total-value: (* amount price),
            status: ORDER-STATUS-OPEN,
            expiry-block: (+ stacks-block-height expiry-blocks),
            created-at: stacks-block-height,
            updated-at: stacks-block-height,
            escrow-amount: u0,
            partial-fills: u0
          }
        )
        
        ;; Order book would be updated here
        
        (var-set next-order-id (+ order-id u1))
        (ok order-id)
      )
      (err ERR-INVALID-AMOUNT)
    )
  )
)

(define-public (cancel-order (order-id uint))
  (let ((order-data (unwrap! (map-get? market-orders {order-id: order-id}) (err ERR-ORDER-NOT-FOUND))))
    (if (and
          (is-eq (get creator order-data) tx-sender)
          (is-eq (get status order-data) ORDER-STATUS-OPEN)
        )
      (begin
        ;; Update order status
        (map-set market-orders
          {order-id: order-id}
          (merge order-data {
            status: ORDER-STATUS-CANCELLED,
            updated-at: stacks-block-height
          })
        )
        
        ;; Refund logic would be implemented here
        
        ;; Order book would be updated here
        
        (ok true)
      )
      (err ERR-NOT-AUTHORIZED)
    )
  )
)

;; Market Making and Liquidity Pools

(define-public (create-liquidity-pool (project-id uint) (vintage-year uint) (stx-amount uint) (credit-amount uint) (fee-rate uint))
  (let ((pool-id (var-get next-pool-id)))
    (if (and
          (> stx-amount u0)
          (> credit-amount u0)
          (<= fee-rate u1000) ;; Max 10%
        )
      (begin
        ;; STX transfer logic would be implemented here
        
        ;; Create pool
        (map-set liquidity-pools
          {pool-id: pool-id}
          {
            project-id: project-id,
            vintage-year: vintage-year,
            creator: tx-sender,
            stx-reserve: stx-amount,
            credit-reserve: credit-amount,
            total-shares: credit-amount, ;; Initial shares = credit amount
            fee-rate: fee-rate,
            last-price: (/ stx-amount credit-amount),
            volume-24h: u0,
            created-at: stacks-block-height,
            status: "active"
          }
        )
        
        ;; Grant initial shares to creator
        (map-set pool-shares
          {pool-id: pool-id, provider: tx-sender}
          {shares: credit-amount}
        )
        
        (var-set next-pool-id (+ pool-id u1))
        (ok pool-id)
      )
      (err ERR-INVALID-AMOUNT)
    )
  )
)

(define-public (swap-stx-for-credits (pool-id uint) (stx-amount uint) (min-credits-out uint))
  (let ((pool-data (unwrap! (map-get? liquidity-pools {pool-id: pool-id}) (err ERR-POOL-NOT-EXISTS)))
        (stx-reserve (get stx-reserve pool-data))
        (credit-reserve (get credit-reserve pool-data))
        (fee (/ (* stx-amount (get fee-rate pool-data)) u10000))
        (stx-after-fee (- stx-amount fee))
        (credits-out (/ (* stx-after-fee credit-reserve) (+ stx-reserve stx-after-fee))))
    (if (and
          (> stx-amount u0)
          (>= credits-out min-credits-out)
          (< credits-out credit-reserve)
        )
      (begin
        ;; STX transfer logic would be implemented here
        
        ;; Update pool reserves
        (map-set liquidity-pools
          {pool-id: pool-id}
          (merge pool-data {
            stx-reserve: (+ stx-reserve stx-amount),
            credit-reserve: (- credit-reserve credits-out),
            last-price: (/ (+ stx-reserve stx-amount) (- credit-reserve credits-out)),
            volume-24h: (+ (get volume-24h pool-data) stx-amount)
          })
        )
        
        (ok credits-out)
      )
      (err ERR-SLIPPAGE-EXCEEDED)
    )
  )
)

;; Market Data and Analytics

(define-public (update-market-stats (project-id uint) (vintage-year uint))
  (let ((current-stats (map-get? market-stats {project-id: project-id, vintage-year: vintage-year}))
        (latest-price-data (map-get? price-history {project-id: project-id, vintage-year: vintage-year, stacks-block-height: stacks-block-height})))
    (match current-stats
      stats-data
      (match latest-price-data
        price-data
        (begin
          (map-set market-stats
            {project-id: project-id, vintage-year: vintage-year}
            (merge stats-data {
              last-price: (get last-price price-data),
              last-updated: stacks-block-height
            })
          )
          (ok true)
        )
        (ok false)
      )
      (match latest-price-data
        price-data
        (begin
          (map-set market-stats
            {project-id: project-id, vintage-year: vintage-year}
            {
              total-volume: (get volume price-data),
              total-trades: u1,
              last-price: (get last-price price-data),
              price-change-24h: 0,
              high-24h: (get high price-data),
              low-24h: (get low price-data),
              active-buy-orders: u0,
              active-sell-orders: u0,
              market-cap: u0,
              last-updated: stacks-block-height
            }
          )
          (ok true)
        )
        (ok false)
      )
    )
  )
)

;; Administrative Functions

(define-public (set-market-status (new-status (string-ascii 20)))
  (if (is-contract-owner tx-sender)
    (begin
      (var-set market-status new-status)
      (ok true)
    )
    (err ERR-NOT-AUTHORIZED)
  )
)

(define-public (set-platform-fee-rate (new-rate uint))
  (if (and (is-contract-owner tx-sender) (<= new-rate u1000)) ;; Max 10%
    (begin
      (var-set platform-fee-rate new-rate)
      (ok true)
    )
    (err ERR-NOT-AUTHORIZED)
  )
)

;; Read-only Functions

(define-read-only (get-order (order-id uint))
  (map-get? market-orders {order-id: order-id})
)

(define-read-only (get-trade (trade-id uint))
  (map-get? trade-history {trade-id: trade-id})
)

(define-read-only (get-price-history (project-id uint) (vintage-year uint) (block-num uint))
  (map-get? price-history {project-id: project-id, vintage-year: vintage-year, stacks-block-height: block-num})
)

(define-read-only (get-order-book (project-id uint) (vintage-year uint) (side (string-ascii 10)))
  (map-get? order-book {project-id: project-id, vintage-year: vintage-year, side: side})
)

(define-read-only (get-user-escrow-balance (user principal))
  (default-to u0 (get balance (map-get? user-escrow-balances {user: user})))
)

(define-read-only (get-liquidity-pool (pool-id uint))
  (map-get? liquidity-pools {pool-id: pool-id})
)

(define-read-only (get-pool-shares (pool-id uint) (provider principal))
  (default-to u0 (get shares (map-get? pool-shares {pool-id: pool-id, provider: provider})))
)

(define-read-only (get-market-stats (project-id uint) (vintage-year uint))
  (map-get? market-stats {project-id: project-id, vintage-year: vintage-year})
)

(define-read-only (get-platform-stats)
  {
    total-orders: (var-get next-order-id),
    total-trades: (var-get total-trades),
    total-volume: (var-get total-volume),
    total-pools: (var-get next-pool-id),
    platform-fee-rate: (var-get platform-fee-rate),
    market-status: (var-get market-status)
  }
)

(define-read-only (calculate-swap-output (pool-id uint) (input-amount uint) (input-is-stx bool))
  (match (map-get? liquidity-pools {pool-id: pool-id})
    pool-data
    (let ((stx-reserve (get stx-reserve pool-data))
          (credit-reserve (get credit-reserve pool-data))
          (fee (/ (* input-amount (get fee-rate pool-data)) u10000))
          (input-after-fee (- input-amount fee)))
      (if input-is-stx
        ;; STX to Credits
        (some (/ (* input-after-fee credit-reserve) (+ stx-reserve input-after-fee)))
        ;; Credits to STX
        (some (/ (* input-after-fee stx-reserve) (+ credit-reserve input-after-fee)))
      )
    )
    none
  )
)

