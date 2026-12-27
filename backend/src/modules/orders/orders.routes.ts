import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, ForbiddenError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { calculateBill, type DiscountType } from '../../common/money.js';
import { allocateKotNumber, allocateOrderNumber } from '../../common/sequences.js';
import { computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';
import { formatKotTicketText, type PrintingService } from '../printing/printing.service.js';
import { deductStockForOrder } from '../stock/stock.service.js';

export function recalculateOrderTotals(db: SqliteDb, orderId: string, branchId: string): void {
  const order = db.prepare('SELECT discount_type, discount_value FROM orders WHERE id = ?').get(orderId) as
    | { discount_type: DiscountType; discount_value: number }
    | undefined;
  if (!order) return;

  const settings = db
    .prepare('SELECT gst_enabled, tax_inclusive, round_grand_total FROM branch_settings WHERE branch_id = ?')
    .get(branchId) as { gst_enabled?: number; tax_inclusive: number; round_grand_total: number } | undefined;

  const lines = db
    .prepare(
      "SELECT billable_total, tax_rate FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED' AND billable_quantity > 0"
    )
    .all(orderId) as Array<{ billable_total: number; tax_rate: number }>;

  const calc = calculateBill({
    lines: lines.map((l) => ({ billableTotal: l.billable_total, taxRate: l.tax_rate })),
    discountType: order.discount_type,
    discountValue: order.discount_value,
    gstEnabled: Boolean(settings?.gst_enabled ?? 1),
    taxInclusive: Boolean(settings?.tax_inclusive),
    roundGrandTotal: Boolean(settings?.round_grand_total ?? 1),
  });

  db.prepare(
    `UPDATE orders
     SET subtotal = ?, discount_amount = ?, tax_amount = ?, cgst_amount = ?, sgst_amount = ?, grand_total = ?, updated_at = ?
     WHERE id = ?`
  ).run(
    calc.subtotal,
    calc.discountAmount,
    calc.taxAmount,
    calc.cgstAmount,
    calc.sgstAmount,
    calc.grandTotal,
    nowIso(),
    orderId
  );

  // Keep any linked UNPAID bill (and its tax lines) synchronized after dish cancellations.
  const unpaidBill = db
    .prepare("SELECT id FROM bills WHERE order_id = ? AND is_credit_note = 0 AND status = 'UNPAID' ORDER BY created_at DESC LIMIT 1")
    .get(orderId) as { id: string } | undefined;
  if (unpaidBill) {
    const ts = nowIso();
    db.prepare(
      `UPDATE bills
       SET subtotal = ?, discount_amount = ?, taxable_value = ?, cgst_amount = ?, sgst_amount = ?,
           rounding_adjustment = ?, grand_total = ?, updated_at = ?, sync_version = sync_version + 1
       WHERE id = ?`
    ).run(
      calc.subtotal,
      calc.discountAmount,
      calc.taxableValue,
      calc.cgstAmount,
      calc.sgstAmount,
      calc.roundingAdjustment,
      calc.grandTotal,
      ts,
      unpaidBill.id
    );
    db.prepare('DELETE FROM bill_tax_lines WHERE bill_id = ?').run(unpaidBill.id);
    for (const tl of calc.taxLines) {
      db.prepare(
        `INSERT INTO bill_tax_lines
          (id, bill_id, tax_rate, taxable_value, cgst_rate, cgst_amount, sgst_rate, sgst_amount, created_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(randomUUID(), unpaidBill.id, tl.taxRate, tl.taxableValue, tl.cgstRate, tl.cgstAmount, tl.sgstRate, tl.sgstAmount, ts);
    }
  }
}

export function registerOrderRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub,
  printingService: PrintingService
): void {
  const { requireAuth } = createAuthMiddleware(db, config);

  function loadOrderDetail(orderId: string, branchId: string) {
    const order = db
      .prepare(
        `SELECT o.*, t.table_number, t.section_id, t.status as table_status, t.capacity as table_capacity,
                t.hold_reason, t.held_until, s.name as section_name, u.full_name as waiter_name
         FROM orders o
         LEFT JOIN tables t ON t.id = o.table_id
         LEFT JOIN sections s ON s.id = t.section_id
         LEFT JOIN users u ON u.id = o.waiter_id
         WHERE o.id = ? AND o.branch_id = ? AND o.deleted_at IS NULL`
      )
      .get(orderId, branchId) as Record<string, unknown> | undefined;
    if (!order) throw new NotFoundError('Order not found');

    const lines = db
      .prepare(
        `SELECT ol.*, k.kot_number, k.print_status as kot_print_status
         FROM order_lines ol
         LEFT JOIN kots k ON k.id = ol.kot_id
         WHERE ol.order_id = ? AND ol.deleted_at IS NULL
         ORDER BY ol.created_at ASC`
      )
      .all(orderId);
    const kots = db
      .prepare('SELECT * FROM kots WHERE order_id = ? ORDER BY round_number ASC, fired_at ASC')
      .all(orderId);
    const bill = db
      .prepare("SELECT * FROM bills WHERE order_id = ? AND is_credit_note = 0 AND status != 'VOIDED' ORDER BY created_at DESC LIMIT 1")
      .get(orderId);
    const payments = bill
      ? db.prepare('SELECT * FROM payments WHERE bill_id = ? ORDER BY received_at ASC').all((bill as { id: string }).id)
      : [];
    const auditHistory = db
      .prepare(
        `SELECT al.*, u.full_name as actor_name
         FROM audit_log al
         LEFT JOIN users u ON u.id = al.user_id
         WHERE al.branch_id = ? AND ((al.entity_type = 'orders' AND al.entity_id = ?) OR (al.entity_type = 'bills' AND al.entity_id = ?))
         ORDER BY al.created_at DESC LIMIT 50`
      )
      .all(branchId, orderId, (bill as { id: string } | undefined)?.id ?? '');

    return { order, lines, kots, bill: bill ?? null, payments, auditHistory };
  }

  app.get('/orders', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        status: z.string().optional(),
        tableId: z.string().uuid().optional(),
        activeOnly: z.enum(['true', 'false']).optional(),
      })
      .parse(request.query);

    const activeFilter = query.activeOnly === 'true' ? 1 : 0;
    const orders = db
      .prepare(
        `SELECT o.*, t.table_number, u.full_name as waiter_name,
                (SELECT COUNT(*) FROM order_lines ol WHERE ol.order_id = o.id AND ol.status = 'PENDING' AND ol.deleted_at IS NULL) as pending_line_count,
                (SELECT COUNT(*) FROM order_lines ol WHERE ol.order_id = o.id AND ol.status = 'FIRED' AND ol.deleted_at IS NULL) as fired_line_count
         FROM orders o
         LEFT JOIN tables t ON t.id = o.table_id
         LEFT JOIN users u ON u.id = o.waiter_id
         WHERE o.branch_id = ? AND o.deleted_at IS NULL
           AND (? IS NULL OR o.status = ?)
           AND (? IS NULL OR o.table_id = ?)
           AND (? = 0 OR o.status IN ('OPEN','FIRED','BILLED'))
         ORDER BY o.opened_at DESC LIMIT 200`
      )
      .all(branchId, query.status ?? null, query.status ?? null, query.tableId ?? null, query.tableId ?? null, activeFilter);

    return { orders };
  });

  app.get('/orders/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    return loadOrderDetail(id, branchId);
  });

  app.post('/orders', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        tableId: z.string().uuid().optional().nullable(),
        serviceType: z.enum(['DINE_IN', 'TAKEAWAY', 'DELIVERY']).default('DINE_IN'),
        guestCount: z.coerce.number().int().min(1).max(100).default(2),
        adultsCount: z.coerce.number().int().min(0).max(100).optional().nullable(),
        childrenCount: z.coerce.number().int().min(0).max(100).optional().nullable(),
        customerName: z.string().trim().max(100).optional().nullable(),
        customerPhone: z.string().trim().max(25).optional().nullable(),
        allowCapacityOverride: z.boolean().default(false),
        waiterId: z.string().uuid().optional().nullable(),
        partyLabel: z.string().trim().max(40).optional().nullable(),
        notes: z.string().trim().max(300).optional().nullable(),
        lines: z
          .array(
            z.object({
              dishId: z.string().uuid(),
              dishPortionId: z.string().uuid(),
              quantity: z.coerce.number().int().min(1).max(200),
              note: z.string().trim().max(200).optional().nullable(),
            })
          )
          .optional()
          .default([]),
      })
      .parse(request.body);

    if (body.serviceType === 'DINE_IN' && !body.tableId) {
      throw new BadRequestError('Table is required for DINE_IN orders');
    }

    const ts = nowIso();
    const orderId = randomUUID();

    const detail = withTransaction(db, () => {
      if (body.tableId) {
        const tbl = db
          .prepare('SELECT id, table_number, status, capacity, live_order_count FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
          .get(body.tableId, branchId) as
          | { id: string; table_number: string; status: string; capacity: number; live_order_count: number }
          | undefined;
        if (!tbl) throw new NotFoundError('Table not found');
        if (tbl.status === 'ON_HOLD') {
          throw new ConflictError('Table is currently on hold; resume or release hold before opening a new order');
        }
        if (tbl.status !== 'AVAILABLE' || tbl.live_order_count > 0) {
          throw new ConflictError(`Table ${tbl.table_number} already has an active order or is ${tbl.status}`);
        }
        if (body.guestCount > tbl.capacity) {
          if (!body.allowCapacityOverride || request.actor!.role === 'WAITER') {
            throw new BadRequestError(
              `Guest count (${body.guestCount}) exceeds table capacity (${tbl.capacity}). Enable authorized override if extra seating is arranged.`,
              'CAPACITY_EXCEEDED'
            );
          }
        }
      }

      const settings = db.prepare('SELECT business_day_start FROM branch_settings WHERE branch_id = ?').get(branchId) as {
        business_day_start: string;
      };
      const businessDate = computeBusinessDate(new Date(), settings?.business_day_start ?? '03:00');
      const orderNumber = allocateOrderNumber(db, branchId);
      const waiterId =
        body.waiterId ?? (request.actor!.role === 'WAITER' ? request.actor!.userId : request.actor!.userId);

      db.prepare(
        `INSERT INTO orders
          (id, branch_id, order_number, table_id, party_label, service_type, status, waiter_id, created_by, device_id, guest_count, adults_count, children_count, customer_name, customer_phone, notes, business_date, opened_at, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, 'OPEN', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(
        orderId,
        branchId,
        orderNumber,
        body.tableId ?? null,
        body.partyLabel ?? null,
        body.serviceType,
        waiterId,
        request.actor!.userId,
        request.actor!.deviceId,
        body.guestCount,
        body.adultsCount ?? null,
        body.childrenCount ?? null,
        body.customerName ?? null,
        body.customerPhone ?? null,
        body.notes ?? null,
        businessDate,
        ts,
        ts,
        ts
      );

      for (const item of body.lines) {
        insertOrderLine(db, branchId, orderId, item, ts);
      }
      recalculateOrderTotals(db, orderId, branchId);

      if (body.tableId) {
        db.prepare(
          "UPDATE tables SET status = 'OCCUPIED', live_order_count = live_order_count + 1, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
        ).run(ts, body.tableId);
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'ORDER_CREATED',
        entityType: 'orders',
        entityId: orderId,
        after: { orderNumber, tableId: body.tableId, guestCount: body.guestCount, customerName: body.customerName },
        ipAddress: request.ip,
      });

      const full = loadOrderDetail(orderId, branchId);
      enqueueSync(db, 'orders', orderId, 'INSERT', full.order);
      return full;
    });

    realtime.emitBranch(branchId, 'order:created', detail);
    if (body.tableId) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: body.tableId, status: 'OCCUPIED' });
    }
    return reply.status(201).send(detail);
  });

  function insertOrderLine(
    database: SqliteDb,
    branchId: string,
    orderId: string,
    item: { dishId: string; dishPortionId: string; quantity: number; note?: string | null },
    ts: string
  ): string {
    const portion = database
      .prepare(
        `SELECT dp.id as portion_id, dp.name as portion_name, dp.price, dp.is_available as portion_available,
                d.id as dish_id, d.name as dish_name, d.tax_rate, d.core, d.is_available as dish_available
         FROM dish_portions dp
         JOIN dishes d ON d.id = dp.dish_id
         WHERE dp.id = ? AND d.id = ? AND d.branch_id = ? AND d.deleted_at IS NULL AND dp.deleted_at IS NULL`
      )
      .get(item.dishPortionId, item.dishId, branchId) as
      | {
          portion_id: string;
          portion_name: string;
          price: number;
          portion_available: number;
          dish_id: string;
          dish_name: string;
          tax_rate: number;
          core: number | null;
          dish_available: number;
        }
      | undefined;

    if (!portion) throw new NotFoundError('Dish or portion not found');
    if (!portion.dish_available || !portion.portion_available) {
      throw new ConflictError(`${portion.dish_name} (${portion.portion_name}) is currently out of stock`);
    }

    const lineId = randomUUID();
    const total = portion.price * item.quantity;
    database
      .prepare(
        `INSERT INTO order_lines
          (id, order_id, dish_id, dish_portion_id, dish_name, portion_name, unit_price, quantity, line_total, billable_quantity, billable_total, tax_rate, tax_amount, core, note, status, round_number, cancelled_quantity, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 'PENDING', 1, 0, ?, ?, 1)`
      )
      .run(
        lineId,
        orderId,
        portion.dish_id,
        portion.portion_id,
        portion.dish_name,
        portion.portion_name,
        portion.price,
        item.quantity,
        total,
        item.quantity,
        total,
        portion.tax_rate,
        portion.core,
        item.note ?? null,
        ts,
        ts
      );
    return lineId;
  }

  app.patch('/orders/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        guestCount: z.coerce.number().int().min(1).max(100).optional(),
        waiterId: z.string().uuid().optional().nullable(),
        partyLabel: z.string().trim().max(40).optional().nullable(),
        customerName: z.string().trim().max(100).optional().nullable(),
        customerPhone: z.string().trim().max(25).optional().nullable(),
        notes: z.string().trim().max(300).optional().nullable(),
        discountType: z.enum(['NONE', 'AMOUNT', 'PERCENT']).optional(),
        discountValue: z.coerce.number().int().min(0).optional(),
        discountReason: z.string().trim().max(200).optional().nullable(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Order not found');
    if (['SETTLED', 'CANCELLED'].includes(existing.status as string)) {
      throw new ConflictError(`Cannot modify a ${existing.status} order`);
    }

    if (body.discountType !== undefined || body.discountValue !== undefined) {
      if (request.actor!.role === 'WAITER') {
        throw new ForbiddenError('Only a receptionist or admin can apply discounts');
      }
      if (body.discountType === 'PERCENT' && (body.discountValue ?? 0) > 100) {
        throw new BadRequestError('Percentage discount cannot exceed 100%');
      }
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      db.prepare(
        `UPDATE orders
         SET guest_count = ?, waiter_id = ?, party_label = ?, customer_name = ?, customer_phone = ?, notes = ?,
             discount_type = ?, discount_value = ?, discount_reason = ?, discount_by = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        body.guestCount ?? existing.guest_count,
        body.waiterId !== undefined ? body.waiterId : existing.waiter_id,
        body.partyLabel !== undefined ? body.partyLabel : existing.party_label,
        body.customerName !== undefined ? body.customerName : existing.customer_name,
        body.customerPhone !== undefined ? body.customerPhone : existing.customer_phone,
        body.notes !== undefined ? body.notes : existing.notes,
        body.discountType ?? existing.discount_type,
        body.discountValue ?? existing.discount_value,
        body.discountReason !== undefined ? body.discountReason : existing.discount_reason,
        body.discountType !== undefined ? request.actor!.userId : existing.discount_by,
        ts,
        id
      );
      recalculateOrderTotals(db, id, branchId);
      if (body.discountType !== undefined) {
        recordAudit(db, {
          branchId,
          userId: request.actor!.userId,
          action: 'ORDER_DISCOUNT_UPDATED',
          entityType: 'orders',
          entityId: id,
          reason: body.discountReason ?? null,
          after: { discountType: body.discountType, discountValue: body.discountValue ?? 0 },
          ipAddress: request.ip,
        });
      }
      return loadOrderDetail(id, branchId);
    });

    realtime.emitBranch(branchId, 'order:updated', detail);
    return detail;
  });

  app.post('/orders/:id/lines', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: orderId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        dishId: z.string().uuid(),
        dishPortionId: z.string().uuid(),
        quantity: z.coerce.number().int().min(1).max(200).default(1),
        note: z.string().trim().max(200).optional().nullable(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT status FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(orderId, branchId) as
      | { status: string }
      | undefined;
    if (!existing) throw new NotFoundError('Order not found');
    if (['BILLED', 'SETTLED', 'CANCELLED'].includes(existing.status)) {
      throw new ConflictError(`Cannot add items to a ${existing.status} order; void any active bill first`);
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      insertOrderLine(db, branchId, orderId, body, ts);
      recalculateOrderTotals(db, orderId, branchId);
      return loadOrderDetail(orderId, branchId);
    });

    realtime.emitBranch(branchId, 'order:updated', detail);
    return reply.status(201).send(detail);
  });

  app.patch('/order-lines/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: lineId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        quantity: z.coerce.number().int().min(1).max(200).optional(),
        note: z.string().trim().max(200).optional().nullable(),
      })
      .parse(request.body);

    const line = db
      .prepare(
        `SELECT ol.*, o.branch_id, o.status as order_status
         FROM order_lines ol JOIN orders o ON o.id = ol.order_id
         WHERE ol.id = ? AND o.branch_id = ? AND ol.deleted_at IS NULL`
      )
      .get(lineId, branchId) as Record<string, unknown> | undefined;
    if (!line) throw new NotFoundError('Order line not found');
    if (['SETTLED', 'CANCELLED', 'BILLED'].includes(line.order_status as string)) {
      throw new ConflictError('Order cannot be edited in its current state');
    }

    if (body.quantity !== undefined && line.status !== 'PENDING') {
      throw new ConflictError('Fired items cannot have quantity edited directly; add a new line or cancel with reason');
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      const qty = body.quantity ?? (line.quantity as number);
      const unitPrice = line.unit_price as number;
      const lineTotal = unitPrice * qty;
      const billableQty = qty - (line.cancelled_quantity as number);
      db.prepare(
        'UPDATE order_lines SET quantity = ?, line_total = ?, billable_quantity = ?, billable_total = ?, note = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
      ).run(qty, lineTotal, billableQty, unitPrice * billableQty, body.note !== undefined ? body.note : line.note, ts, lineId);
      recalculateOrderTotals(db, line.order_id as string, branchId);
      return loadOrderDetail(line.order_id as string, branchId);
    });

    realtime.emitBranch(branchId, 'order:updated', detail);
    return detail;
  });

  app.delete('/order-lines/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: lineId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const line = db
      .prepare(
        `SELECT ol.*, o.branch_id, o.status as order_status
         FROM order_lines ol JOIN orders o ON o.id = ol.order_id
         WHERE ol.id = ? AND o.branch_id = ? AND ol.deleted_at IS NULL`
      )
      .get(lineId, branchId) as Record<string, unknown> | undefined;
    if (!line) throw new NotFoundError('Order line not found');
    if (line.status !== 'PENDING') {
      throw new ConflictError('Fired items must be cancelled with a reason via /order-lines/:id/cancel');
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      db.prepare('UPDATE order_lines SET deleted_at = ?, updated_at = ? WHERE id = ?').run(ts, ts, lineId);
      recalculateOrderTotals(db, line.order_id as string, branchId);
      return loadOrderDetail(line.order_id as string, branchId);
    });
    realtime.emitBranch(branchId, 'order:updated', detail);
    return detail;
  });

  app.post('/order-lines/:id/cancel', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: lineId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        quantity: z.coerce.number().int().min(1),
        reason: z.string().trim().max(200).optional(),
      })
      .parse(request.body ?? {});

    const line = db
      .prepare(
        `SELECT ol.*, o.branch_id, o.status as order_status, o.business_date
         FROM order_lines ol JOIN orders o ON o.id = ol.order_id
         WHERE ol.id = ? AND o.branch_id = ? AND ol.deleted_at IS NULL`
      )
      .get(lineId, branchId) as Record<string, unknown> | undefined;
    if (!line) throw new NotFoundError('Order line not found');
    if (['SETTLED', 'CANCELLED'].includes(line.order_status as string)) {
      throw new ConflictError('Cannot cancel items on a settled or cancelled order');
    }

    const isBilled = line.order_status === 'BILLED';
    const unpaidBill = isBilled
      ? (db
          .prepare("SELECT id, is_saved, grand_total FROM bills WHERE order_id = ? AND is_credit_note = 0 AND status = 'UNPAID' ORDER BY created_at DESC LIMIT 1")
          .get(line.order_id) as { id: string; is_saved: number; grand_total: number } | undefined)
      : undefined;

    if (isBilled && !unpaidBill) {
      throw new ConflictError('Cannot cancel items on a paid or closed bill');
    }

    const wasFired = Boolean(line.kot_id);
    const normalizedReason = body.reason && body.reason.length > 0 ? body.reason : null;
    if ((wasFired || isBilled) && (!normalizedReason || normalizedReason.length < 2)) {
      throw new BadRequestError('Cancellation reason is required for billed or KOT items');
    }

    const currentBillable = line.billable_quantity as number;
    if (body.quantity > currentBillable) {
      throw new BadRequestError(`Cannot cancel ${body.quantity}; only ${currentBillable} remaining`);
    }

    if (unpaidBill) {
      // Prevent cancelling the very last billable item on an issued unpaid bill.
      const remainingOther = (
        db
          .prepare(
            "SELECT COUNT(*) as cnt FROM order_lines WHERE order_id = ? AND id != ? AND deleted_at IS NULL AND status != 'CANCELLED' AND billable_quantity > 0"
          )
          .get(line.order_id, lineId) as { cnt: number }
      ).cnt;
      if (remainingOther === 0 && body.quantity === currentBillable) {
        throw new ConflictError('Cannot remove the last item on a bill. Void the bill or cancel the order instead.');
      }

      // Check existing partial payments don't exceed the reduced line total.
      const alreadyPaid = (
        db
          .prepare('SELECT COALESCE(SUM(CASE WHEN is_reversal = 0 THEN amount ELSE -amount END), 0) as paid FROM payments WHERE bill_id = ?')
          .get(unpaidBill.id) as { paid: number }
      ).paid;
      if (alreadyPaid > 0) {
        throw new ConflictError('Partial payments are already recorded on this bill; void the bill before cancelling dishes.');
      }
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      const newCancelled = (line.cancelled_quantity as number) + body.quantity;
      const newBillable = (line.quantity as number) - newCancelled;
      const unitPrice = line.unit_price as number;
      const newStatus = newCancelled === (line.quantity as number) ? 'CANCELLED' : (line.status as string);

      db.prepare(
        `UPDATE order_lines
         SET cancelled_quantity = ?, billable_quantity = ?, billable_total = ?, status = ?,
             last_cancelled_reason = ?, last_cancelled_by = ?, last_cancelled_at = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(newCancelled, newBillable, unitPrice * newBillable, newStatus, normalizedReason, request.actor!.userId, ts, ts, lineId);

      // Fired items create waste_events
      if (wasFired) {
        const wasteId = randomUUID();
        const corePerUnit = (line.core as number | null) ?? null;
        const coreWasted = corePerUnit !== null ? corePerUnit * body.quantity : null;
        const wasteValue = unitPrice * body.quantity;
        db.prepare(
          `INSERT INTO waste_events
            (id, branch_id, business_date, order_id, order_line_id, dish_id, dish_name, portion_name, quantity, core_wasted, unit_price, waste_value, reason, cancelled_by, kot_id, cancelled_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
        ).run(
          wasteId,
          branchId,
          line.business_date,
          line.order_id,
          lineId,
          line.dish_id,
          line.dish_name,
          line.portion_name,
          body.quantity,
          coreWasted,
          unitPrice,
          wasteValue,
          normalizedReason,
          request.actor!.userId,
          line.kot_id,
          ts
        );
        enqueueSync(db, 'waste_events', wasteId, 'INSERT', { id: wasteId, dish_name: line.dish_name, quantity: body.quantity, waste_value: wasteValue });
      }

      recalculateOrderTotals(db, line.order_id as string, branchId);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'ORDER_LINE_CANCELLED',
        entityType: 'order_lines',
        entityId: lineId,
        reason: normalizedReason ?? undefined,
        after: { cancelledQty: body.quantity, wasFired },
        ipAddress: request.ip,
      });

      return loadOrderDetail(line.order_id as string, branchId);
    });

    realtime.emitBranch(branchId, 'order:updated', detail);
    return detail;
  });

  app.post('/orders/:id/cancel', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: orderId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const rawBody = z
      .object({ reason: z.string().trim().max(200).optional() })
      .parse(request.body ?? {});

    const existing = db.prepare('SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(orderId, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Order not found');
    if (['BILLED', 'SETTLED', 'CANCELLED'].includes(existing.status as string)) {
      throw new ConflictError(`Cannot cancel order in ${existing.status} state`);
    }

    const activeLines = db
      .prepare("SELECT * FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED' AND billable_quantity > 0")
      .all(orderId) as Array<Record<string, unknown>>;
    const hasFiredLines = activeLines.some((l) => Boolean(l.kot_id));
    const normalizedReason = rawBody.reason && rawBody.reason.length > 0 ? rawBody.reason : null;
    if (hasFiredLines && (!normalizedReason || normalizedReason.length < 2)) {
      throw new BadRequestError('Cancellation reason is required because items were sent to KOT');
    }

    const ts = nowIso();
    const detail = withTransaction(db, () => {
      for (const l of activeLines) {
        const qtyToCancel = l.billable_quantity as number;
        const unitPrice = l.unit_price as number;
        db.prepare(
          `UPDATE order_lines SET cancelled_quantity = quantity, billable_quantity = 0, billable_total = 0, status = 'CANCELLED',
           last_cancelled_reason = ?, last_cancelled_by = ?, last_cancelled_at = ?, updated_at = ? WHERE id = ?`
        ).run(normalizedReason, request.actor!.userId, ts, ts, l.id);

        if (l.kot_id) {
          const coreWasted = l.core !== null && l.core !== undefined ? (l.core as number) * qtyToCancel : null;
          db.prepare(
            `INSERT INTO waste_events
              (id, branch_id, business_date, order_id, order_line_id, dish_id, dish_name, portion_name, quantity, core_wasted, unit_price, waste_value, reason, cancelled_by, kot_id, cancelled_at, sync_version)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
          ).run(
            randomUUID(),
            branchId,
            existing.business_date,
            orderId,
            l.id,
            l.dish_id,
            l.dish_name,
            l.portion_name,
            qtyToCancel,
            coreWasted,
            unitPrice,
            unitPrice * qtyToCancel,
            normalizedReason,
            request.actor!.userId,
            l.kot_id,
            ts
          );
        }
      }

      db.prepare(
        "UPDATE orders SET status = 'CANCELLED', subtotal = 0, discount_amount = 0, tax_amount = 0, cgst_amount = 0, sgst_amount = 0, grand_total = 0, cancelled_reason = ?, cancelled_by = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(normalizedReason, request.actor!.userId, ts, orderId);

      if (existing.table_id) {
        const remaining = (
          db
            .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
            .get(existing.table_id) as { cnt: number }
        ).cnt;
        db.prepare(
          `UPDATE tables SET live_order_count = ?, status = CASE WHEN ? = 0 THEN 'AVAILABLE' ELSE status END, updated_at = ? WHERE id = ?`
        ).run(remaining, remaining, ts, existing.table_id);
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'ORDER_CANCELLED',
        entityType: 'orders',
        entityId: orderId,
        reason: normalizedReason ?? undefined,
        ipAddress: request.ip,
      });

      return loadOrderDetail(orderId, branchId);
    });

    realtime.emitBranch(branchId, 'order:changed', detail);
    if (existing.table_id) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: existing.table_id });
    }
    return detail;
  });

  // --- KOT FIRING ---
  app.post('/orders/:id/fire', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: orderId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z.object({ lineIds: z.array(z.string().uuid()).optional() }).parse(request.body ?? {});

    const ts = nowIso();
    const fireResult = withTransaction(db, () => {
      const order = db
        .prepare(
          `SELECT o.*, b.name as branch_name, t.table_number, t.section_id, u.full_name as waiter_name
           FROM orders o
           JOIN branches b ON b.id = o.branch_id
           LEFT JOIN tables t ON t.id = o.table_id
           LEFT JOIN users u ON u.id = o.waiter_id
           WHERE o.id = ? AND o.branch_id = ? AND o.deleted_at IS NULL`
        )
        .get(orderId, branchId) as Record<string, unknown> | undefined;

      if (!order) throw new NotFoundError('Order not found');
      if (['BILLED', 'SETTLED', 'CANCELLED'].includes(order.status as string)) {
        throw new ConflictError(`Cannot fire KOT on a ${order.status} order`);
      }

      let pendingLines = db
        .prepare(
          `SELECT ol.*, d.category_id, d.kot_printer_id
           FROM order_lines ol
           JOIN dishes d ON d.id = ol.dish_id
           WHERE ol.order_id = ? AND ol.status = 'PENDING' AND ol.deleted_at IS NULL AND ol.billable_quantity > 0
           ORDER BY ol.created_at ASC`
        )
        .all(orderId) as Array<Record<string, unknown>>;

      if (body.lineIds && body.lineIds.length > 0) {
        const allow = new Set(body.lineIds);
        pendingLines = pendingLines.filter((l) => allow.has(l.id as string));
      }

      if (pendingLines.length === 0) {
        throw new ConflictError('No pending items to fire to the kitchen');
      }

      const maxRound = (
        db.prepare('SELECT COALESCE(MAX(round_number), 0) as r FROM kots WHERE order_id = ?').get(orderId) as { r: number }
      ).r;
      const nextRound = maxRound + 1;

      // Group pending lines by resolved printerId
      const grouped = new Map<string, Array<Record<string, unknown>>>();
      for (const line of pendingLines) {
        const pid = printingService.resolveKotPrinterId(
          branchId,
          (line.kot_printer_id as string | null) ?? null,
          line.category_id as string,
          (order.section_id as string | null) ?? null
        );
        const key = pid ?? '__UNASSIGNED__';
        const list = grouped.get(key) ?? [];
        list.push(line);
        grouped.set(key, list);
      }

      const settings = db
        .prepare('SELECT paper_width_mm FROM branch_settings WHERE branch_id = ?')
        .get(branchId) as { paper_width_mm: number } | undefined;
      const branchPaperWidth = settings?.paper_width_mm ?? 80;

      const createdKots: unknown[] = [];

      for (const [key, lines] of grouped.entries()) {
        const printerId = key === '__UNASSIGNED__' ? null : key;
        const printer = printerId
          ? (db.prepare('SELECT name, paper_width_mm FROM printers WHERE id = ?').get(printerId) as
              | { name: string; paper_width_mm: number }
              | undefined)
          : undefined;

        const kotId = randomUUID();
        const kotNumber = allocateKotNumber(db, branchId);
        const paperWidth = printer?.paper_width_mm ?? branchPaperWidth;

        db.prepare(
          `INSERT INTO kots
            (id, branch_id, order_id, kot_number, round_number, table_id, fired_by, device_id, printer_id, printer_label, print_status, print_attempts, fired_at, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', 0, ?, ?, ?, 1)`
        ).run(
          kotId,
          branchId,
          orderId,
          kotNumber,
          nextRound,
          order.table_id ?? null,
          request.actor!.userId,
          request.actor!.deviceId,
          printerId,
          printer?.name ?? null,
          ts,
          ts,
          ts
        );

        for (const l of lines) {
          db.prepare(
            "UPDATE order_lines SET status = 'FIRED', kot_id = ?, round_number = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
          ).run(kotId, nextRound, ts, l.id);
        }

        const payload = formatKotTicketText({
          branchName: order.branch_name as string,
          kotNumber,
          roundNumber: nextRound,
          orderNumber: order.order_number as string,
          tableNumber: (order.table_number as string | null) ?? null,
          serviceType: order.service_type as string,
          waiterName: (order.waiter_name as string | null) ?? request.actor!.fullName,
          firedAt: ts,
          paperWidthMm: paperWidth,
          items: lines.map((l) => ({
            dishName: l.dish_name as string,
            portionName: l.portion_name as string,
            quantity: l.billable_quantity as number,
            note: (l.note as string | null) ?? null,
          })),
        });

        const jobId = printingService.enqueuePrintJob({
          branchId,
          printerId,
          jobType: 'KOT',
          refId: kotId,
          payload,
          requestedBy: request.actor!.userId,
        });

        const kotRow = db.prepare('SELECT * FROM kots WHERE id = ?').get(kotId);
        createdKots.push({ ...(kotRow as object), printJobId: jobId, items: lines });
        enqueueSync(db, 'kots', kotId, 'INSERT', kotRow);
      }

      db.prepare("UPDATE orders SET status = 'FIRED', updated_at = ?, sync_version = sync_version + 1 WHERE id = ? AND status = 'OPEN'").run(
        ts,
        orderId
      );

      return { kots: createdKots, detail: loadOrderDetail(orderId, branchId) };
    });

    void printingService.processQueueTick();
    realtime.emitBranch(branchId, 'kot:fired', { orderId, kots: fireResult.kots });
    realtime.emitBranch(branchId, 'order:updated', fireResult.detail);
    return reply.status(201).send(fireResult);
  });

  app.get('/orders/:id/kots', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: orderId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const kots = db
      .prepare('SELECT * FROM kots WHERE order_id = ? AND branch_id = ? ORDER BY round_number ASC, fired_at ASC')
      .all(orderId, branchId);
    return { kots };
  });

  app.get('/kots/active', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const kots = db
      .prepare(
        `SELECT k.*, o.order_number, o.service_type, o.status as order_status, t.table_number, u.full_name as waiter_name
         FROM kots k
         JOIN orders o ON o.id = k.order_id
         LEFT JOIN tables t ON t.id = k.table_id
         LEFT JOIN users u ON u.id = k.fired_by
         WHERE k.branch_id = ? AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED')
         ORDER BY k.fired_at DESC LIMIT 100`
      )
      .all(branchId) as Array<Record<string, unknown>>;

    const lines = db
      .prepare(
        `SELECT ol.* FROM order_lines ol
         JOIN kots k ON k.id = ol.kot_id
         WHERE k.branch_id = ? AND ol.deleted_at IS NULL`
      )
      .all(branchId) as Array<Record<string, unknown>>;

    const byKot = new Map<string, Array<Record<string, unknown>>>();
    for (const l of lines) {
      const kid = l.kot_id as string;
      const list = byKot.get(kid) ?? [];
      list.push(l);
      byKot.set(kid, list);
    }

    return {
      kots: kots.map((k) => ({ ...k, items: byKot.get(k.id as string) ?? [] })),
    };
  });

  app.post('/kots/:id/reprint', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: kotId } = z.object({ id: z.string().uuid() }).parse(request.params);

    const kot = db
      .prepare(
        `SELECT k.*, o.order_number, o.service_type, b.name as branch_name, t.table_number, u.full_name as waiter_name
         FROM kots k
         JOIN orders o ON o.id = k.order_id
         JOIN branches b ON b.id = k.branch_id
         LEFT JOIN tables t ON t.id = k.table_id
         LEFT JOIN users u ON u.id = k.fired_by
         WHERE k.id = ? AND k.branch_id = ?`
      )
      .get(kotId, branchId) as Record<string, unknown> | undefined;
    if (!kot) throw new NotFoundError('KOT not found');

    const items = db
      .prepare('SELECT * FROM order_lines WHERE kot_id = ? AND deleted_at IS NULL AND billable_quantity > 0')
      .all(kotId) as Array<Record<string, unknown>>;

    const prevJob = db
      .prepare("SELECT id FROM print_jobs WHERE ref_id = ? AND job_type = 'KOT' ORDER BY created_at DESC LIMIT 1")
      .get(kotId) as { id: string } | undefined;

    const printerId =
      (kot.printer_id as string | null) ?? printingService.resolveKotPrinterId(branchId, null, '', null);
    const settings = db
      .prepare('SELECT paper_width_mm FROM branch_settings WHERE branch_id = ?')
      .get(branchId) as { paper_width_mm: number } | undefined;
    const printer = printerId
      ? (db.prepare('SELECT paper_width_mm FROM printers WHERE id = ?').get(printerId) as { paper_width_mm: number } | undefined)
      : undefined;
    const paperWidthMm = printer?.paper_width_mm ?? settings?.paper_width_mm ?? 80;

    const payload = formatKotTicketText({
      branchName: kot.branch_name as string,
      kotNumber: kot.kot_number as string,
      roundNumber: kot.round_number as number,
      orderNumber: kot.order_number as string,
      tableNumber: (kot.table_number as string | null) ?? null,
      serviceType: kot.service_type as string,
      waiterName: (kot.waiter_name as string | null) ?? request.actor!.fullName,
      firedAt: kot.fired_at as string,
      paperWidthMm,
      isReprint: true,
      items: items.map((l) => ({
        dishName: l.dish_name as string,
        portionName: l.portion_name as string,
        quantity: l.billable_quantity as number,
        note: (l.note as string | null) ?? null,
      })),
    });

    const jobId = printingService.enqueuePrintJob({
      branchId,
      printerId,
      jobType: 'KOT',
      refId: kotId,
      payload,
      requestedBy: request.actor!.userId,
      isReprint: true,
      reprintOfJobId: prevJob?.id ?? null,
    });
    void printingService.processQueueTick();
    return { ok: true, jobId };
  });

  app.post('/orders/:id/close', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: orderId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const ts = nowIso();

    const detail = withTransaction(db, () => {
      const order = db.prepare('SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(orderId, branchId) as
        | Record<string, unknown>
        | undefined;
      if (!order) throw new NotFoundError('Order not found');
      if (order.status === 'CANCELLED') throw new ConflictError('Order is already cancelled');

      const bill = db
        .prepare("SELECT * FROM bills WHERE order_id = ? AND is_credit_note = 0 AND status != 'VOIDED' ORDER BY created_at DESC LIMIT 1")
        .get(orderId) as { id: string; status: string; is_saved: number; grand_total: number } | undefined;

      const isPaid = bill !== undefined && ['PAID', 'PARTIALLY_REFUNDED', 'REFUNDED'].includes(bill.status);
      const kotCount = (
        db.prepare('SELECT COUNT(*) as cnt FROM kots WHERE order_id = ?').get(orderId) as { cnt: number }
      ).cnt;
      const activeFiredLineCount = (
        db
          .prepare(
            `SELECT COUNT(*) as cnt
             FROM order_lines
             WHERE order_id = ?
               AND deleted_at IS NULL
               AND status != 'CANCELLED'
               AND billable_quantity > 0
               AND (kot_id IS NOT NULL OR status = 'FIRED')`
          )
          .get(orderId) as { cnt: number }
      ).cnt;
      const hasActiveKitchenItems = activeFiredLineCount > 0;

      if (!isPaid) {
        if (hasActiveKitchenItems) {
          throw new ConflictError('Cannot close an unpaid order after items are sent to the kitchen. Complete payment settlement first.');
        }
        if (bill && bill.is_saved === 0) {
          throw new ConflictError('Cannot close an order with an active unpaid bill. Void or settle the bill first.');
        }
        if (bill && bill.is_saved === 1) {
          db.prepare('DELETE FROM bill_tax_lines WHERE bill_id = ?').run(bill.id);
          db.prepare('DELETE FROM bills WHERE id = ?').run(bill.id);
        }

        const closeReason = kotCount > 0 ? 'Closed after all KOT items were cancelled' : 'Closed before sending to kitchen';
        const auditAction = kotCount > 0 ? 'ORDER_CLOSED_ALL_KOT_CANCELLED' : 'ORDER_CLOSED_BEFORE_KOT';
        db.prepare(
          `UPDATE order_lines
           SET cancelled_quantity = quantity, billable_quantity = 0, billable_total = 0, status = 'CANCELLED',
               last_cancelled_reason = ?, last_cancelled_by = ?, last_cancelled_at = ?, updated_at = ?
           WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED'`
        ).run(closeReason, request.actor!.userId, ts, ts, orderId);

        db.prepare(
          `UPDATE orders
           SET status = 'CANCELLED', subtotal = 0, discount_amount = 0, tax_amount = 0, cgst_amount = 0, sgst_amount = 0, grand_total = 0,
               closed_at = COALESCE(closed_at, ?), cancelled_reason = ?, cancelled_by = ?, updated_at = ?, sync_version = sync_version + 1
           WHERE id = ?`
        ).run(ts, closeReason, request.actor!.userId, ts, orderId);

        if (order.table_id) {
          const remaining = (
            db
              .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
              .get(order.table_id) as { cnt: number }
          ).cnt;
          db.prepare(
            `UPDATE tables SET live_order_count = ?, status = CASE WHEN ? = 0 THEN 'AVAILABLE' ELSE 'OCCUPIED' END, held_until = NULL, held_by = NULL, hold_reason = NULL, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?`
          ).run(remaining, remaining, ts, order.table_id);
        }

        recordAudit(db, {
          branchId,
          userId: request.actor!.userId,
          action: auditAction,
          entityType: 'orders',
          entityId: orderId,
          reason: closeReason,
          ipAddress: request.ip,
        });

        return {
          ...loadOrderDetail(orderId, branchId),
          stockWarnings: [],
          stockDeductionCount: 0,
        };
      }

      db.prepare(
        "UPDATE orders SET status = 'SETTLED', closed_at = COALESCE(closed_at, ?), settled_at = COALESCE(settled_at, ?), updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(ts, ts, ts, orderId);

      const stockDeduction = deductStockForOrder(db, {
        branchId,
        orderId,
        billId: bill.id,
        userId: request.actor!.userId,
        userName: request.actor!.fullName,
      });

      if (order.table_id) {
        const remaining = (
          db
            .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
            .get(order.table_id) as { cnt: number }
        ).cnt;
        db.prepare(
          `UPDATE tables SET live_order_count = ?, status = CASE WHEN ? = 0 THEN 'AVAILABLE' ELSE 'OCCUPIED' END, held_until = NULL, held_by = NULL, hold_reason = NULL, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?`
        ).run(remaining, remaining, ts, order.table_id);
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'ORDER_CLOSED',
        entityType: 'orders',
        entityId: orderId,
        ipAddress: request.ip,
      });

      return {
        ...loadOrderDetail(orderId, branchId),
        stockWarnings: stockDeduction.warnings,
        stockDeductionCount: stockDeduction.deductions,
        stockTypes: stockDeduction.stockTypes,
      };
    });

    realtime.emitBranch(branchId, 'order:changed', detail);
    if (detail.stockDeductionCount > 0) {
      realtime.emitBranch(branchId, 'inventory:changed', {
        branchId,
        stockTypes: 'stockTypes' in detail ? detail.stockTypes : ['COOKED'],
        orderId,
        warnings: detail.stockWarnings,
      });
    }
    if (detail.order.table_id) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: detail.order.table_id });
    }
    return detail;
  });
}
