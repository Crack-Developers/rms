import { randomUUID } from 'node:crypto';
import type { SqliteDb } from '../db/connection.js';
import { nowIso } from './time.js';

export interface AuditInput {
  branchId: string;
  userId?: string | null;
  action: string;
  entityType?: string | null;
  entityId?: string | null;
  before?: unknown;
  after?: unknown;
  reason?: string | null;
  ipAddress?: string | null;
  deviceId?: string | null;
}

export function recordAudit(db: SqliteDb, input: AuditInput): string {
  const id = randomUUID();
  const ts = nowIso();
  db.prepare(
    `INSERT INTO audit_log
      (id, branch_id, user_id, action, entity_type, entity_id, before_json, after_json, reason, ip_address, device_id, created_at, sync_version)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
  ).run(
    id,
    input.branchId,
    input.userId ?? null,
    input.action,
    input.entityType ?? null,
    input.entityId ?? null,
    input.before !== undefined ? JSON.stringify(input.before) : null,
    input.after !== undefined ? JSON.stringify(input.after) : null,
    input.reason ?? null,
    input.ipAddress ?? null,
    input.deviceId ?? null,
    ts
  );
  return id;
}

export function enqueueSync(
  db: SqliteDb,
  entityType: string,
  entityId: string,
  operation: 'INSERT' | 'UPDATE' | 'DELETE',
  payload: unknown,
  syncVersion = 1,
  trigger: 'EVENT' | 'RETRY_SWEEP' | 'CATCHUP_SWEEP' | 'DAY_CLOSE' = 'EVENT'
): void {
  const ts = nowIso();
  db.prepare(
    `INSERT INTO sync_queue
      (entity_type, entity_id, operation, payload, sync_version, trigger, status, attempts, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, 'PENDING', 0, ?, ?)`
  ).run(entityType, entityId, operation, JSON.stringify(payload), syncVersion, trigger, ts, ts);

  db.prepare(
    `INSERT INTO sync_state (id, pending_count, is_online, consecutive_failures, updated_at)
     VALUES (1, 1, 0, 0, ?)
     ON CONFLICT(id) DO UPDATE SET
       pending_count = (SELECT COUNT(*) FROM sync_queue WHERE status IN ('PENDING','IN_FLIGHT','FAILED')),
       updated_at = excluded.updated_at`
  ).run(ts);
}
