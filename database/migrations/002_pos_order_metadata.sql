-- CampBee RMS — Migration 002: POS Order Metadata & Section/Table Descriptions
-- Backward-compatible additive columns for guest details, discount reason, and floor descriptions.

ALTER TABLE sections ADD COLUMN description TEXT;
ALTER TABLE tables ADD COLUMN description TEXT;
ALTER TABLE orders ADD COLUMN adults_count INTEGER;
ALTER TABLE orders ADD COLUMN children_count INTEGER;
ALTER TABLE orders ADD COLUMN customer_name TEXT;
ALTER TABLE orders ADD COLUMN customer_phone TEXT;
ALTER TABLE orders ADD COLUMN discount_reason TEXT;
ALTER TABLE orders ADD COLUMN closed_at TEXT;
