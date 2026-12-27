import { randomUUID } from 'node:crypto';
import bcrypt from 'bcryptjs';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { detectLanIpv4, type AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { checkDatabaseIntegrity, withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { nowIso } from '../../common/time.js';
import { signUserToken } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

const GSTIN_REGEX = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$/;
const PHONE_REGEX = /^[0-9+\-\s()]{7,20}$/;
const TIME_REGEX = /^([01]\d|2[0-3]):[0-5]\d$/;

const SectionInputSchema = z.object({
  name: z.string().trim().min(1, 'Section name is required').max(60),
  tableCount: z.coerce.number().int().min(1).max(100),
  seatsPerTable: z.coerce.number().int().min(1).max(30).default(4),
});

const SetupBodySchema = z.object({
  restaurantName: z.string().trim().min(1, 'Restaurant name is required').max(120),
  branchName: z.string().trim().max(120).optional(),
  branchCode: z
    .string()
    .trim()
    .min(2, 'Branch code must be at least 2 characters')
    .max(20)
    .transform((v) => v.toUpperCase()),
  address: z.string().trim().max(300).optional().nullable(),
  gstin: z
    .string()
    .trim()
    .optional()
    .nullable()
    .transform((v) => (v ? v.toUpperCase() : null))
    .refine((v) => !v || GSTIN_REGEX.test(v), 'Invalid 15-character GSTIN format'),
  phone: z
    .string()
    .trim()
    .optional()
    .nullable()
    .transform((v) => v || null)
    .refine((v) => !v || PHONE_REGEX.test(v), 'Invalid phone number format'),
  floorMode: z.boolean().default(false),
  floorCode: z
    .string()
    .trim()
    .max(10)
    .optional()
    .nullable()
    .transform((v) => (v ? v.toUpperCase() : null)),
  opensAt: z.string().regex(TIME_REGEX, 'Opening time must be HH:MM').default('11:30'),
  closesAt: z.string().regex(TIME_REGEX, 'Closing time must be HH:MM').default('23:30'),
  receptionistUsername: z.string().trim().min(2).max(40).default('desk'),
  receptionistFullName: z.string().trim().min(1).max(80).default('Front desk'),
  receptionistPassword: z.string().min(4).max(100).default('desk1234'),
  sections: z.array(SectionInputSchema).min(1, 'At least one section is required'),
});

export function registerSetupRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const startedAt = Date.now();

  app.get('/health', async () => {
    const branchCountRow = db
      .prepare('SELECT COUNT(*) as cnt FROM branches WHERE deleted_at IS NULL')
      .get() as { cnt: number };
    const integrity = checkDatabaseIntegrity(db);
    return {
      ok: integrity.ok,
      status: integrity.ok ? 'healthy' : 'degraded',
      setupRequired: branchCountRow.cnt === 0,
      branchCount: branchCountRow.cnt,
      lanHost: detectLanIpv4() ?? config.lanIp ?? '127.0.0.1',
      lanPort: config.PORT,
      version: config.APP_VERSION,
      uptimeSeconds: Math.floor((Date.now() - startedAt) / 1000),
      connectedClients: realtime.connectedCount(),
      dbIntegrity: integrity.result,
    };
  });

  app.get('/branches', async () => {
    const branches = db
      .prepare(
        `SELECT b.*, bs.restaurant_name, bs.floor_code, bs.paper_width_mm, bs.business_day_start,
                bs.default_tax_rate, bs.gst_enabled, bs.tax_inclusive, bs.bill_number_prefix, bs.bill_number_period
         FROM branches b
         LEFT JOIN branch_settings bs ON bs.branch_id = b.id
         WHERE b.deleted_at IS NULL
         ORDER BY b.created_at ASC`
      )
      .all();
    return { branches, setupRequired: branches.length === 0 };
  });

  app.post('/setup', async (request, reply) => {
    const existingCount = (
      db.prepare('SELECT COUNT(*) as cnt FROM branches WHERE deleted_at IS NULL').get() as { cnt: number }
    ).cnt;
    if (existingCount > 0) {
      throw new ConflictError('Initial setup has already been completed', 'ALREADY_SETUP');
    }

    const body = SetupBodySchema.parse(request.body);
    if (body.opensAt === body.closesAt) {
      throw new BadRequestError('Opening and closing times cannot be identical', 'INVALID_TRADING_HOURS');
    }
    if (body.floorMode && !body.floorCode) {
      throw new BadRequestError('Floor code is required when floor mode is enabled', 'FLOOR_CODE_REQUIRED');
    }

    const sectionNames = new Set<string>();
    for (const sec of body.sections) {
      const key = sec.name.toLowerCase();
      if (sectionNames.has(key)) {
        throw new BadRequestError(`Duplicate section name: ${sec.name}`, 'DUPLICATE_SECTION');
      }
      sectionNames.add(key);
    }

    const passwordHash = await bcrypt.hash(body.receptionistPassword, 12);
    const branchId = randomUUID();
    const userId = randomUUID();
    const ts = nowIso();
    const branchDisplayName = body.branchName?.trim() || body.restaurantName;
    const floorCode = body.floorMode ? body.floorCode : null;
    const billPrefix = floorCode ? `INV-${floorCode}` : 'INV';

    const result = withTransaction(db, () => {
      db.prepare(
        `INSERT INTO branches
          (id, code, name, address, phone, gstin, timezone, currency, lan_host, lan_port, opens_at, closes_at, is_active, menu_version, settings_version, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, 'Asia/Kolkata', 'INR', ?, ?, ?, ?, 1, 0, 0, ?, ?, 1)`
      ).run(
        branchId,
        body.branchCode,
        branchDisplayName,
        body.address ?? null,
        body.phone ?? null,
        body.gstin ?? null,
        detectLanIpv4() ?? config.lanIp ?? '127.0.0.1',
        config.PORT,
        body.opensAt,
        body.closesAt,
        ts,
        ts
      );

      db.prepare(
        `INSERT INTO branch_settings
          (branch_id, restaurant_name, header_line, footer_message, default_tax_rate, tax_inclusive, round_grand_total, business_day_start, bill_number_period, bill_number_prefix, floor_code, paper_width_mm, updated_at, sync_version)
         VALUES (?, ?, NULL, 'Thank you. Please visit again.', 5.0, 0, 1, '03:00', 'DAILY', ?, ?, 80, ?, 1)`
      ).run(branchId, body.restaurantName, billPrefix, floorCode, ts);

      db.prepare(
        `INSERT INTO users
          (id, branch_id, username, full_name, role, password_hash, is_active, created_source, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, 'RECEPTIONIST', ?, 1, 'BRANCH', ?, ?, 1)`
      ).run(userId, branchId, body.receptionistUsername, body.receptionistFullName, passwordHash, ts, ts);

      enqueueSync(db, 'users', userId, 'INSERT', {
        id: userId,
        branch_id: branchId,
        username: body.receptionistUsername,
        full_name: body.receptionistFullName,
        role: 'RECEPTIONIST',
      });

      const createdSections: Array<Record<string, unknown>> = [];
      const createdTables: Array<Record<string, unknown>> = [];

      body.sections.forEach((sec, sIdx) => {
        const sectionId = randomUUID();
        db.prepare(
          `INSERT INTO sections
            (id, branch_id, name, display_order, is_active, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, 1, ?, ?, 1)`
        ).run(sectionId, branchId, sec.name, sIdx, ts, ts);

        const sectionRow = {
          id: sectionId,
          branch_id: branchId,
          name: sec.name,
          display_order: sIdx,
          is_active: 1,
        };
        createdSections.push(sectionRow);
        enqueueSync(db, 'sections', sectionId, 'INSERT', sectionRow);

        const prefix = sec.name.toUpperCase().trim();
        for (let i = 1; i <= sec.tableCount; i++) {
          const tableId = randomUUID();
          const tableNumber = `${prefix}-${i}`;
          db.prepare(
            `INSERT INTO tables
              (id, branch_id, section_id, table_number, capacity, status, live_order_count, display_order, is_active, created_at, updated_at, sync_version)
             VALUES (?, ?, ?, ?, ?, 'AVAILABLE', 0, ?, 1, ?, ?, 1)`
          ).run(tableId, branchId, sectionId, tableNumber, sec.seatsPerTable, i - 1, ts, ts);

          const tableRow = {
            id: tableId,
            branch_id: branchId,
            section_id: sectionId,
            table_number: tableNumber,
            capacity: sec.seatsPerTable,
            status: 'AVAILABLE',
            display_order: i - 1,
          };
          createdTables.push(tableRow);
          enqueueSync(db, 'tables', tableId, 'INSERT', tableRow);
        }
      });

      for (const seqType of ['ORDER', 'KOT'] as const) {
        db.prepare(
          `INSERT OR IGNORE INTO sequences (branch_id, sequence_type, period, last_number, updated_at)
           VALUES (?, ?, 'ALL', 0, ?)`
        ).run(branchId, seqType, ts);
      }

      recordAudit(db, {
        branchId,
        userId,
        action: 'BRANCH_SETUP_COMPLETED',
        entityType: 'branches',
        entityId: branchId,
        after: {
          code: body.branchCode,
          name: branchDisplayName,
          sectionsCount: createdSections.length,
          tablesCount: createdTables.length,
        },
        ipAddress: request.ip,
      });

      const branch = db.prepare('SELECT * FROM branches WHERE id = ?').get(branchId);
      const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId);
      const user = db
        .prepare('SELECT id, branch_id, username, full_name, role, is_active FROM users WHERE id = ?')
        .get(userId);

      return { branch, settings, user, sections: createdSections, tables: createdTables };
    });

    const token = signUserToken(
      {
        userId,
        role: 'RECEPTIONIST',
        branchId,
        deviceId: null,
        fullName: body.receptionistFullName,
        username: body.receptionistUsername,
      },
      config
    );

    return reply.status(201).send({
      ...result,
      token,
    });
  });
}
