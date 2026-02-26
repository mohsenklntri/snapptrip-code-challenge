-- bronze_hotels.sql
-- ============================================================
-- LAYER: Bronze
-- SOURCE: seeds/hotels_raw.csv
-- PURPOSE: Load raw hotel dimension data as-is.
--          This is a slowly-changing dimension (SCD) — hotels
--          rarely change city or star rating.
-- ============================================================

SELECT
    hotel_id,
    city,
    CAST(star_rating AS INTEGER) AS star_rating,

    -- Audit column: when was this data loaded into the warehouse
    CURRENT_TIMESTAMP            AS ingested_at

FROM {{ ref('hotels_raw') }}