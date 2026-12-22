# CampBee RMS — REST & Socket.IO API Contract

Base URL: `http://127.0.0.1:3001` (local) or `http://<LAN_IP>:3001` (LAN)
Auth Header: `Authorization: Bearer <jwt_or_device_token>`

## 1. Health & Onboarding
- `GET /health` — Public. Returns `{ ok, status, setupRequired, branchCount, lanHost, lanPort, version, uptimeSeconds }`.
- `GET /branches` — Returns active branches (`setupRequired` detection on startup).
- `POST /setup` — Public only when 0 branches exist. Atomically creates branch, branch settings, receptionist (`desk` or custom username/password), initial sections, generated tables, and sync queue entries. Returns `{ branch, user, token, sections, tables }`.

## 2. Authentication & Devices
- `POST /auth/login` — Username + password login (`ADMIN` / `RECEPTIONIST`). Lockout after repeated failed attempts.
- `POST /auth/desk` — Receptionist desk quick-sign-in / branch desk unlock.
- `POST /auth/login/pin` — Waiter PIN login (`username`/`employee_code` + `pin` + `branchId`).
- `POST /auth/pair` — Redeem single-use 10-minute pairing token (`token`, `deviceName`, `deviceFingerprint`, `pin`) -> registers `devices` row and returns long-lived device token + user + branch.
- `POST /auth/device` — Authenticate paired waiter device using device token + optional PIN verification.
- `POST /auth/logout` — Authenticated session logout.
- `GET /auth/me` — Current authenticated actor (`id`, `role`, `branchId`, `deviceId`, `fullName`).
- `GET /devices` — List paired devices for branch (`ADMIN`, `RECEPTIONIST`).
- `DELETE /devices/:id` — Revoke a paired device (`ADMIN`, `RECEPTIONIST`); emits `auth:revoked`.

## 3. Branch Settings, Logo & Trading Hours
- `GET /branch-settings` — Branch + settings + computed bill number preview.
- `PATCH /branch-settings` — Update branch details, bill customization, tax rate, tax_inclusive, round_grand_total, business_day_start, bill numbering, floor_code, paper width (`ADMIN`, `RECEPTIONIST`).
- `PUT /branch-settings/logo` / `GET /branch-settings/logo` / `GET /branch-settings/logo/preview` — Upload/serve branch thermal receipt logo.
- `POST /branch-settings/sample-bill` — Render live sample thermal bill calculation & formatted lines using current/unsaved settings.
- `POST /branch-settings/bill-number/preview` — Preview formatted bill number for a template, prefix, period, and floor code.
- `GET /trading-hours` — Current trading status (open/closed/extended, `opens_at`, `closes_at`, active extension).
- `POST /trading-hours/extend` / `DELETE /trading-hours/extend` — Extend or clear today's trading hours.

## 4. Floor, Sections, Tables, Merges & Reservations
- `GET /sections` / `POST /sections` / `PATCH /sections/:id` / `DELETE /sections/:id` / `PUT /sections/order`
- `GET /tables` / `GET /tables/:id` / `POST /tables` / `POST /tables/bulk` / `PATCH /tables/:id` / `DELETE /tables/:id`
- `POST /tables/:id/hold` — Place or release (`release: true`) a timed hold (`durationMinutes`, `reason`).
- `GET /table-merges` — List active/historical merges and splits.
- `POST /table-merges` — Merge source order/table into target order/table (`sourceOrderId`, `targetOrderId`).
- `POST /table-merges/:id/unmerge` — Reverse a merge when permitted (before billing/settlement).
- `POST /order-splits` — Split selected order lines/quantities into a destination table or new party on same table.
- `GET /reservations` / `GET /reservations/:id` / `POST /reservations` / `PATCH /reservations/:id`
- `POST /reservations/:id/seat` — Transactional seating: marks reservation `SEATED`, marks table(s) `OCCUPIED`, creates live `OPEN` order.
- `POST /reservations/:id/cancel` / `POST /reservations/:id/no-show`

## 5. Menu Management
- `GET /categories` / `POST /categories` / `PATCH /categories/:id` / `DELETE /categories/:id`
- `GET /dishes` / `GET /dishes/:id` / `POST /dishes` / `PATCH /dishes/:id` / `DELETE /dishes/:id`
- `PATCH /dishes/:id/availability` — Toggle `is_available` (`In Stock` / `Out of Stock`); emits `stock:changed`.
- `POST /dishes/:id/portions` / `PATCH /portions/:id` / `DELETE /portions/:id`
- `PATCH /menu/reorder` — Reorder categories or dishes by explicit ID arrays.
- `GET /menu/import/template` — Download CSV template.
- `POST /menu/import/preview` — Parse & validate CSV rows, returning valid preview + row-level errors.
- `POST /menu/import` — Commit validated menu import transactionally.

## 6. Orders & KOT
- `GET /orders` / `GET /orders/:id` / `POST /orders` / `PATCH /orders/:id` / `POST /orders/:id/cancel`
- `POST /orders/:id/lines` / `PATCH /order-lines/:id` / `DELETE /order-lines/:id`
- `POST /order-lines/:id/cancel` — Cancel quantity (`quantity`, `reason`); if line was fired (`kot_id` set), records `waste_events`.
- `POST /orders/:id/fire` — Idempotent KOT firing: groups `PENDING` lines by resolved KOT printer, allocates KOT number(s), updates lines to `FIRED`, creates `print_jobs`, emits `kot:fired`.
- `GET /orders/:id/kots` / `GET /kots/active` / `POST /kots/:id/reprint`

## 7. Billing, Payments, Voids & Refunds
- `GET /bills` / `GET /bills/saved` / `GET /bills/queue` / `GET /bills/:id` / `GET /bills/:id/preview`
- `POST /bills` — Generate a saved draft (`saveOnly: true`) or issue an invoice (`saveOnly: false`). Applies discount, computes pro-rata tax lines, rounds grand total, allocates bill number if issued.
- `POST /bills/:id/discard` — Discard an unpaid saved draft (`is_saved = 1`).
- `POST /bills/:id/print` — Queue receipt print job.
- `POST /bills/:id/settle` — Record payment(s) (`CASH`/`CARD`/`UPI`). Waiter sets `waiter_marked_paid = 1` without settling; Receptionist/Admin settles bill, marks order `SETTLED`, updates `daily_sales_aggregates`, releases table if no other live orders.
- `POST /bills/:id/void` — Receptionist/Admin only. Voids unpaid/issued bill with required reason and returns order to `FIRED`.
- `POST /bills/:id/refund` — Receptionist/Admin only. Full or partial refund, creates reversal payment(s) with `refund_reason` and optional credit note bill (`is_credit_note = 1`).

## 8. Printers & Print Queue
- `GET /printers` / `GET /printers/discover` / `POST /printers` / `PATCH /printers/:id` / `DELETE /printers/:id` / `POST /printers/:id/test`
- `GET /print-jobs` (`?limit=60&status=...`) / `POST /print-jobs/:id/retry` / `POST /print-jobs/:id/cancel`

## 9. Waiters, Reports & Sync
- `GET /waiters` / `POST /waiters` / `PATCH /waiters/:id` / `DELETE /waiters/:id` / `POST /waiters/:id/reset-pin` / `POST /waiters/:id/pair-token`
- `GET /reports/sales` / `GET /reports/bills` / `GET /reports/waste` / `GET /reports/waste/events` / `GET /reports/branches`
- `GET /reports/archive/preview` / `POST /reports/archive`
- `GET /sync/status`

## 10. Socket.IO Real-Time Events
- Server -> Branch Room: `table:status_changed`, `layout:changed`, `order:created`, `order:updated`, `order:changed`, `kot:fired`, `kot:print_result`, `printer:changed`, `bill:generated`, `bill:discarded`, `bill:marked_paid`, `bill:settled`, `bill:voided`, `bill:refunded`, `menu:changed`, `stock:changed`, `reservation:changed`, `reservation:auto_released`, `settings:changed`, `trading:changed`, `staff:changed`, `auth:revoked`.
- Client -> Server: `state:resync` (checks `menu_version` / `settings_version` to skip unchanged payloads).
