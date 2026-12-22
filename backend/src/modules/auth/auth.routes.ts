import { randomUUID } from 'node:crypto';
import bcrypt from 'bcryptjs';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import {
  BadRequestError,
  ForbiddenError,
  NotFoundError,
  UnauthorizedError,
} from '../../common/errors.js';
import { recordAudit } from '../../common/audit.js';
import { nowIso } from '../../common/time.js';
import {
  createAuthMiddleware,
  hashDeviceToken,
  resolveBranchId,
  signDeviceToken,
  signUserToken,
  type UserRole,
} from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

const LoginSchema = z.object({
  username: z.string().trim().min(1),
  password: z.string().min(1),
  branchId: z.string().uuid().optional(),
});

const PinLoginSchema = z.object({
  identifier: z.string().trim().min(1), // username or employee_code
  pin: z.string().trim().min(4).max(12),
  branchId: z.string().uuid().optional(),
});

const PairSchema = z.object({
  token: z.string().trim().min(6),
  deviceName: z.string().trim().min(1).max(80),
  deviceFingerprint: z.string().trim().max(120).optional(),
  pin: z.string().trim().min(4).max(12).optional(),
});

const DeskSchema = z.object({
  branchId: z.string().uuid().optional(),
  username: z.string().trim().optional(),
  password: z.string().optional(),
});

interface UserRow {
  id: string;
  branch_id: string | null;
  username: string;
  email: string | null;
  full_name: string;
  role: UserRole;
  password_hash: string | null;
  pin_hash: string | null;
  employee_code: string | null;
  is_active: number;
  failed_attempts: number;
  locked_until: string | null;
  deleted_at: string | null;
}

export function registerAuthRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  app.post('/auth/login', async (request) => {
    const body = LoginSchema.parse(request.body);
    const user = db
      .prepare(
        `SELECT * FROM users
         WHERE username = ? AND deleted_at IS NULL
           AND (? IS NULL OR branch_id = ? OR role = 'ADMIN')
         ORDER BY CASE WHEN role = 'ADMIN' THEN 0 ELSE 1 END LIMIT 1`
      )
      .get(body.username, body.branchId ?? null, body.branchId ?? null) as UserRow | undefined;

    if (!user || !user.password_hash) {
      throw new UnauthorizedError('Invalid username or password');
    }
    if (!user.is_active) {
      throw new ForbiddenError('Account is deactivated');
    }
    if (user.locked_until && new Date(user.locked_until) > new Date()) {
      throw new ForbiddenError('Account temporarily locked due to failed attempts');
    }

    const ok = await bcrypt.compare(body.password, user.password_hash);
    const ts = nowIso();
    if (!ok) {
      const attempts = user.failed_attempts + 1;
      const lockedUntil =
        attempts >= 5 ? new Date(Date.now() + 15 * 60 * 1000).toISOString() : null;
      db.prepare('UPDATE users SET failed_attempts = ?, locked_until = ?, updated_at = ? WHERE id = ?').run(
        attempts,
        lockedUntil,
        ts,
        user.id
      );
      throw new UnauthorizedError('Invalid username or password');
    }

    db.prepare(
      'UPDATE users SET failed_attempts = 0, locked_until = NULL, last_login_at = ?, updated_at = ? WHERE id = ?'
    ).run(ts, ts, user.id);

    const token = signUserToken(
      {
        userId: user.id,
        role: user.role,
        branchId: user.branch_id,
        deviceId: null,
        fullName: user.full_name,
        username: user.username,
      },
      config
    );

    return {
      token,
      user: {
        id: user.id,
        branch_id: user.branch_id,
        username: user.username,
        full_name: user.full_name,
        role: user.role,
        employee_code: user.employee_code,
      },
    };
  });

  app.post('/auth/desk', async (request) => {
    const body = DeskSchema.parse(request.body ?? {});
    const branchId = resolveBranchId(db, undefined, body.branchId);
    const user = db
      .prepare(
        `SELECT * FROM users
         WHERE branch_id = ? AND role IN ('RECEPTIONIST','ADMIN') AND is_active = 1 AND deleted_at IS NULL
           AND (? IS NULL OR username = ?)
         ORDER BY created_at ASC LIMIT 1`
      )
      .get(branchId, body.username ?? null, body.username ?? null) as UserRow | undefined;

    if (!user) {
      throw new UnauthorizedError('No active desk user found for branch');
    }

    if (body.password && user.password_hash) {
      const ok = await bcrypt.compare(body.password, user.password_hash);
      if (!ok) throw new UnauthorizedError('Invalid desk password');
    } else {
      const remoteAddr = request.ip;
      const isLocal = remoteAddr === '127.0.0.1' || remoteAddr === '::1' || remoteAddr === '::ffff:127.0.0.1';
      if (!isLocal) {
        throw new UnauthorizedError('Password required for remote desk login');
      }
    }

    const ts = nowIso();
    db.prepare('UPDATE users SET last_login_at = ?, updated_at = ? WHERE id = ?').run(ts, ts, user.id);

    const token = signUserToken(
      {
        userId: user.id,
        role: user.role,
        branchId: user.branch_id,
        deviceId: null,
        fullName: user.full_name,
        username: user.username,
      },
      config
    );

    return {
      token,
      user: {
        id: user.id,
        branch_id: user.branch_id,
        username: user.username,
        full_name: user.full_name,
        role: user.role,
      },
    };
  });

  app.post('/auth/login/pin', async (request) => {
    const body = PinLoginSchema.parse(request.body);
    const branchId = resolveBranchId(db, undefined, body.branchId);

    const waiter = db
      .prepare(
        `SELECT * FROM users
         WHERE branch_id = ? AND role = 'WAITER' AND deleted_at IS NULL
           AND (LOWER(username) = LOWER(?) OR LOWER(employee_code) = LOWER(?))
         LIMIT 1`
      )
      .get(branchId, body.identifier, body.identifier) as UserRow | undefined;

    if (!waiter || !waiter.pin_hash) {
      throw new UnauthorizedError('Invalid waiter credentials');
    }
    if (!waiter.is_active) {
      throw new ForbiddenError('Waiter account is deactivated');
    }
    if (waiter.locked_until && new Date(waiter.locked_until) > new Date()) {
      throw new ForbiddenError('Account temporarily locked');
    }

    const ok = await bcrypt.compare(body.pin, waiter.pin_hash);
    const ts = nowIso();
    if (!ok) {
      const attempts = waiter.failed_attempts + 1;
      const lockedUntil =
        attempts >= 5 ? new Date(Date.now() + 10 * 60 * 1000).toISOString() : null;
      db.prepare('UPDATE users SET failed_attempts = ?, locked_until = ?, updated_at = ? WHERE id = ?').run(
        attempts,
        lockedUntil,
        ts,
        waiter.id
      );
      throw new UnauthorizedError('Invalid PIN');
    }

    db.prepare(
      'UPDATE users SET failed_attempts = 0, locked_until = NULL, last_login_at = ?, updated_at = ? WHERE id = ?'
    ).run(ts, ts, waiter.id);

    const token = signUserToken(
      {
        userId: waiter.id,
        role: 'WAITER',
        branchId: waiter.branch_id,
        deviceId: null,
        fullName: waiter.full_name,
        username: waiter.username,
      },
      config
    );

    return {
      token,
      user: {
        id: waiter.id,
        branch_id: waiter.branch_id,
        username: waiter.username,
        full_name: waiter.full_name,
        role: waiter.role,
        employee_code: waiter.employee_code,
      },
    };
  });

  app.post('/auth/pair', async (request) => {
    const body = PairSchema.parse(request.body);
    const pairRow = db
      .prepare('SELECT * FROM pair_tokens WHERE token = ?')
      .get(body.token) as
      | {
          id: string;
          token: string;
          branch_id: string;
          user_id: string | null;
          expires_at: string;
          used_at: string | null;
        }
      | undefined;

    if (!pairRow) {
      throw new UnauthorizedError('Invalid pairing token');
    }
    if (pairRow.used_at) {
      throw new UnauthorizedError('Pairing token has already been used');
    }
    if (new Date(pairRow.expires_at) <= new Date()) {
      throw new UnauthorizedError('Pairing token has expired');
    }
    if (!pairRow.user_id) {
      throw new BadRequestError('Pairing token is not bound to a waiter');
    }

    const waiter = db
      .prepare("SELECT * FROM users WHERE id = ? AND role = 'WAITER' AND deleted_at IS NULL")
      .get(pairRow.user_id) as UserRow | undefined;

    if (!waiter || !waiter.is_active) {
      throw new ForbiddenError('Waiter account is inactive or missing');
    }

    if (body.pin && waiter.pin_hash) {
      const pinOk = await bcrypt.compare(body.pin, waiter.pin_hash);
      if (!pinOk) {
        throw new UnauthorizedError('Invalid waiter PIN');
      }
    }

    const deviceId = randomUUID();
    const ts = nowIso();
    const token = signDeviceToken(
      {
        userId: waiter.id,
        role: 'WAITER',
        branchId: waiter.branch_id,
        deviceId,
        fullName: waiter.full_name,
        username: waiter.username,
      },
      config
    );
    const tokenHash = hashDeviceToken(token);

    withTransaction(db, () => {
      db.prepare(
        `INSERT INTO devices
          (id, branch_id, user_id, device_name, device_fingerprint, token_hash, paired_at, last_seen_at, is_revoked, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)`
      ).run(
        deviceId,
        pairRow.branch_id,
        waiter.id,
        body.deviceName,
        body.deviceFingerprint ?? null,
        tokenHash,
        ts,
        ts,
        ts,
        ts
      );

      db.prepare('UPDATE pair_tokens SET used_at = ?, used_by_device_id = ? WHERE id = ?').run(
        ts,
        deviceId,
        pairRow.id
      );

      recordAudit(db, {
        branchId: pairRow.branch_id,
        userId: waiter.id,
        deviceId,
        action: 'DEVICE_PAIRED',
        entityType: 'devices',
        entityId: deviceId,
        after: { deviceName: body.deviceName, waiterId: waiter.id },
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(pairRow.branch_id, 'staff:changed', {
      type: 'DEVICE_PAIRED',
      waiterId: waiter.id,
      deviceId,
    });

    const branch = db.prepare('SELECT id, code, name, currency, timezone FROM branches WHERE id = ?').get(pairRow.branch_id);

    return {
      token,
      device: {
        id: deviceId,
        device_name: body.deviceName,
        paired_at: ts,
      },
      user: {
        id: waiter.id,
        branch_id: waiter.branch_id,
        username: waiter.username,
        full_name: waiter.full_name,
        role: waiter.role,
        employee_code: waiter.employee_code,
      },
      branch,
    };
  });

  app.post('/auth/device', { preHandler: requireAuth }, async (request) => {
    return { ok: true, actor: request.actor };
  });

  app.post('/auth/logout', { preHandler: requireAuth }, async () => ({ ok: true }));

  app.get('/auth/me', { preHandler: requireAuth }, async (request) => {
    const actor = request.actor!;
    const branch = actor.branchId
      ? db
          .prepare(
            `SELECT b.id, b.code, b.name, b.address, b.phone, b.gstin, b.currency, b.timezone, b.opens_at, b.closes_at,
                    bs.restaurant_name, bs.header_line, bs.footer_message
             FROM branches b
             LEFT JOIN branch_settings bs ON bs.branch_id = b.id
             WHERE b.id = ?`
          )
          .get(actor.branchId)
      : null;
    return { user: actor, branch };
  });

  app.get('/devices', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const devices = db
      .prepare(
        `SELECT d.id, d.branch_id, d.user_id, d.device_name, d.device_fingerprint,
                d.paired_at, d.last_seen_at, d.is_revoked, d.created_at,
                u.full_name as waiter_name, u.username as waiter_username, u.employee_code
         FROM devices d
         JOIN users u ON u.id = d.user_id
         WHERE d.branch_id = ?
         ORDER BY d.is_revoked ASC, d.paired_at DESC`
      )
      .all(branchId);
    return { devices };
  });

  app.delete('/devices/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const branchId = resolveBranchId(db, request.actor);
    const device = db
      .prepare('SELECT * FROM devices WHERE id = ? AND branch_id = ?')
      .get(id, branchId) as { id: string; user_id: string; device_name: string | null } | undefined;
    if (!device) {
      throw new NotFoundError('Device not found');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE devices SET is_revoked = 1, updated_at = ? WHERE id = ?').run(ts, id);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'DEVICE_REVOKED',
        entityType: 'devices',
        entityId: id,
        after: { is_revoked: 1, waiterId: device.user_id },
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(branchId, 'auth:revoked', { deviceId: id, userId: device.user_id });
    realtime.emitBranch(branchId, 'staff:changed', { type: 'DEVICE_REVOKED', deviceId: id });
    return { ok: true, id };
  });
}
