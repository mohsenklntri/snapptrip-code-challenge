# travel_dbt — Hotel Booking Analytics Pipeline

A dbt + DuckDB pipeline that transforms raw hotel booking data into
analytics-ready KPIs using a Bronze → Silver → Gold medallion architecture.

---

## Project Structure

```
travel_dbt/
├── dbt_project.yml
├── seeds/
│   ├── bookings_raw.csv          # Raw booking records (event-sourced, multi-row per booking)
│   ├── booking_events_raw.csv    # Append-only event log (source of truth for status)
│   └── hotels_raw.csv            # Hotel dimension (city, star rating)
└── models/
    ├── bronze/
    │   ├── bronze_bookings.sql
    │   ├── bronze_booking_events.sql
    │   ├── bronze_hotels.sql
    │   └── schema.yml            # Tests & documentation for bronze models
    ├── silver/
    │   ├── silver_bookings.sql
    │   └── schema.yml            # Tests & documentation for silver model
    └── gold/
        ├── gold_daily_city_kpis.sql
        └── schema.yml            # Tests & documentation for gold model
```

---

## Assumptions

- **`booking_events_raw` is the source of truth for status.**
  It is an append-only event log that cannot be overwritten, making it more
  reliable than `bookings_raw` which is mutable (CDC-style updates).

- **`bookings_raw` is the source of truth for booking metadata.**
  Fields like `user_id`, `hotel_id`, and `price` are read from here since
  `booking_events_raw` does not carry these fields.

- **Late-arriving events are handled by always picking the latest `event_ts`.**
  If an event arrives late but has an older `event_ts` than what we already
  processed, `ROW_NUMBER() ORDER BY event_ts DESC` will correctly de-prioritize it.

- **Duplicate events (same booking, same event_type, different timestamps)
  are resolved by keeping the latest `event_ts`.**
  Example: `b3` has two `confirmed` events — we keep the one with the later timestamp.

- **`created_at` (booking creation date) is the date basis for Gold KPIs.**
  This answers "how much demand did we receive per day?" — not when statuses changed.

- **Only `confirmed` bookings count as realized revenue.**
  Cancelled and pending bookings have not generated income.

- **`price` does not change across status updates for the same booking.**
  We use `MIN(price)` in the Silver aggregation — any aggregate gives the same result.

- **A booking with no matching event in `booking_events_raw` is a data quality gap.**
  We fall back to the `status` column from `bookings_raw` using `COALESCE`.

---

## Architecture — Medallion Layers

### Bronze (Materialized as: `VIEW`)
Loads raw CSV seeds into DuckDB with correct data types and an `ingested_at`
audit timestamp. No business logic is applied here — data is kept exactly
as received from the source.

| Model | Source | Description |
|---|---|---|
| `bronze_bookings` | `bookings_raw.csv` | Raw booking records, multiple rows per booking |
| `bronze_booking_events` | `booking_events_raw.csv` | Append-only event log per booking |
| `bronze_hotels` | `hotels_raw.csv` | Hotel dimension — city and star rating |

Bronze is materialized as a `VIEW` (not a `TABLE`) because it reads directly
from seeds with no heavy computation, so there is no need to store a copy.

---

### Silver (Materialized as: `TABLE`)
Produces **exactly one row per `booking_id`** with the correct final status.

**Key deduplication logic in `silver_bookings`:**
- `bookings_raw` is event-sourced — the same `booking_id` appears multiple
  times (once per status change). We use `GROUP BY booking_id` to collapse
  these into one row and retrieve `user_id`, `hotel_id`, `price`, and
  `created_at`.
- `booking_events_raw` is the **source of truth for status** because it is
  append-only and cannot be overwritten. We use `ROW_NUMBER() OVER
  (PARTITION BY booking_id ORDER BY event_ts DESC)` to find the latest event
  per booking.
- If a booking has no event record (data quality gap), we fall back to the
  `status` column from `bookings_raw` using `COALESCE`.

**Why `ROW_NUMBER()` instead of `MAX()`?**
`MAX()` only returns the maximum value of one column. We need the entire row
that belongs to the latest timestamp — `ROW_NUMBER()` lets us rank rows and
then filter to `rn = 1` to keep the full winning row.

**Why `LEFT JOIN` instead of `INNER JOIN`?**
`booking_base` is the master list of bookings. A booking with no matching
event (like `b4`) must not be silently dropped. `LEFT JOIN` keeps all
bookings and returns `NULL` for missing event columns, which `COALESCE`
then handles gracefully.

---

### Gold (Materialized as: `TABLE`)
Aggregates Silver into **daily KPIs per city and star rating** — ready for
dashboards and business reports.

**`gold_daily_city_kpis` metrics:**

| Column | Description |
|---|---|
| `booking_date` | Date the booking was created (not last updated) |
| `city` | City of the hotel |
| `star_rating` | Star rating of the hotel |
| `total_bookings` | All bookings created on this date in this city |
| `confirmed_bookings` | Bookings that ended up confirmed |
| `cancelled_bookings` | Bookings that ended up cancelled |
| `pending_bookings` | Bookings still in created/pending state |
| `cancellation_rate_pct` | `cancelled / total * 100` |
| `confirmed_revenue` | Sum of price for confirmed bookings only |
| `avg_booking_price` | Average price across all bookings |

**Why group by `city` and `star_rating` instead of `hotel_id`?**
The business question is city-level performance, not individual hotel
performance. Grouping by `city + star_rating` lets analysts compare market
segments (e.g. 5-star Shiraz vs 3-star Isfahan) across days. If two hotels
in the same city have different star ratings they correctly appear as
separate rows, since they represent different market segments.

**Why use `created_at` as the date basis?**
We use the day the booking was *made* — not the day it was last updated.
This answers "how much demand did we receive per day?" Using `last_updated_at`
would scatter bookings across multiple days as their status changes, making
daily volume trends misleading.

**`NULLIF` for safe division:**
`NULLIF(COUNT(*), 0)` prevents a division-by-zero crash when calculating
cancellation rate. If `total_bookings = 0`, it returns `NULL` instead of
throwing an error.

---

## Data Lineage

```
seeds/bookings_raw.csv         →  bronze_bookings          ─┐
seeds/booking_events_raw.csv   →  bronze_booking_events     ├→  silver_bookings  →  gold_daily_city_kpis
seeds/hotels_raw.csv           →  bronze_hotels            ─┘        ↑
                                                        (also joins bronze_hotels)
```

Every arrow is a `{{ ref() }}` call — dbt automatically resolves the full
dependency graph and runs models in the correct order.

---

## How to Run

```bash
# 1. Create python virtual environment
python -m venv .venv

# 2. Activate your virtual environment
source venv/bin/activate

# 3. Install requirement packages
pip install -r requirements.txt

# 4. Go into the project folder
cd travel_dbt

# 5. Verify the database connection
dbt debug

# 6. Load CSV seed files into DuckDB
dbt seed

# 7. Build all models (bronze → silver → gold)
dbt run

# 8. Run all data quality tests defined in schema.yml
dbt test

# 9. (Optional) Generate and serve documentation UI
dbt docs generate && dbt docs serve --port 10000
```

---

## Data Quality Tests

All tests are defined in `models/schema.yml` and run automatically with `dbt test`.

| Test | Models |
|---|---|
| `unique` | `bronze_hotels.hotel_id`, `silver_bookings.booking_id` |
| `not_null` | All key columns across all layers |
| `accepted_values` | `status` and `event_type` → only `created`, `confirmed`, `cancelled` |
| `relationships` | `silver_bookings.hotel_id` → `bronze_hotels.hotel_id` |

---

## Known Limitations

- **No incremental loading.** All models run as full refreshes. In production
  with large datasets, Silver and Gold should use `incremental` materialization
  with `updated_at` / `event_ts` as the watermark.

- **No handling of price changes.** If a booking's price is updated after
  creation, `MIN(price)` in Silver will silently pick the wrong value.
  A production pipeline should explicitly define which price snapshot to use.

- **No SCD (Slowly Changing Dimension) for hotels.** If a hotel changes its
  city or star rating, all historical Gold KPIs will be retroactively affected.
  A production system should use SCD Type 2 for `hotels_raw`.

- **Late events beyond the current run are not reprocessed.** If an event
  arrives after the pipeline has already run for that day, it will only be
  reflected in the next full refresh. Incremental models with a lookback window
  would be needed to handle this correctly.

- **DuckDB is used for local development only.** In production, this pipeline
  should run on a distributed engine (Trino or Spark) against Iceberg/Delta
  tables in a lakehouse. The SQL is written to be compatible with standard
  SQL and should port with minimal changes.

- **No schema evolution handling.** If upstream CDC adds or removes columns,
  models will break. A production setup should include contract testing or
  schema enforcement at the Bronze layer.

---

## Tech Stack

| Tool | Purpose |
|---|---|
| dbt-core | Data transformation framework |
| dbt-duckdb | DuckDB adapter for dbt |
| DuckDB | In-process analytical database |
| CSV seeds | Raw data source (simulating ingestion layer) |