-- bronze_bookings.sql
-- ============================================================
-- LAYER: Bronze
-- SOURCE: seeds/bookings_raw.csv
-- PURPOSE: Load raw booking records as-is, just add ingested_at
--          for audit trail. No business logic here.
-- NOTE: bookings_raw is event-sourced → multiple rows per booking_id
--       (one row per status change). Silver layer will deduplicate.
-- ============================================================

SELECT
    booking_id,
    user_id,
    hotel_id,
    status,
    CAST(price AS DOUBLE)       AS price,
    CAST(created_at AS TIMESTAMP) AS created_at,
    CAST(updated_at AS TIMESTAMP) AS updated_at,

    -- Audit column: when was this data loaded into the warehouse
    CURRENT_TIMESTAMP           AS ingested_at

FROM {{ ref('bookings_raw') }}