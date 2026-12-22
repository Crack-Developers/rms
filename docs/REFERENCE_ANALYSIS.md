# CampBee RMS — Reference Application Analysis

## 1. Investigation Scope & Sources

This document summarizes the findings from inspecting the reference CampBee RMS deployment (`_reference/backend/`) and the 12 supplied desktop UI screenshots.

- **Database**: `_reference/backend/data/campee.db` (SQLite 3 with WAL mode enabled; inspected alongside `campee.db-wal` and `campee.db-shm`).
- **Service Configuration**: `_reference/backend/campee-service.xml` (WinSW service wrapper `CampeeBackend` running `campee-backend.exe` on Windows).
- **Service Logs**: `_reference/backend/logs/campee-service.out.log` (523 structured Pino JSON log lines) and `campee-service.wrapper.log`.
- **Compiled Backend Binary**: `_reference/backend/campee-backend.exe` (inspected strictly for route inventory, Socket.IO event names, and non-sensitive business-rule structures; all credentials/secrets/tokens excluded).
- **Reference Screenshots (12 screens)**:
  1. Initial Setup Step 1 of 2 (Branch details & floor mode toggle)
  2. Initial Setup Step 2 of 2 (Sections & table generation)
  3. Main POS Floor Screen (Sections, table cards, status filter pills, top nav)
  4. Menu Management (Category chips, dish rows, multi-portion price chips, search/import)
  5. Waiters & QR Management (Waiter card, paired device status/revoke, Show QR, Reset PIN, Deactivate/Delete)
  6. Printers Management (USB/Auto-detect & Network tabs, Print Queue right panel)
  7. Settings & Billing (Branch settings & Bill numbering tabs, live 58/76/80mm sample thermal bill preview, sticky unsaved-changes bar)
  8. Sales Summary (Sales / Waste / Bills views, date range filter, dish search, Export & archive, Export CSV)

---

## 2. Database & Migration Findings

The reference SQLite database contains **33 user tables** plus `schema_migrations` and `sqlite_sequence`.

### Migration History (`schema_migrations`)
The database records 17 applied migrations (versions `1` through `18`, skipping `11`):
1. `1 - initial_schema`
2. `2 - drop_duplicated_branch_facts`
3. `3 - table_on_hold`
4. `4 - custom_bill_numbers`
5. `5 - saved_bills`
6. `6 - branch_trading_hours`
7. `7 - trading_extensions`
8. `8 - business_day_start_0300`
9. `9 - bill_is_saved`
10. `10 - printer_categories`
11. `12 - user_created_source`
12. `13 - floor_display_order_backfill`
13. `14 - floor_order_backfill_synced`
14. `15 - branch_deletions`
15. `16 - daily_bill_period_default`
16. `17 - branch_floor_code`
17. `18 - archived_periods`

### Seeded State Observed After Setup
After the reference app completed Step 1 & Step 2 setup for a sample branch:
- `branches`: 1 row (`code: 'JN01'`, `name: 'jauns'`, `timezone: 'Asia/Kolkata'`, `currency: 'INR'`, `lan_port: 3001`, `opens_at: '11:30'`, `closes_at: '23:30'`).
- `branch_settings`: 1 row (`default_tax_rate: 5.0`, `tax_inclusive: 0`, `round_grand_total: 1`, `business_day_start: '03:00'`, `bill_number_period: 'DAILY'`, `bill_number_prefix: 'INV-F1'`, `floor_code: 'F1'`, `paper_width_mm: 80`, `reservation_grace_minutes: 15`, sync intervals `2s / 5m / 15m / 15m`).
- `users`: 1 `RECEPTIONIST` user (`username: 'desk'`, `full_name: 'Front desk'`, `created_source: 'BRANCH'`).
- `sections`: 1 row (`Main Hall`, `display_order: 0`).
- `tables`: 10 rows (`MAIN HALL-1` through `MAIN HALL-10`, `capacity: 4`, `status: 'AVAILABLE'`, `display_order: 0..9`).
- `sync_queue`: 12 `PENDING` `INSERT` events (1 user, 1 section, 10 tables) queued atomically during setup.

### Critical Schema Design Patterns Preserved
- **Integer Paise**: All monetary columns (`price`, `unit_price`, `line_total`, `billable_total`, `subtotal`, `discount_amount`, `tax_amount`, `cgst_amount`, `sgst_amount`, `rounding_adjustment`, `grand_total`, `amount`, `waste_value`, `gross_revenue`, `net_revenue`) are `INTEGER` paise.
- **Draft vs Issued Bills**: `bills.is_saved` (`0` or `1`) enforces two `CHECK` constraints:
  - Draft (`is_saved = 1`): `bill_number IS NULL` (never consumes a GST invoice number).
  - Issued (`is_saved = 0`): `bill_number IS NOT NULL` (atomically allocated from `sequences`).
- **Waiter Paid vs Receptionist Settlement**: `bills.waiter_marked_paid` records waiter cash collection separately from `bills.settled_by` / `settled_at` (receptionist-only settlement).
- **Partial Cancellation & Waste**: `order_lines` tracks `quantity`, `cancelled_quantity`, `billable_quantity = quantity - cancelled_quantity`, and `billable_total`. Cancelling already-fired items (`kot_id IS NOT NULL`) inserts immutable `waste_events` rows.
- **Printer Routing & Persistent Queue**: `printers` (`USB` / `LAN`, roles `KOT_ONLY` / `RECEIPT_ONLY` / `KOT_AND_BILL`), `printer_categories`, `printer_sections`, and `print_jobs` (`ux_print_jobs_one_printing` ensures at most 1 job is `PRINTING` per printer at a time; terminal attempts = 3 with backoff 2s then 8s).
- **Local-Only vs Cloud-Syncable**: Branch-local tables (`printers`, `print_jobs`, `devices`, `pair_tokens`, `sequences`, `sync_queue`, `sync_state`, `trading_extensions`) stay local; domain tables carry `synced_at` and `sync_version`.

---

## 3. Backend Startup, Logs & Observed Endpoints

From `campee-service.out.log`:
- **Dual Binding**: Listens on `http://127.0.0.1:3001` and the machine's active LAN IPv4 address (e.g., `http://<LAN_IP>:3001`).
- **Offline Cloud Fallback**: Logs `cloud sync disabled — CLOUD_DATABASE_URL not set` at startup and operates 100% locally.
- **Fresh Boot State**: Logs `no branches provisioned — login is unavailable until one exists` until `POST /setup` succeeds.
- **Observed Desktop Calls**:
  - `GET /health`, `GET /branches`, `POST /setup` (`201`)
  - `GET /sections`, `GET /tables`, `GET /categories`, `GET /dishes`
  - `GET /waiters`, `GET /devices`
  - `GET /printers`, `GET /printers/discover`, `GET /print-jobs?limit=60` (polled periodically + Socket.IO)
  - `GET /branch-settings`, `POST /branch-settings/sample-bill`
  - `GET /kots/active`, `GET /reports/sales`

---

## 4. UI & UX Critique of Reference Screenshots -> Redesign Goals

1. **Setup Flow**: Reference setup split-screen is clean and clear. We will preserve the split-screen navy/white layout, add explicit opening/closing time pickers, floor code input when floor mode is enabled, and inline validation.
2. **POS Floor Screen**: In the reference screenshot, table card names truncated (`MAIN H...`) and lacked capacity, guest count, active order count, running amount, and waiter name. Our redesign will give each table card structured status badges, clear typography without truncation, quick action bars (New Order, View Order, Fire KOT, Bill, Hold, Merge/Split, Reservations drawer), and an integrated side-by-side POS Order Workspace so staff can take orders, fire KOTs, and settle bills rapidly without page-hopping.
3. **Navigation & Shell**: Preserve the deep navy (`#111827` / `#1B263B`) + warm gold (`#D9A323`) + crisp light canvas (`#F4F6FA`) identity, adding explicit connection status pill (Local + Sync), Kitchen Display (KDS) access, Reservations quick-access, and current user/role badge with logout/switch-user support.
4. **Menu, Waiters, Printers, Settings, Reports**: Keep the functional structure from the screenshots while upgrading table/card density, keyboard friendliness, explicit loading/empty/error states, and full interactive dialogs for every operation (CSV import preview with row-level errors, bill void/refund/credit note modals, printer category/section routing rules, waiter QR modal, live thermal receipt preview).
