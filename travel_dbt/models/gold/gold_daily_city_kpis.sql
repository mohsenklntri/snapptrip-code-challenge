-- gold_daily_city_kpis.sql
-- ============================================================
-- LAYER: Gold
-- SOURCE: silver_bookings + bronze_hotels
-- PURPOSE: Daily KPIs broken down by city.
--          Answers business questions like:
--            - How many bookings did each city get per day?
--            - What is the cancellation rate per city?
--            - How much revenue did we confirm per city?
--
-- DATE BASIS: booking's created_at date
--   → We use the day the booking was MADE (not last updated),
--     so we can track "how many bookings did we get on day X"
--
-- REVENUE RULE: Only count price for CONFIRMED bookings.
--   Cancelled/pending bookings are not realized revenue.
-- ============================================================

SELECT
    -- Truncate timestamp to date for daily aggregation
    CAST(s.created_at AS DATE)                              AS booking_date,
    h.city,
    h.star_rating,

    -- Volume metrics
    COUNT(*)                                                AS total_bookings,

    COUNT(*) FILTER (WHERE s.current_status = 'confirmed') AS confirmed_bookings,
    COUNT(*) FILTER (WHERE s.current_status = 'cancelled') AS cancelled_bookings,
    COUNT(*) FILTER (WHERE s.current_status = 'created')   AS pending_bookings,

    -- Cancellation rate: what % of bookings ended up cancelled?
    -- dbt/DuckDB lets you write this cleanly with FILTER and NULLIF to avoid division by zero
    ROUND(
        COUNT(*) FILTER (WHERE s.current_status = 'cancelled') * 100.0
        / NULLIF(COUNT(*), 0),   -- NULLIF prevents division-by-zero
        2
    )                                                       AS cancellation_rate_pct,

    -- Revenue: only confirmed bookings count as realized revenue
    COALESCE(
        SUM(s.price) FILTER (WHERE s.current_status = 'confirmed'),
        0
    )                                                       AS confirmed_revenue,

    -- Average price across ALL bookings (regardless of status)
    ROUND(AVG(s.price), 2)                                  AS avg_booking_price

FROM {{ ref('silver_bookings') }}   s
LEFT JOIN {{ ref('bronze_hotels') }} h ON s.hotel_id = h.hotel_id

GROUP BY
    CAST(s.created_at AS DATE),
    h.city,
    h.star_rating

ORDER BY
    booking_date ASC,
    city ASC