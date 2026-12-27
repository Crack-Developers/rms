-- CampBee RMS — Migration 007: Separate Food and Bottle Categories
-- Adds item_type ('FOOD' | 'BOTTLE') to categories so Food and Bottle menus
-- each have their own independent categories and dishes.

ALTER TABLE categories ADD COLUMN item_type TEXT NOT NULL DEFAULT 'FOOD' CHECK (item_type IN ('FOOD', 'BOTTLE'));

-- Auto-classify any existing category that contains ONLY bottle items as BOTTLE.
UPDATE categories
SET item_type = 'BOTTLE'
WHERE deleted_at IS NULL
  AND EXISTS (
    SELECT 1 FROM dishes d WHERE d.category_id = categories.id AND d.deleted_at IS NULL AND d.item_type = 'BOTTLE'
  )
  AND NOT EXISTS (
    SELECT 1 FROM dishes d WHERE d.category_id = categories.id AND d.deleted_at IS NULL AND d.item_type != 'BOTTLE'
  );
