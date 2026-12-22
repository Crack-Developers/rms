import crypto from 'node:crypto';
import type { FastifyReply, FastifyRequest } from 'fastify';
import jwt from 'jsonwebtoken';
import type { AppConfig } from '../config/env.js';
import type { SqliteDb } from '../db/connection.js';
import { ForbiddenError, UnauthorizedError } from '../common/errors.js';

export type UserRole = 'ADMIN' | 'RECEPTIONIST' | 'WAITER';

export interface AuthActor {
  userId: string;
  role: UserRole;
  branchId: string | null;
  deviceId: string | null;
  fullName: string;
  username: string;
}

interface JwtPayload extends AuthActor {
  type: 'USER' | 'DEVICE';
  iat?: number;
  exp?: number;
}

declare module 'fastify' {
  interface FastifyRequest {
    actor?: AuthActor;
  }
}

export function hashDeviceToken(rawToken: string): string {
  return crypto.createHash('sha256').update(rawToken).digest('hex');
}

export function signUserToken(actor: AuthActor, config: AppConfig): string {
  return jwt.sign({ ...actor, type: 'USER' }, config.JWT_SECRET, {
    expiresIn: config.JWT_EXPIRES_IN as jwt.SignOptions['expiresIn'],
  });
}

export function signDeviceToken(actor: AuthActor, config: AppConfig): string {
  return jwt.sign({ ...actor, type: 'DEVICE' }, config.JWT_SECRET, {
    expiresIn: config.DEVICE_TOKEN_EXPIRES_IN as jwt.SignOptions['expiresIn'],
  });
}

export function verifyAuthToken(token: string, config: AppConfig): JwtPayload {
  try {
    return jwt.verify(token, config.JWT_SECRET) as JwtPayload;
  } catch {
    throw new UnauthorizedError('Invalid or expired authentication token');
  }
}

export function createAuthMiddleware(db: SqliteDb, config: AppConfig) {
  async function requireAuth(request: FastifyRequest, _reply: FastifyReply): Promise<void> {
    const authHeader = request.headers.authorization;
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      throw new UnauthorizedError('Missing Bearer token');
    }
    const rawToken = authHeader.slice(7).trim();
    if (!rawToken) {
      throw new UnauthorizedError('Empty Bearer token');
    }

    const payload = verifyAuthToken(rawToken, config);
    const user = db
      .prepare('SELECT id, branch_id, username, full_name, role, is_active, deleted_at FROM users WHERE id = ?')
      .get(payload.userId) as
      | {
          id: string;
          branch_id: string | null;
          username: string;
          full_name: string;
          role: UserRole;
          is_active: number;
          deleted_at: string | null;
        }
      | undefined;

    if (!user || user.deleted_at || !user.is_active) {
      throw new UnauthorizedError('User account is inactive or removed');
    }

    if (payload.type === 'DEVICE' || payload.deviceId) {
      const device = db
        .prepare('SELECT id, is_revoked FROM devices WHERE id = ? AND user_id = ?')
        .get(payload.deviceId, user.id) as { id: string; is_revoked: number } | undefined;
      if (!device || device.is_revoked) {
        throw new UnauthorizedError('Device access has been revoked');
      }
      db.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').run(
        new Date().toISOString(),
        device.id
      );
    }

    request.actor = {
      userId: user.id,
      role: user.role,
      branchId: user.branch_id,
      deviceId: payload.deviceId ?? null,
      fullName: user.full_name,
      username: user.username,
    };
  }

  function requireRole(...roles: UserRole[]) {
    return async (request: FastifyRequest, _reply: FastifyReply): Promise<void> => {
      if (!request.actor) {
        throw new UnauthorizedError();
      }
      if (!roles.includes(request.actor.role)) {
        throw new ForbiddenError(`Requires one of roles: ${roles.join(', ')}`);
      }
    };
  }

  return { requireAuth, requireRole };
}

export function resolveBranchId(
  db: SqliteDb,
  actor: AuthActor | undefined,
  requestedBranchId?: string | null
): string {
  if (actor?.branchId) {
    if (requestedBranchId && requestedBranchId !== actor.branchId) {
      throw new ForbiddenError('Cannot access another branch');
    }
    return actor.branchId;
  }
  if (requestedBranchId) return requestedBranchId;
  const first = db
    .prepare('SELECT id FROM branches WHERE deleted_at IS NULL AND is_active = 1 ORDER BY created_at LIMIT 1')
    .get() as { id: string } | undefined;
  if (!first) {
    throw new ForbiddenError('No active branch provisioned');
  }
  return first.id;
}
