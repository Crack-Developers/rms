# CampBee RMS — Business Rules Specification

## 1. Monetary & Tax Arithmetic (Integer Paise)
1. **Storage**: Every price and money column is stored in integer paise (`1 INR = 100 paise`).
2. **Order Line Totals**:
   - `line_total = unit_price * quantity`
   - `billable_quantity = quantity - cancelled_quantity`
   - `billable_total = unit_price * billable_quantity`
3. **Discount Apportionment**:
   - Only `ADMIN` or `RECEPTIONIST` can apply order discounts (`discount_type`: `NONE`, `AMOUNT`, `PERCENT`).
   - Discount is clamped to `[0, subtotal]` and apportioned across billable lines proportionally by `billable_total` using largest-remainder allocation so `sum(shares) === discount_amount`.
4. **GST Calculation (`tax_inclusive` vs `tax_exclusive`)**:
   - On each line's discounted amount `net = billable_total - discount_share`:
     - **Exclusive (`tax_inclusive = 0`)**: `taxable = net`, `tax = Math.round(net * tax_rate / 100)`.
     - **Inclusive (`tax_inclusive = 1`)**: `taxable = Math.round(net * 100 / (100 + tax_rate))`, `tax = net - taxable`.
   - Split per tax-rate bucket into `bill_tax_lines`:
     - `cgst_rate = tax_rate / 2`, `sgst_rate = tax_rate / 2`
     - `cgst_amount = Math.floor(tax / 2)`, `sgst_amount = tax - cgst_amount` (ensuring `cgst + sgst === tax` with no lost paise).
5. **Grand Total Rounding**:
   - When `round_grand_total = 1`, `rawTotal = taxable_total + cgst_total + sgst_total` is rounded to the nearest rupee (`Math.round(rawTotal / 100) * 100`), producing `rounding_adjustment = grand_total - rawTotal` in `[-50, +50]` paise.

## 2. Saved Drafts, Bill Issuance & Numbering
- **Draft (`is_saved = 1`)**: `bill_number` MUST be `NULL`. Figures are real and payable, but no GST invoice sequence is consumed. Can be discarded (`POST /bills/:id/discard`) or converted to an issued invoice (`POST /bills` with `saveOnly: false`).
- **Issued Bill (`is_saved = 0`)**: `bill_number` MUST be non-null and is atomically allocated inside `BEGIN IMMEDIATE` using `sequences` (`sequence_type = 'BILL'`).
- **Numbering Periods**:
  - `DAILY`: `YYYY-MM-DD` (from `business_date`)
  - `MONTHLY`: `YYYY-MM`
  - `FINANCIAL_YEAR`: `YYYY-YY` (April–March, e.g. `2026-27`)
  - `CALENDAR_YEAR`: `YYYY`
  - `NONE`: `'ALL'`
- **Format Tokens**: Supports `{PREFIX}`, `{FLOOR}`, `{BRANCH}`, `{YYYY}`, `{YY}`, `{MM}`, `{DD}`, `{FY}`, and `{N...}` (zero-padded counter).

## 3. Business Date & Trading Hours
- Timezone: `Asia/Kolkata` (`+05:30`).
- `business_day_start` defaults to `'03:00'`.
- Any timestamp whose local IST `HH:MM` is strictly earlier than `business_day_start` belongs to the previous calendar date's `business_date`.
- `trading_extensions` allows extending `closes_at` past midnight for a specific `business_date` without affecting tomorrow's schedule.

## 4. Order, KOT & Waste Lifecycle
- Order statuses: `OPEN` -> `FIRED` -> `BILLED` -> `SETTLED` (or `CANCELLED`).
- Firing KOT (`POST /orders/:id/fire`):
  - Only `PENDING` lines are included. Repeated identical fire requests when 0 `PENDING` lines remain are prevented (no duplicate KOT).
  - Lines are grouped by resolved KOT printer: `dish.kot_printer_id` -> `printer_categories` -> `printer_sections` -> branch `is_default_kot` -> `NULL` (unassigned queue).
  - Each printer group creates a `kots` row with `round_number` incremented and a persistent `print_jobs` entry.
- Cancelling Lines:
  - `PENDING` lines can be removed/cancelled cleanly without waste.
  - Cancelling quantity from a `FIRED` line (`kot_id IS NOT NULL`) decrements `billable_quantity`, increments `cancelled_quantity`, sets status `CANCELLED` only when `cancelled_quantity === quantity`, and records a `waste_events` row (`quantity`, `unit_price`, `waste_value = unit_price * quantity`, `kot_id`, `reason`, `cancelled_by`).

## 5. Settlement, Voids, Refunds & RBAC
- **Waiter Paid vs Settlement**: A `WAITER` can mark a bill collected (`waiter_marked_paid = 1`), leaving `status = 'UNPAID'` and `settled_at = NULL`. Only `RECEPTIONIST` or `ADMIN` can execute final settlement (`status = 'PAID'`, `settled_by`, `settled_at`), release the table (`AVAILABLE` if no other live orders), and update `daily_sales_aggregates`.
- **Voiding**: Only `RECEPTIONIST` / `ADMIN`. Requires `void_reason`. Unsettled issued bills transition to `VOIDED`, and the order returns to `FIRED` so it can be edited/re-billed. Issued documents are never deleted.
- **Refunding**: Only `RECEPTIONIST` / `ADMIN`. Records reversal payment(s) (`is_reversal = 1`, `reverses_payment_id`, `refund_reason`), updates original bill to `PARTIALLY_REFUNDED` or `REFUNDED`, and optionally generates a credit note (`is_credit_note = 1`).
- **Back-end RBAC**: Permissions are enforced on every API route via Fastify `preHandler` hooks, independent of UI visibility.

## 6. Reservations & Table Holds
- **Hold**: Sets table `status = 'ON_HOLD'`, `held_until`, `held_by`. Background timer auto-releases expired holds when `held_until <= now`.
- **Reservation**: Tracks `reserved_for`, `grace_minutes` (default 15), `auto_release_at`. Background timer auto-releases overdue `PENDING` reservations (`AUTO_RELEASED`). Seating creates the `OPEN` order and occupies table(s) in a single transaction.

## 7. Printer Queue & Recovery
- Print jobs are saved in `print_jobs` before attempting I/O.
- Worker claims 1 `QUEUED` job per printer (`ux_print_jobs_one_printing`), attempts delivery (`USB` OS print spooler or `LAN` TCP socket port `9100`), and on error retries at `+2s` and `+8s` (max 3 attempts) before marking `FAILED`.
- Manual retry (`POST /print-jobs/:id/retry`) resets attempts and re-queues immediately.
