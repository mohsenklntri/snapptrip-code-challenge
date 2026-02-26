-- silver_bookings.sql
-- ============================================================
-- LAYER: Silver
-- SOURCE: bronze_bookings + bronze_booking_events
-- PURPOSE: Produce exactly ONE row per booking_id with the
--          correct final status and clean business fields.
--
-- DEDUPLICATION LOGIC:
--   - bookings_raw has multiple rows per booking (event-sourced)
--     → we pick the row with the earliest created_at for metadata
--       (user_id, hotel_id, price never change across rows)
--   - booking_events_raw is the source of truth for status
--     → we pick the LAST event by event_ts per booking
--   - If a booking has no events (data quality issue), we fall
--     back to the status column from bookings_raw
--
-- DUPLICATE EVENT HANDLING:
--   b3 has two "confirmed" events at different timestamps.
--   ROW_NUMBER picks the latest one — safe to ignore the earlier.
-- ============================================================

WITH

-- Step 1: Get one row per booking from bookings_raw
--         Use MIN(created_at) to get the original booking time.
--         price, user_id, hotel_id are the same across all rows
--         so any aggregate (MIN/MAX) gives the same result.
booking_base AS (
    SELECT
        booking_id,
        MIN(user_id)     AS user_id,
        MIN(hotel_id)    AS hotel_id,
        MIN(price)       AS price,
        MIN(created_at)  AS created_at
    FROM {{ ref('bronze_bookings') }}
    GROUP BY booking_id
),

-- Step 2: Get the LATEST event per booking from booking_events
--         ROW_NUMBER() partitioned by booking_id, ordered by event_ts DESC
--         → rn = 1 is the most recent event
latest_event AS (
    SELECT
        booking_id,
        event_type,
        event_ts,
        ROW_NUMBER() OVER (
            PARTITION BY booking_id
            ORDER BY event_ts DESC
        ) AS rn
    FROM {{ ref('bronze_booking_events') }}
),

-- Step 3: Keep only the latest event row per booking
final_event AS (
    SELECT
        booking_id,
        event_type  AS latest_event_type,
        event_ts    AS last_event_ts
    FROM latest_event
    WHERE rn = 1
),

-- Step 4: Also get the last known status from bookings_raw
--         as a fallback in case booking_events has no data
last_booking_status AS (
    SELECT
        booking_id,
        status AS fallback_status
    FROM {{ ref('bronze_bookings') }}
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY booking_id
        ORDER BY updated_at DESC
    ) = 1
)

-- Step 5: Join everything together
SELECT
    b.booking_id,
    b.user_id,
    b.hotel_id,
    b.price,
    b.created_at,

    -- Use the latest event as the source of truth for status.
    -- Fall back to bookings_raw status only if no event exists.
    COALESCE(e.latest_event_type, s.fallback_status) AS current_status,

    -- Timestamp of the last known activity on this booking
    COALESCE(e.last_event_ts, b.created_at)          AS last_updated_at,

    CURRENT_TIMESTAMP AS ingested_at

FROM booking_base        b
LEFT JOIN final_event    e ON b.booking_id = e.booking_id
LEFT JOIN last_booking_status s ON b.booking_id = s.booking_id