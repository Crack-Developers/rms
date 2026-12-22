# CampBee RMS — Database Design

## 1. Engine Configuration & Conventions

- **Engine**: SQLite 3 via `better-sqlite3`
- **Pragmas applied on every connection**:
  - `PRAGMA foreign_keys = ON;`
  - `PRAGMA journal_mode = WAL;`
  - `PRAGMA synchronous = NORMAL;`
  - `PRAGMA busy_timeout = 5000;`
- **Primary Keys**: UUID v4 (`TEXT`) for all domain entities; `INTEGER PRIMARY KEY AUTOINCREMENT` for `sync_queue`; composite PK `(branch_id, sequence_type, period)` for `sequences`.
- **Money**: Stored exclusively as `INTEGER` paise (`₹1.00 = 100`). Never floating point.
- **Timestamps**: ISO-8601 UTC strings (`YYYY-MM-DDTHH:mm:ss.sssZ`).
- **Business Dates**: `YYYY-MM-DD` calculated in `Asia/Kolkata` against `branch_settings.business_day_start` (default `'03:00'`).

---

## 2. Entity Relationship Diagram

```mermaid
erDiagram
    branches ||--|| branch_settings : has
    branches ||--o{ users : employs
    branches ||--o{ sections : contains
    branches ||--o{ categories : defines
    branches ||--o{ dishes : offers
    branches ||--o{ orders : processes
    branches ||--o{ bills : issues
    branches ||--o{ printers : configures
    branches ||--o{ reservations : schedules
    branches ||--o{ sequences : tracks
    branches ||--o{ trading_extensions : extends
    branches ||--o{ archived_periods : archives

    users ||--o{ devices : pairs
    sections ||--o{ tables : groups
    categories ||--o{ dishes : classifies
    dishes ||--o{ dish_portions : variants

    tables ||--o{ orders : hosts
    orders ||--o{ order_lines : contains
    orders ||--o{ kots : fires
    orders ||--o{ bills : bills
    kots ||--o{ order_lines : groups

    bills ||--o{ bill_tax_lines : breaks_down
    bills ||--o{ payments : collects

    printers ||--o{ printer_sections : routes_section
    printers ||--o{ printer_categories : routes_category
    printers ||--o{ print_jobs : queues

    reservations ||--o{ reservation_tables : reserves
    table_merges ||--o{ table_merge_lines : tracks
```

---

## 3. Core Tables & Reference Mapping

All 33 core tables from `campee.db` are preserved cleanly in versioned SQL migrations (`database/migrations/001_initial_schema.sql`):

| Domain | Tables | Key Invariants & Notes |
|---|---|---|
| **Tenancy & Config** | `branches`, `branch_settings`, `trading_extensions`, `branch_deletions` | `ux_branches_code`; `branch_settings` holds tax, rounding, paper width (`58/76/80`), `business_day_start` (`03:00`), `bill_number_period`, `floor_code`, sync intervals. |
| **Auth & Devices** | `users`, `devices`, `pair_tokens` | Roles: `ADMIN`, `RECEPTIONIST`, `WAITER`. Bcrypt hashes for `password_hash` / `pin_hash`. `pair_tokens` expire in 10 mins and are single-use (`used_at`). |
| **Floor & Reservations** | `sections`, `tables`, `table_merges`, `table_merge_lines`, `reservations`, `reservation_tables` | Table statuses: `AVAILABLE`, `OCCUPIED`, `RESERVED`, `BILLING`, `ON_HOLD`. `reservations` auto-release after `reserved_for + grace_minutes`. |
| **Menu** | `categories`, `dishes`, `dish_portions` | Manual `display_order`. `dishes.core` (`REAL`), `tax_rate` (`REAL`), `kot_printer_id`. `ux_portion_default` ensures at most 1 default portion per dish. |
| **Orders & KOT** | `orders`, `order_lines`, `kots` | Order statuses: `OPEN`, `FIRED`, `BILLED`, `SETTLED`, `CANCELLED`. `order_lines` enforces `billable_quantity = quantity - cancelled_quantity`. |
| **Billing & Payments** | `bills`, `bill_tax_lines`, `payments`, `sequences` | `CHECK (is_saved = 0 OR bill_number IS NULL)` & `CHECK (is_saved = 1 OR bill_number IS NOT NULL)`. `payments` enforces reversal linkage and `refund_reason` on refunds. |
| **Printing** | `printers`, `printer_sections`, `printer_categories`, `print_jobs` | `ux_printers_default_kot`, `ux_printers_default_bill`, `ux_print_jobs_one_printing`. Max 3 attempts with 2s/8s backoff. |
| **Reporting & Waste** | `waste_events`, `daily_sales_aggregates`, `archived_periods` | `waste_events` requires `kot_id` (only fired items create waste). `daily_sales_aggregates` rebuildable from settled orders + waste events. |
| **Audit & Sync** | `audit_log`, `sync_queue`, `sync_state`, `schema_migrations` | `sync_state` singleton (`id = 1`). Every syncable mutation writes to `sync_queue` in the same DB transaction. |

---

## 4. Concurrency, Integrity & Backup Strategy

- **Atomic Sequences**: `sequences` row for `(branch_id, sequence_type, period)` is upserted and incremented inside a `BEGIN IMMEDIATE` transaction before issuing a bill, order, or KOT number — guaranteeing zero duplicate numbers under concurrent LAN requests.
- **Database Integrity**: Startup and admin maintenance endpoint run `PRAGMA integrity_check` and support safe hot backups using SQLite's online backup API (`better-sqlite3`'s `db.backup()`).
