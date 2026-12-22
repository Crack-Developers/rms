import type { Server as HttpServer } from 'node:http';
import { Server as SocketIOServer } from 'socket.io';
import type { FastifyBaseLogger } from 'fastify';
import type { AppConfig } from '../config/env.js';
import type { SqliteDb } from '../db/connection.js';
import { verifyAuthToken } from '../middleware/auth.js';

export type RealtimeEventName =
  | 'table:status_changed'
  | 'layout:changed'
  | 'order:created'
  | 'order:updated'
  | 'order:changed'
  | 'kot:fired'
  | 'kot:print_result'
  | 'printer:changed'
  | 'bill:generated'
  | 'bill:discarded'
  | 'bill:marked_paid'
  | 'bill:settled'
  | 'bill:voided'
  | 'bill:refunded'
  | 'menu:changed'
  | 'stock:changed'
  | 'inventory:changed'
  | 'reservation:changed'
  | 'reservation:auto_released'
  | 'settings:changed'
  | 'trading:changed'
  | 'staff:changed'
  | 'auth:revoked';

export interface RealtimeHub {
  io: SocketIOServer;
  emitBranch: (branchId: string, event: RealtimeEventName, payload: unknown) => void;
  connectedCount: () => number;
  close: () => Promise<void>;
}

export function createRealtimeHub(
  httpServer: HttpServer,
  db: SqliteDb,
  config: AppConfig,
  logger: FastifyBaseLogger
): RealtimeHub {
  const io = new SocketIOServer(httpServer, {
    cors: { origin: '*', methods: ['GET', 'POST'] },
  });

  io.use((socket, next) => {
    const token =
      (socket.handshake.auth?.token as string | undefined) ||
      (socket.handshake.headers.authorization?.replace(/^Bearer\s+/i, '') as string | undefined);
    if (!token) {
      // Allow desktop local client handshake prior to login if needed, or enforce token
      return next();
    }
    try {
      const payload = verifyAuthToken(token, config);
      socket.data.actor = payload;
      next();
    } catch {
      next(new Error('Unauthorized socket connection'));
    }
  });

  io.on('connection', (socket) => {
    logger.info({ id: socket.id }, 'client connected');
    const actor = socket.data.actor as { branchId?: string | null } | undefined;
    if (actor?.branchId) {
      socket.join(`branch:${actor.branchId}`);
    } else {
      const branch = db
        .prepare('SELECT id FROM branches WHERE deleted_at IS NULL LIMIT 1')
        .get() as { id: string } | undefined;
      if (branch) {
        socket.join(`branch:${branch.id}`);
      }
    }

    socket.on('state:resync', (clientVersions: { branchId?: string; menuVersion?: number; settingsVersion?: number } = {}, ack) => {
      const targetBranchId =
        actor?.branchId ??
        clientVersions.branchId ??
        ((db.prepare('SELECT id FROM branches WHERE deleted_at IS NULL LIMIT 1').get() as { id: string } | undefined)
          ?.id ??
          null);

      if (!targetBranchId) {
        if (typeof ack === 'function') ack({ ok: false });
        return;
      }

      const branch = db
        .prepare('SELECT menu_version, settings_version FROM branches WHERE id = ?')
        .get(targetBranchId) as { menu_version: number; settings_version: number } | undefined;

      const tables = db
        .prepare('SELECT * FROM tables WHERE branch_id = ? AND deleted_at IS NULL ORDER BY display_order')
        .all(targetBranchId);
      const activeOrders = db
        .prepare(
          "SELECT * FROM orders WHERE branch_id = ? AND deleted_at IS NULL AND status IN ('OPEN','FIRED','BILLED')"
        )
        .all(targetBranchId);

      const includeMenu =
        branch && clientVersions.menuVersion !== undefined
          ? branch.menu_version !== clientVersions.menuVersion
          : true;
      const includeSettings =
        branch && clientVersions.settingsVersion !== undefined
          ? branch.settings_version !== clientVersions.settingsVersion
          : true;

      const response: Record<string, unknown> = {
        ok: true,
        menuVersion: branch?.menu_version ?? 0,
        settingsVersion: branch?.settings_version ?? 0,
        tables,
        activeOrders,
      };
      if (includeMenu) {
        response.categories = db
          .prepare('SELECT * FROM categories WHERE branch_id = ? AND deleted_at IS NULL ORDER BY display_order')
          .all(targetBranchId);
        response.dishes = db
          .prepare('SELECT * FROM dishes WHERE branch_id = ? AND deleted_at IS NULL ORDER BY display_order')
          .all(targetBranchId);
        response.portions = db
          .prepare(
            `SELECT dp.* FROM dish_portions dp
             JOIN dishes d ON d.id = dp.dish_id
             WHERE d.branch_id = ? AND dp.deleted_at IS NULL ORDER BY dp.display_order`
          )
          .all(targetBranchId);
      }
      if (includeSettings) {
        response.settings = db
          .prepare('SELECT * FROM branch_settings WHERE branch_id = ?')
          .get(targetBranchId);
      }

      if (typeof ack === 'function') ack(response);
    });

    socket.on('disconnect', (reason) => {
      logger.info({ id: socket.id, reason }, 'client disconnected');
    });
  });

  return {
    io,
    emitBranch(branchId, event, payload) {
      io.to(`branch:${branchId}`).emit(event, payload);
    },
    connectedCount() {
      return io.engine.clientsCount;
    },
    async close() {
      await new Promise<void>((resolve) => io.close(() => resolve()));
    },
  };
}
