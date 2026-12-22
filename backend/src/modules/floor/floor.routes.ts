import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { allocateOrderNumber } from '../../common/sequences.js';
import { computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

export function registerFloorRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): { runBackgroundSweeps: () => void } {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function refreshExpiredHoldsAndReservations(): void {
    const now = nowIso();
    // 1. Auto-release expired table holds
    const expiredHolds = db
      .prepare(
        "SELECT id, branch_id, table_number FROM tables WHERE status = 'ON_HOLD' AND held_until IS NOT NULL AND held_until <= ? AND deleted_at IS NULL"
      )
      .all(now) as Array<{ id: string; branch_id: string; table_number: string }>;

    for (const t of expiredHolds) {
      withTransaction(db, () => {
        db.prepare(
          "UPDATE tables SET status = CASE WHEN live_order_count > 0 THEN 'OCCUPIED' ELSE 'AVAILABLE' END, held_until = NULL, held_by = NULL, hold_reason = NULL, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
        ).run(now, t.id);
      });
      realtime.emitBranch(t.branch_id, 'table:status_changed', { tableId: t.id, status: 'AVAILABLE' });
    }

    // 2. Auto-release overdue reservations
    const overdueRes = db
      .prepare(
        "SELECT id, branch_id, primary_table_id FROM reservations WHERE status = 'PENDING' AND auto_release_at <= ? AND deleted_at IS NULL"
      )
      .all(now) as Array<{ id: string; branch_id: string; primary_table_id: string | null }>;

    for (const res of overdueRes) {
      const releasedTables: string[] = [];
      withTransaction(db, () => {
        db.prepare(
          "UPDATE reservations SET status = 'AUTO_RELEASED', released_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
        ).run(now, now, res.id);

        const linked = db
          .prepare('SELECT table_id FROM reservation_tables WHERE reservation_id = ?')
          .all(res.id) as Array<{ table_id: string }>;
        for (const l of linked) {
          const updated = db
            .prepare(
              "UPDATE tables SET status = 'AVAILABLE', updated_at = ?, sync_version = sync_version + 1 WHERE id = ? AND status = 'RESERVED' AND live_order_count = 0"
            )
            .run(now, l.table_id);
          if (updated.changes > 0) releasedTables.push(l.table_id);
        }
      });
      realtime.emitBranch(res.branch_id, 'reservation:auto_released', {
        reservationId: res.id,
        releasedTables,
      });
      for (const tid of releasedTables) {
        realtime.emitBranch(res.branch_id, 'table:status_changed', { tableId: tid, status: 'AVAILABLE' });
      }
    }
  }

  // --- SECTIONS ---
  app.get('/sections', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const sections = db
      .prepare(
        `SELECT s.*,
                (SELECT COUNT(*) FROM tables t WHERE t.section_id = s.id AND t.deleted_at IS NULL AND t.is_active = 1) as table_count
         FROM sections s
         WHERE s.branch_id = ? AND s.deleted_at IS NULL
         ORDER BY s.display_order ASC, s.created_at ASC`
      )
      .all(branchId);
    return { sections };
  });

  app.post('/sections', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        name: z.string().trim().min(1).max(60),
        description: z.string().trim().max(200).optional().nullable(),
        displayOrder: z.coerce.number().int().min(0).optional(),
        tableCount: z.coerce.number().int().min(0).max(100).default(0),
        seatsPerTable: z.coerce.number().int().min(1).max(30).default(4),
      })
      .parse(request.body);

    const dup = db
      .prepare('SELECT id FROM sections WHERE branch_id = ? AND LOWER(name) = LOWER(?) AND deleted_at IS NULL')
      .get(branchId, body.name);
    if (dup) throw new ConflictError(`Section "${body.name}" already exists`);

    const maxOrder = (
      db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM sections WHERE branch_id = ? AND deleted_at IS NULL').get(branchId) as { m: number }
    ).m;

    const sectionId = randomUUID();
    const ts = nowIso();
    const createdTables: Array<Record<string, unknown>> = [];

    const section = withTransaction(db, () => {
      db.prepare(
        'INSERT INTO sections (id, branch_id, name, description, display_order, is_active, created_at, updated_at, sync_version) VALUES (?, ?, ?, ?, ?, 1, ?, ?, 1)'
      ).run(sectionId, branchId, body.name, body.description ?? null, body.displayOrder ?? maxOrder + 1, ts, ts);

      const prefix = body.name.toUpperCase().trim();
      for (let i = 1; i <= body.tableCount; i++) {
        const tableId = randomUUID();
        const tableNumber = `${prefix}-${i}`;
        db.prepare(
          `INSERT INTO tables (id, branch_id, section_id, table_number, capacity, status, live_order_count, display_order, is_active, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, 'AVAILABLE', 0, ?, 1, ?, ?, 1)`
        ).run(tableId, branchId, sectionId, tableNumber, body.seatsPerTable, i - 1, ts, ts);
        const trow = { id: tableId, branch_id: branchId, section_id: sectionId, table_number: tableNumber, capacity: body.seatsPerTable };
        createdTables.push(trow);
        enqueueSync(db, 'tables', tableId, 'INSERT', trow);
      }

      const secRow = db.prepare('SELECT * FROM sections WHERE id = ?').get(sectionId);
      enqueueSync(db, 'sections', sectionId, 'INSERT', secRow);
      return secRow;
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'SECTION_CREATED', sectionId });
    return reply.status(201).send({ section, tables: createdTables });
  });

  app.patch('/sections/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        name: z.string().trim().min(1).max(60).optional(),
        description: z.string().trim().max(200).optional().nullable(),
        isActive: z.boolean().optional(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM sections WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Section not found');

    if (body.name) {
      const dup = db
        .prepare('SELECT id FROM sections WHERE branch_id = ? AND LOWER(name) = LOWER(?) AND id != ? AND deleted_at IS NULL')
        .get(branchId, body.name, id);
      if (dup) throw new ConflictError(`Section "${body.name}" already exists`);
    }

    const ts = nowIso();
    const updated = withTransaction(db, () => {
      db.prepare(
        'UPDATE sections SET name = ?, description = ?, is_active = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
      ).run(
        body.name ?? existing.name,
        body.description !== undefined ? body.description : existing.description,
        body.isActive !== undefined ? (body.isActive ? 1 : 0) : existing.is_active,
        ts,
        id
      );
      const row = db.prepare('SELECT * FROM sections WHERE id = ?').get(id);
      enqueueSync(db, 'sections', id, 'UPDATE', row);
      return row;
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'SECTION_UPDATED', sectionId: id });
    return { section: updated };
  });

  app.delete('/sections/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db.prepare('SELECT * FROM sections WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!existing) throw new NotFoundError('Section not found');

    const busy = db
      .prepare("SELECT COUNT(*) as cnt FROM tables WHERE section_id = ? AND deleted_at IS NULL AND (status != 'AVAILABLE' OR live_order_count > 0)")
      .get(id) as { cnt: number };
    if (busy.cnt > 0) {
      throw new ConflictError('Cannot delete section while tables are occupied, billing, reserved, or on hold');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE tables SET deleted_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE section_id = ? AND deleted_at IS NULL').run(
        ts,
        ts,
        id
      );
      db.prepare('UPDATE sections SET deleted_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(ts, ts, id);
      enqueueSync(db, 'sections', id, 'DELETE', { id });
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'SECTION_DELETED', sectionId: id });
    return { ok: true, id };
  });

  app.put('/sections/order', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { sectionIds } = z.object({ sectionIds: z.array(z.string().uuid()).min(1) }).parse(request.body);
    const ts = nowIso();
    withTransaction(db, () => {
      const stmt = db.prepare('UPDATE sections SET display_order = ?, updated_at = ? WHERE id = ? AND branch_id = ?');
      sectionIds.forEach((sid, idx) => stmt.run(idx, ts, sid, branchId));
    });
    realtime.emitBranch(branchId, 'layout:changed', { type: 'SECTIONS_REORDERED' });
    return { ok: true };
  });

  // --- TABLES ---
  app.get('/tables', { preHandler: requireAuth }, async (request) => {
    refreshExpiredHoldsAndReservations();
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        sectionId: z.string().uuid().optional(),
        status: z.enum(['AVAILABLE', 'OCCUPIED', 'RESERVED', 'BILLING', 'ON_HOLD']).optional(),
      })
      .parse(request.query);

    const tables = db
      .prepare(
        `SELECT t.*, s.name as section_name,
                (SELECT COALESCE(SUM(o.grand_total), 0) FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED')) as current_amount,
                (SELECT u.full_name FROM orders o JOIN users u ON u.id = o.waiter_id WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as waiter_name,
                (SELECT o.id FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as active_order_id,
                (SELECT o.order_number FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as active_order_number,
                (SELECT o.status FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as active_order_status,
                (SELECT o.guest_count FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as active_guest_count,
                (SELECT o.opened_at FROM orders o WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') ORDER BY o.opened_at DESC LIMIT 1) as active_opened_at,
                (SELECT b.id FROM orders o JOIN bills b ON b.order_id = o.id WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') AND b.is_credit_note = 0 AND b.status != 'VOIDED' ORDER BY b.created_at DESC LIMIT 1) as active_bill_id,
                (SELECT b.bill_number FROM orders o JOIN bills b ON b.order_id = o.id WHERE o.table_id = t.id AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED') AND b.is_credit_note = 0 AND b.status != 'VOIDED' ORDER BY b.created_at DESC LIMIT 1) as active_bill_number,
                (SELECT r.id FROM reservations r JOIN reservation_tables rt ON rt.reservation_id = r.id WHERE rt.table_id = t.id AND r.status = 'PENDING' AND r.deleted_at IS NULL ORDER BY r.reserved_for ASC LIMIT 1) as pending_reservation_id,
                (SELECT r.guest_name FROM reservations r JOIN reservation_tables rt ON rt.reservation_id = r.id WHERE rt.table_id = t.id AND r.status = 'PENDING' AND r.deleted_at IS NULL ORDER BY r.reserved_for ASC LIMIT 1) as reserved_guest_name,
                (SELECT r.reserved_for FROM reservations r JOIN reservation_tables rt ON rt.reservation_id = r.id WHERE rt.table_id = t.id AND r.status = 'PENDING' AND r.deleted_at IS NULL ORDER BY r.reserved_for ASC LIMIT 1) as reserved_for
         FROM tables t
         JOIN sections s ON s.id = t.section_id
         WHERE t.branch_id = ? AND t.deleted_at IS NULL AND s.deleted_at IS NULL
           AND (? IS NULL OR t.section_id = ?)
           AND (? IS NULL OR t.status = ?)
         ORDER BY s.display_order ASC, t.display_order ASC, t.table_number ASC`
      )
      .all(branchId, query.sectionId ?? null, query.sectionId ?? null, query.status ?? null, query.status ?? null);

    return { tables };
  });

  app.get('/tables/:id', { preHandler: requireAuth }, async (request) => {
    refreshExpiredHoldsAndReservations();
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const table = db
      .prepare('SELECT t.*, s.name as section_name FROM tables t JOIN sections s ON s.id = t.section_id WHERE t.id = ? AND t.branch_id = ? AND t.deleted_at IS NULL')
      .get(id, branchId);
    if (!table) throw new NotFoundError('Table not found');

    const orders = db
      .prepare(
        `SELECT o.*, u.full_name as waiter_name
         FROM orders o
         LEFT JOIN users u ON u.id = o.waiter_id
         WHERE o.table_id = ? AND o.deleted_at IS NULL AND o.status IN ('OPEN','FIRED','BILLED')
         ORDER BY o.opened_at ASC`
      )
      .all(id);
    return { table, orders };
  });

  app.post('/tables', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        sectionId: z.string().uuid(),
        tableNumber: z.string().trim().min(1).max(30),
        capacity: z.coerce.number().int().min(1).max(30).default(4),
        description: z.string().trim().max(200).optional().nullable(),
      })
      .parse(request.body);

    const section = db.prepare('SELECT id FROM sections WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(body.sectionId, branchId);
    if (!section) throw new NotFoundError('Section not found');

    const dup = db
      .prepare('SELECT id FROM tables WHERE branch_id = ? AND LOWER(table_number) = LOWER(?) AND deleted_at IS NULL')
      .get(branchId, body.tableNumber);
    if (dup) throw new ConflictError(`Table "${body.tableNumber}" already exists`);

    const maxOrder = (
      db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM tables WHERE section_id = ? AND deleted_at IS NULL').get(body.sectionId) as { m: number }
    ).m;

    const id = randomUUID();
    const ts = nowIso();
    const table = withTransaction(db, () => {
      db.prepare(
        `INSERT INTO tables (id, branch_id, section_id, table_number, capacity, description, status, live_order_count, display_order, is_active, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, 'AVAILABLE', 0, ?, 1, ?, ?, 1)`
      ).run(id, branchId, body.sectionId, body.tableNumber, body.capacity, body.description ?? null, maxOrder + 1, ts, ts);
      const row = db.prepare('SELECT * FROM tables WHERE id = ?').get(id);
      enqueueSync(db, 'tables', id, 'INSERT', row);
      return row;
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'TABLE_CREATED', tableId: id });
    return reply.status(201).send({ table });
  });

  app.post('/tables/bulk', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        sectionId: z.string().uuid(),
        prefix: z.string().trim().min(1).max(20).optional(),
        startNumber: z.coerce.number().int().min(1).default(1),
        count: z.coerce.number().int().min(1).max(50),
        capacity: z.coerce.number().int().min(1).max(30).default(4),
      })
      .parse(request.body);

    const section = db
      .prepare('SELECT id, name FROM sections WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
      .get(body.sectionId, branchId) as { id: string; name: string } | undefined;
    if (!section) throw new NotFoundError('Section not found');

    const prefix = (body.prefix ?? section.name).toUpperCase().trim();
    const ts = nowIso();

    const tables = withTransaction(db, () => {
      const maxOrder = (
        db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM tables WHERE section_id = ? AND deleted_at IS NULL').get(body.sectionId) as { m: number }
      ).m;
      const created: unknown[] = [];
      for (let i = 0; i < body.count; i++) {
        const num = body.startNumber + i;
        const tableNumber = `${prefix}-${num}`;
        const dup = db
          .prepare('SELECT id FROM tables WHERE branch_id = ? AND LOWER(table_number) = LOWER(?) AND deleted_at IS NULL')
          .get(branchId, tableNumber);
        if (dup) throw new ConflictError(`Table "${tableNumber}" already exists`);

        const id = randomUUID();
        db.prepare(
          `INSERT INTO tables (id, branch_id, section_id, table_number, capacity, status, live_order_count, display_order, is_active, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, 'AVAILABLE', 0, ?, 1, ?, ?, 1)`
        ).run(id, branchId, body.sectionId, tableNumber, body.capacity, maxOrder + 1 + i, ts, ts);
        const row = db.prepare('SELECT * FROM tables WHERE id = ?').get(id);
        created.push(row);
        enqueueSync(db, 'tables', id, 'INSERT', row);
      }
      return created;
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'TABLES_BULK_CREATED', sectionId: body.sectionId });
    return reply.status(201).send({ tables });
  });

  app.patch('/tables/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        tableNumber: z.string().trim().min(1).max(30).optional(),
        sectionId: z.string().uuid().optional(),
        capacity: z.coerce.number().int().min(1).max(30).optional(),
        description: z.string().trim().max(200).optional().nullable(),
        displayOrder: z.coerce.number().int().min(0).optional(),
        isActive: z.boolean().optional(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Table not found');

    if (body.sectionId && body.sectionId !== existing.section_id && ((existing.live_order_count as number) > 0 || existing.status !== 'AVAILABLE')) {
      throw new ConflictError('Cannot move an active or reserved table to another section while an order or reservation is active');
    }

    if (body.tableNumber) {
      const dup = db
        .prepare('SELECT id FROM tables WHERE branch_id = ? AND LOWER(table_number) = LOWER(?) AND id != ? AND deleted_at IS NULL')
        .get(branchId, body.tableNumber, id);
      if (dup) throw new ConflictError(`Table "${body.tableNumber}" already exists`);
    }

    const ts = nowIso();
    const table = withTransaction(db, () => {
      db.prepare(
        `UPDATE tables
         SET table_number = ?, section_id = ?, capacity = ?, description = ?, display_order = ?, is_active = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        body.tableNumber ?? existing.table_number,
        body.sectionId ?? existing.section_id,
        body.capacity ?? existing.capacity,
        body.description !== undefined ? body.description : existing.description,
        body.displayOrder ?? existing.display_order,
        body.isActive !== undefined ? (body.isActive ? 1 : 0) : existing.is_active,
        ts,
        id
      );
      const row = db.prepare('SELECT * FROM tables WHERE id = ?').get(id);
      enqueueSync(db, 'tables', id, 'UPDATE', row);
      return row;
    });

    realtime.emitBranch(branchId, 'layout:changed', { type: 'TABLE_UPDATED', tableId: id });
    return { table };
  });

  app.delete('/tables/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db.prepare('SELECT * FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | { status: string; live_order_count: number }
      | undefined;
    if (!existing) throw new NotFoundError('Table not found');
    if (existing.status !== 'AVAILABLE' || existing.live_order_count > 0) {
      throw new ConflictError('Cannot delete a table that is occupied, reserved, billing, or on hold');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE tables SET deleted_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(ts, ts, id);
      enqueueSync(db, 'tables', id, 'DELETE', { id });
    });
    realtime.emitBranch(branchId, 'layout:changed', { type: 'TABLE_DELETED', tableId: id });
    return { ok: true, id };
  });

  app.post('/tables/:id/hold', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        release: z.boolean().default(false),
        durationMinutes: z.coerce.number().int().min(1).max(480).optional().nullable(),
        reason: z.string().trim().max(200).optional().nullable(),
      })
      .parse(request.body ?? {});

    const existing = db.prepare('SELECT * FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | { id: string; status: string; live_order_count: number }
      | undefined;
    if (!existing) throw new NotFoundError('Table not found');

    const ts = nowIso();
    const table = withTransaction(db, () => {
      if (body.release) {
        if (existing.status !== 'ON_HOLD') {
          throw new ConflictError('Table is not currently on hold');
        }
        const activeOrder = db
          .prepare("SELECT status FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED') ORDER BY opened_at DESC LIMIT 1")
          .get(id) as { status: string } | undefined;
        const restoredStatus = activeOrder
          ? (activeOrder.status === 'BILLED' ? 'BILLING' : 'OCCUPIED')
          : 'AVAILABLE';
        db.prepare(
          'UPDATE tables SET status = ?, held_until = NULL, held_by = NULL, hold_reason = NULL, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
        ).run(restoredStatus, ts, id);
      } else {
        if (!['AVAILABLE', 'OCCUPIED'].includes(existing.status)) {
          throw new ConflictError(`Cannot place a ${existing.status} table on hold`);
        }
        const heldUntil =
          body.durationMinutes != null
            ? new Date(Date.now() + body.durationMinutes * 60 * 1000).toISOString()
            : existing.live_order_count === 0
              ? new Date(Date.now() + 30 * 60 * 1000).toISOString()
              : null;
        db.prepare(
          "UPDATE tables SET status = 'ON_HOLD', held_until = ?, held_by = ?, hold_reason = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
        ).run(heldUntil, request.actor!.userId, body.reason ?? null, ts, id);
      }
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: body.release ? 'TABLE_HOLD_RELEASED' : 'TABLE_HELD',
        entityType: 'tables',
        entityId: id,
        reason: body.reason ?? null,
        ipAddress: request.ip,
      });
      return db.prepare('SELECT * FROM tables WHERE id = ?').get(id);
    });

    realtime.emitBranch(branchId, 'table:status_changed', { tableId: id, table });
    return { table };
  });

  // --- TABLE MERGES & ORDER SPLITS ---
  app.get('/table-merges', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const merges = db
      .prepare(
        `SELECT tm.*,
                st.table_number as source_table_number,
                tt.table_number as target_table_number,
                so.order_number as source_order_number,
                to2.order_number as target_order_number
         FROM table_merges tm
         LEFT JOIN tables st ON st.id = tm.source_table_id
         LEFT JOIN tables tt ON tt.id = tm.target_table_id
         LEFT JOIN orders so ON so.id = tm.source_order_id
         LEFT JOIN orders to2 ON to2.id = tm.target_order_id
         WHERE tm.branch_id = ?
         ORDER BY tm.performed_at DESC LIMIT 100`
      )
      .all(branchId);
    return { merges };
  });

  app.post('/table-merges', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        sourceOrderId: z.string().uuid(),
        targetOrderId: z.string().uuid(),
      })
      .parse(request.body);

    if (body.sourceOrderId === body.targetOrderId) {
      throw new BadRequestError('Cannot merge an order into itself');
    }

    const ts = nowIso();
    const mergeResult = withTransaction(db, () => {
      const source = db
        .prepare("SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED')")
        .get(body.sourceOrderId, branchId) as Record<string, unknown> | undefined;
      const target = db
        .prepare("SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED')")
        .get(body.targetOrderId, branchId) as Record<string, unknown> | undefined;

      if (!source || !target) {
        throw new ConflictError('Both source and target orders must be active (OPEN or FIRED) and unbilled');
      }

      const lines = db
        .prepare('SELECT * FROM order_lines WHERE order_id = ? AND deleted_at IS NULL')
        .all(body.sourceOrderId) as Array<Record<string, unknown>>;

      const mergeId = randomUUID();
      db.prepare(
        `INSERT INTO table_merges
          (id, branch_id, operation, source_table_id, target_table_id, source_order_id, target_order_id, performed_by, performed_at, sync_version)
         VALUES (?, ?, 'MERGE', ?, ?, ?, ?, ?, ?, 1)`
      ).run(
        mergeId,
        branchId,
        source.table_id ?? null,
        target.table_id ?? null,
        body.sourceOrderId,
        body.targetOrderId,
        request.actor!.userId,
        ts
      );

      for (const line of lines) {
        db.prepare('UPDATE order_lines SET order_id = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(
          body.targetOrderId,
          ts,
          line.id
        );
        db.prepare(
          'INSERT INTO table_merge_lines (id, table_merge_id, order_line_id, from_order_id, to_order_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
        ).run(randomUUID(), mergeId, line.id, body.sourceOrderId, body.targetOrderId, ts);
      }

      // Move KOT references if any
      db.prepare('UPDATE kots SET order_id = ?, updated_at = ? WHERE order_id = ?').run(
        body.targetOrderId,
        ts,
        body.sourceOrderId
      );

      // Recompute target totals & cancel source order
      const targetTotals = db
        .prepare(
          "SELECT COALESCE(SUM(billable_total), 0) as subtotal, COALESCE(SUM(tax_amount), 0) as tax FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED'"
        )
        .get(body.targetOrderId) as { subtotal: number; tax: number };

      const targetStatus =
        lines.some((l) => l.status === 'FIRED') || target.status === 'FIRED' ? 'FIRED' : 'OPEN';

      db.prepare(
        'UPDATE orders SET status = ?, subtotal = ?, tax_amount = ?, grand_total = ?, merged_from_order_id = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
      ).run(
        targetStatus,
        targetTotals.subtotal,
        targetTotals.tax,
        targetTotals.subtotal + targetTotals.tax,
        body.sourceOrderId,
        ts,
        body.targetOrderId
      );

      db.prepare(
        "UPDATE orders SET status = 'CANCELLED', cancelled_reason = ?, cancelled_by = ?, subtotal = 0, tax_amount = 0, grand_total = 0, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(`Merged into order ${target.order_number}`, request.actor!.userId, ts, body.sourceOrderId);

      // Release source table if it had no other live orders
      if (source.table_id && source.table_id !== target.table_id) {
        const remaining = (
          db
            .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
            .get(source.table_id) as { cnt: number }
        ).cnt;
        db.prepare(
          `UPDATE tables SET live_order_count = ?, status = ?, merged_into_table_id = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?`
        ).run(remaining, remaining === 0 ? 'AVAILABLE' : 'OCCUPIED', remaining === 0 ? target.table_id ?? null : null, ts, source.table_id);
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'TABLES_MERGED',
        entityType: 'table_merges',
        entityId: mergeId,
        after: { sourceOrderId: body.sourceOrderId, targetOrderId: body.targetOrderId, lineCount: lines.length },
        ipAddress: request.ip,
      });

      return { mergeId, sourceTableId: source.table_id, targetTableId: target.table_id };
    });

    realtime.emitBranch(branchId, 'order:changed', { type: 'MERGED', ...mergeResult });
    realtime.emitBranch(branchId, 'table:status_changed', { type: 'MERGED', ...mergeResult });
    return reply.status(201).send(mergeResult);
  });

  app.post('/table-merges/:id/unmerge', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const ts = nowIso();

    const result = withTransaction(db, () => {
      const merge = db
        .prepare("SELECT * FROM table_merges WHERE id = ? AND branch_id = ? AND operation = 'MERGE'")
        .get(id, branchId) as Record<string, unknown> | undefined;
      if (!merge) throw new NotFoundError('Merge record not found');
      if (merge.unmerged_at) throw new ConflictError('Merge has already been reversed');

      const targetOrder = db.prepare('SELECT * FROM orders WHERE id = ?').get(merge.target_order_id) as
        | { status: string; table_id: string | null }
        | undefined;
      if (!targetOrder || !['OPEN', 'FIRED'].includes(targetOrder.status)) {
        throw new ConflictError('Cannot unmerge after the target order has been billed or settled');
      }

      const mergeLines = db
        .prepare('SELECT * FROM table_merge_lines WHERE table_merge_id = ?')
        .all(id) as Array<{ order_line_id: string; from_order_id: string }>;

      for (const ml of mergeLines) {
        db.prepare('UPDATE order_lines SET order_id = ?, updated_at = ? WHERE id = ?').run(
          ml.from_order_id,
          ts,
          ml.order_line_id
        );
      }

      const srcLines = db
        .prepare("SELECT status, billable_total, tax_amount FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED'")
        .all(merge.source_order_id) as Array<{ status: string; billable_total: number; tax_amount: number }>;
      const srcSub = srcLines.reduce((s, l) => s + l.billable_total, 0);
      const srcTax = srcLines.reduce((s, l) => s + l.tax_amount, 0);
      const srcStatus = srcLines.some((l) => l.status === 'FIRED') ? 'FIRED' : 'OPEN';

      db.prepare(
        'UPDATE orders SET status = ?, cancelled_reason = NULL, cancelled_by = NULL, subtotal = ?, tax_amount = ?, grand_total = ?, updated_at = ? WHERE id = ?'
      ).run(srcStatus, srcSub, srcTax, srcSub + srcTax, ts, merge.source_order_id);

      const tgtLines = db
        .prepare("SELECT status, billable_total, tax_amount FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED'")
        .all(merge.target_order_id) as Array<{ status: string; billable_total: number; tax_amount: number }>;
      const tgtSub = tgtLines.reduce((s, l) => s + l.billable_total, 0);
      const tgtTax = tgtLines.reduce((s, l) => s + l.tax_amount, 0);

      db.prepare(
        'UPDATE orders SET subtotal = ?, tax_amount = ?, grand_total = ?, merged_from_order_id = NULL, updated_at = ? WHERE id = ?'
      ).run(tgtSub, tgtTax, tgtSub + tgtTax, ts, merge.target_order_id);

      if (merge.source_table_id) {
        const cnt = (
          db
            .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
            .get(merge.source_table_id) as { cnt: number }
        ).cnt;
        db.prepare(
          "UPDATE tables SET live_order_count = ?, status = 'OCCUPIED', merged_into_table_id = NULL, updated_at = ? WHERE id = ?"
        ).run(cnt, ts, merge.source_table_id);
      }

      db.prepare('UPDATE table_merges SET unmerged_at = ?, unmerged_by = ? WHERE id = ?').run(
        ts,
        request.actor!.userId,
        id
      );

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'TABLES_UNMERGED',
        entityType: 'table_merges',
        entityId: id,
        ipAddress: request.ip,
      });

      return { ok: true, id };
    });

    realtime.emitBranch(branchId, 'order:changed', { type: 'UNMERGED', mergeId: id });
    realtime.emitBranch(branchId, 'table:status_changed', { type: 'UNMERGED', mergeId: id });
    return result;
  });

  app.post('/order-splits', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        sourceOrderId: z.string().uuid(),
        targetTableId: z.string().uuid().optional(),
        partyLabel: z.string().trim().max(40).optional(),
        lines: z
          .array(
            z.object({
              orderLineId: z.string().uuid(),
              quantity: z.coerce.number().int().min(1),
            })
          )
          .min(1),
      })
      .parse(request.body);

    const ts = nowIso();
    const result = withTransaction(db, () => {
      const sourceOrder = db
        .prepare("SELECT * FROM orders WHERE id = ? AND branch_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED')")
        .get(body.sourceOrderId, branchId) as Record<string, unknown> | undefined;
      if (!sourceOrder) throw new ConflictError('Source order must be OPEN or FIRED');

      const destTableId = body.targetTableId ?? (sourceOrder.table_id as string | null);
      if (destTableId) {
        const destTable = db
          .prepare('SELECT id, status FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
          .get(destTableId, branchId) as { id: string; status: string } | undefined;
        if (!destTable) throw new NotFoundError('Destination table not found');
      }

      const settings = db.prepare('SELECT business_day_start FROM branch_settings WHERE branch_id = ?').get(branchId) as {
        business_day_start: string;
      };
      const businessDate = computeBusinessDate(new Date(), settings?.business_day_start ?? '03:00');
      const newOrderId = randomUUID();
      const newOrderNumber = allocateOrderNumber(db, branchId);
      const splitId = randomUUID();

      db.prepare(
        `INSERT INTO orders
          (id, branch_id, order_number, table_id, party_label, service_type, status, waiter_id, created_by, device_id, guest_count, split_from_order_id, business_date, opened_at, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, 'OPEN', ?, ?, ?, 1, ?, ?, ?, ?, ?, 1)`
      ).run(
        newOrderId,
        branchId,
        newOrderNumber,
        destTableId,
        body.partyLabel ?? 'Split',
        sourceOrder.service_type,
        sourceOrder.waiter_id ?? request.actor!.userId,
        request.actor!.userId,
        request.actor!.deviceId,
        body.sourceOrderId,
        businessDate,
        ts,
        ts,
        ts
      );

      db.prepare(
        `INSERT INTO table_merges
          (id, branch_id, operation, source_table_id, target_table_id, source_order_id, target_order_id, performed_by, performed_at, sync_version)
         VALUES (?, ?, 'SPLIT', ?, ?, ?, ?, ?, ?, 1)`
      ).run(
        splitId,
        branchId,
        sourceOrder.table_id ?? null,
        destTableId,
        body.sourceOrderId,
        newOrderId,
        request.actor!.userId,
        ts
      );

      let anyFiredMoved = false;
      for (const item of body.lines) {
        const line = db
          .prepare('SELECT * FROM order_lines WHERE id = ? AND order_id = ? AND deleted_at IS NULL')
          .get(item.orderLineId, body.sourceOrderId) as Record<string, unknown> | undefined;
        if (!line) throw new NotFoundError(`Order line ${item.orderLineId} not found`);

        const billableQty = line.billable_quantity as number;
        if (item.quantity > billableQty) {
          throw new BadRequestError(`Cannot split ${item.quantity} of ${line.dish_name}; only ${billableQty} billable`);
        }

        if (line.status === 'FIRED') anyFiredMoved = true;

        if (item.quantity === billableQty && (line.cancelled_quantity as number) === 0) {
          // Move entire line
          db.prepare('UPDATE order_lines SET order_id = ?, updated_at = ? WHERE id = ?').run(newOrderId, ts, line.id);
          db.prepare(
            'INSERT INTO table_merge_lines (id, table_merge_id, order_line_id, from_order_id, to_order_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
          ).run(randomUUID(), splitId, line.id, body.sourceOrderId, newOrderId, ts);
        } else {
          // Partial split: reduce source line quantity and create new line on destination
          const unitPrice = line.unit_price as number;
          const remainingQty = (line.quantity as number) - item.quantity;
          const remainingBillable = billableQty - item.quantity;
          db.prepare(
            'UPDATE order_lines SET quantity = ?, line_total = ?, billable_quantity = ?, billable_total = ?, updated_at = ? WHERE id = ?'
          ).run(remainingQty, unitPrice * remainingQty, remainingBillable, unitPrice * remainingBillable, ts, line.id);

          const splitLineId = randomUUID();
          const newTotal = unitPrice * item.quantity;
          db.prepare(
            `INSERT INTO order_lines
              (id, order_id, dish_id, dish_portion_id, dish_name, portion_name, unit_price, quantity, line_total, billable_quantity, billable_total, tax_rate, tax_amount, core, note, status, kot_id, round_number, cancelled_quantity, created_at, updated_at, sync_version)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, 0, ?, ?, 1)`
          ).run(
            splitLineId,
            newOrderId,
            line.dish_id,
            line.dish_portion_id,
            line.dish_name,
            line.portion_name,
            unitPrice,
            item.quantity,
            newTotal,
            item.quantity,
            newTotal,
            line.tax_rate,
            line.core ?? null,
            line.note ?? null,
            line.status,
            line.kot_id ?? null,
            line.round_number,
            ts,
            ts
          );
          db.prepare(
            'INSERT INTO table_merge_lines (id, table_merge_id, order_line_id, from_order_id, to_order_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
          ).run(randomUUID(), splitId, splitLineId, body.sourceOrderId, newOrderId, ts);
        }
      }

      // Update order totals on both orders
      for (const oid of [body.sourceOrderId, newOrderId]) {
        const tot = db
          .prepare(
            "SELECT COALESCE(SUM(billable_total), 0) as s FROM order_lines WHERE order_id = ? AND deleted_at IS NULL AND status != 'CANCELLED'"
          )
          .get(oid) as { s: number };
        const st = oid === newOrderId && anyFiredMoved ? 'FIRED' : undefined;
        db.prepare(
          `UPDATE orders SET subtotal = ?, grand_total = ?, status = COALESCE(?, status), updated_at = ? WHERE id = ?`
        ).run(tot.s, tot.s, st ?? null, ts, oid);
      }

      if (destTableId) {
        const cnt = (
          db
            .prepare("SELECT COUNT(*) as cnt FROM orders WHERE table_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')")
            .get(destTableId) as { cnt: number }
        ).cnt;
        db.prepare("UPDATE tables SET live_order_count = ?, status = 'OCCUPIED', updated_at = ? WHERE id = ?").run(
          cnt,
          ts,
          destTableId
        );
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'ORDER_SPLIT',
        entityType: 'table_merges',
        entityId: splitId,
        after: { sourceOrderId: body.sourceOrderId, newOrderId },
        ipAddress: request.ip,
      });

      return { splitId, newOrderId, newOrderNumber, targetTableId: destTableId };
    });

    realtime.emitBranch(branchId, 'order:changed', { type: 'SPLIT', ...result });
    realtime.emitBranch(branchId, 'table:status_changed', { type: 'SPLIT', ...result });
    return reply.status(201).send(result);
  });

  // --- RESERVATIONS ---
  app.get('/reservations', { preHandler: requireAuth }, async (request) => {
    refreshExpiredHoldsAndReservations();
    const branchId = resolveBranchId(db, request.actor);
    const query = z.object({ status: z.string().optional() }).parse(request.query);
    const reservations = db
      .prepare(
        `SELECT r.*, t.table_number as primary_table_number
         FROM reservations r
         LEFT JOIN tables t ON t.id = r.primary_table_id
         WHERE r.branch_id = ? AND r.deleted_at IS NULL
           AND (? IS NULL OR r.status = ?)
         ORDER BY r.reserved_for ASC`
      )
      .all(branchId, query.status ?? null, query.status ?? null);

    const tablesByRes = new Map<string, unknown[]>();
    const linked = db
      .prepare(
        `SELECT rt.reservation_id, rt.table_id, rt.is_primary, t.table_number, t.capacity
         FROM reservation_tables rt
         JOIN tables t ON t.id = rt.table_id
         JOIN reservations r ON r.id = rt.reservation_id
         WHERE r.branch_id = ? AND r.deleted_at IS NULL`
      )
      .all(branchId) as Array<{ reservation_id: string }>;
    for (const row of linked) {
      const list = tablesByRes.get(row.reservation_id) ?? [];
      list.push(row);
      tablesByRes.set(row.reservation_id, list);
    }

    return {
      reservations: (reservations as Array<Record<string, unknown>>).map((r) => ({
        ...r,
        tables: tablesByRes.get(r.id as string) ?? [],
      })),
    };
  });

  app.get('/reservations/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const reservation = db.prepare('SELECT * FROM reservations WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!reservation) throw new NotFoundError('Reservation not found');
    const tables = db
      .prepare('SELECT rt.*, t.table_number FROM reservation_tables rt JOIN tables t ON t.id = rt.table_id WHERE rt.reservation_id = ?')
      .all(id);
    return { reservation, tables };
  });

  app.post('/reservations', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        guestName: z.string().trim().min(1).max(100),
        guestPhone: z.string().trim().max(25).optional().nullable(),
        guestCount: z.coerce.number().int().min(1).max(100),
        reservedFor: z.string().min(10),
        graceMinutes: z.coerce.number().int().min(1).max(180).optional(),
        tableIds: z.array(z.string().uuid()).min(1),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);

    const settings = db
      .prepare('SELECT reservation_grace_minutes FROM branch_settings WHERE branch_id = ?')
      .get(branchId) as { reservation_grace_minutes: number } | undefined;
    const grace = body.graceMinutes ?? settings?.reservation_grace_minutes ?? 15;
    const reservedDate = new Date(body.reservedFor);
    if (Number.isNaN(reservedDate.getTime())) {
      throw new BadRequestError('Invalid reservedFor timestamp');
    }
    const autoReleaseAt = new Date(reservedDate.getTime() + grace * 60 * 1000).toISOString();
    const id = randomUUID();
    const primaryTableId = body.tableIds[0];
    const ts = nowIso();

    const reservation = withTransaction(db, () => {
      for (const tid of body.tableIds) {
        const tbl = db.prepare('SELECT id, status FROM tables WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(tid, branchId) as
          | { id: string; status: string }
          | undefined;
        if (!tbl) throw new NotFoundError(`Table ${tid} not found`);
      }

      db.prepare(
        `INSERT INTO reservations
          (id, branch_id, guest_name, guest_phone, guest_count, reserved_for, grace_minutes, auto_release_at, status, primary_table_id, created_by, notes, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', ?, ?, ?, ?, ?, 1)`
      ).run(
        id,
        branchId,
        body.guestName,
        body.guestPhone ?? null,
        body.guestCount,
        reservedDate.toISOString(),
        grace,
        autoReleaseAt,
        primaryTableId,
        request.actor!.userId,
        body.notes ?? null,
        ts,
        ts
      );

      body.tableIds.forEach((tid, idx) => {
        db.prepare(
          'INSERT INTO reservation_tables (id, reservation_id, table_id, is_primary, created_at, sync_version) VALUES (?, ?, ?, ?, ?, 1)'
        ).run(randomUUID(), id, tid, idx === 0 ? 1 : 0, ts);
        db.prepare("UPDATE tables SET status = 'RESERVED', updated_at = ? WHERE id = ? AND status = 'AVAILABLE'").run(ts, tid);
      });

      const row = db.prepare('SELECT * FROM reservations WHERE id = ?').get(id);
      enqueueSync(db, 'reservations', id, 'INSERT', row);
      return row;
    });

    realtime.emitBranch(branchId, 'reservation:changed', { type: 'CREATED', reservationId: id });
    for (const tid of body.tableIds) {
      realtime.emitBranch(branchId, 'table:status_changed', { tableId: tid });
    }
    return reply.status(201).send({ reservation });
  });

  app.patch('/reservations/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        guestName: z.string().trim().min(1).max(100).optional(),
        guestPhone: z.string().trim().max(25).optional().nullable(),
        guestCount: z.coerce.number().int().min(1).max(100).optional(),
        reservedFor: z.string().optional(),
        graceMinutes: z.coerce.number().int().min(1).max(180).optional(),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM reservations WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Reservation not found');
    if (existing.status !== 'PENDING') throw new ConflictError('Only pending reservations can be edited');

    const reservedFor = body.reservedFor ? new Date(body.reservedFor).toISOString() : (existing.reserved_for as string);
    const grace = body.graceMinutes ?? (existing.grace_minutes as number);
    const autoReleaseAt = new Date(new Date(reservedFor).getTime() + grace * 60 * 1000).toISOString();
    const ts = nowIso();

    const reservation = withTransaction(db, () => {
      db.prepare(
        `UPDATE reservations
         SET guest_name = ?, guest_phone = ?, guest_count = ?, reserved_for = ?, grace_minutes = ?, auto_release_at = ?, notes = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        body.guestName ?? existing.guest_name,
        body.guestPhone !== undefined ? body.guestPhone : existing.guest_phone,
        body.guestCount ?? existing.guest_count,
        reservedFor,
        grace,
        autoReleaseAt,
        body.notes !== undefined ? body.notes : existing.notes,
        ts,
        id
      );
      return db.prepare('SELECT * FROM reservations WHERE id = ?').get(id);
    });
    realtime.emitBranch(branchId, 'reservation:changed', { type: 'UPDATED', reservationId: id });
    return { reservation };
  });

  app.post('/reservations/:id/seat', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z.object({ waiterId: z.string().uuid().optional() }).parse(request.body ?? {});
    const ts = nowIso();

    const result = withTransaction(db, () => {
      const res = db
        .prepare('SELECT * FROM reservations WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
        .get(id, branchId) as Record<string, unknown> | undefined;
      if (!res) throw new NotFoundError('Reservation not found');
      if (res.status !== 'PENDING') throw new ConflictError(`Reservation is already ${res.status}`);

      const tableId = res.primary_table_id as string | null;
      if (!tableId) throw new BadRequestError('Reservation has no assigned table');

      const settings = db.prepare('SELECT business_day_start FROM branch_settings WHERE branch_id = ?').get(branchId) as {
        business_day_start: string;
      };
      const businessDate = computeBusinessDate(new Date(), settings?.business_day_start ?? '03:00');
      const orderId = randomUUID();
      const orderNumber = allocateOrderNumber(db, branchId);

      db.prepare(
        `INSERT INTO orders
          (id, branch_id, order_number, table_id, service_type, status, waiter_id, created_by, device_id, guest_count, notes, business_date, opened_at, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, 'DINE_IN', 'OPEN', ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(
        orderId,
        branchId,
        orderNumber,
        tableId,
        body.waiterId ?? request.actor!.userId,
        request.actor!.userId,
        request.actor!.deviceId,
        res.guest_count,
        res.notes ?? null,
        businessDate,
        ts,
        ts,
        ts
      );

      db.prepare(
        "UPDATE reservations SET status = 'SEATED', order_id = ?, seated_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?"
      ).run(orderId, ts, ts, id);

      const resTables = db
        .prepare('SELECT table_id FROM reservation_tables WHERE reservation_id = ?')
        .all(id) as Array<{ table_id: string }>;
      for (const rt of resTables) {
        if (rt.table_id === tableId) {
          db.prepare(
            "UPDATE tables SET status = 'OCCUPIED', live_order_count = live_order_count + 1, updated_at = ? WHERE id = ?"
          ).run(ts, rt.table_id);
        } else {
          db.prepare(
            "UPDATE tables SET status = CASE WHEN live_order_count > 0 THEN status ELSE 'AVAILABLE' END, updated_at = ? WHERE id = ?"
          ).run(ts, rt.table_id);
        }
      }

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'RESERVATION_SEATED',
        entityType: 'reservations',
        entityId: id,
        after: { orderId, orderNumber, tableId },
        ipAddress: request.ip,
      });

      const order = db.prepare('SELECT * FROM orders WHERE id = ?').get(orderId);
      const reservation = db.prepare('SELECT * FROM reservations WHERE id = ?').get(id);
      return { reservation, order, tableId };
    });

    realtime.emitBranch(branchId, 'reservation:changed', { type: 'SEATED', reservationId: id });
    realtime.emitBranch(branchId, 'table:status_changed', { tableId: result.tableId });
    realtime.emitBranch(branchId, 'order:created', { order: result.order });
    return result;
  });

  async function releaseReservation(id: string, branchId: string, newStatus: 'CANCELLED' | 'NO_SHOW') {
    const ts = nowIso();
    const tableIds: string[] = [];
    const reservation = withTransaction(db, () => {
      const existing = db
        .prepare('SELECT * FROM reservations WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
        .get(id, branchId) as { status: string } | undefined;
      if (!existing) throw new NotFoundError('Reservation not found');
      if (existing.status !== 'PENDING') throw new ConflictError(`Reservation is already ${existing.status}`);

      db.prepare(
        'UPDATE reservations SET status = ?, released_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
      ).run(newStatus, ts, ts, id);

      const linked = db
        .prepare('SELECT table_id FROM reservation_tables WHERE reservation_id = ?')
        .all(id) as Array<{ table_id: string }>;
      for (const l of linked) {
        const res = db
          .prepare("UPDATE tables SET status = 'AVAILABLE', updated_at = ? WHERE id = ? AND status = 'RESERVED' AND live_order_count = 0")
          .run(ts, l.table_id);
        if (res.changes > 0) tableIds.push(l.table_id);
      }
      return db.prepare('SELECT * FROM reservations WHERE id = ?').get(id);
    });

    realtime.emitBranch(branchId, 'reservation:changed', { type: newStatus, reservationId: id });
    for (const tid of tableIds) realtime.emitBranch(branchId, 'table:status_changed', { tableId: tid });
    return { reservation };
  }

  app.post('/reservations/:id/cancel', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    return releaseReservation(id, branchId, 'CANCELLED');
  });

  app.post('/reservations/:id/no-show', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    return releaseReservation(id, branchId, 'NO_SHOW');
  });

  return { runBackgroundSweeps: refreshExpiredHoldsAndReservations };
}
