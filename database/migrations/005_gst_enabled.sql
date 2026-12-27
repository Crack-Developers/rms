-- CampBee RMS — Migration 005: GST On/Off Toggle
-- Adds branch-level gst_enabled flag (1 = GST enabled, 0 = GST disabled / no CGST & SGST).

ALTER TABLE branch_settings ADD COLUMN gst_enabled INTEGER NOT NULL DEFAULT 1 CHECK (gst_enabled IN (0, 1));
