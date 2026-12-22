import { randomBytes, randomUUID } from 'node:crypto';
import bcrypt from 'bcryptjs';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { ConflictError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

export function registerWaiterRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  app.get('/waiters', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { search } = z.object({ search: z.string().optional() }).parse(request.query);
    const like = search?.trim() ? `%${search.trim()}%` : null;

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

    return {
      waiters: waiters.map((w) => {
        const devs = byUser.get(w.id as string) ?? [];
        return { ...w, devices: devs, device_count: devs.length };
      }),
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
    return reply.status(201).send({ waiter: { ...(waiter as object), devices: [], device_count: 0 } });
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

    const host = config.lanIp ?? '127.0.0.1';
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
