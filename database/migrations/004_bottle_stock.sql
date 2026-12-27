-- CampBee RMS — Migration 004: RestoBar Bottle Menu & Bottle Stock Management
-- Adds item_type and bottle_size_ml to dishes, serve_ml and deduction_qty to dish_portions,
-- creates bottle_stock_items (UNIT or ML tracking), and expands stock_movements to include 'BOTTLE'.

ALTER TABLE dishes ADD COLUMN item_type TEXT NOT NULL DEFAULT 'FOOD' CHECK (item_type IN ('FOOD','BOTTLE'));
ALTER TABLE dishes ADD COLUMN bottle_size_ml INTEGER;

ALTER TABLE dish_portions ADD COLUMN serve_ml INTEGER;
ALTER TABLE dish_portions ADD COLUMN deduction_qty REAL;

CREATE TABLE IF NOT EXISTS bottle_stock_items (
  id                  TEXT PRIMARY KEY,
  branch_id           TEXT NOT NULL REFERENCES branches(id),
  dish_id             TEXT REFERENCES dishes(id),
  dish_portion_id     TEXT REFERENCES dish_portions(id),
  name                TEXT NOT NULL,
  tracking_mode       TEXT NOT NULL DEFAULT 'UNIT' CHECK (tracking_mode IN ('UNIT','ML')),
  bottle_size_ml      INTEGER,
  unit                TEXT NOT NULL DEFAULT 'bottles',
  quantity            REAL NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  low_stock_threshold REAL CHECK (low_stock_threshold IS NULL OR low_stock_threshold >= 0),
  notes               TEXT,
  created_by          TEXT REFERENCES users(id),
  updated_by          TEXT REFERENCES users(id),
  created_at          TEXT NOT NULL,
  updated_at          TEXT NOT NULL,
  deleted_at          TEXT,
  synced_at           TEXT,
  sync_version        INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_bottle_stock_branch_name
  ON bottle_stock_items(branch_id, lower(name)) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_bottle_stock_branch_portion
  ON bottle_stock_items(branch_id, dish_portion_id) WHERE dish_portion_id IS NOT NULL AND deleted_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_bottle_stock_branch_dish_all
  ON bottle_stock_items(branch_id, dish_id) WHERE dish_id IS NOT NULL AND dish_portion_id IS NULL AND deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_bottle_stock_branch
  ON bottle_stock_items(branch_id, deleted_at, name);

-- Recreate stock_movements so stock_type CHECK constraint includes 'BOTTLE' while preserving all rows.
CREATE TABLE stock_movements_new (
  id                TEXT PRIMARY KEY,
  branch_id         TEXT NOT NULL REFERENCES branches(id),
  stock_type        TEXT NOT NULL CHECK (stock_type IN ('RAW','COOKED','BOTTLE')),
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

INSERT INTO stock_movements_new (
  id, branch_id, stock_type, item_id, item_name, unit, movement_type, delta,
  previous_quantity, new_quantity, order_id, order_number, bill_id, reason,
  performed_by, performed_by_name, created_at, synced_at, sync_version
)
SELECT
  id, branch_id, stock_type, item_id, item_name, unit, movement_type, delta,
  previous_quantity, new_quantity, order_id, order_number, bill_id, reason,
  performed_by, performed_by_name, created_at, synced_at, sync_version
FROM stock_movements;

DROP TABLE stock_movements;
ALTER TABLE stock_movements_new RENAME TO stock_movements;

CREATE INDEX IF NOT EXISTS ix_stock_movements_branch_type_created
  ON stock_movements(branch_id, stock_type, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_stock_movements_item
  ON stock_movements(item_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_stock_movements_order
  ON stock_movements(order_id) WHERE order_id IS NOT NULL;
