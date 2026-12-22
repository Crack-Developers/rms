-- CampBee RMS — Initial Production SQLite Schema (Version 1)
-- Preserves all 33 core entities, constraints, indexes, and integer-paise invariants.

CREATE TABLE IF NOT EXISTS branches (
  id                TEXT PRIMARY KEY,
  code              TEXT NOT NULL,
  name              TEXT NOT NULL,
  address           TEXT,
  phone             TEXT,
  gstin             TEXT,
  timezone          TEXT NOT NULL DEFAULT 'Asia/Kolkata',
  currency          TEXT NOT NULL DEFAULT 'INR',
  lan_host          TEXT,
  lan_port          INTEGER DEFAULT 3001,
  opens_at          TEXT NOT NULL DEFAULT '11:30',
  closes_at         TEXT NOT NULL DEFAULT '23:30',
  is_active         INTEGER NOT NULL DEFAULT 1,
  menu_version      INTEGER NOT NULL DEFAULT 0,
  settings_version  INTEGER NOT NULL DEFAULT 0,
  created_at        TEXT NOT NULL,
  updated_at        TEXT NOT NULL,
  deleted_at        TEXT,
  synced_at         TEXT,
  sync_version      INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_branches_code ON branches(code) WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS branch_settings (
  branch_id                  TEXT PRIMARY KEY REFERENCES branches(id) ON DELETE CASCADE,
  restaurant_name            TEXT,
  logo_path                  TEXT,
  logo_blob                  BLOB,
  header_line                TEXT,
  footer_message             TEXT,
  default_tax_rate           REAL NOT NULL DEFAULT 5.0,
  tax_inclusive              INTEGER NOT NULL DEFAULT 0,
  round_grand_total          INTEGER NOT NULL DEFAULT 1,
  business_day_start         TEXT NOT NULL DEFAULT '03:00',
  bill_number_period         TEXT NOT NULL DEFAULT 'DAILY'
    CHECK (bill_number_period IN ('DAILY','MONTHLY','FINANCIAL_YEAR','CALENDAR_YEAR','NONE')),
  bill_number_format         TEXT,
  bill_number_prefix         TEXT NOT NULL DEFAULT 'INV',
  floor_code                 TEXT,
  reservation_grace_minutes  INTEGER NOT NULL DEFAULT 15,
  sync_debounce_seconds      INTEGER NOT NULL DEFAULT 2,
  sync_retry_sweep_minutes   INTEGER NOT NULL DEFAULT 5,
  sync_catchup_sweep_minutes INTEGER NOT NULL DEFAULT 15,
  sync_config_pull_minutes   INTEGER NOT NULL DEFAULT 15,
  paper_width_mm             INTEGER NOT NULL DEFAULT 80 CHECK (paper_width_mm IN (58, 76, 80)),
  updated_at                 TEXT NOT NULL,
  synced_at                  TEXT,
  sync_version               INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS users (
  id              TEXT PRIMARY KEY,
  branch_id       TEXT REFERENCES branches(id),
  username        TEXT NOT NULL,
  email           TEXT,
  full_name       TEXT NOT NULL,
  role            TEXT NOT NULL CHECK (role IN ('ADMIN','RECEPTIONIST','WAITER')),
  password_hash   TEXT,
  pin_hash        TEXT,
  employee_code   TEXT,
  is_active       INTEGER NOT NULL DEFAULT 1,
  last_login_at   TEXT,
  failed_attempts INTEGER NOT NULL DEFAULT 0,
  locked_until    TEXT,
  created_source  TEXT NOT NULL DEFAULT 'BRANCH',
  created_by      TEXT REFERENCES users(id),
  created_at      TEXT NOT NULL,
  updated_at      TEXT NOT NULL,
  deleted_at      TEXT,
  synced_at       TEXT,
  sync_version    INTEGER NOT NULL DEFAULT 0,

  CHECK (role != 'ADMIN' OR (branch_id IS NULL AND email IS NOT NULL AND password_hash IS NOT NULL)),
  CHECK (role != 'RECEPTIONIST' OR (branch_id IS NOT NULL AND password_hash IS NOT NULL)),
  CHECK (role != 'WAITER' OR (branch_id IS NOT NULL AND pin_hash IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_branch_username ON users(branch_id, username) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_admin_username ON users(username) WHERE role = 'ADMIN' AND deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_users_branch_role ON users(branch_id, role);

CREATE TABLE IF NOT EXISTS devices (
  id                 TEXT PRIMARY KEY,
  branch_id          TEXT NOT NULL REFERENCES branches(id),
  user_id            TEXT NOT NULL REFERENCES users(id),
  device_name        TEXT,
  device_fingerprint TEXT,
  token_hash         TEXT NOT NULL,
  paired_at          TEXT,
  last_seen_at       TEXT,
  is_revoked         INTEGER NOT NULL DEFAULT 0,
  created_at         TEXT NOT NULL,
  updated_at         TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_devices_branch ON devices(branch_id);
CREATE INDEX IF NOT EXISTS ix_devices_user ON devices(user_id);

CREATE TABLE IF NOT EXISTS pair_tokens (
  id                TEXT PRIMARY KEY,
  token             TEXT NOT NULL UNIQUE,
  branch_id         TEXT NOT NULL REFERENCES branches(id),
  user_id           TEXT REFERENCES users(id),
  expires_at        TEXT NOT NULL,
  used_at           TEXT,
  used_by_device_id TEXT REFERENCES devices(id),
  created_at        TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_pair_tokens_expiry ON pair_tokens(expires_at) WHERE used_at IS NULL;

CREATE TABLE IF NOT EXISTS sections (
  id            TEXT PRIMARY KEY,
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  name          TEXT NOT NULL,
  display_order INTEGER NOT NULL DEFAULT 0,
  is_active     INTEGER NOT NULL DEFAULT 1,
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,
  deleted_at    TEXT,
  synced_at     TEXT,
  sync_version  INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_sections_branch_name ON sections(branch_id, name) WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS tables (
  id                   TEXT PRIMARY KEY,
  branch_id            TEXT NOT NULL REFERENCES branches(id),
  section_id           TEXT NOT NULL REFERENCES sections(id),
  table_number         TEXT NOT NULL,
  capacity             INTEGER NOT NULL DEFAULT 4,
  status               TEXT NOT NULL DEFAULT 'AVAILABLE'
                         CHECK (status IN ('AVAILABLE','OCCUPIED','RESERVED','BILLING','ON_HOLD')),
  live_order_count     INTEGER NOT NULL DEFAULT 0,
  merged_into_table_id TEXT REFERENCES tables(id),
  display_order        INTEGER NOT NULL DEFAULT 0,
  is_active            INTEGER NOT NULL DEFAULT 1,
  held_until           TEXT,
  held_by              TEXT REFERENCES users(id),
  hold_reason          TEXT,
  created_at           TEXT NOT NULL,
  updated_at           TEXT NOT NULL,
  deleted_at           TEXT,
  synced_at            TEXT,
  sync_version         INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_tables_branch_number ON tables(branch_id, table_number) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_tables_branch_status ON tables(branch_id, status);
CREATE INDEX IF NOT EXISTS ix_tables_section ON tables(section_id);
CREATE INDEX IF NOT EXISTS ix_tables_held_until ON tables(held_until) WHERE held_until IS NOT NULL;

CREATE TABLE IF NOT EXISTS categories (
  id            TEXT PRIMARY KEY,
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  name          TEXT NOT NULL,
  display_order INTEGER NOT NULL DEFAULT 0,
  is_active     INTEGER NOT NULL DEFAULT 1,
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,
  deleted_at    TEXT,
  synced_at     TEXT,
  sync_version  INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_categories_branch_name ON categories(branch_id, name) WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS printers (
  id              TEXT PRIMARY KEY,
  branch_id       TEXT NOT NULL REFERENCES branches(id),
  name            TEXT NOT NULL,
  connection_type TEXT NOT NULL CHECK (connection_type IN ('USB','LAN')),
  usb_identifier  TEXT,
  ip_address      TEXT,
  port            INTEGER DEFAULT 9100,
  role            TEXT NOT NULL CHECK (role IN ('KOT_ONLY','RECEIPT_ONLY','KOT_AND_BILL')),
  paper_width_mm  INTEGER NOT NULL DEFAULT 80,
  is_default_kot  INTEGER NOT NULL DEFAULT 0,
  is_default_bill INTEGER NOT NULL DEFAULT 0,
  priority        INTEGER NOT NULL DEFAULT 0,
  status          TEXT NOT NULL DEFAULT 'UNKNOWN' CHECK (status IN ('ONLINE','OFFLINE','UNKNOWN')),
  last_checked_at TEXT,
  is_active       INTEGER NOT NULL DEFAULT 1,
  created_at      TEXT NOT NULL,
  updated_at      TEXT NOT NULL,
  deleted_at      TEXT,

  CHECK (is_default_kot = 0 OR role IN ('KOT_ONLY','KOT_AND_BILL')),
  CHECK (is_default_bill = 0 OR role IN ('RECEIPT_ONLY','KOT_AND_BILL')),
  CHECK (connection_type != 'LAN' OR ip_address IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_printers_default_kot ON printers(branch_id) WHERE is_default_kot AND deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_printers_default_bill ON printers(branch_id) WHERE is_default_bill AND deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_printers_branch ON printers(branch_id, is_active);

CREATE TABLE IF NOT EXISTS dishes (
  id             TEXT PRIMARY KEY,
  branch_id      TEXT NOT NULL REFERENCES branches(id),
  category_id    TEXT NOT NULL REFERENCES categories(id),
  name           TEXT NOT NULL,
  description    TEXT,
  core           REAL,
  tax_rate       REAL NOT NULL DEFAULT 5.0,
  kot_printer_id TEXT REFERENCES printers(id),
  is_available   INTEGER NOT NULL DEFAULT 1,
  source         TEXT NOT NULL DEFAULT 'MANUAL' CHECK (source IN ('MANUAL','EXCEL')),
  display_order  INTEGER NOT NULL DEFAULT 0,
  created_at     TEXT NOT NULL,
  updated_at     TEXT NOT NULL,
  deleted_at     TEXT,
  synced_at      TEXT,
  sync_version   INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_dishes_branch_category ON dishes(branch_id, category_id, is_available);
CREATE INDEX IF NOT EXISTS ix_dishes_branch_available ON dishes(branch_id, is_available);
CREATE INDEX IF NOT EXISTS ix_dishes_branch_name ON dishes(branch_id, name);

CREATE TABLE IF NOT EXISTS dish_portions (
  id            TEXT PRIMARY KEY,
  dish_id       TEXT NOT NULL REFERENCES dishes(id),
  name          TEXT NOT NULL,
  price         INTEGER NOT NULL,
  is_default    INTEGER NOT NULL DEFAULT 0,
  display_order INTEGER NOT NULL DEFAULT 0,
  is_available  INTEGER NOT NULL DEFAULT 1,
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,
  deleted_at    TEXT,
  synced_at     TEXT,
  sync_version  INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_portions_dish_name ON dish_portions(dish_id, name) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_portion_default ON dish_portions(dish_id) WHERE is_default AND deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS orders (
  id                   TEXT PRIMARY KEY,
  branch_id            TEXT NOT NULL REFERENCES branches(id),
  order_number         TEXT NOT NULL,
  table_id             TEXT REFERENCES tables(id),
  party_label          TEXT,
  service_type         TEXT NOT NULL DEFAULT 'DINE_IN'
                         CHECK (service_type IN ('DINE_IN','TAKEAWAY','DELIVERY')),
  status               TEXT NOT NULL DEFAULT 'OPEN'
                         CHECK (status IN ('OPEN','FIRED','BILLED','SETTLED','CANCELLED')),
  waiter_id            TEXT REFERENCES users(id),
  created_by           TEXT REFERENCES users(id),
  device_id            TEXT REFERENCES devices(id),
  device_label         TEXT,
  guest_count          INTEGER,
  subtotal             INTEGER NOT NULL DEFAULT 0,
  discount_type        TEXT NOT NULL DEFAULT 'NONE' CHECK (discount_type IN ('NONE','AMOUNT','PERCENT')),
  discount_value       INTEGER NOT NULL DEFAULT 0,
  discount_amount      INTEGER NOT NULL DEFAULT 0,
  discount_by          TEXT REFERENCES users(id),
  tax_amount           INTEGER NOT NULL DEFAULT 0,
  cgst_amount          INTEGER NOT NULL DEFAULT 0,
  sgst_amount          INTEGER NOT NULL DEFAULT 0,
  grand_total          INTEGER NOT NULL DEFAULT 0,
  notes                TEXT,
  merged_from_order_id TEXT REFERENCES orders(id),
  split_from_order_id  TEXT REFERENCES orders(id),
  cancelled_reason     TEXT,
  cancelled_by         TEXT REFERENCES users(id),
  business_date        TEXT NOT NULL,
  opened_at            TEXT NOT NULL,
  billed_at            TEXT,
  settled_at           TEXT,
  created_at           TEXT NOT NULL,
  updated_at           TEXT NOT NULL,
  deleted_at           TEXT,
  synced_at            TEXT,
  sync_version         INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_orders_branch_number ON orders(branch_id, order_number);
CREATE INDEX IF NOT EXISTS ix_orders_branch_status ON orders(branch_id, status);
CREATE INDEX IF NOT EXISTS ix_orders_table ON orders(table_id);
CREATE INDEX IF NOT EXISTS ix_orders_waiter ON orders(waiter_id);
CREATE INDEX IF NOT EXISTS ix_orders_branch_opened ON orders(branch_id, opened_at);
CREATE INDEX IF NOT EXISTS ix_orders_branch_business_date ON orders(branch_id, business_date);

CREATE TABLE IF NOT EXISTS kots (
  id             TEXT PRIMARY KEY,
  branch_id      TEXT NOT NULL REFERENCES branches(id),
  order_id       TEXT NOT NULL REFERENCES orders(id),
  kot_number     TEXT NOT NULL,
  round_number   INTEGER NOT NULL DEFAULT 1,
  table_id       TEXT REFERENCES tables(id),
  fired_by       TEXT REFERENCES users(id),
  device_id      TEXT REFERENCES devices(id),
  printer_id     TEXT REFERENCES printers(id),
  printer_label  TEXT,
  print_status   TEXT NOT NULL DEFAULT 'PENDING'
                   CHECK (print_status IN ('PENDING','PRINTED','FAILED','REPRINT_NEEDED')),
  print_attempts INTEGER NOT NULL DEFAULT 0,
  print_error    TEXT,
  fired_at       TEXT NOT NULL,
  printed_at     TEXT,
  created_at     TEXT NOT NULL,
  updated_at     TEXT NOT NULL,
  synced_at      TEXT,
  sync_version   INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_kots_branch_number ON kots(branch_id, kot_number);
CREATE INDEX IF NOT EXISTS ix_kots_order ON kots(order_id);
CREATE INDEX IF NOT EXISTS ix_kots_table ON kots(table_id);

CREATE TABLE IF NOT EXISTS order_lines (
  id                    TEXT PRIMARY KEY,
  order_id              TEXT NOT NULL REFERENCES orders(id),
  dish_id               TEXT NOT NULL REFERENCES dishes(id),
  dish_portion_id       TEXT NOT NULL REFERENCES dish_portions(id),
  dish_name             TEXT NOT NULL,
  portion_name          TEXT NOT NULL,
  unit_price            INTEGER NOT NULL,
  quantity              INTEGER NOT NULL DEFAULT 1,
  line_total            INTEGER NOT NULL,
  billable_quantity     INTEGER NOT NULL,
  billable_total        INTEGER NOT NULL,
  tax_rate              REAL NOT NULL DEFAULT 0,
  tax_amount            INTEGER NOT NULL DEFAULT 0,
  core                  REAL,
  note                  TEXT,
  status                TEXT NOT NULL DEFAULT 'PENDING'
                          CHECK (status IN ('PENDING','FIRED','CANCELLED')),
  kot_id                TEXT REFERENCES kots(id),
  round_number          INTEGER NOT NULL DEFAULT 1,
  cancelled_quantity    INTEGER NOT NULL DEFAULT 0,
  last_cancelled_reason TEXT,
  last_cancelled_by     TEXT REFERENCES users(id),
  last_cancelled_at     TEXT,
  created_at            TEXT NOT NULL,
  updated_at            TEXT NOT NULL,
  deleted_at            TEXT,
  synced_at             TEXT,
  sync_version          INTEGER NOT NULL DEFAULT 0,

  CHECK (cancelled_quantity >= 0 AND cancelled_quantity <= quantity),
  CHECK (billable_quantity = quantity - cancelled_quantity)
);
CREATE INDEX IF NOT EXISTS ix_order_lines_order ON order_lines(order_id);
CREATE INDEX IF NOT EXISTS ix_order_lines_kot ON order_lines(kot_id);
CREATE INDEX IF NOT EXISTS ix_order_lines_order_status ON order_lines(order_id, status);

CREATE TABLE IF NOT EXISTS table_merges (
  id              TEXT PRIMARY KEY,
  branch_id       TEXT NOT NULL REFERENCES branches(id),
  operation       TEXT NOT NULL CHECK (operation IN ('MERGE','SPLIT')),
  source_table_id TEXT REFERENCES tables(id),
  target_table_id TEXT REFERENCES tables(id),
  source_order_id TEXT NOT NULL REFERENCES orders(id),
  target_order_id TEXT NOT NULL REFERENCES orders(id),
  performed_by    TEXT REFERENCES users(id),
  performed_at    TEXT NOT NULL,
  unmerged_at     TEXT,
  unmerged_by     TEXT REFERENCES users(id),
  synced_at       TEXT,
  sync_version    INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_table_merges_branch ON table_merges(branch_id, performed_at);
CREATE INDEX IF NOT EXISTS ix_table_merges_source_order ON table_merges(source_order_id);
CREATE INDEX IF NOT EXISTS ix_table_merges_target_order ON table_merges(target_order_id);

CREATE TABLE IF NOT EXISTS table_merge_lines (
  id             TEXT PRIMARY KEY,
  table_merge_id TEXT NOT NULL REFERENCES table_merges(id),
  order_line_id  TEXT NOT NULL REFERENCES order_lines(id),
  from_order_id  TEXT NOT NULL REFERENCES orders(id),
  to_order_id    TEXT NOT NULL REFERENCES orders(id),
  created_at     TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_merge_lines ON table_merge_lines(table_merge_id, order_line_id);
CREATE INDEX IF NOT EXISTS ix_merge_lines_line ON table_merge_lines(order_line_id);

CREATE TABLE IF NOT EXISTS bills (
  id                  TEXT PRIMARY KEY,
  branch_id           TEXT NOT NULL REFERENCES branches(id),
  order_id            TEXT NOT NULL REFERENCES orders(id),
  bill_number         TEXT,
  table_number        TEXT,
  party_label         TEXT,
  subtotal            INTEGER NOT NULL,
  discount_amount     INTEGER NOT NULL DEFAULT 0,
  taxable_value       INTEGER NOT NULL,
  cgst_amount         INTEGER NOT NULL DEFAULT 0,
  sgst_amount         INTEGER NOT NULL DEFAULT 0,
  rounding_adjustment INTEGER NOT NULL DEFAULT 0,
  grand_total         INTEGER NOT NULL,
  is_saved            INTEGER NOT NULL DEFAULT 0 CHECK (is_saved IN (0,1)),
  status              TEXT NOT NULL DEFAULT 'UNPAID'
                        CHECK (status IN ('UNPAID','PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')),
  is_credit_note      INTEGER NOT NULL DEFAULT 0,
  waiter_marked_paid  INTEGER NOT NULL DEFAULT 0,
  marked_paid_by      TEXT REFERENCES users(id),
  settled_by          TEXT REFERENCES users(id),
  void_reason         TEXT,
  voided_by           TEXT REFERENCES users(id),
  reverses_bill_id    TEXT REFERENCES bills(id),
  printer_id          TEXT REFERENCES printers(id),
  print_status        TEXT CHECK (print_status IN ('PENDING','PRINTED','FAILED','REPRINT_NEEDED')),
  print_attempts      INTEGER NOT NULL DEFAULT 0,
  business_date       TEXT NOT NULL,
  generated_at        TEXT NOT NULL,
  printed_at          TEXT,
  settled_at          TEXT,
  voided_at           TEXT,
  created_at          TEXT NOT NULL,
  updated_at          TEXT NOT NULL,
  synced_at           TEXT,
  sync_version        INTEGER NOT NULL DEFAULT 0,

  CHECK (is_saved = 0 OR bill_number IS NULL),
  CHECK (is_saved = 1 OR bill_number IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_bills_branch_number ON bills(branch_id, bill_number);
CREATE UNIQUE INDEX IF NOT EXISTS ux_bills_order_sale ON bills(order_id) WHERE is_credit_note = 0 AND status != 'VOIDED';
CREATE INDEX IF NOT EXISTS ix_bills_branch_status ON bills(branch_id, status);
CREATE INDEX IF NOT EXISTS ix_bills_order ON bills(order_id);
CREATE INDEX IF NOT EXISTS ix_bills_branch_generated ON bills(branch_id, generated_at);
CREATE INDEX IF NOT EXISTS ix_bills_settlement_queue ON bills(branch_id, is_saved, status, waiter_marked_paid, generated_at);

CREATE TABLE IF NOT EXISTS bill_tax_lines (
  id            TEXT PRIMARY KEY,
  bill_id       TEXT NOT NULL REFERENCES bills(id),
  tax_rate      REAL NOT NULL,
  taxable_value INTEGER NOT NULL,
  cgst_rate     REAL NOT NULL,
  cgst_amount   INTEGER NOT NULL,
  sgst_rate     REAL NOT NULL,
  sgst_amount   INTEGER NOT NULL,
  created_at    TEXT NOT NULL,
  synced_at     TEXT,
  sync_version  INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_bill_tax_lines ON bill_tax_lines(bill_id, tax_rate);

CREATE TABLE IF NOT EXISTS payments (
  id                  TEXT PRIMARY KEY,
  branch_id           TEXT NOT NULL REFERENCES branches(id),
  bill_id             TEXT NOT NULL REFERENCES bills(id),
  method              TEXT NOT NULL CHECK (method IN ('CASH','CARD','UPI','OTHER')),
  amount              INTEGER NOT NULL,
  reference           TEXT,
  received_by         TEXT REFERENCES users(id),
  received_at         TEXT NOT NULL,
  is_reversal         INTEGER NOT NULL DEFAULT 0,
  reverses_payment_id TEXT REFERENCES payments(id),
  refund_reason       TEXT,
  created_at          TEXT NOT NULL,
  updated_at          TEXT NOT NULL,
  synced_at           TEXT,
  sync_version        INTEGER NOT NULL DEFAULT 0,

  CHECK (is_reversal = 0 OR (refund_reason IS NOT NULL AND reverses_payment_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS ix_payments_bill ON payments(bill_id);
CREATE INDEX IF NOT EXISTS ix_payments_branch_received ON payments(branch_id, received_at);

CREATE TABLE IF NOT EXISTS sequences (
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  sequence_type TEXT NOT NULL CHECK (sequence_type IN ('BILL','ORDER','KOT')),
  period        TEXT NOT NULL,
  last_number   INTEGER NOT NULL DEFAULT 0,
  updated_at    TEXT NOT NULL,
  PRIMARY KEY (branch_id, sequence_type, period)
);

CREATE TABLE IF NOT EXISTS reservations (
  id               TEXT PRIMARY KEY,
  branch_id        TEXT NOT NULL REFERENCES branches(id),
  guest_name       TEXT NOT NULL,
  guest_phone      TEXT,
  guest_count      INTEGER NOT NULL,
  reserved_for     TEXT NOT NULL,
  grace_minutes    INTEGER NOT NULL DEFAULT 15,
  auto_release_at  TEXT NOT NULL,
  status           TEXT NOT NULL DEFAULT 'PENDING'
                     CHECK (status IN ('PENDING','SEATED','AUTO_RELEASED','CANCELLED','NO_SHOW')),
  primary_table_id TEXT REFERENCES tables(id),
  order_id         TEXT REFERENCES orders(id),
  created_by       TEXT REFERENCES users(id),
  seated_at        TEXT,
  released_at      TEXT,
  notes            TEXT,
  created_at       TEXT NOT NULL,
  updated_at       TEXT NOT NULL,
  deleted_at       TEXT,
  synced_at        TEXT,
  sync_version     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_reservations_release ON reservations(branch_id, status, auto_release_at);

CREATE TABLE IF NOT EXISTS reservation_tables (
  id             TEXT PRIMARY KEY,
  reservation_id TEXT NOT NULL REFERENCES reservations(id),
  table_id       TEXT NOT NULL REFERENCES tables(id),
  is_primary     INTEGER NOT NULL DEFAULT 0,
  created_at     TEXT NOT NULL,
  synced_at      TEXT,
  sync_version   INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_reservation_tables ON reservation_tables(reservation_id, table_id);
CREATE INDEX IF NOT EXISTS ix_reservation_tables_table ON reservation_tables(table_id);

CREATE TABLE IF NOT EXISTS printer_sections (
  id         TEXT PRIMARY KEY,
  printer_id TEXT NOT NULL REFERENCES printers(id),
  section_id TEXT NOT NULL REFERENCES sections(id)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_printer_sections ON printer_sections(printer_id, section_id);
CREATE INDEX IF NOT EXISTS ix_printer_sections_section ON printer_sections(section_id);

CREATE TABLE IF NOT EXISTS printer_categories (
  id          TEXT PRIMARY KEY,
  printer_id  TEXT NOT NULL REFERENCES printers(id),
  category_id TEXT NOT NULL REFERENCES categories(id)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_printer_categories ON printer_categories(printer_id, category_id);
CREATE INDEX IF NOT EXISTS ix_printer_categories_category ON printer_categories(category_id);

CREATE TABLE IF NOT EXISTS print_jobs (
  id                TEXT PRIMARY KEY,
  branch_id         TEXT NOT NULL REFERENCES branches(id),
  printer_id        TEXT REFERENCES printers(id),
  job_type          TEXT NOT NULL CHECK (job_type IN ('KOT','BILL','TEST')),
  ref_id            TEXT,
  payload           TEXT,
  status            TEXT NOT NULL DEFAULT 'QUEUED'
                      CHECK (status IN ('QUEUED','PRINTING','PRINTED','FAILED','CANCELLED','REPRINT_NEEDED')),
  attempts          INTEGER NOT NULL DEFAULT 0,
  next_attempt_at   TEXT,
  locked_at         TEXT,
  locked_by         TEXT,
  is_reprint        INTEGER NOT NULL DEFAULT 0,
  reprint_of_job_id TEXT REFERENCES print_jobs(id),
  requested_by      TEXT REFERENCES users(id),
  last_error        TEXT,
  created_at        TEXT NOT NULL,
  updated_at        TEXT NOT NULL,
  printed_at        TEXT
);
CREATE INDEX IF NOT EXISTS ix_print_jobs_queue ON print_jobs(printer_id, status, created_at);
CREATE INDEX IF NOT EXISTS ix_print_jobs_retry ON print_jobs(status, next_attempt_at);
CREATE INDEX IF NOT EXISTS ix_print_jobs_ref ON print_jobs(ref_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_print_jobs_one_printing ON print_jobs(printer_id) WHERE status = 'PRINTING';

CREATE TABLE IF NOT EXISTS audit_log (
  id           TEXT PRIMARY KEY,
  branch_id    TEXT NOT NULL REFERENCES branches(id),
  user_id      TEXT REFERENCES users(id),
  action       TEXT NOT NULL,
  entity_type  TEXT,
  entity_id    TEXT,
  before_json  TEXT,
  after_json   TEXT,
  reason       TEXT,
  ip_address   TEXT,
  device_id    TEXT REFERENCES devices(id),
  created_at   TEXT NOT NULL,
  synced_at    TEXT,
  sync_version INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_audit_branch_created ON audit_log(branch_id, created_at);
CREATE INDEX IF NOT EXISTS ix_audit_entity ON audit_log(entity_type, entity_id);

CREATE TABLE IF NOT EXISTS sync_queue (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  entity_type     TEXT NOT NULL,
  entity_id       TEXT NOT NULL,
  operation       TEXT NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE')),
  payload         TEXT NOT NULL,
  sync_version    INTEGER NOT NULL,
  trigger         TEXT NOT NULL DEFAULT 'EVENT'
                    CHECK (trigger IN ('EVENT','RETRY_SWEEP','CATCHUP_SWEEP','DAY_CLOSE')),
  status          TEXT NOT NULL DEFAULT 'PENDING'
                    CHECK (status IN ('PENDING','IN_FLIGHT','SYNCED','FAILED')),
  attempts        INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TEXT,
  last_error      TEXT,
  created_at      TEXT NOT NULL,
  updated_at      TEXT NOT NULL,
  synced_at       TEXT
);
CREATE INDEX IF NOT EXISTS ix_sync_queue_retry ON sync_queue(status, next_attempt_at);
CREATE INDEX IF NOT EXISTS ix_sync_queue_drain ON sync_queue(status, created_at);

CREATE TABLE IF NOT EXISTS sync_state (
  id                    INTEGER PRIMARY KEY CHECK (id = 1),
  last_push_at          TEXT,
  last_pull_at          TEXT,
  last_pull_cursor      TEXT,
  last_catchup_sweep_at TEXT,
  last_retry_sweep_at   TEXT,
  pending_count         INTEGER NOT NULL DEFAULT 0,
  is_online             INTEGER NOT NULL DEFAULT 0,
  consecutive_failures  INTEGER NOT NULL DEFAULT 0,
  last_error            TEXT,
  updated_at            TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS daily_sales_aggregates (
  id             TEXT PRIMARY KEY,
  branch_id      TEXT NOT NULL REFERENCES branches(id),
  business_date  TEXT NOT NULL,
  dish_id        TEXT,
  dish_name      TEXT,
  portion_name   TEXT,
  category_name  TEXT,
  service_type   TEXT NOT NULL CHECK (service_type IN ('DINE_IN','TAKEAWAY','DELIVERY','ALL')),
  qty_sold       INTEGER NOT NULL DEFAULT 0,
  core_consumed  REAL NOT NULL DEFAULT 0,
  order_count    INTEGER NOT NULL DEFAULT 0,
  gross_revenue  INTEGER NOT NULL DEFAULT 0,
  discount_total INTEGER NOT NULL DEFAULT 0,
  tax_total      INTEGER NOT NULL DEFAULT 0,
  net_revenue    INTEGER NOT NULL DEFAULT 0,
  avg_rate       INTEGER NOT NULL DEFAULT 0,
  qty_wasted     INTEGER NOT NULL DEFAULT 0,
  core_wasted    REAL NOT NULL DEFAULT 0,
  waste_value    INTEGER NOT NULL DEFAULT 0,
  computed_at    TEXT NOT NULL,
  synced_at      TEXT,
  sync_version   INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_daily_aggregates ON daily_sales_aggregates(branch_id, business_date, dish_id, service_type)
  WHERE dish_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_daily_aggregates_total ON daily_sales_aggregates(branch_id, business_date, service_type)
  WHERE dish_id IS NULL;
CREATE INDEX IF NOT EXISTS ix_daily_aggregates_date ON daily_sales_aggregates(branch_id, business_date);

CREATE TABLE IF NOT EXISTS waste_events (
  id            TEXT PRIMARY KEY,
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  business_date TEXT NOT NULL,
  order_id      TEXT,
  order_line_id TEXT,
  dish_id       TEXT,
  dish_name     TEXT NOT NULL,
  portion_name  TEXT NOT NULL,
  quantity      INTEGER NOT NULL,
  core_wasted   REAL,
  unit_price    INTEGER NOT NULL,
  waste_value   INTEGER NOT NULL,
  reason        TEXT,
  cancelled_by  TEXT REFERENCES users(id),
  kot_id        TEXT NOT NULL,
  cancelled_at  TEXT NOT NULL,
  synced_at     TEXT,
  sync_version  INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_waste_branch_date ON waste_events(branch_id, business_date);
CREATE INDEX IF NOT EXISTS ix_waste_dish ON waste_events(dish_id);
CREATE INDEX IF NOT EXISTS ix_waste_line ON waste_events(order_line_id);

CREATE TABLE IF NOT EXISTS trading_extensions (
  id            TEXT PRIMARY KEY,
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  business_date TEXT NOT NULL,
  extended_to   TEXT NOT NULL,
  reason        TEXT,
  extended_by   TEXT REFERENCES users(id),
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_trading_extensions_night ON trading_extensions(branch_id, business_date);

CREATE TABLE IF NOT EXISTS branch_deletions (
  branch_id       TEXT PRIMARY KEY,
  branch_code     TEXT NOT NULL,
  branch_name     TEXT NOT NULL,
  requested_at    TEXT NOT NULL,
  cloud_purged_at TEXT NOT NULL,
  local_purged_at TEXT,
  updated_at      TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS archived_periods (
  id           TEXT PRIMARY KEY,
  branch_id    TEXT NOT NULL REFERENCES branches(id),
  from_date    TEXT NOT NULL,
  to_date      TEXT NOT NULL,
  bill_count   INTEGER NOT NULL,
  grand_total  INTEGER NOT NULL,
  archived_by  TEXT NOT NULL REFERENCES users(id),
  archived_at  TEXT NOT NULL,
  CHECK (from_date <= to_date)
);
CREATE INDEX IF NOT EXISTS ix_archived_periods_branch ON archived_periods(branch_id, from_date, to_date);
