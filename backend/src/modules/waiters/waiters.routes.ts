import { randomBytes, randomUUID } from 'node:crypto';
import bcrypt from 'bcryptjs';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { detectLanIpv4, type AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { ConflictError, NotFoundError, BadRequestError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { addDaysToYmd, computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

type WaiterPeriodPreset = 'today' | 'yesterday' | 'all' | 'custom';

interface ResolvedPeriod {
  preset: WaiterPeriodPreset;
  fromDate: string | null;
  toDate: string | null;
}

function resolveStatsPeriod(
  db: SqliteDb,
  branchId: string,
  query: { preset?: WaiterPeriodPreset; fromDate?: string; toDate?: string }
): ResolvedPeriod {
  const preset: WaiterPeriodPreset = query.preset ?? (query.fromDate && query.toDate ? 'custom' : 'today');
  if (preset === 'all') {
    return { preset: 'all', fromDate: null, toDate: null };
  }

  const settings = db
    .prepare('SELECT business_day_start FROM branch_settings WHERE branch_id = ?')
    .get(branchId) as { business_day_start: string } | undefined;
  const today = computeBusinessDate(new Date(), settings?.business_day_start ?? '03:00');

  if (preset === 'yesterday') {
    const y = addDaysToYmd(today, -1);
    return { preset: 'yesterday', fromDate: y, toDate: y };
  }
  if (preset === 'custom' && query.fromDate && query.toDate) {
    if (query.fromDate > query.toDate) {
      throw new BadRequestError('fromDate must be on or before toDate');
    }
    return { preset: 'custom', fromDate: query.fromDate, toDate: query.toDate };
  }
  return { preset: 'today', fromDate: today, toDate: today };
}

function emptyWaiterStats() {
  return {
    order_count: 0,
    live_order_count: 0,
    settled_order_count: 0,
    cancelled_order_count: 0,
    dish_count: 0,
    unique_dish_count: 0,
    total_amount: 0,
    settled_amount: 0,
    average_order_value: 0,
    top_dishes: [] as Array<{
      dish_id: string;
      dish_name: string;
      portion_name: string;
      qty_sold: number;
      amount: number;
    }>,
  };
}

export function registerWaiterRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  app.get('/waiters', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        search: z.string().optional(),
        preset: z.enum(['today', 'yesterday', 'all', 'custom']).optional(),
        fromDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
        toDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
      })
      .parse(request.query);
    const like = query.search?.trim() ? `%${query.search.trim()}%` : null;
    const period = resolveStatsPeriod(db, branchId, query);
    const dateFilter = period.fromDate !== null && period.toDate !== null;
    const dateSql = dateFilter ? 'AND o.business_date BETWEEN ? AND ?' : '';
    const dateArgs = dateFilter ? [period.fromDate!, period.toDate!] : [];

    const waiters = db
      .prepare(
        `SELECT id, branch_id, username, full_name, employee_code, is_active, last_login_at, created_at, updated_at
         FROM users
         WHERE branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL
           AND (? IS NULL OR full_name LIKE ? OR username LIKE ? OR COALESCE(employee_code, '') LIKE ?)
         ORDER BY is_active DESC, full_name ASC`
      )
      .all(branchId, like, like, like, like) as Array<Record<string, unknown>>;

    const devices = db
      .prepare(
        `SELECT id, user_id, device_name, paired_at, last_seen_at
         FROM devices
         WHERE branch_id = ? AND is_revoked = 0
         ORDER BY paired_at DESC`
      )
      .all(branchId) as Array<Record<string, unknown>>;

    const byUser = new Map<string, Array<Record<string, unknown>>>();
    for (const d of devices) {
      const uid = d.user_id as string;
      const list = byUser.get(uid) ?? [];
      list.push(d);
      byUser.set(uid, list);
    }

    // Per-waiter order counts & amounts
    const orderStatsRows = db
      .prepare(
        `SELECT o.waiter_id,
                SUM(CASE WHEN o.status != 'CANCELLED' THEN 1 ELSE 0 END) as order_count,
                SUM(CASE WHEN o.status IN ('OPEN','FIRED','BILLED') THEN 1 ELSE 0 END) as live_order_count,
                SUM(CASE WHEN o.status = 'SETTLED' THEN 1 ELSE 0 END) as settled_order_count,
                SUM(CASE WHEN o.status = 'CANCELLED' THEN 1 ELSE 0 END) as cancelled_order_count,
                COALESCE(SUM(CASE WHEN o.status != 'CANCELLED' THEN o.grand_total ELSE 0 END), 0) as total_amount,
                COALESCE(SUM(CASE WHEN o.status = 'SETTLED' THEN o.grand_total ELSE 0 END), 0) as settled_amount
         FROM orders o
         WHERE o.branch_id = ? AND o.deleted_at IS NULL AND o.waiter_id IS NOT NULL ${dateSql}
         GROUP BY o.waiter_id`
      )
      .all(branchId, ...dateArgs) as Array<{
      waiter_id: string;
      order_count: number;
      live_order_count: number;
      settled_order_count: number;
      cancelled_order_count: number;
      total_amount: number;
      settled_amount: number;
    }>;

    const orderStatsByWaiter = new Map(orderStatsRows.map((r) => [r.waiter_id, r]));

    // Per-waiter dish quantities & unique dishes
    const dishTotalsRows = db
      .prepare(
        `SELECT o.waiter_id,
                COALESCE(SUM(ol.billable_quantity), 0) as dish_count,
                COUNT(DISTINCT ol.dish_id) as unique_dish_count
         FROM order_lines ol
         JOIN orders o ON o.id = ol.order_id
         WHERE o.branch_id = ? AND o.deleted_at IS NULL AND o.waiter_id IS NOT NULL
           AND o.status != 'CANCELLED'
           AND ol.deleted_at IS NULL AND ol.billable_quantity > 0 ${dateSql}
         GROUP BY o.waiter_id`
      )
      .all(branchId, ...dateArgs) as Array<{
      waiter_id: string;
      dish_count: number;
      unique_dish_count: number;
    }>;

    const dishTotalsByWaiter = new Map(dishTotalsRows.map((r) => [r.waiter_id, r]));

    // Top dishes per waiter (top 3 for card preview)
    const waiterDishRows = db
      .prepare(
        `SELECT o.waiter_id,
                ol.dish_id,
                ol.dish_name,
                ol.portion_name,
                COALESCE(SUM(ol.billable_quantity), 0) as qty_sold,
                COALESCE(SUM(ol.billable_total), 0) as amount
         FROM order_lines ol
         JOIN orders o ON o.id = ol.order_id
         WHERE o.branch_id = ? AND o.deleted_at IS NULL AND o.waiter_id IS NOT NULL
           AND o.status != 'CANCELLED'
           AND ol.deleted_at IS NULL AND ol.billable_quantity > 0 ${dateSql}
         GROUP BY o.waiter_id, ol.dish_id, ol.dish_name, ol.portion_name
         ORDER BY qty_sold DESC, amount DESC`
      )
      .all(branchId, ...dateArgs) as Array<{
      waiter_id: string;
      dish_id: string;
      dish_name: string;
      portion_name: string;
      qty_sold: number;
      amount: number;
    }>;

    const topDishesByWaiter = new Map<
      string,
      Array<{ dish_id: string; dish_name: string; portion_name: string; qty_sold: number; amount: number }>
    >();
    for (const row of waiterDishRows) {
      const list = topDishesByWaiter.get(row.waiter_id) ?? [];
      if (list.length < 3) {
        list.push({
          dish_id: row.dish_id,
          dish_name: row.dish_name,
          portion_name: row.portion_name,
          qty_sold: row.qty_sold,
          amount: row.amount,
        });
        topDishesByWaiter.set(row.waiter_id, list);
      }
    }

    let totalOrders = 0;
    let totalDishes = 0;
    let totalAmount = 0;
    let totalSettledAmount = 0;

    const enrichedWaiters = waiters.map((w) => {
      const uid = w.id as string;
      const devs = byUser.get(uid) ?? [];
      const os = orderStatsByWaiter.get(uid);
      const dt = dishTotalsByWaiter.get(uid);
      const orderCount = os?.order_count ?? 0;
      const liveOrderCount = os?.live_order_count ?? 0;
      const settledOrderCount = os?.settled_order_count ?? 0;
      const cancelledOrderCount = os?.cancelled_order_count ?? 0;
      const waiterTotalAmount = os?.total_amount ?? 0;
      const waiterSettledAmount = os?.settled_amount ?? 0;
      const dishCount = dt?.dish_count ?? 0;
      const uniqueDishCount = dt?.unique_dish_count ?? 0;

      totalOrders += orderCount;
      totalDishes += dishCount;
      totalAmount += waiterTotalAmount;
      totalSettledAmount += waiterSettledAmount;

      return {
        ...w,
        devices: devs,
        device_count: devs.length,
        order_count: orderCount,
        live_order_count: liveOrderCount,
        settled_order_count: settledOrderCount,
        cancelled_order_count: cancelledOrderCount,
        dish_count: dishCount,
        unique_dish_count: uniqueDishCount,
        total_amount: waiterTotalAmount,
        settled_amount: waiterSettledAmount,
        average_order_value: orderCount > 0 ? Math.round(waiterTotalAmount / orderCount) : 0,
        top_dishes: topDishesByWaiter.get(uid) ?? [],
      };
    });

    return {
      period,
      totals: {
        order_count: totalOrders,
        dish_count: totalDishes,
        total_amount: totalAmount,
        settled_amount: totalSettledAmount,
      },
      waiters: enrichedWaiters,
    };
  });

  app.get('/waiters/:id/summary', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const query = z
      .object({
        preset: z.enum(['today', 'yesterday', 'all', 'custom']).optional(),
        fromDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
        toDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
      })
      .parse(request.query);

    const waiter = db
      .prepare(
        `SELECT id, branch_id, username, full_name, employee_code, is_active, last_login_at, created_at, updated_at
         FROM users
         WHERE id = ? AND branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL`
      )
      .get(id, branchId) as Record<string, unknown> | undefined;
    if (!waiter) throw new NotFoundError('Waiter not found');

    const period = resolveStatsPeriod(db, branchId, query);
    const dateFilter = period.fromDate !== null && period.toDate !== null;
    const dateSql = dateFilter ? 'AND o.business_date BETWEEN ? AND ?' : '';
    const dateArgs = dateFilter ? [period.fromDate!, period.toDate!] : [];

    const statsRow = db
      .prepare(
        `SELECT SUM(CASE WHEN o.status != 'CANCELLED' THEN 1 ELSE 0 END) as order_count,
                SUM(CASE WHEN o.status IN ('OPEN','FIRED','BILLED') THEN 1 ELSE 0 END) as live_order_count,
                SUM(CASE WHEN o.status = 'SETTLED' THEN 1 ELSE 0 END) as settled_order_count,
                SUM(CASE WHEN o.status = 'CANCELLED' THEN 1 ELSE 0 END) as cancelled_order_count,
                COALESCE(SUM(CASE WHEN o.status != 'CANCELLED' THEN o.grand_total ELSE 0 END), 0) as total_amount,
                COALESCE(SUM(CASE WHEN o.status = 'SETTLED' THEN o.grand_total ELSE 0 END), 0) as settled_amount
         FROM orders o
         WHERE o.branch_id = ? AND o.waiter_id = ? AND o.deleted_at IS NULL ${dateSql}`
      )
      .get(branchId, id, ...dateArgs) as {
      order_count: number | null;
      live_order_count: number | null;
      settled_order_count: number | null;
      cancelled_order_count: number | null;
      total_amount: number;
      settled_amount: number;
    };

    const dishes = db
      .prepare(
        `SELECT ol.dish_id,
                ol.dish_name,
                ol.portion_name,
                COALESCE(SUM(ol.billable_quantity), 0) as qty_sold,
                COUNT(DISTINCT ol.order_id) as order_count,
                COALESCE(SUM(ol.billable_total), 0) as amount
         FROM order_lines ol
         JOIN orders o ON o.id = ol.order_id
         WHERE o.branch_id = ? AND o.waiter_id = ? AND o.deleted_at IS NULL
           AND o.status != 'CANCELLED'
           AND ol.deleted_at IS NULL AND ol.billable_quantity > 0 ${dateSql}
         GROUP BY ol.dish_id, ol.dish_name, ol.portion_name
         ORDER BY qty_sold DESC, amount DESC`
      )
      .all(branchId, id, ...dateArgs) as Array<{
      dish_id: string;
      dish_name: string;
      portion_name: string;
      qty_sold: number;
      order_count: number;
      amount: number;
    }>;

    const dishCount = dishes.reduce((sum, d) => sum + d.qty_sold, 0);
    const uniqueDishCount = new Set(dishes.map((d) => d.dish_id)).size;
    const orderCount = statsRow.order_count ?? 0;
    const totalAmount = statsRow.total_amount ?? 0;

    const orders = db
      .prepare(
        `SELECT o.id, o.order_number, o.service_type, o.status, o.party_label, o.guest_count,
                o.subtotal, o.discount_amount, o.tax_amount, o.grand_total,
                o.business_date, o.opened_at, o.billed_at, o.settled_at,
                t.table_number,
                b.bill_number, b.status as bill_status,
                (SELECT COALESCE(SUM(ol.billable_quantity), 0)
                 FROM order_lines ol
                 WHERE ol.order_id = o.id AND ol.deleted_at IS NULL AND ol.billable_quantity > 0) as dish_count
         FROM orders o
         LEFT JOIN tables t ON t.id = o.table_id
         LEFT JOIN bills b ON b.order_id = o.id AND b.is_credit_note = 0 AND b.status != 'VOIDED'
         WHERE o.branch_id = ? AND o.waiter_id = ? AND o.deleted_at IS NULL ${dateSql}
         ORDER BY o.opened_at DESC`
      )
      .all(branchId, id, ...dateArgs) as Array<Record<string, unknown>>;

    const orderIds = orders.map((o) => o.id as string);
    const linesByOrder = new Map<string, Array<Record<string, unknown>>>();
    if (orderIds.length > 0) {
      const placeholders = orderIds.map(() => '?').join(',');
      const lines = db
        .prepare(
          `SELECT order_id, dish_id, dish_name, portion_name, unit_price, quantity, billable_quantity, billable_total, status
           FROM order_lines
           WHERE order_id IN (${placeholders}) AND deleted_at IS NULL AND billable_quantity > 0
           ORDER BY created_at ASC`
        )
        .all(...orderIds) as Array<Record<string, unknown>>;
      for (const l of lines) {
        const oid = l.order_id as string;
        const list = linesByOrder.get(oid) ?? [];
        list.push(l);
        linesByOrder.set(oid, list);
      }
    }

    return {
      waiter,
      period,
      stats: {
        order_count: orderCount,
        live_order_count: statsRow.live_order_count ?? 0,
        settled_order_count: statsRow.settled_order_count ?? 0,
        cancelled_order_count: statsRow.cancelled_order_count ?? 0,
        dish_count: dishCount,
        unique_dish_count: uniqueDishCount,
        total_amount: totalAmount,
        settled_amount: statsRow.settled_amount ?? 0,
        average_order_value: orderCount > 0 ? Math.round(totalAmount / orderCount) : 0,
      },
      dishes,
      orders: orders.map((o) => ({
        ...o,
        lines: linesByOrder.get(o.id as string) ?? [],
      })),
    };
  });

  app.post('/waiters', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        fullName: z.string().trim().min(1).max(80),
        username: z
          .string()
          .trim()
          .min(2)
          .max(40)
          .transform((v) => v.toLowerCase()),
        employeeCode: z
          .string()
          .trim()
          .max(20)
          .optional()
          .nullable()
          .transform((v) => (v ? v.toUpperCase() : null)),
        pin: z.string().trim().regex(/^\d{4,8}$/, 'PIN must be 4 to 8 digits'),
      })
      .parse(request.body);

    const dup = db
      .prepare('SELECT id FROM users WHERE branch_id = ? AND LOWER(username) = LOWER(?) AND deleted_at IS NULL')
      .get(branchId, body.username);
    if (dup) throw new ConflictError(`Username "${body.username}" is already in use`);

    const pinHash = await bcrypt.hash(body.pin, 10);
    const id = randomUUID();
    const ts = nowIso();

    const waiter = withTransaction(db, () => {
      db.prepare(
        `INSERT INTO users
          (id, branch_id, username, full_name, role, pin_hash, employee_code, is_active, created_source, created_by, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, 'WAITER', ?, ?, 1, 'BRANCH', ?, ?, ?, 1)`
      ).run(id, branchId, body.username, body.fullName, pinHash, body.employeeCode ?? null, request.actor!.userId, ts, ts);

      const row = db
        .prepare('SELECT id, branch_id, username, full_name, employee_code, is_active, created_at FROM users WHERE id = ?')
        .get(id);
      enqueueSync(db, 'users', id, 'INSERT', row);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'WAITER_CREATED',
        entityType: 'users',
        entityId: id,
        after: { username: body.username, fullName: body.fullName },
        ipAddress: request.ip,
      });
      return row;
    });

    realtime.emitBranch(branchId, 'staff:changed', { type: 'WAITER_CREATED', waiterId: id });
    return reply.status(201).send({
      waiter: { ...(waiter as object), devices: [], device_count: 0, ...emptyWaiterStats() },
    });
  });

  app.patch('/waiters/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        fullName: z.string().trim().min(1).max(80).optional(),
        username: z
          .string()
          .trim()
          .min(2)
          .max(40)
          .transform((v) => v.toLowerCase())
          .optional(),
        employeeCode: z
          .string()
          .trim()
          .max(20)
          .optional()
          .nullable()
          .transform((v) => (v ? v.toUpperCase() : null)),
        isActive: z.boolean().optional(),
      })
      .parse(request.body);

    const existing = db
      .prepare("SELECT * FROM users WHERE id = ? AND branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL")
      .get(id, branchId) as Record<string, unknown> | undefined;
    if (!existing) throw new NotFoundError('Waiter not found');

    if (body.username) {
      const dup = db
        .prepare('SELECT id FROM users WHERE branch_id = ? AND LOWER(username) = LOWER(?) AND id != ? AND deleted_at IS NULL')
        .get(branchId, body.username, id);
      if (dup) throw new ConflictError(`Username "${body.username}" is already in use`);
    }

    const ts = nowIso();
    const waiter = withTransaction(db, () => {
      db.prepare(
        `UPDATE users SET full_name = ?, username = ?, employee_code = ?, is_active = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?`
      ).run(
        body.fullName ?? existing.full_name,
        body.username ?? existing.username,
        body.employeeCode !== undefined ? body.employeeCode : existing.employee_code,
        body.isActive !== undefined ? (body.isActive ? 1 : 0) : existing.is_active,
        ts,
        id
      );
      if (body.isActive === false) {
        db.prepare('UPDATE devices SET is_revoked = 1, updated_at = ? WHERE user_id = ?').run(ts, id);
      }
      const row = db
        .prepare('SELECT id, branch_id, username, full_name, employee_code, is_active, created_at FROM users WHERE id = ?')
        .get(id);
      enqueueSync(db, 'users', id, 'UPDATE', row);
      return row;
    });

    realtime.emitBranch(branchId, 'staff:changed', { type: 'WAITER_UPDATED', waiterId: id });
    return { waiter };
  });

  app.post('/waiters/:id/reset-pin', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const { pin } = z
      .object({ pin: z.string().trim().regex(/^\d{4,8}$/, 'PIN must be 4 to 8 digits') })
      .parse(request.body);

    const existing = db
      .prepare("SELECT id FROM users WHERE id = ? AND branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL")
      .get(id, branchId);
    if (!existing) throw new NotFoundError('Waiter not found');

    const pinHash = await bcrypt.hash(pin, 10);
    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE users SET pin_hash = ?, failed_attempts = 0, locked_until = NULL, updated_at = ? WHERE id = ?').run(
        pinHash,
        ts,
        id
      );
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'WAITER_PIN_RESET',
        entityType: 'users',
        entityId: id,
        ipAddress: request.ip,
      });
    });

    return { ok: true, id };
  });

  app.post('/waiters/:id/pair-token', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const waiter = db
      .prepare("SELECT id, full_name, username, is_active FROM users WHERE id = ? AND branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL")
      .get(id, branchId) as { id: string; full_name: string; username: string; is_active: number } | undefined;
    if (!waiter) throw new NotFoundError('Waiter not found');
    if (!waiter.is_active) throw new ConflictError('Activate waiter before generating a pairing QR');

    const branch = db.prepare('SELECT code, name FROM branches WHERE id = ?').get(branchId) as { code: string; name: string };
    const token = randomBytes(16).toString('hex');
    const tokenId = randomUUID();
    const ts = nowIso();
    const expiresAt = new Date(Date.now() + 10 * 60 * 1000).toISOString();

    withTransaction(db, () => {
      db.prepare(
        'INSERT INTO pair_tokens (id, token, branch_id, user_id, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?)'
      ).run(tokenId, token, branchId, id, expiresAt, ts);
    });

    const host = detectLanIpv4() ?? config.lanIp ?? '127.0.0.1';
    const baseUrl = `http://${host}:${config.PORT}`;
    const qrPayload = JSON.stringify({
      type: 'campbee-pair',
      serverUrl: baseUrl,
      token,
      branchCode: branch.code,
      branchName: branch.name,
      waiterName: waiter.full_name,
      waiterUsername: waiter.username,
      expiresAt,
    });

    return reply.status(201).send({
      token,
      expiresAt,
      serverUrl: baseUrl,
      qrPayload,
      waiter,
    });
  });

  app.delete('/waiters/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db
      .prepare("SELECT id FROM users WHERE id = ? AND branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL")
      .get(id, branchId);
    if (!existing) throw new NotFoundError('Waiter not found');

    const liveOrders = (
      db
        .prepare("SELECT COUNT(*) as cnt FROM orders WHERE waiter_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
        .get(id) as { cnt: number }
    ).cnt;
    if (liveOrders > 0) {
      throw new ConflictError('Reassign or settle live orders assigned to this waiter before deleting');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE devices SET is_revoked = 1, updated_at = ? WHERE user_id = ?').run(ts, id);
      db.prepare('UPDATE users SET deleted_at = ?, is_active = 0, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(
        ts,
        ts,
        id
      );
      enqueueSync(db, 'users', id, 'DELETE', { id });
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'WAITER_DELETED',
        entityType: 'users',
        entityId: id,
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(branchId, 'staff:changed', { type: 'WAITER_DELETED', waiterId: id });
    return { ok: true, id };
  });
}
