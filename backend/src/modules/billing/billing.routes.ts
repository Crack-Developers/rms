import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, ForbiddenError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { calculateBill, type DiscountType } from '../../common/money.js';
import { allocateBillNumber } from '../../common/sequences.js';
import { type BillNumberPeriod, computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';
import { formatBillReceiptText, type PrintingService } from '../printing/printing.service.js';
import { deductStockForOrder } from '../stock/stock.service.js';

export function rebuildDailyAggregatesForDate(db: SqliteDb, branchId: string, businessDate: string): void {
  const ts = nowIso();
  db.prepare('DELETE FROM daily_sales_aggregates WHERE branch_id = ? AND business_date = ?').run(
    branchId,
    businessDate
  );

  // Aggregate settled orders (non-voided, non-credit-note)
  const settledBills = db
    .prepare(
      `SELECT b.id as bill_id, b.order_id, b.subtotal, b.discount_amount, b.cgst_amount, b.sgst_amount, b.grand_total,
              o.service_type
       FROM bills b
       JOIN orders o ON o.id = b.order_id
       WHERE b.branch_id = ? AND b.business_date = ? AND b.is_saved = 0 AND b.is_credit_note = 0
         AND b.status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')`
    )
    .all(branchId, businessDate) as Array<{
    bill_id: string;
    order_id: string;
    subtotal: number;
    discount_amount: number;
    cgst_amount: number;
    sgst_amount: number;
    grand_total: number;
    service_type: 'DINE_IN' | 'TAKEAWAY' | 'DELIVERY';
  }>;

  const branchTotals = new Map<
    string,
    { orderCount: number; gross: number; discount: number; tax: number; net: number; qty: number }
  >();
  const dishMap = new Map<
    string,
    {
      dishId: string;
      dishName: string;
      portionName: string;
      categoryName: string;
      serviceType: string;
      qtySold: number;
      coreConsumed: number;
      gross: number;
      qtyWasted: number;
      coreWasted: number;
      wasteValue: number;
    }
  >();

  for (const sb of settledBills) {
    for (const st of [sb.service_type, 'ALL'] as const) {
      const bt = branchTotals.get(st) ?? { orderCount: 0, gross: 0, discount: 0, tax: 0, net: 0, qty: 0 };
      bt.orderCount += 1;
      bt.gross += sb.subtotal;
      bt.discount += sb.discount_amount;
      bt.tax += sb.cgst_amount + sb.sgst_amount;
      bt.net += sb.grand_total;
      branchTotals.set(st, bt);
    }

    const lines = db
      .prepare(
        `SELECT ol.dish_id, ol.dish_name, ol.portion_name, ol.billable_quantity, ol.billable_total, ol.core,
                COALESCE(c.name, 'Uncategorized') as category_name
         FROM order_lines ol
         LEFT JOIN dishes d ON d.id = ol.dish_id
         LEFT JOIN categories c ON c.id = d.category_id
         WHERE ol.order_id = ? AND ol.deleted_at IS NULL AND ol.billable_quantity > 0`
      )
      .all(sb.order_id) as Array<{
      dish_id: string;
      dish_name: string;
      portion_name: string;
      billable_quantity: number;
      billable_total: number;
      core: number | null;
      category_name: string;
    }>;

    for (const l of lines) {
      for (const st of [sb.service_type, 'ALL'] as const) {
        const key = `${l.dish_id}::${st}`;
        const cur = dishMap.get(key) ?? {
          dishId: l.dish_id,
          dishName: l.dish_name,
          portionName: l.portion_name,
          categoryName: l.category_name,
          serviceType: st,
          qtySold: 0,
          coreConsumed: 0,
          gross: 0,
          qtyWasted: 0,
          coreWasted: 0,
          wasteValue: 0,
        };
        cur.qtySold += l.billable_quantity;
        cur.coreConsumed += (l.core ?? 0) * l.billable_quantity;
        cur.gross += l.billable_total;
        dishMap.set(key, cur);
        const bt = branchTotals.get(st)!;
        bt.qty += l.billable_quantity;
      }
    }
  }

  // Merge waste events into ALL dish rows
  const wastes = db
    .prepare(
      'SELECT dish_id, dish_name, portion_name, quantity, core_wasted, waste_value FROM waste_events WHERE branch_id = ? AND business_date = ?'
    )
    .all(branchId, businessDate) as Array<{
    dish_id: string | null;
    dish_name: string;
    portion_name: string;
    quantity: number;
    core_wasted: number | null;
    waste_value: number;
  }>;

  let totalWasteQty = 0;
  let totalWasteVal = 0;
  let totalWasteCore = 0;
  for (const w of wastes) {
    totalWasteQty += w.quantity;
    totalWasteVal += w.waste_value;
    totalWasteCore += w.core_wasted ?? 0;
    if (w.dish_id) {
      const key = `${w.dish_id}::ALL`;
      const cur = dishMap.get(key) ?? {
        dishId: w.dish_id,
        dishName: w.dish_name,
        portionName: w.portion_name,
        categoryName: 'Menu',
        serviceType: 'ALL',
        qtySold: 0,
        coreConsumed: 0,
        gross: 0,
        qtyWasted: 0,
        coreWasted: 0,
        wasteValue: 0,
      };
      cur.qtyWasted += w.quantity;
      cur.coreWasted += w.core_wasted ?? 0;
      cur.wasteValue += w.waste_value;
      dishMap.set(key, cur);
    }
  }

  for (const [st, bt] of branchTotals.entries()) {
    db.prepare(
      `INSERT INTO daily_sales_aggregates
        (id, branch_id, business_date, dish_id, service_type, qty_sold, order_count, gross_revenue, discount_total, tax_total, net_revenue, avg_rate, qty_wasted, core_wasted, waste_value, computed_at, sync_version)
       VALUES (?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
    ).run(
      randomUUID(),
      branchId,
      businessDate,
      st,
      bt.qty,
      bt.orderCount,
      bt.gross,
      bt.discount,
      bt.tax,
      bt.net,
      bt.orderCount > 0 ? Math.round(bt.net / bt.orderCount) : 0,
      st === 'ALL' ? totalWasteQty : 0,
      st === 'ALL' ? totalWasteCore : 0,
      st === 'ALL' ? totalWasteVal : 0,
      ts
    );
  }

  for (const d of dishMap.values()) {
    db.prepare(
      `INSERT INTO daily_sales_aggregates
        (id, branch_id, business_date, dish_id, dish_name, portion_name, category_name, service_type, qty_sold, core_consumed, order_count, gross_revenue, net_revenue, avg_rate, qty_wasted, core_wasted, waste_value, computed_at, sync_version)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, 1)`
    ).run(
      randomUUID(),
      branchId,
      businessDate,
      d.dishId,
      d.dishName,
      d.portionName,
      d.categoryName,
      d.serviceType,
      d.qtySold,
      d.coreConsumed,
      d.gross,
      d.gross,
      d.qtySold > 0 ? Math.round(d.gross / d.qtySold) : 0,
      d.qtyWasted,
      d.coreWasted,
      d.wasteValue,
      ts
    );
  }
}

export function registerBillingRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub,
  printingService: PrintingService
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function loadBillDetail(billId: string, branchId: string) {
    const bill = db
      .prepare(
        `SELECT b.*, o.order_number, o.service_type, o.discount_type, o.discount_value,
                u_settle.full_name as settled_by_name, u_waiter.full_name as marked_paid_by_name
         FROM bills b
         JOIN orders o ON o.id = b.order_id
         LEFT JOIN users u_settle ON u_settle.id = b.settled_by
         LEFT JOIN users u_waiter ON u_waiter.id = b.marked_paid_by
         WHERE b.id = ? AND b.branch_id = ?`
      )
      .get(billId, branchId) as Record<string, unknown> | undefined;
    if (!bill) throw new NotFoundError('Bill not found');

    const taxLines = db.prepare('SELECT * FROM bill_tax_lines WHERE bill_id = ? ORDER BY tax_rate ASC').all(billId);
    const payments = db.prepare('SELECT * FROM payments WHERE bill_id = ? ORDER BY received_at ASC').all(billId);
    const items = db
      .prepare('SELECT * FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND billable_quantity > 0 ORDER BY created_at ASC')
      .all(bill.order_id);

    return { bill, taxLines, payments, items };
  }

  function resolvePaperWidthForPrinter(branchId: string, printerId: string | null | undefined, fallbackMm?: number): number {
    if (printerId) {
      const p = db
        .prepare('SELECT paper_width_mm FROM printers WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
        .get(printerId, branchId) as { paper_width_mm: number } | undefined;
      if (p?.paper_width_mm) return p.paper_width_mm;
    }
    return fallbackMm ?? 80;
  }

  function buildReceiptTextForBill(billId: string, branchId: string, targetPrinterId?: string | null): string {
    const detail = loadBillDetail(billId, branchId);
    const b = detail.bill;
    const branch = db.prepare('SELECT * FROM branches WHERE id = ?').get(branchId) as Record<string, unknown>;
    const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId) as Record<string, unknown>;
    const resolvedPrinterId = targetPrinterId ?? (b.printer_id as string | null) ?? printingService.resolveBillPrinterId(branchId, null);
    const paperWidthMm = resolvePaperWidthForPrinter(branchId, resolvedPrinterId, (settings.paper_width_mm as number) ?? 80);

    return formatBillReceiptText({
      tradingName: (settings.restaurant_name as string | null) || (branch.name as string),
      tagline: settings.header_line as string | null,
      address: branch.address as string | null,
      phone: branch.phone as string | null,
      gstin: Boolean(settings.gst_enabled ?? 1) ? (branch.gstin as string | null) : null,
      footerMessage: (settings.footer_message as string | null) || 'Thank you. Please visit again.',
      billNumber: (b.bill_number as string | null) ?? null,
      isSaved: Boolean(b.is_saved),
      tableNumber: (b.table_number as string | null) ?? null,
      orderNumber: b.order_number as string,
      generatedAt: b.generated_at as string,
      paperWidthMm,
      items: (detail.items as Array<Record<string, unknown>>).map((i) => ({
        dishName: i.dish_name as string,
        portionName: i.portion_name as string,
        quantity: i.billable_quantity as number,
        unitPrice: i.unit_price as number,
        total: i.billable_total as number,
      })),
      subtotal: b.subtotal as number,
      discountAmount: b.discount_amount as number,
      cgstAmount: b.cgst_amount as number,
      sgstAmount: b.sgst_amount as number,
      roundingAdjustment: b.rounding_adjustment as number,
      grandTotal: b.grand_total as number,
    });
  }

  app.get('/bills', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z.object({ status: z.string().optional(), businessDate: z.string().optional() }).parse(request.query);
    const bills = db
      .prepare(
        `SELECT b.*, o.order_number, o.service_type
         FROM bills b
         JOIN orders o ON o.id = b.order_id
         WHERE b.branch_id = ?
           AND (? IS NULL OR b.status = ?)
           AND (? IS NULL OR b.business_date = ?)
         ORDER BY b.generated_at DESC LIMIT 200`
      )
      .all(branchId, query.status ?? null, query.status ?? null, query.businessDate ?? null, query.businessDate ?? null);
    return { bills };
  });

  app.get('/bills/saved', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const bills = db
      .prepare(
        `SELECT b.*, o.order_number, o.service_type
         FROM bills b JOIN orders o ON o.id = b.order_id
         WHERE b.branch_id = ? AND b.is_saved = 1 AND b.status = 'UNPAID'
         ORDER BY b.generated_at DESC`
      )
      .all(branchId);
    return { bills };
  });

  app.get('/bills/queue', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const bills = db
      .prepare(
        `SELECT b.*, o.order_number, o.service_type, u.full_name as marked_paid_by_name
         FROM bills b
         JOIN orders o ON o.id = b.order_id
         LEFT JOIN users u ON u.id = b.marked_paid_by
         WHERE b.branch_id = ? AND b.status = 'UNPAID'
         ORDER BY b.waiter_marked_paid DESC, b.generated_at ASC`
      )
      .all(branchId);
    return { bills };
  });

  app.get('/bills/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    return loadBillDetail(id, branchId);
  });

  app.get('/bills/:id/preview', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const detail = loadBillDetail(id, branchId);
    const receiptText = buildReceiptTextForBill(id, branchId);
    return { ...detail, receiptText };
  });

  app.post('/bills', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        orderId: z.string().uuid(),
        saveOnly: z.boolean().default(false),
        discountType: z.enum(['NONE', 'AMOUNT', 'PERCENT']).optional(),
        discountValue: z.coerce.number().int().min(0).optional(),
        autoPrint: z.boolean().default(false),
      })
      .parse(request.body);

    const ts = nowIso();
    const result = withTransaction(db, () => {
      const order = db
        .prepare(
          `SELECT o.*, t.table_number, t.section_id
           FROM orders o LEFT JOIN tables t ON t.id = o.table_id
           WHERE o.id = ? AND o.branch_id = ? AND o.deleted_at IS NULL`
        )
        .get(body.orderId, branchId) as Record<string, unknown> | undefined;

      if (!order) throw new NotFoundError('Order not found');
      if (['SETTLED', 'CANCELLED'].includes(order.status as string)) {
        throw new ConflictError(`Cannot bill a ${order.status} order`);
      }

      if (body.discountType !== undefined && request.actor!.role === 'WAITER') {
        throw new ForbiddenError('Only receptionist or admin can apply discounts');
      }

      const lines = db
        .prepare(
          "SELECT * FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED' AND billable_quantity > 0"
        )
        .all(body.orderId) as Array<{ billable_total: number; tax_rate: number }>;

      if (lines.length === 0) {
        throw new BadRequestError('Order has no billable items');
      }

      const branch = db.prepare('SELECT code FROM branches WHERE id = ?').get(branchId) as { code: string };
      const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId) as {
        gst_enabled?: number;
        tax_inclusive: number;
        round_grand_total: number;
        business_day_start: string;
        bill_number_period: BillNumberPeriod;
        bill_number_format: string | null;
        bill_number_prefix: string;
        floor_code: string | null;
      };

      const discountType = (body.discountType ?? order.discount_type) as DiscountType;
      const discountValue = body.discountValue ?? (order.discount_value as number);

      const calc = calculateBill({
        lines: lines.map((l) => ({ billableTotal: l.billable_total, taxRate: l.tax_rate })),
        discountType,
        discountValue,
        gstEnabled: Boolean(settings.gst_enabled ?? 1),
        taxInclusive: Boolean(settings.tax_inclusive),
        roundGrandTotal: Boolean(settings.round_grand_total),
      });

      const businessDate = computeBusinessDate(new Date(), settings.business_day_start || '03:00');
      const existingBill = db
        .prepare("SELECT * FROM bills WHERE order_id = ? AND is_credit_note = 0 AND status != 'VOIDED' LIMIT 1")
        .get(body.orderId) as Record<string, unknown> | undefined;

      if (existingBill && !existingBill.is_saved) {
        throw new ConflictError('Order already has an issued bill; void it before re-issuing');
      }

      let billId: string;
      let billNumber: string | null = null;

      if (!body.saveOnly) {
        billNumber = allocateBillNumber(db, {
          branchId,
          branchCode: branch.code,
          businessDate,
          periodType: settings.bill_number_period,
          prefix: settings.bill_number_prefix,
          floorCode: settings.floor_code,
          template: settings.bill_number_format,
        });
      }

      const printerId = printingService.resolveBillPrinterId(branchId, (order.section_id as string | null) ?? null);

      if (existingBill) {
        // Update existing draft (either saving again or issuing it now)
        billId = existingBill.id as string;
        db.prepare(
          `UPDATE bills
           SET bill_number = ?, subtotal = ?, discount_amount = ?, taxable_value = ?, cgst_amount = ?, sgst_amount = ?,
               rounding_adjustment = ?, grand_total = ?, is_saved = ?, printer_id = ?, business_date = ?, updated_at = ?, sync_version = sync_version + 1
           WHERE id = ?`
        ).run(
          billNumber,
          calc.subtotal,
          calc.discountAmount,
          calc.taxableValue,
          calc.cgstAmount,
          calc.sgstAmount,
          calc.roundingAdjustment,
          calc.grandTotal,
          body.saveOnly ? 1 : 0,
          printerId,
          businessDate,
          ts,
          billId
        );
        db.prepare('DELETE FROM bill_tax_lines WHERE bill_id = ?').run(billId);
      } else {
        billId = randomUUID();
        db.prepare(
          `INSERT INTO bills
            (id, branch_id, order_id, bill_number, table_number, party_label, subtotal, discount_amount, taxable_value, cgst_amount, sgst_amount, rounding_adjustment, grand_total, is_saved, status, is_credit_note, waiter_marked_paid, printer_id, print_status, business_date, generated_at, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'UNPAID', 0, 0, ?, 'PENDING', ?, ?, ?, ?, 1)`
        ).run(
          billId,
          branchId,
          body.orderId,
          billNumber,
          order.table_number ?? null,
          order.party_label ?? null,
          calc.subtotal,
          calc.discountAmount,
          calc.taxableValue,
          calc.cgstAmount,
          calc.sgstAmount,
          calc.roundingAdjustment,
          calc.grandTotal,
          body.saveOnly ? 1 : 0,
          printerId,
          businessDate,
          ts,
          ts,
          ts
        );
      }

      for (const tl of calc.taxLines) {
        db.prepare(
          `INSERT INTO bill_tax_lines
            (id, bill_id, tax_rate, taxable_value, cgst_rate, cgst_amount, sgst_rate, sgst_amount, created_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
        ).run(randomUUID(), billId, tl.taxRate, tl.taxableValue, tl.cgstRate, tl.cgstAmount, tl.sgstRate, tl.sgstAmount, ts);
      }

      db.prepare(
        `UPDATE orders
         SET subtotal = ?, discount_type = ?, discount_value = ?, discount_amount = ?, tax_amount = ?, cgst_amount = ?, sgst_amount = ?, grand_total = ?,
             status = ?, billed_at = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        calc.subtotal,
        discountType,
        discountValue,
        calc.discountAmount,
        calc.taxAmount,
        calc.cgstAmount,
        calc.sgstAmount,
        calc.grandTotal,
        body.saveOnly ? order.status : 'BILLED',
        body.saveOnly ? order.billed_at : ts,
        ts,
        body.orderId
      );

      if (!body.saveOnly && order.table_id) {
        db.prepare(
          "UPDATE tables SET status = 'BILLING', held_until = NULL, held_by = NULL, hold_reason = NULL, updated_at = ? WHERE id = ?"
        ).run(ts, order.table_id);
      }

      const detail = loadBillDetail(billId, branchId);
      enqueueSync(db, 'bills', billId, existingBill ? 'UPDATE' : 'INSERT', detail.bill);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: body.saveOnly ? 'BILL_SAVED_DRAFT' : 'BILL_ISSUED',
        entityType: 'bills',
        entityId: billId,
        after: { billNumber, grandTotal: calc.grandTotal },
        ipAddress: request.ip,
      });

      // Never print before payment — bills start UNPAID and may only be printed once PAID.
      return { ...detail, tableId: order.table_id as string | null };
    });

    realtime.emitBranch(branchId, 'bill:generated', result);
    if (result.tableId && !body.saveOnly) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: result.tableId, status: 'BILLING' });
    }
    return reply.status(201).send(result);
  });

  app.post('/bills/:id/discard', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: billId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const bill = db.prepare('SELECT * FROM bills WHERE id = ? AND branch_id = ?').get(billId, branchId) as
      | { id: string; is_saved: number; status: string; order_id: string }
      | undefined;
    if (!bill) throw new NotFoundError('Bill not found');
    if (!bill.is_saved) throw new ConflictError('Issued tax bills cannot be discarded; void them instead');
    if (bill.status !== 'UNPAID') throw new ConflictError('Only unpaid drafts can be discarded');

    withTransaction(db, () => {
      db.prepare('DELETE FROM bill_tax_lines WHERE bill_id = ?').run(billId);
      db.prepare('DELETE FROM bills WHERE id = ?').run(billId);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'BILL_DRAFT_DISCARDED',
        entityType: 'bills',
        entityId: billId,
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(branchId, 'bill:discarded', { billId, orderId: bill.order_id });
    return { ok: true, id: billId };
  });

  app.post('/bills/:id/print', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: billId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const bill = db.prepare('SELECT * FROM bills WHERE id = ? AND branch_id = ?').get(billId, branchId) as
      | { id: string; printer_id: string | null; status: string }
      | undefined;
    if (!bill) throw new NotFoundError('Bill not found');
    if (!['PAID', 'PARTIALLY_REFUNDED', 'REFUNDED'].includes(bill.status)) {
      throw new ConflictError('Bill must be paid (Cash / UPI / Card) before printing');
    }

    const printerId = bill.printer_id ?? printingService.resolveBillPrinterId(branchId, null);
    const text = buildReceiptTextForBill(billId, branchId, printerId);
    const jobId = printingService.enqueuePrintJob({
      branchId,
      printerId,
      jobType: 'BILL',
      refId: billId,
      payload: text,
      requestedBy: request.actor!.userId,
    });
    void printingService.processQueueTick();
    return { ok: true, jobId };
  });

  app.post('/bills/:id/settle', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: billId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        payments: z
          .array(
            z.object({
              method: z.enum(['CASH', 'CARD', 'UPI', 'OTHER']),
              amount: z.coerce.number().int().min(1),
              reference: z.string().trim().max(100).optional().nullable(),
            })
          )
          .min(1),
      })
      .parse(request.body);

    const ts = nowIso();
    const isWaiter = request.actor!.role === 'WAITER';

    const result = withTransaction(db, () => {
      const bill = db.prepare('SELECT * FROM bills WHERE id = ? AND branch_id = ?').get(billId, branchId) as
        | Record<string, unknown>
        | undefined;
      if (!bill) throw new NotFoundError('Bill not found');
      if (bill.status !== 'UNPAID') throw new ConflictError(`Bill is already ${bill.status}`);

      const order = db.prepare('SELECT * FROM orders WHERE id = ?').get(bill.order_id) as Record<string, unknown>;
      const totalTender = body.payments.reduce((s, p) => s + p.amount, 0);

      if (isWaiter) {
        // Waiter can only mark payment collected; receptionist settles!
        db.prepare(
          'UPDATE bills SET waiter_marked_paid = 1, marked_paid_by = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
        ).run(request.actor!.userId, ts, billId);

        recordAudit(db, {
          branchId,
          userId: request.actor!.userId,
          action: 'BILL_WAITER_MARKED_PAID',
          entityType: 'bills',
          entityId: billId,
          after: { totalTender, payments: body.payments },
          ipAddress: request.ip,
        });

        return { settled: false, waiterMarkedPaid: true, ...loadBillDetail(billId, branchId), tableId: order.table_id as string | null };
      }

      // Receptionist / Admin settlement
      const alreadyPaid = (
        db
          .prepare('SELECT COALESCE(SUM(CASE WHEN is_reversal = 0 THEN amount ELSE -amount END), 0) as paid FROM payments WHERE bill_id = ?')
          .get(billId) as { paid: number }
      ).paid;

      const grandTotal = bill.grand_total as number;
      const newTotalPaid = alreadyPaid + totalTender;
      const isFullPayment = newTotalPaid >= grandTotal;

      for (const p of body.payments) {
        const pid = randomUUID();
        db.prepare(
          `INSERT INTO payments
            (id, branch_id, bill_id, method, amount, reference, received_by, received_at, is_reversal, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 1)`
        ).run(pid, branchId, billId, p.method, p.amount, p.reference ?? null, request.actor!.userId, ts, ts, ts);
      }

      if (!isFullPayment) {
        // Partial payment recorded; bill remains UNPAID until settled in full
        recordAudit(db, {
          branchId,
          userId: request.actor!.userId,
          action: 'PARTIAL_PAYMENT_RECORDED',
          entityType: 'bills',
          entityId: billId,
          after: { paidNow: totalTender, totalPaid: newTotalPaid, balanceDue: grandTotal - newTotalPaid },
          ipAddress: request.ip,
        });
        return {
          settled: false,
          waiterMarkedPaid: false,
          paidSoFar: newTotalPaid,
          balanceDue: grandTotal - newTotalPaid,
          ...loadBillDetail(billId, branchId),
          tableId: order.table_id as string | null,
        };
      }

      // Issue number automatically if settling a saved draft
      let billNumber = bill.bill_number as string | null;
      if (bill.is_saved) {
        const branch = db.prepare('SELECT code FROM branches WHERE id = ?').get(branchId) as { code: string };
        const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId) as {
          bill_number_period: BillNumberPeriod;
          bill_number_format: string | null;
          bill_number_prefix: string;
          floor_code: string | null;
        };
        billNumber = allocateBillNumber(db, {
          branchId,
          branchCode: branch.code,
          businessDate: bill.business_date as string,
          periodType: settings.bill_number_period,
          prefix: settings.bill_number_prefix,
          floorCode: settings.floor_code,
          template: settings.bill_number_format,
        });
      }

      db.prepare(
        `UPDATE bills
         SET bill_number = ?, is_saved = 0, status = 'PAID', settled_by = ?, settled_at = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(billNumber, request.actor!.userId, ts, ts, billId);

      db.prepare(
        "UPDATE orders SET status = 'SETTLED', settled_at = ?, closed_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(ts, ts, ts, bill.order_id);

      const stockDeduction = deductStockForOrder(db, {
        branchId,
        orderId: bill.order_id as string,
        billId,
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
          `UPDATE tables
           SET live_order_count = ?, status = CASE WHEN ? = 0 THEN 'AVAILABLE' ELSE 'OCCUPIED' END,
               held_until = NULL, held_by = NULL, hold_reason = NULL,
               merged_into_table_id = NULL, updated_at = ?, sync_version = sync_version + 1
           WHERE id = ?`
        ).run(remaining, remaining, ts, order.table_id);
      }

      rebuildDailyAggregatesForDate(db, branchId, bill.business_date as string);

      const detail = loadBillDetail(billId, branchId);
      enqueueSync(db, 'bills', billId, 'UPDATE', detail.bill);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'BILL_SETTLED',
        entityType: 'bills',
        entityId: billId,
        after: { billNumber, grandTotal, totalPaid: newTotalPaid },
        ipAddress: request.ip,
      });

      return {
        settled: true,
        waiterMarkedPaid: false,
        stockWarnings: stockDeduction.warnings,
        stockDeductionCount: stockDeduction.deductions,
        stockTypes: stockDeduction.stockTypes,
        ...detail,
        tableId: order.table_id as string | null,
      };
    });

    if (result.waiterMarkedPaid) {
      realtime.emitBranch(branchId, 'bill:marked_paid', result);
    } else if (result.settled) {
      realtime.emitBranch(branchId, 'bill:settled', result);
      if ('stockDeductionCount' in result && result.stockDeductionCount && result.stockDeductionCount > 0) {
        realtime.emitBranch(branchId, 'inventory:changed', {
          branchId,
          stockTypes: 'stockTypes' in result ? result.stockTypes : ['COOKED'],
          warnings: result.stockWarnings,
        });
      }
      if (result.tableId) {
        realtime.emitBranch(branchId, 'table:status_changed', { tableId: result.tableId });
      }
    }
    return result;
  });

  app.post('/bills/:id/void', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: billId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const { reason } = z.object({ reason: z.string().trim().min(2).max(200) }).parse(request.body);
    const ts = nowIso();

    const result = withTransaction(db, () => {
      const bill = db.prepare('SELECT * FROM bills WHERE id = ? AND branch_id = ?').get(billId, branchId) as
        | Record<string, unknown>
        | undefined;
      if (!bill) throw new NotFoundError('Bill not found');
      if (bill.status !== 'UNPAID') {
        throw new ConflictError('Only UNPAID bills can be voided; settled bills require a refund');
      }

      db.prepare(
        "UPDATE bills SET status = 'VOIDED', void_reason = ?, voided_by = ?, voided_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(reason, request.actor!.userId, ts, ts, billId);

      const order = db.prepare('SELECT * FROM orders WHERE id = ?').get(bill.order_id) as Record<string, unknown>;
      const hasFired =
        (
          db
            .prepare("SELECT COUNT(*) as cnt FROM order_lines WHERE order_id = ? AND status = 'FIRED' AND deleted_at IS NULL")
            .get(bill.order_id) as { cnt: number }
        ).cnt > 0;

      db.prepare("UPDATE orders SET status = ?, billed_at = NULL, updated_at = ? WHERE id = ?").run(
        hasFired ? 'FIRED' : 'OPEN',
        ts,
        bill.order_id
      );

      if (order.table_id) {
        db.prepare("UPDATE tables SET status = 'OCCUPIED', updated_at = ? WHERE id = ?").run(ts, order.table_id);
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'BILL_VOIDED',
        entityType: 'bills',
        entityId: billId,
        reason,
        ipAddress: request.ip,
      });

      return { ...loadBillDetail(billId, branchId), tableId: order.table_id as string | null };
    });

    realtime.emitBranch(branchId, 'bill:voided', result);
    if (result.tableId) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: result.tableId, status: 'OCCUPIED' });
    }
    return result;
  });

  app.post('/bills/:id/refund', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: billId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        paymentId: z.string().uuid().optional(),
        amount: z.coerce.number().int().min(1),
        reason: z.string().trim().min(2).max(200),
        issueCreditNote: z.boolean().default(true),
      })
      .parse(request.body);

    const ts = nowIso();
    const result = withTransaction(db, () => {
      const bill = db.prepare('SELECT * FROM bills WHERE id = ? AND branch_id = ?').get(billId, branchId) as
        | Record<string, unknown>
        | undefined;
      if (!bill) throw new NotFoundError('Bill not found');
      if (!['PAID', 'PARTIALLY_REFUNDED'].includes(bill.status as string)) {
        throw new ConflictError('Only PAID or PARTIALLY_REFUNDED bills can be refunded');
      }

      const origPayments = db
        .prepare('SELECT * FROM payments WHERE bill_id = ? AND is_reversal = 0 ORDER BY received_at ASC')
        .all(billId) as Array<{ id: string; method: string; amount: number }>;
      if (origPayments.length === 0) throw new ConflictError('No original payment records found');

      const targetPayment = body.paymentId
        ? origPayments.find((p) => p.id === body.paymentId)
        : origPayments[0];
      if (!targetPayment) throw new NotFoundError('Target payment to reverse not found');

      const alreadyReversedTotal = (
        db
          .prepare('SELECT COALESCE(SUM(amount), 0) as rev FROM payments WHERE bill_id = ? AND is_reversal = 1')
          .get(billId) as { rev: number }
      ).rev;
      const totalCollected = origPayments.reduce((s, p) => s + p.amount, 0);
      const refundableRemaining = totalCollected - alreadyReversedTotal;

      if (body.amount > refundableRemaining) {
        throw new BadRequestError(`Refund exceeds refundable balance (${refundableRemaining} paise)`);
      }

      const reversalId = randomUUID();
      db.prepare(
        `INSERT INTO payments
          (id, branch_id, bill_id, method, amount, received_by, received_at, is_reversal, reverses_payment_id, refund_reason, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, 1)`
      ).run(reversalId, branchId, billId, targetPayment.method, body.amount, request.actor!.userId, ts, targetPayment.id, body.reason, ts, ts);

      const newReversedTotal = alreadyReversedTotal + body.amount;
      const newStatus = newReversedTotal >= (bill.grand_total as number) ? 'REFUNDED' : 'PARTIALLY_REFUNDED';
      db.prepare('UPDATE bills SET status = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(
        newStatus,
        ts,
        billId
      );

      let creditNoteId: string | null = null;
      if (body.issueCreditNote) {
        const branch = db.prepare('SELECT code FROM branches WHERE id = ?').get(branchId) as { code: string };
        const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId) as {
          bill_number_period: BillNumberPeriod;
          bill_number_format: string | null;
          bill_number_prefix: string;
          floor_code: string | null;
        };
        const cnNumber = allocateBillNumber(db, {
          branchId,
          branchCode: branch.code,
          businessDate: bill.business_date as string,
          periodType: settings.bill_number_period,
          prefix: `CN-${settings.bill_number_prefix}`,
          floorCode: settings.floor_code,
          template: settings.bill_number_format,
        });
        creditNoteId = randomUUID();
        db.prepare(
          `INSERT INTO bills
            (id, branch_id, order_id, bill_number, table_number, party_label, subtotal, discount_amount, taxable_value, cgst_amount, sgst_amount, rounding_adjustment, grand_total, is_saved, status, is_credit_note, reverses_bill_id, void_reason, voided_by, business_date, generated_at, settled_at, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, 0, 0, 0, ?, 0, 'REFUNDED', 1, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
        ).run(
          creditNoteId,
          branchId,
          bill.order_id,
          cnNumber,
          bill.table_number ?? null,
          bill.party_label ?? null,
          -body.amount,
          -body.amount,
          -body.amount,
          billId,
          body.reason,
          request.actor!.userId,
          bill.business_date,
          ts,
          ts,
          ts,
          ts
        );
      }

      rebuildDailyAggregatesForDate(db, branchId, bill.business_date as string);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'BILL_REFUNDED',
        entityType: 'bills',
        entityId: billId,
        reason: body.reason,
        after: { amount: body.amount, newStatus, creditNoteId },
        ipAddress: request.ip,
      });

      return { ...loadBillDetail(billId, branchId), creditNoteId };
    });

    realtime.emitBranch(branchId, 'bill:refunded', result);
    return result;
  });
}
