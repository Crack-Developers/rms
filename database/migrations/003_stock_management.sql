-- CampBee RMS — Migration 003: Raw & Cooked Stock Management
-- Adds branch-scoped raw stock items, cooked stock items (optionally mapped to dishes/portions),
-- immutable stock movement history, and per-order deduction idempotency tracking.

CREATE TABLE IF NOT EXISTS raw_stock_items (
  id           TEXT PRIMARY KEY,
  branch_id    TEXT NOT NULL REFERENCES branches(id),
  name         TEXT NOT NULL,
  unit         TEXT NOT NULL,
  quantity     REAL NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  notes        TEXT,
  created_by   TEXT REFERENCES users(id),
  updated_by   TEXT REFERENCES users(id),
  created_at   TEXT NOT NULL,
  updated_at   TEXT NOT NULL,
  deleted_at   TEXT,
  synced_at    TEXT,
  sync_version INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_raw_stock_branch_name
  ON raw_stock_items(branch_id, lower(name)) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_raw_stock_branch
  ON raw_stock_items(branch_id, deleted_at, name);

CREATE TABLE IF NOT EXISTS cooked_stock_items (
  id              TEXT PRIMARY KEY,
  branch_id       TEXT NOT NULL REFERENCES branches(id),
  dish_id         TEXT REFERENCES dishes(id),
  dish_portion_id TEXT REFERENCES dish_portions(id),
  name            TEXT NOT NULL,
  unit            TEXT NOT NULL DEFAULT 'portions',
  quantity        REAL NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  notes           TEXT,
  created_by      TEXT REFERENCES users(id),
  updated_by      TEXT REFERENCES users(id),
  created_at      TEXT NOT NULL,
  updated_at      TEXT NOT NULL,
  deleted_at      TEXT,
  synced_at       TEXT,
  sync_version    INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_cooked_stock_branch_name
  ON cooked_stock_items(branch_id, lower(name)) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_cooked_stock_branch_portion
  ON cooked_stock_items(branch_id, dish_portion_id) WHERE dish_portion_id IS NOT NULL AND deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_cooked_stock_branch_dish_all
  ON cooked_stock_items(branch_id, dish_id) WHERE dish_id IS NOT NULL AND dish_portion_id IS NULL AND deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_cooked_stock_branch
  ON cooked_stock_items(branch_id, deleted_at, name);

CREATE TABLE IF NOT EXISTS stock_movements (
  id                TEXT PRIMARY KEY,
  branch_id         TEXT NOT NULL REFERENCES branches(id),
  stock_type        TEXT NOT NULL CHECK (stock_type IN ('RAW','COOKED')),
  item_id           TEXT NOT NULL,
  item_name         TEXT NOT NULL,
  unit              TEXT NOT NULL,
  movement_type     TEXT NOT NULL CHECK (movement_type IN ('INITIAL','ADD','REDUCE','SET','SALE_DEDUCTION')),
  delta             REAL NOT NULL,
  previous_quantity REAL NOT NULL,
  new_quantity      REAL NOT NULL,
  order_id          TEXT REFERENCES orders(id),
  order_number      TEXT,
  bill_id           TEXT REFERENCES bills(id),
  reason            TEXT,
  performed_by      TEXT REFERENCES users(id),
  performed_by_name TEXT,
  created_at        TEXT NOT NULL,
  synced_at         TEXT,
  sync_version      INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_stock_movements_branch_type_created
  ON stock_movements(branch_id, stock_type, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_stock_movements_item
  ON stock_movements(item_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_stock_movements_order
  ON stock_movements(order_id) WHERE order_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS stock_order_deductions (
  order_id      TEXT PRIMARY KEY REFERENCES orders(id),
  branch_id     TEXT NOT NULL REFERENCES branches(id),
  bill_id       TEXT REFERENCES bills(id),
  deducted_at   TEXT NOT NULL,
  warnings_json TEXT
);
CREATE INDEX IF NOT EXISTS ix_stock_order_deductions_branch
  ON stock_order_deductions(branch_id, deducted_at DESC);
