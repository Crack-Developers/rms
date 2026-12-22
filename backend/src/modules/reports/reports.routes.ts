import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError } from '../../common/errors.js';
import { recordAudit } from '../../common/audit.js';
import { addDaysToYmd, computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import { rebuildDailyAggregatesForDate } from '../billing/billing.routes.js';

export function registerReportRoutes(app: FastifyInstance, db: SqliteDb, config: AppConfig): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function resolveDateRange(
    branchId: string,
    query: { preset?: string; fromDate?: string; toDate?: string }
  ): { fromDate: string; toDate: string } {
    const settings = db
      .prepare('SELECT business_day_start FROM branch_settings WHERE branch_id = ?')
      .get(branchId) as { business_day_start: string } | undefined;
    const today = computeBusinessDate(new Date(), settings?.business_day_start ?? '03:00');

    if (query.preset === 'yesterday') {
      const y = addDaysToYmd(today, -1);
      return { fromDate: y, toDate: y };
    }
    if (query.fromDate && query.toDate) {
      if (query.fromDate > query.toDate) {
        throw new BadRequestError('fromDate must be on or before toDate');
      }
      return { fromDate: query.fromDate, toDate: query.toDate };
    }
    return { fromDate: today, toDate: today };
  }

  function isDateArchived(branchId: string, businessDateColumn = 'b.business_date'): string {
    return `NOT EXISTS (
      SELECT 1 FROM archived_periods ap
      WHERE ap.branch_id = ? AND ${businessDateColumn} BETWEEN ap.from_date AND ap.to_date
    )`;
  }

  app.get('/reports/sales', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        preset: z.enum(['today', 'yesterday', 'custom']).optional(),
        fromDate: z.string().optional(),
        toDate: z.string().optional(),
        serviceType: z.enum(['ALL', 'DINE_IN', 'TAKEAWAY', 'DELIVERY']).default('ALL'),
        search: z.string().optional(),
        includeArchived: z.enum(['true', 'false']).default('false'),
      })
      .parse(request.query);

    const { fromDate, toDate } = resolveDateRange(branchId, query);
    const includeArch = query.includeArchived === 'true';
    const archClause = includeArch ? '1=1' : isDateArchived(branchId, 'b.business_date');
    const stFilter = query.serviceType === 'ALL' ? null : query.serviceType;

    const summaryParams = includeArch
      ? [branchId, fromDate, toDate, stFilter, stFilter]
      : [branchId, fromDate, toDate, stFilter, stFilter, branchId];

    const summary = db
      .prepare(
        `SELECT COUNT(b.id) as settled_bill_count,
                COUNT(DISTINCT b.order_id) as order_count,
                COALESCE(SUM(b.subtotal), 0) as subtotal,
                COALESCE(SUM(b.discount_amount), 0) as discount_total,
                COALESCE(SUM(b.cgst_amount), 0) as cgst_total,
                COALESCE(SUM(b.sgst_amount), 0) as sgst_total,
                COALESCE(SUM(b.cgst_amount + b.sgst_amount), 0) as tax_total,
                COALESCE(SUM(b.rounding_adjustment), 0) as rounding_total,
                COALESCE(SUM(b.grand_total), 0) as total_revenue
         FROM bills b
         JOIN orders o ON o.id = b.order_id
         WHERE b.branch_id = ?
           AND b.business_date BETWEEN ? AND ?
           AND b.is_saved = 0
           AND b.is_credit_note = 0
           AND b.status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')
           AND (? IS NULL OR o.service_type = ?)
           AND ${archClause}`
      )
      .get(...summaryParams) as Record<string, number>;

    // Net refunds in period
    const refundParams = includeArch ? [branchId, fromDate, toDate] : [branchId, fromDate, toDate, branchId];
    const refundsRow = db
      .prepare(
        `SELECT COALESCE(SUM(p.amount), 0) as total_refunded
         FROM payments p
         JOIN bills b ON b.id = p.bill_id
         WHERE b.branch_id = ? AND b.business_date BETWEEN ? AND ? AND p.is_reversal = 1
           AND ${includeArch ? '1=1' : isDateArchived(branchId, 'b.business_date')}`
      )
      .get(...refundParams) as { total_refunded: number };

    const paymentBreakdown = db
      .prepare(
        `SELECT p.method,
                COALESCE(SUM(CASE WHEN p.is_reversal = 0 THEN p.amount ELSE -p.amount END), 0) as net_amount,
                COUNT(CASE WHEN p.is_reversal = 0 THEN 1 END) as transaction_count
         FROM payments p
         JOIN bills b ON b.id = p.bill_id
         JOIN orders o ON o.id = b.order_id
         WHERE b.branch_id = ?
           AND b.business_date BETWEEN ? AND ?
           AND b.is_saved = 0
           AND b.status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')
           AND (? IS NULL OR o.service_type = ?)
           AND ${archClause}
         GROUP BY p.method
         ORDER BY net_amount DESC`
      )
      .all(...summaryParams);

    const searchLike = query.search?.trim() ? `%${query.search.trim()}%` : null;
    const dishParams = includeArch
      ? [branchId, fromDate, toDate, stFilter, stFilter, searchLike, searchLike]
      : [branchId, fromDate, toDate, stFilter, stFilter, searchLike, searchLike, branchId];

    const dishes = db
      .prepare(
        `SELECT ol.dish_id, ol.dish_name, ol.portion_name,
                COALESCE(SUM(ol.billable_quantity), 0) as qty_sold,
                COALESCE(SUM(ol.billable_total), 0) as revenue,
                CASE WHEN SUM(ol.billable_quantity) > 0 THEN ROUND(SUM(ol.billable_total) * 1.0 / SUM(ol.billable_quantity)) ELSE 0 END as avg_price
         FROM order_lines ol
         JOIN bills b ON b.order_id = ol.order_id
         JOIN orders o ON o.id = b.order_id
         WHERE b.branch_id = ?
           AND b.business_date BETWEEN ? AND ?
           AND b.is_saved = 0
           AND b.is_credit_note = 0
           AND b.status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')
           AND ol.deleted_at IS NULL
           AND ol.billable_quantity > 0
           AND (? IS NULL OR o.service_type = ?)
           AND (? IS NULL OR ol.dish_name LIKE ?)
           AND ${archClause}
         GROUP BY ol.dish_id, ol.dish_name, ol.portion_name
         ORDER BY revenue DESC`
      )
      .all(...dishParams);

    const wasteTotalRow = db
      .prepare(
        'SELECT COALESCE(SUM(quantity), 0) as qty_wasted, COALESCE(SUM(waste_value), 0) as waste_value FROM waste_events WHERE branch_id = ? AND business_date BETWEEN ? AND ?'
      )
      .get(branchId, fromDate, toDate) as { qty_wasted: number; waste_value: number };

    const billCount = summary.settled_bill_count ?? 0;
    const totalRevenue = summary.total_revenue ?? 0;

    return {
      fromDate,
      toDate,
      serviceType: query.serviceType,
      summary: {
        ...summary,
        total_refunded: refundsRow.total_refunded,
        net_revenue: totalRevenue - refundsRow.total_refunded,
        average_order_value: billCount > 0 ? Math.round(totalRevenue / billCount) : 0,
        qty_wasted: wasteTotalRow.qty_wasted,
        waste_value: wasteTotalRow.waste_value,
      },
      paymentBreakdown,
      dishes,
    };
  });

  app.get('/reports/waste', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        preset: z.enum(['today', 'yesterday', 'custom']).optional(),
        fromDate: z.string().optional(),
        toDate: z.string().optional(),
      })
      .parse(request.query);
    const { fromDate, toDate } = resolveDateRange(branchId, query);

    const summary = db
      .prepare(
        `SELECT dish_id, dish_name, portion_name,
                COALESCE(SUM(quantity), 0) as qty_wasted,
                COALESCE(SUM(core_wasted), 0) as core_wasted,
                COALESCE(SUM(waste_value), 0) as waste_value
         FROM waste_events
         WHERE branch_id = ? AND business_date BETWEEN ? AND ?
         GROUP BY dish_id, dish_name, portion_name
         ORDER BY waste_value DESC`
      )
      .all(branchId, fromDate, toDate);

    return { fromDate, toDate, summary };
  });

  app.get('/reports/waste/events', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        preset: z.enum(['today', 'yesterday', 'custom']).optional(),
        fromDate: z.string().optional(),
        toDate: z.string().optional(),
      })
      .parse(request.query);
    const { fromDate, toDate } = resolveDateRange(branchId, query);

    const events = db
      .prepare(
        `SELECT we.*, u.full_name as cancelled_by_name, o.order_number, k.kot_number
         FROM waste_events we
         LEFT JOIN users u ON u.id = we.cancelled_by
         LEFT JOIN orders o ON o.id = we.order_id
         LEFT JOIN kots k ON k.id = we.kot_id
         WHERE we.branch_id = ? AND we.business_date BETWEEN ? AND ?
         ORDER BY we.cancelled_at DESC`
      )
      .all(branchId, fromDate, toDate);

    return { fromDate, toDate, events };
  });

  app.get('/reports/bills', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        preset: z.enum(['today', 'yesterday', 'custom']).optional(),
        fromDate: z.string().optional(),
        toDate: z.string().optional(),
        status: z.string().optional(),
        search: z.string().optional(),
      })
      .parse(request.query);
    const { fromDate, toDate } = resolveDateRange(branchId, query);
    const searchLike = query.search?.trim() ? `%${query.search.trim()}%` : null;

    const bills = db
      .prepare(
        `SELECT b.*, o.order_number, o.service_type,
                u_settle.full_name as settled_by_name
         FROM bills b
         JOIN orders o ON o.id = b.order_id
         LEFT JOIN users u_settle ON u_settle.id = b.settled_by
         WHERE b.branch_id = ? AND b.business_date BETWEEN ? AND ?
           AND (? IS NULL OR b.status = ?)
           AND (? IS NULL OR COALESCE(b.bill_number, '') LIKE ? OR COALESCE(b.table_number, '') LIKE ? OR o.order_number LIKE ?)
         ORDER BY b.generated_at DESC`
      )
      .all(
        branchId,
        fromDate,
        toDate,
        query.status ?? null,
        query.status ?? null,
        searchLike,
        searchLike,
        searchLike,
        searchLike
      );

    return { fromDate, toDate, bills };
  });

  app.get('/reports/branches', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async () => {
    const branches = db
      .prepare('SELECT id, code, name, currency, timezone FROM branches WHERE deleted_at IS NULL ORDER BY created_at')
      .all();
    return { branches };
  });

  app.get('/reports/archive/preview', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z.object({ fromDate: z.string(), toDate: z.string() }).parse(request.query);
    if (query.fromDate > query.toDate) throw new BadRequestError('fromDate must be on or before toDate');

    const stats = db
      .prepare(
        `SELECT COUNT(*) as bill_count, COALESCE(SUM(grand_total), 0) as grand_total
         FROM bills
         WHERE branch_id = ? AND business_date BETWEEN ? AND ? AND is_saved = 0 AND is_credit_note = 0 AND status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')`
      )
      .get(branchId, query.fromDate, query.toDate) as { bill_count: number; grand_total: number };

    const history = db
      .prepare(
        `SELECT ap.*, u.full_name as archived_by_name
         FROM archived_periods ap
         JOIN users u ON u.id = ap.archived_by
         WHERE ap.branch_id = ?
         ORDER BY ap.archived_at DESC`
      )
      .all(branchId);

    return { ...stats, fromDate: query.fromDate, toDate: query.toDate, history };
  });

  app.post('/reports/archive', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z.object({ fromDate: z.string(), toDate: z.string() }).parse(request.body);
    if (body.fromDate > body.toDate) throw new BadRequestError('fromDate must be on or before toDate');

    const ts = nowIso();
    const archive = withTransaction(db, () => {
      const stats = db
        .prepare(
          `SELECT COUNT(*) as bill_count, COALESCE(SUM(grand_total), 0) as grand_total
           FROM bills
           WHERE branch_id = ? AND business_date BETWEEN ? AND ? AND is_saved = 0 AND is_credit_note = 0 AND status IN ('PAID','PARTIALLY_REFUNDED','REFUNDED')`
        )
        .get(branchId, body.fromDate, body.toDate) as { bill_count: number; grand_total: number };

      const id = randomUUID();
      db.prepare(
        'INSERT INTO archived_periods (id, branch_id, from_date, to_date, bill_count, grand_total, archived_by, archived_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)'
      ).run(id, branchId, body.fromDate, body.toDate, stats.bill_count, stats.grand_total, request.actor!.userId, ts);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'PERIOD_ARCHIVED',
        entityType: 'archived_periods',
        entityId: id,
        after: { ...body, ...stats },
        ipAddress: request.ip,
      });

      return db.prepare('SELECT * FROM archived_periods WHERE id = ?').get(id);
    });

    return reply.status(201).send({ archive });
  });

  app.post('/reports/rebuild', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { businessDate } = z.object({ businessDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/) }).parse(request.body);
    withTransaction(db, () => rebuildDailyAggregatesForDate(db, branchId, businessDate));
    return { ok: true, businessDate };
  });
}
