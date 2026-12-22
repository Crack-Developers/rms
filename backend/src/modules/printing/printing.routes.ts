import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, NotFoundError } from '../../common/errors.js';
import { nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';
import type { PrintingService } from './printing.service.js';

const PrinterCreateSchema = z.object({
  name: z.string().trim().min(1).max(80),
  connectionType: z.enum(['USB', 'LAN']),
  usbIdentifier: z.string().trim().max(150).optional().nullable(),
  ipAddress: z.string().trim().max(64).optional().nullable(),
  port: z.coerce.number().int().min(1).max(65535).default(9100),
  role: z.enum(['KOT_ONLY', 'RECEIPT_ONLY', 'KOT_AND_BILL']),
  paperWidthMm: z.coerce.number().refine((v) => [58, 76, 80].includes(v)).default(80),
  isDefaultKot: z.boolean().default(false),
  isDefaultBill: z.boolean().default(false),
  priority: z.coerce.number().int().min(0).max(1000).default(0),
  categoryIds: z.array(z.string().uuid()).optional().default([]),
  sectionIds: z.array(z.string().uuid()).optional().default([]),
});

export function registerPrintingRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub,
  printingService: PrintingService
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function loadPrinterWithRoutes(printerId: string) {
    const printer = db.prepare('SELECT * FROM printers WHERE id = ? AND deleted_at IS NULL').get(printerId) as
      | Record<string, unknown>
      | undefined;
    if (!printer) return null;
    const categoryIds = (
      db.prepare('SELECT category_id FROM printer_categories WHERE printer_id = ?').all(printerId) as Array<{
        category_id: string;
      }>
    ).map((r) => r.category_id);
    const sectionIds = (
      db.prepare('SELECT section_id FROM printer_sections WHERE printer_id = ?').all(printerId) as Array<{
        section_id: string;
      }>
    ).map((r) => r.section_id);
    return { ...printer, categoryIds, sectionIds };
  }

  app.get('/printers', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const rows = db
      .prepare('SELECT * FROM printers WHERE branch_id = ? AND deleted_at IS NULL ORDER BY priority ASC, created_at ASC')
      .all(branchId) as Array<{ id: string }>;
    const printers = rows.map((r) => loadPrinterWithRoutes(r.id)).filter(Boolean);
    return { printers };
  });

  app.get('/printers/discover', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async () => {
    const usbPrinters = await printingService.discoverUsbPrinters();
    return { usbPrinters, platform: process.platform };
  });

  app.post('/printers', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = PrinterCreateSchema.parse(request.body);

    if (body.connectionType === 'LAN' && !body.ipAddress) {
      throw new BadRequestError('IP address is required for LAN printers');
    }
    if (body.connectionType === 'USB' && !body.usbIdentifier) {
      throw new BadRequestError('USB device name or identifier is required');
    }
    if (body.isDefaultKot && body.role === 'RECEIPT_ONLY') {
      throw new BadRequestError('A RECEIPT_ONLY printer cannot be the default KOT printer');
    }
    if (body.isDefaultBill && body.role === 'KOT_ONLY') {
      throw new BadRequestError('A KOT_ONLY printer cannot be the default Bill printer');
    }

    const id = randomUUID();
    const ts = nowIso();
    let initialStatus: 'ONLINE' | 'OFFLINE' | 'UNKNOWN' = 'UNKNOWN';
    if (body.connectionType === 'LAN' && body.ipAddress) {
      const test = await printingService.testTcpConnection(body.ipAddress, body.port);
      initialStatus = test.ok ? 'ONLINE' : 'OFFLINE';
    }

    const printer = withTransaction(db, () => {
      if (body.isDefaultKot) {
        db.prepare('UPDATE printers SET is_default_kot = 0, updated_at = ? WHERE branch_id = ? AND deleted_at IS NULL').run(ts, branchId);
      }
      if (body.isDefaultBill) {
        db.prepare('UPDATE printers SET is_default_bill = 0, updated_at = ? WHERE branch_id = ? AND deleted_at IS NULL').run(ts, branchId);
      }

      db.prepare(
        `INSERT INTO printers
          (id, branch_id, name, connection_type, usb_identifier, ip_address, port, role, paper_width_mm, is_default_kot, is_default_bill, priority, status, last_checked_at, is_active, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)`
      ).run(
        id,
        branchId,
        body.name,
        body.connectionType,
        body.usbIdentifier ?? null,
        body.ipAddress ?? null,
        body.port,
        body.role,
        body.paperWidthMm,
        body.isDefaultKot ? 1 : 0,
        body.isDefaultBill ? 1 : 0,
        body.priority,
        initialStatus,
        ts,
        ts,
        ts
      );

      for (const cid of body.categoryIds) {
        db.prepare('INSERT OR IGNORE INTO printer_categories (id, printer_id, category_id) VALUES (?, ?, ?)').run(randomUUID(), id, cid);
      }
      for (const sid of body.sectionIds) {
        db.prepare('INSERT OR IGNORE INTO printer_sections (id, printer_id, section_id) VALUES (?, ?, ?)').run(randomUUID(), id, sid);
      }

      return loadPrinterWithRoutes(id);
    });

    realtime.emitBranch(branchId, 'printer:changed', { type: 'CREATED', printerId: id });
    return reply.status(201).send({ printer });
  });

  app.patch('/printers/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = PrinterCreateSchema.partial()
      .extend({ isActive: z.boolean().optional() })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM printers WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Printer not found');

    const nextRole = (body.role ?? existing.role) as 'KOT_ONLY' | 'RECEIPT_ONLY' | 'KOT_AND_BILL';
    const nextDefKot = body.isDefaultKot !== undefined ? body.isDefaultKot : Boolean(existing.is_default_kot);
    const nextDefBill = body.isDefaultBill !== undefined ? body.isDefaultBill : Boolean(existing.is_default_bill);
    if (nextDefKot && nextRole === 'RECEIPT_ONLY') {
      throw new BadRequestError('RECEIPT_ONLY printer cannot be default KOT');
    }
    if (nextDefBill && nextRole === 'KOT_ONLY') {
      throw new BadRequestError('KOT_ONLY printer cannot be default Bill');
    }

    const ts = nowIso();
    const printer = withTransaction(db, () => {
      if (body.isDefaultKot) {
        db.prepare('UPDATE printers SET is_default_kot = 0, updated_at = ? WHERE branch_id = ? AND id != ? AND deleted_at IS NULL').run(
          ts,
          branchId,
          id
        );
      }
      if (body.isDefaultBill) {
        db.prepare('UPDATE printers SET is_default_bill = 0, updated_at = ? WHERE branch_id = ? AND id != ? AND deleted_at IS NULL').run(
          ts,
          branchId,
          id
        );
      }

      db.prepare(
        `UPDATE printers
         SET name = ?, connection_type = ?, usb_identifier = ?, ip_address = ?, port = ?, role = ?, paper_width_mm = ?,
             is_default_kot = ?, is_default_bill = ?, priority = ?, is_active = ?, updated_at = ?
         WHERE id = ?`
      ).run(
        body.name ?? existing.name,
        body.connectionType ?? existing.connection_type,
        body.usbIdentifier !== undefined ? body.usbIdentifier : existing.usb_identifier,
        body.ipAddress !== undefined ? body.ipAddress : existing.ip_address,
        body.port ?? existing.port,
        nextRole,
        body.paperWidthMm ?? existing.paper_width_mm,
        nextDefKot ? 1 : 0,
        nextDefBill ? 1 : 0,
        body.priority ?? existing.priority,
        body.isActive !== undefined ? (body.isActive ? 1 : 0) : existing.is_active,
        ts,
        id
      );

      if (body.categoryIds) {
        db.prepare('DELETE FROM printer_categories WHERE printer_id = ?').run(id);
        for (const cid of body.categoryIds) {
          db.prepare('INSERT OR IGNORE INTO printer_categories (id, printer_id, category_id) VALUES (?, ?, ?)').run(randomUUID(), id, cid);
        }
      }
      if (body.sectionIds) {
        db.prepare('DELETE FROM printer_sections WHERE printer_id = ?').run(id);
        for (const sid of body.sectionIds) {
          db.prepare('INSERT OR IGNORE INTO printer_sections (id, printer_id, section_id) VALUES (?, ?, ?)').run(randomUUID(), id, sid);
        }
      }

      return loadPrinterWithRoutes(id);
    });

    realtime.emitBranch(branchId, 'printer:changed', { type: 'UPDATED', printerId: id });
    return { printer };
  });

  app.delete('/printers/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db.prepare('SELECT id FROM printers WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!existing) throw new NotFoundError('Printer not found');

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('DELETE FROM printer_categories WHERE printer_id = ?').run(id);
      db.prepare('DELETE FROM printer_sections WHERE printer_id = ?').run(id);
      db.prepare('UPDATE dishes SET kot_printer_id = NULL WHERE kot_printer_id = ?').run(id);
      db.prepare('UPDATE printers SET deleted_at = ?, is_default_kot = 0, is_default_bill = 0, updated_at = ? WHERE id = ?').run(ts, ts, id);
    });

    realtime.emitBranch(branchId, 'printer:changed', { type: 'DELETED', printerId: id });
    return { ok: true, id };
  });

  app.post('/printers/:id/test', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const printer = db.prepare('SELECT * FROM printers WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | { id: string; name: string; connection_type: 'USB' | 'LAN'; ip_address: string | null; port: number | null }
      | undefined;
    if (!printer) throw new NotFoundError('Printer not found');

    if (printer.connection_type === 'LAN' && printer.ip_address) {
      const probe = await printingService.testTcpConnection(printer.ip_address, printer.port ?? 9100);
      const ts = nowIso();
      db.prepare('UPDATE printers SET status = ?, last_checked_at = ?, updated_at = ? WHERE id = ?').run(
        probe.ok ? 'ONLINE' : 'OFFLINE',
        ts,
        ts,
        id
      );
      if (!probe.ok) {
        return { ok: false, queued: false, error: probe.error ?? 'Printer unreachable' };
      }
    }

    const payload = [
      '================================',
      '        CAMPBEE RMS TEST        ',
      '================================',
      `Printer: ${printer.name}`,
      `Time: ${new Date().toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' })}`,
      'Status: Connection verified OK',
      '================================',
    ].join('\n');

    const jobId = printingService.enqueuePrintJob({
      branchId,
      printerId: id,
      jobType: 'TEST',
      payload,
      requestedBy: request.actor!.userId,
    });
    void printingService.processQueueTick();
    return { ok: true, queued: true, jobId };
  });

  app.get('/print-jobs', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        limit: z.coerce.number().int().min(1).max(200).default(60),
        status: z.string().optional(),
      })
      .parse(request.query);

    const jobs = db
      .prepare(
        `SELECT pj.*, p.name as printer_name, p.connection_type as printer_type
         FROM print_jobs pj
         LEFT JOIN printers p ON p.id = pj.printer_id
         WHERE pj.branch_id = ?
           AND (? IS NULL OR pj.status = ?)
         ORDER BY pj.created_at DESC
         LIMIT ?`
      )
      .all(branchId, query.status ?? null, query.status ?? null, query.limit);
    return { jobs };
  });

  app.post('/print-jobs/:id/retry', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z.object({ printerId: z.string().uuid().optional() }).parse(request.body ?? {});

    const job = db.prepare('SELECT * FROM print_jobs WHERE id = ? AND branch_id = ?').get(id, branchId) as
      | { id: string; status: string; printer_id: string | null; job_type: string; ref_id: string | null }
      | undefined;
    if (!job) throw new NotFoundError('Print job not found');
    if (job.status === 'PRINTING') throw new ConflictError('Job is currently printing');

    let targetPrinterId = body.printerId ?? job.printer_id;
    if (!targetPrinterId) {
      if (job.job_type === 'KOT') {
        targetPrinterId = printingService.resolveKotPrinterId(branchId, null, '', null);
      } else {
        targetPrinterId = printingService.resolveBillPrinterId(branchId, null);
      }
    }

    const ts = nowIso();
    db.prepare(
      "UPDATE print_jobs SET printer_id = ?, status = 'QUEUED', attempts = 0, next_attempt_at = NULL, last_error = NULL, updated_at = ? WHERE id = ?"
    ).run(targetPrinterId, ts, id);

    void printingService.processQueueTick();
    return { ok: true, id, printerId: targetPrinterId };
  });

  app.post('/print-jobs/:id/cancel', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const job = db.prepare('SELECT id, status FROM print_jobs WHERE id = ? AND branch_id = ?').get(id, branchId) as
      | { id: string; status: string }
      | undefined;
    if (!job) throw new NotFoundError('Print job not found');
    if (job.status === 'PRINTED') throw new ConflictError('Cannot cancel an already printed job');

    db.prepare("UPDATE print_jobs SET status = 'CANCELLED', updated_at = ? WHERE id = ?").run(nowIso(), id);
    return { ok: true, id };
  });
}
