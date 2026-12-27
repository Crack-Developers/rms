import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { calculateBill } from '../../common/money.js';
import { formatBillNumber, validateBillNumberTemplate } from '../../common/sequences.js';
import { type BillNumberPeriod, computeBusinessDate, nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

const TIME_REGEX = /^([01]\d|2[0-3]):[0-5]\d$/;
const GSTIN_REGEX = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$/;

const UpdateSettingsSchema = z.object({
  branchName: z.string().trim().min(1).max(120).optional(),
  address: z.string().trim().max(300).optional().nullable(),
  phone: z.string().trim().max(25).optional().nullable(),
  gstin: z
    .string()
    .trim()
    .optional()
    .nullable()
    .transform((v) => (v ? v.toUpperCase() : null))
    .refine((v) => !v || GSTIN_REGEX.test(v), 'Invalid GSTIN format'),
  opensAt: z.string().regex(TIME_REGEX).optional(),
  closesAt: z.string().regex(TIME_REGEX).optional(),
  restaurantName: z.string().trim().max(120).optional().nullable(),
  headerLine: z.string().trim().max(200).optional().nullable(),
  footerMessage: z.string().trim().max(200).optional().nullable(),
  defaultTaxRate: z.coerce.number().min(0).max(50).optional(),
  gstEnabled: z.boolean().optional(),
  taxInclusive: z.boolean().optional(),
  roundGrandTotal: z.boolean().optional(),
  businessDayStart: z.string().regex(TIME_REGEX).optional(),
  billNumberPeriod: z
    .enum(['DAILY', 'MONTHLY', 'FINANCIAL_YEAR', 'CALENDAR_YEAR', 'NONE'])
    .optional(),
  billNumberFormat: z.string().trim().max(100).optional().nullable(),
  billNumberPrefix: z.string().trim().min(1).max(20).optional(),
  floorCode: z
    .string()
    .trim()
    .max(10)
    .optional()
    .nullable()
    .transform((v) => (v ? v.toUpperCase() : null)),
  reservationGraceMinutes: z.coerce.number().int().min(1).max(180).optional(),
  paperWidthMm: z.coerce.number().refine((v) => [58, 76, 80].includes(v), 'Paper width must be 58, 76, or 80').optional(),
});

const BillPreviewSchema = z.object({
  billNumberPrefix: z.string().optional(),
  billNumberFormat: z.string().optional().nullable(),
  billNumberPeriod: z.enum(['DAILY', 'MONTHLY', 'FINANCIAL_YEAR', 'CALENDAR_YEAR', 'NONE']).optional(),
  floorCode: z.string().optional().nullable(),
  sequence: z.coerce.number().int().min(1).default(1),
});

const SampleBillSchema = z.object({
  tradingName: z.string().optional().nullable(),
  tagline: z.string().optional().nullable(),
  footerMessage: z.string().optional().nullable(),
  gstin: z.string().optional().nullable(),
  paperWidthMm: z.coerce.number().optional(),
  defaultTaxRate: z.coerce.number().min(0).max(50).optional(),
  gstEnabled: z.boolean().optional(),
  taxInclusive: z.boolean().optional(),
  roundGrandTotal: z.boolean().optional(),
});

export function registerBranchRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function loadFullSettings(branchId: string) {
    const branch = db.prepare('SELECT * FROM branches WHERE id = ? AND deleted_at IS NULL').get(branchId) as
      | Record<string, unknown>
      | undefined;
    const settings = db.prepare('SELECT * FROM branch_settings WHERE branch_id = ?').get(branchId) as
      | Record<string, unknown>
      | undefined;
    if (!branch || !settings) throw new NotFoundError('Branch settings not found');

    const { logo_blob: _blob, ...settingsWithoutBlob } = settings;
    return {
      branch,
      settings: {
        ...settingsWithoutBlob,
        hasLogo: Boolean(settings.logo_blob || settings.logo_path),
      } as Record<string, unknown>,
    };
  }

  app.get('/branch-settings', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    return loadFullSettings(branchId);
  });

  app.patch(
    '/branch-settings',
    { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] },
    async (request) => {
      const branchId = resolveBranchId(db, request.actor);
      const body = UpdateSettingsSchema.parse(request.body);

      if (body.billNumberFormat) {
        const err = validateBillNumberTemplate(body.billNumberFormat);
        if (err) throw new BadRequestError(err, 'INVALID_BILL_FORMAT');
      }

      const ts = nowIso();
      const result = withTransaction(db, () => {
        const current = loadFullSettings(branchId);
        const curBranch = current.branch as Record<string, unknown>;
        const curSettings = current.settings as Record<string, unknown>;

        const newOpens = body.opensAt ?? (curBranch.opens_at as string);
        const newCloses = body.closesAt ?? (curBranch.closes_at as string);
        if (newOpens === newCloses) {
          throw new BadRequestError('Opening and closing times cannot be identical');
        }

        db.prepare(
          `UPDATE branches
           SET name = ?, address = ?, phone = ?, gstin = ?, opens_at = ?, closes_at = ?,
               settings_version = settings_version + 1, updated_at = ?, sync_version = sync_version + 1
           WHERE id = ?`
        ).run(
          body.branchName ?? curBranch.name,
          body.address !== undefined ? body.address : curBranch.address,
          body.phone !== undefined ? body.phone : curBranch.phone,
          body.gstin !== undefined ? body.gstin : curBranch.gstin,
          newOpens,
          newCloses,
          ts,
          branchId
        );

        db.prepare(
          `UPDATE branch_settings
           SET restaurant_name = ?, header_line = ?, footer_message = ?,
               default_tax_rate = ?, gst_enabled = ?, tax_inclusive = ?, round_grand_total = ?,
               business_day_start = ?, bill_number_period = ?, bill_number_format = ?,
               bill_number_prefix = ?, floor_code = ?, reservation_grace_minutes = ?,
               paper_width_mm = ?, updated_at = ?, sync_version = sync_version + 1
           WHERE branch_id = ?`
        ).run(
          body.restaurantName !== undefined ? body.restaurantName : curSettings.restaurant_name,
          body.headerLine !== undefined ? body.headerLine : curSettings.header_line,
          body.footerMessage !== undefined ? body.footerMessage : curSettings.footer_message,
          body.defaultTaxRate ?? curSettings.default_tax_rate,
          body.gstEnabled !== undefined ? (body.gstEnabled ? 1 : 0) : (curSettings.gst_enabled ?? 1),
          body.taxInclusive !== undefined ? (body.taxInclusive ? 1 : 0) : curSettings.tax_inclusive,
          body.roundGrandTotal !== undefined ? (body.roundGrandTotal ? 1 : 0) : curSettings.round_grand_total,
          body.businessDayStart ?? curSettings.business_day_start,
          body.billNumberPeriod ?? curSettings.bill_number_period,
          body.billNumberFormat !== undefined ? body.billNumberFormat : curSettings.bill_number_format,
          body.billNumberPrefix ?? curSettings.bill_number_prefix,
          body.floorCode !== undefined ? body.floorCode : curSettings.floor_code,
          body.reservationGraceMinutes ?? curSettings.reservation_grace_minutes,
          body.paperWidthMm ?? curSettings.paper_width_mm,
          ts,
          branchId
        );

        const updated = loadFullSettings(branchId);
        recordAudit(db, {
          branchId,
          userId: request.actor!.userId,
          action: 'BRANCH_SETTINGS_UPDATED',
          entityType: 'branch_settings',
          entityId: branchId,
          before: current,
          after: updated,
          ipAddress: request.ip,
        });
        enqueueSync(db, 'branch_settings', branchId, 'UPDATE', updated);
        return updated;
      });

      realtime.emitBranch(branchId, 'settings:changed', result);
      return result;
    }
  );

  app.put(
    '/branch-settings/logo',
    { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] },
    async (request) => {
      const branchId = resolveBranchId(db, request.actor);
      const body = z.object({ imageBase64: z.string().min(10).nullable() }).parse(request.body);
      const buf = body.imageBase64 ? Buffer.from(body.imageBase64.replace(/^data:image\/\w+;base64,/, ''), 'base64') : null;
      const ts = nowIso();
      withTransaction(db, () => {
        db.prepare('UPDATE branch_settings SET logo_blob = ?, updated_at = ? WHERE branch_id = ?').run(
          buf,
          ts,
          branchId
        );
        db.prepare('UPDATE branches SET settings_version = settings_version + 1, updated_at = ? WHERE id = ?').run(
          ts,
          branchId
        );
      });
      realtime.emitBranch(branchId, 'settings:changed', { hasLogo: Boolean(buf) });
      return { ok: true, hasLogo: Boolean(buf) };
    }
  );

  app.get('/branch-settings/logo', { preHandler: requireAuth }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const row = db.prepare('SELECT logo_blob FROM branch_settings WHERE branch_id = ?').get(branchId) as
      | { logo_blob: Buffer | null }
      | undefined;
    if (!row?.logo_blob) {
      return reply.status(404).send({ message: 'No logo set' });
    }
    reply.header('Content-Type', 'image/png');
    return row.logo_blob;
  });

  app.get('/branch-settings/logo/preview', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const row = db.prepare('SELECT logo_blob FROM branch_settings WHERE branch_id = ?').get(branchId) as
      | { logo_blob: Buffer | null }
      | undefined;
    return {
      hasLogo: Boolean(row?.logo_blob),
      imageBase64: row?.logo_blob ? row.logo_blob.toString('base64') : null,
    };
  });

  app.post('/branch-settings/bill-number/preview', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = BillPreviewSchema.parse(request.body ?? {});
    const { branch, settings } = loadFullSettings(branchId);
    const businessDate = computeBusinessDate(
      new Date(),
      (settings.business_day_start as string) || '03:00'
    );
    const preview = formatBillNumber({
      template: body.billNumberFormat !== undefined ? body.billNumberFormat : (settings.bill_number_format as string | null),
      prefix: body.billNumberPrefix ?? (settings.bill_number_prefix as string) ?? 'INV',
      floorCode: body.floorCode !== undefined ? body.floorCode : (settings.floor_code as string | null),
      branchCode: branch.code as string,
      businessDate,
      sequence: body.sequence,
    });
    return { preview, businessDate };
  });

  app.post('/branch-settings/sample-bill', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = SampleBillSchema.parse(request.body ?? {});
    const { branch, settings } = loadFullSettings(branchId);

    const taxRate = body.defaultTaxRate ?? (settings.default_tax_rate as number) ?? 5.0;
    const gstEnabled =
      body.gstEnabled !== undefined ? body.gstEnabled : Boolean(settings.gst_enabled ?? 1);
    const taxInclusive =
      body.taxInclusive !== undefined ? body.taxInclusive : Boolean(settings.tax_inclusive);
    const roundGrandTotal =
      body.roundGrandTotal !== undefined ? body.roundGrandTotal : Boolean(settings.round_grand_total);

    const sampleItems = [
      { name: 'Chicken Mandi (Half)', qty: 1, unitPrice: 45000, billableTotal: 45000, taxRate },
      { name: 'Mint Lemonade', qty: 2, unitPrice: 12000, billableTotal: 24000, taxRate },
    ];
    const calc = calculateBill({
      lines: sampleItems.map((i) => ({ billableTotal: i.billableTotal, taxRate: i.taxRate })),
      discountType: 'NONE',
      discountValue: 0,
      gstEnabled,
      taxInclusive,
      roundGrandTotal,
    });

    const tradingName = body.tradingName?.trim() || (settings.restaurant_name as string | null) || (branch.name as string);
    const tagline = body.tagline !== undefined ? body.tagline : (settings.header_line as string | null);
    const gstin = body.gstin !== undefined ? body.gstin : (branch.gstin as string | null);
    const footerMessage =
      body.footerMessage !== undefined
        ? body.footerMessage
        : (settings.footer_message as string | null) || 'Thank you. Please visit again.';

    return {
      tradingName,
      tagline,
      gstin: gstEnabled ? gstin : null,
      gstEnabled,
      gstinWarning: gstEnabled && !gstin ? 'No GSTIN set — a tax invoice needs one' : null,
      footerMessage,
      paperWidthMm: body.paperWidthMm ?? (settings.paper_width_mm as number) ?? 80,
      billNo: 'SPECIMEN',
      table: '7',
      order: 'SAMPLE',
      items: sampleItems,
      ...calc,
    };
  });

  app.get('/trading-hours', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { branch, settings } = loadFullSettings(branchId);
    const businessDate = computeBusinessDate(new Date(), (settings.business_day_start as string) || '03:00');
    const extension = db
      .prepare('SELECT * FROM trading_extensions WHERE branch_id = ? AND business_date = ?')
      .get(branchId, businessDate);
    return {
      opensAt: branch.opens_at,
      closesAt: branch.closes_at,
      businessDate,
      extension: extension ?? null,
    };
  });

  app.post(
    '/trading-hours/extend',
    { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] },
    async (request) => {
      const branchId = resolveBranchId(db, request.actor);
      const body = z
        .object({
          extendedTo: z.string().regex(TIME_REGEX),
          reason: z.string().trim().max(200).optional(),
        })
        .parse(request.body);
      const { settings } = loadFullSettings(branchId);
      const businessDate = computeBusinessDate(new Date(), (settings.business_day_start as string) || '03:00');
      const ts = nowIso();
      const id = randomUUID();

      withTransaction(db, () => {
        db.prepare(
          `INSERT INTO trading_extensions (id, branch_id, business_date, extended_to, reason, extended_by, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(branch_id, business_date)
           DO UPDATE SET extended_to = excluded.extended_to, reason = excluded.reason, extended_by = excluded.extended_by, updated_at = excluded.updated_at`
        ).run(id, branchId, businessDate, body.extendedTo, body.reason ?? null, request.actor!.userId, ts, ts);
      });

      const extension = db
        .prepare('SELECT * FROM trading_extensions WHERE branch_id = ? AND business_date = ?')
        .get(branchId, businessDate);
      realtime.emitBranch(branchId, 'trading:changed', { businessDate, extension });
      return { businessDate, extension };
    }
  );

  app.delete(
    '/trading-hours/extend',
    { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] },
    async (request) => {
      const branchId = resolveBranchId(db, request.actor);
      const { settings } = loadFullSettings(branchId);
      const businessDate = computeBusinessDate(new Date(), (settings.business_day_start as string) || '03:00');
      db.prepare('DELETE FROM trading_extensions WHERE branch_id = ? AND business_date = ?').run(
        branchId,
        businessDate
      );
      realtime.emitBranch(branchId, 'trading:changed', { businessDate, extension: null });
      return { ok: true, businessDate };
    }
  );
}
