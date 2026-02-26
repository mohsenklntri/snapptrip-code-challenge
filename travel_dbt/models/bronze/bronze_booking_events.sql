-- bronze_booking_events.sql
-- ============================================================
-- LAYER: Bronze
-- SOURCE: seeds/booking_events_raw.csv
-- PURPOSE: Load raw booking events as-is.
--          This is an append-only event log — every state change
--          (created, confirmed, cancelled) is a separate row.
--          This table is the source of truth for booking status.
-- ============================================================

SELECT
    booking_id,
    event_type,
    CAST(event_ts AS TIMESTAMP) AS event_ts,

    -- Audit column: when was this data loaded into the warehouse
    CURRENT_TIMESTAMP           AS ingested_at

FROM {{ ref('booking_events_raw') }}