import type { FastifyBaseLogger, FastifyInstance } from 'fastify';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { nowIso } from '../../common/time.js';
import { createAuthMiddleware } from '../../middleware/auth.js';

export function registerSyncRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  logger: FastifyBaseLogger
): { runSyncSweep: () => void } {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);
  const cloudConfigured = Boolean(config.CLOUD_DATABASE_URL && config.CLOUD_DATABASE_URL.trim());

  if (!cloudConfigured) {
    logger.warn('cloud sync disabled — CLOUD_DATABASE_URL not set');
  }

  function readStatus() {
    const pendingCount = (
      db.prepare("SELECT COUNT(*) as cnt FROM sync_queue WHERE status IN ('PENDING','IN_FLIGHT','FAILED')").get() as {
        cnt: number;
      }
    ).cnt;
    const row = db.prepare('SELECT * FROM sync_state WHERE id = 1').get() as Record<string, unknown> | undefined;

    return {
      cloudConfigured,
      localOperational: true,
      pendingCount,
      isOnline: cloudConfigured ? Boolean(row?.is_online) : false,
      lastPushAt: row?.last_push_at ?? null,
      lastPullAt: row?.last_pull_at ?? null,
      lastCatchupSweepAt: row?.last_catchup_sweep_at ?? null,
      lastRetrySweepAt: row?.last_retry_sweep_at ?? null,
      consecutiveFailures: (row?.consecutive_failures as number) ?? 0,
      lastError: cloudConfigured ? (row?.last_error ?? null) : 'Cloud sync disabled (offline local mode)',
    };
  }

  function runSyncSweep(): void {
    const ts = nowIso();
    const pendingCount = (
      db.prepare("SELECT COUNT(*) as cnt FROM sync_queue WHERE status IN ('PENDING','IN_FLIGHT','FAILED')").get() as {
        cnt: number;
      }
    ).cnt;
    db.prepare(
      `INSERT INTO sync_state (id, pending_count, is_online, consecutive_failures, last_retry_sweep_at, updated_at)
       VALUES (1, ?, 0, 0, ?, ?)
       ON CONFLICT(id) DO UPDATE SET pending_count = excluded.pending_count, last_retry_sweep_at = excluded.last_retry_sweep_at, updated_at = excluded.updated_at`
    ).run(pendingCount, ts, ts);
  }

  app.get('/sync/status', async () => readStatus());

  app.get('/sync/queue', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async () => {
    const items = db
      .prepare('SELECT id, entity_type, entity_id, operation, sync_version, trigger, status, attempts, last_error, created_at FROM sync_queue ORDER BY id DESC LIMIT 100')
      .all();
    return { status: readStatus(), items };
  });

  return { runSyncSweep };
}
