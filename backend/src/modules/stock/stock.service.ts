import { randomUUID } from 'node:crypto';
import type { SqliteDb } from '../../db/connection.js';
import { nowIso } from '../../common/time.js';
import { recordAudit } from '../../common/audit.js';

export type StockType = 'RAW' | 'COOKED';
export type StockMovementType = 'INITIAL' | 'ADD' | 'REDUCE' | 'SET' | 'SALE_DEDUCTION';

export interface StockWarning {
  itemId: string;
  itemName: string;
  dishName: string;
  portionName: string;
  unit: string;
  requestedQuantity: number;
  availableQuantity: number;
  deductedQuantity: number;
  shortageQuantity: number;
  message: string;
}

export interface DeductCookedStockInput {
  branchId: string;
  orderId: string;
  billId?: string | null;
  userId?: string | null;
  userName?: string | null;
}

export interface DeductCookedStockResult {
  alreadyDeducted: boolean;
  deductions: number;
  warnings: StockWarning[];
}

export function roundQty(value: number): number {
  const rounded = Math.round(value * 1000) / 1000;
  return Object.is(rounded, -0) ? 0 : rounded;
}

export function formatQty(value: number): string {
  const r = roundQty(value);
  return Number.isInteger(r) ? String(r) : String(r);
}

/**
 * Deducts cooked stock for a successfully completed/settled order.
 *
 * Guarantees:
 * - Strictly idempotent per orderId via `stock_order_deductions` table.
 * - Must be called inside the same SQLite transaction that settles/closes the order.
 * - Only deducts for lines with an explicit cooked stock mapping (portion-specific first,
 *   then dish-wide). Unmapped items are safely ignored and never deduct unrelated stock.
 * - Never allows negative stock; clamps at 0 and returns structured warnings for any shortage.
 * - Records immutable `stock_movements` history entries (including order number & user).
 */
export function deductCookedStockForOrder(
  db: SqliteDb,
  input: DeductCookedStockInput
): DeductCookedStockResult {
  const existing = db
    .prepare('SELECT order_id FROM stock_order_deductions WHERE order_id = ?')
    .get(input.orderId) as { order_id: string } | undefined;

  if (existing) {
    return { alreadyDeducted: true, deductions: 0, warnings: [] };
  }

  const order = db
    .prepare('SELECT id, branch_id, order_number, status FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
    .get(input.orderId, input.branchId) as
    | { id: string; branch_id: string; order_number: string; status: string }
    | undefined;

  if (!order || order.status === 'CANCELLED') {
    return { alreadyDeducted: false, deductions: 0, warnings: [] };
  }

  const lines = db
    .prepare(
      `SELECT ol.dish_id, ol.dish_portion_id, ol.dish_name, ol.portion_name, ol.billable_quantity
       FROM order_lines ol
       WHERE ol.order_id = ? AND ol.deleted_at IS NULL AND ol.status != 'CANCELLED' AND ol.billable_quantity > 0`
    )
    .all(input.orderId) as Array<{
    dish_id: string;
    dish_portion_id: string;
    dish_name: string;
    portion_name: string;
    billable_quantity: number;
  }>;

  const findPortionMapping = db.prepare(
    `SELECT id, name, unit, quantity
     FROM cooked_stock_items
     WHERE branch_id = ? AND dish_portion_id = ? AND deleted_at IS NULL
     LIMIT 1`
  );
  const findDishMapping = db.prepare(
    `SELECT id, name, unit, quantity
     FROM cooked_stock_items
     WHERE branch_id = ? AND dish_id = ? AND dish_portion_id IS NULL AND deleted_at IS NULL
     LIMIT 1`
  );

  type AggregatedNeed = {
    itemId: string;
    itemName: string;
    unit: string;
    dishName: string;
    portionName: string;
    requestedQty: number;
  };
  const needs = new Map<string, AggregatedNeed>();

  for (const line of lines) {
    const mapped = (findPortionMapping.get(input.branchId, line.dish_portion_id) ??
      findDishMapping.get(input.branchId, line.dish_id)) as
      | { id: string; name: string; unit: string; quantity: number }
      | undefined;

    if (!mapped) continue;

    const current = needs.get(mapped.id);
    if (current) {
      current.requestedQty = roundQty(current.requestedQty + line.billable_quantity);
    } else {
      needs.set(mapped.id, {
        itemId: mapped.id,
        itemName: mapped.name,
        unit: mapped.unit,
        dishName: line.dish_name,
        portionName: line.portion_name,
        requestedQty: roundQty(line.billable_quantity),
      });
    }
  }

  const ts = nowIso();
  const warnings: StockWarning[] = [];
  let deductions = 0;

  const selectStock = db.prepare(
    'SELECT id, name, unit, quantity FROM cooked_stock_items WHERE id = ? AND branch_id = ? AND deleted_at IS NULL'
  );
  const updateStock = db.prepare(
    `UPDATE cooked_stock_items
     SET quantity = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1
     WHERE id = ? AND branch_id = ?`
  );
  const insertMovement = db.prepare(
    `INSERT INTO stock_movements
      (id, branch_id, stock_type, item_id, item_name, unit, movement_type, delta, previous_quantity, new_quantity,
       order_id, order_number, bill_id, reason, performed_by, performed_by_name, created_at, sync_version)
     VALUES (?, ?, 'COOKED', ?, ?, ?, 'SALE_DEDUCTION', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
  );

  for (const need of needs.values()) {
    const stock = selectStock.get(need.itemId, input.branchId) as
      | { id: string; name: string; unit: string; quantity: number }
      | undefined;
    if (!stock) continue;

    const prevQty = roundQty(stock.quantity);
    const newQty = Math.max(0, roundQty(prevQty - need.requestedQty));
    const deductedQty = roundQty(prevQty - newQty);
    const shortageQty = roundQty(need.requestedQty - deductedQty);
    const delta = roundQty(newQty - prevQty);

    let reason = `Order ${order.order_number} completed (sold ${formatQty(need.requestedQty)} ${stock.unit})`;
    if (shortageQty > 0) {
      const msg = `Insufficient cooked stock for ${stock.name}: sold ${formatQty(need.requestedQty)} ${stock.unit}, only ${formatQty(prevQty)} available. Stock set to 0 (shortage: ${formatQty(shortageQty)} ${stock.unit}).`;
      warnings.push({
        itemId: stock.id,
        itemName: stock.name,
        dishName: need.dishName,
        portionName: need.portionName,
        unit: stock.unit,
        requestedQuantity: need.requestedQty,
        availableQuantity: prevQty,
        deductedQuantity: deductedQty,
        shortageQuantity: shortageQty,
        message: msg,
      });
      reason = `Order ${order.order_number} completed (sold ${formatQty(need.requestedQty)} ${stock.unit}; insufficient stock: available ${formatQty(prevQty)}, shortage ${formatQty(shortageQty)}, clamped to 0)`;
    }

    updateStock.run(newQty, input.userId ?? null, ts, stock.id, input.branchId);
    insertMovement.run(
      randomUUID(),
      input.branchId,
      stock.id,
      stock.name,
      stock.unit,
      delta,
      prevQty,
      newQty,
      order.id,
      order.order_number,
      input.billId ?? null,
      reason,
      input.userId ?? null,
      input.userName ?? null,
      ts
    );

    recordAudit(db, {
      branchId: input.branchId,
      userId: input.userId ?? null,
      action: shortageQty > 0 ? 'COOKED_STOCK_SHORTAGE_DEDUCTED' : 'COOKED_STOCK_SALE_DEDUCTED',
      entityType: 'cooked_stock_items',
      entityId: stock.id,
      before: { quantity: prevQty },
      after: { quantity: newQty, requestedQty: need.requestedQty, deductedQty, shortageQty, orderNumber: order.order_number },
      reason,
    });

    deductions += 1;
  }

  db.prepare(
    `INSERT INTO stock_order_deductions (order_id, branch_id, bill_id, deducted_at, warnings_json)
     VALUES (?, ?, ?, ?, ?)`
  ).run(
    order.id,
    input.branchId,
    input.billId ?? null,
    ts,
    warnings.length > 0 ? JSON.stringify(warnings) : null
  );

  return { alreadyDeducted: false, deductions, warnings };
}
