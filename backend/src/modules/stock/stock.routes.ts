import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, NotFoundError } from '../../common/errors.js';
import { recordAudit } from '../../common/audit.js';
import { nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';
import { formatQty, roundQty, type StockType } from './stock.service.js';

const AdjustSchema = z.object({
  branchId: z.string().uuid().optional(),
  action: z.enum(['ADD', 'REDUCE', 'SET']),
  quantity: z.coerce.number().finite().min(0),
  reason: z.string().trim().max(250).optional().nullable(),
});

export function registerStockRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);
  const deskGuard = [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')];

  function loadRawItem(id: string, branchId: string) {
    return db
      .prepare(
        `SELECT r.*, u_upd.full_name as updated_by_name, u_crt.full_name as created_by_name
         FROM raw_stock_items r
         LEFT JOIN users u_upd ON u_upd.id = r.updated_by
         LEFT JOIN users u_crt ON u_crt.id = r.created_by
         WHERE r.id = ? AND r.branch_id = ? AND r.deleted_at IS NULL`
      )
      .get(id, branchId) as Record<string, unknown> | undefined;
  }

  function loadCookedItem(id: string, branchId: string) {
    return db
      .prepare(
        `SELECT c.*, d.name as dish_name, dp.name as portion_name,
                u_upd.full_name as updated_by_name, u_crt.full_name as created_by_name
         FROM cooked_stock_items c
         LEFT JOIN dishes d ON d.id = c.dish_id
         LEFT JOIN dish_portions dp ON dp.id = c.dish_portion_id
         LEFT JOIN users u_upd ON u_upd.id = c.updated_by
         LEFT JOIN users u_crt ON u_crt.id = c.created_by
         WHERE c.id = ? AND c.branch_id = ? AND c.deleted_at IS NULL`
      )
      .get(id, branchId) as Record<string, unknown> | undefined;
  }

  function insertMovement(params: {
    branchId: string;
    stockType: StockType;
    itemId: string;
    itemName: string;
    unit: string;
    movementType: 'INITIAL' | 'ADD' | 'REDUCE' | 'SET';
    delta: number;
    previousQuantity: number;
    newQuantity: number;
    reason?: string | null;
    userId: string;
    userName: string;
    createdAt: string;
  }) {
    db.prepare(
      `INSERT INTO stock_movements
        (id, branch_id, stock_type, item_id, item_name, unit, movement_type, delta, previous_quantity, new_quantity,
         reason, performed_by, performed_by_name, created_at, sync_version)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
    ).run(
      randomUUID(),
      params.branchId,
      params.stockType,
      params.itemId,
      params.itemName,
      params.unit,
      params.movementType,
      roundQty(params.delta),
      roundQty(params.previousQuantity),
      roundQty(params.newQuantity),
      params.reason ?? null,
      params.userId,
      params.userName,
      params.createdAt
    );
  }

  function validateDishMapping(
    branchId: string,
    dishId: string | null | undefined,
    dishPortionId: string | null | undefined
  ): { dishId: string | null; dishPortionId: string | null } {
    if (!dishId && !dishPortionId) {
      return { dishId: null, dishPortionId: null };
    }

    let resolvedDishId = dishId ?? null;
    let resolvedPortionId = dishPortionId ?? null;

    if (resolvedPortionId) {
      const portion = db
        .prepare(
          `SELECT dp.id, dp.dish_id
           FROM dish_portions dp
           JOIN dishes d ON d.id = dp.dish_id
           WHERE dp.id = ? AND d.branch_id = ? AND dp.deleted_at IS NULL AND d.deleted_at IS NULL`
        )
        .get(resolvedPortionId, branchId) as { id: string; dish_id: string } | undefined;
      if (!portion) {
        throw new BadRequestError('Selected dish portion was not found in this branch');
      }
      if (resolvedDishId && resolvedDishId !== portion.dish_id) {
        throw new BadRequestError('Selected portion does not belong to the selected dish');
      }
      resolvedDishId = portion.dish_id;
    } else if (resolvedDishId) {
      const dish = db
        .prepare('SELECT id FROM dishes WHERE id = ? AND branch_id = ? AND deleted_at IS NULL')
        .get(resolvedDishId, branchId) as { id: string } | undefined;
      if (!dish) {
        throw new BadRequestError('Selected menu dish was not found in this branch');
      }
    }

    return { dishId: resolvedDishId, dishPortionId: resolvedPortionId };
  }

  function assertNoDuplicateCookedMapping(
    branchId: string,
    dishId: string | null,
    dishPortionId: string | null,
    excludeId?: string
  ): void {
    if (!dishId && !dishPortionId) return;

    if (dishPortionId) {
      const existingPortion = db
        .prepare(
          `SELECT id, name FROM cooked_stock_items
           WHERE branch_id = ? AND dish_portion_id = ? AND deleted_at IS NULL
             AND (? IS NULL OR id != ?)`
        )
        .get(branchId, dishPortionId, excludeId ?? null, excludeId ?? null) as
        | { id: string; name: string }
        | undefined;
      if (existingPortion) {
        throw new ConflictError(`This menu portion is already mapped to "${existingPortion.name}"`);
      }
    } else if (dishId) {
      const existingDish = db
        .prepare(
          `SELECT id, name FROM cooked_stock_items
           WHERE branch_id = ? AND dish_id = ? AND dish_portion_id IS NULL AND deleted_at IS NULL
             AND (? IS NULL OR id != ?)`
        )
        .get(branchId, dishId, excludeId ?? null, excludeId ?? null) as
        | { id: string; name: string }
        | undefined;
      if (existingDish) {
        throw new ConflictError(`This menu item is already mapped to "${existingDish.name}"`);
      }
    }
  }

  // --- RAW STOCK ---

  app.get('/stock/raw', { preHandler: deskGuard }, async (request) => {
    const query = z
      .object({
        branchId: z.string().uuid().optional(),
        search: z.string().optional(),
      })
      .parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);
    const searchLike = query.search?.trim() ? `%${query.search.trim()}%` : null;

    const items = db
      .prepare(
        `SELECT r.*, u_upd.full_name as updated_by_name, u_crt.full_name as created_by_name
         FROM raw_stock_items r
         LEFT JOIN users u_upd ON u_upd.id = r.updated_by
         LEFT JOIN users u_crt ON u_crt.id = r.created_by
         WHERE r.branch_id = ? AND r.deleted_at IS NULL
           AND (? IS NULL OR r.name LIKE ? OR r.unit LIKE ?)
         ORDER BY lower(r.name) ASC`
      )
      .all(branchId, searchLike, searchLike, searchLike);

    return { branchId, items };
  });

  app.post('/stock/raw', { preHandler: deskGuard }, async (request, reply) => {
    const body = z
      .object({
        branchId: z.string().uuid().optional(),
        name: z.string().trim().min(1).max(120),
        unit: z.string().trim().min(1).max(40),
        quantity: z.coerce.number().finite().min(0).default(0),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const ts = nowIso();
    const qty = roundQty(body.quantity);

    const item = withTransaction(db, () => {
      const dup = db
        .prepare('SELECT id FROM raw_stock_items WHERE branch_id = ? AND lower(name) = lower(?) AND deleted_at IS NULL')
        .get(branchId, body.name);
      if (dup) {
        throw new ConflictError(`Raw stock item "${body.name}" already exists in this branch`);
      }

      const id = randomUUID();
      db.prepare(
        `INSERT INTO raw_stock_items
          (id, branch_id, name, unit, quantity, notes, created_by, updated_by, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(id, branchId, body.name, body.unit, qty, body.notes ?? null, request.actor!.userId, request.actor!.userId, ts, ts);

      insertMovement({
        branchId,
        stockType: 'RAW',
        itemId: id,
        itemName: body.name,
        unit: body.unit,
        movementType: 'INITIAL',
        delta: qty,
        previousQuantity: 0,
        newQuantity: qty,
        reason: body.notes ?? 'Initial raw stock entry',
        userId: request.actor!.userId,
        userName: request.actor!.fullName,
        createdAt: ts,
      });

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'RAW_STOCK_CREATED',
        entityType: 'raw_stock_items',
        entityId: id,
        after: { name: body.name, unit: body.unit, quantity: qty },
        ipAddress: request.ip,
      });

      return loadRawItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'RAW' });
    return reply.status(201).send({ item });
  });

  app.patch('/stock/raw/:id', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        branchId: z.string().uuid().optional(),
        name: z.string().trim().min(1).max(120).optional(),
        unit: z.string().trim().min(1).max(40).optional(),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const ts = nowIso();

    const item = withTransaction(db, () => {
      const existing = loadRawItem(id, branchId);
      if (!existing) throw new NotFoundError('Raw stock item not found');

      const nextName = body.name ?? (existing.name as string);
      const nextUnit = body.unit ?? (existing.unit as string);
      const nextNotes = body.notes !== undefined ? body.notes : (existing.notes as string | null);

      if (nextName.toLowerCase() !== (existing.name as string).toLowerCase()) {
        const dup = db
          .prepare(
            'SELECT id FROM raw_stock_items WHERE branch_id = ? AND lower(name) = lower(?) AND id != ? AND deleted_at IS NULL'
          )
          .get(branchId, nextName, id);
        if (dup) throw new ConflictError(`Raw stock item "${nextName}" already exists in this branch`);
      }

      db.prepare(
        `UPDATE raw_stock_items
         SET name = ?, unit = ?, notes = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ? AND branch_id = ?`
      ).run(nextName, nextUnit, nextNotes, request.actor!.userId, ts, id, branchId);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'RAW_STOCK_UPDATED',
        entityType: 'raw_stock_items',
        entityId: id,
        before: { name: existing.name, unit: existing.unit, notes: existing.notes },
        after: { name: nextName, unit: nextUnit, notes: nextNotes },
        ipAddress: request.ip,
      });

      return loadRawItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'RAW' });
    return { item };
  });

  app.post('/stock/raw/:id/adjust', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = AdjustSchema.parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const qty = roundQty(body.quantity);

    if ((body.action === 'ADD' || body.action === 'REDUCE') && qty <= 0) {
      throw new BadRequestError('Adjustment quantity must be greater than 0');
    }

    const ts = nowIso();
    const item = withTransaction(db, () => {
      const existing = loadRawItem(id, branchId);
      if (!existing) throw new NotFoundError('Raw stock item not found');

      const prevQty = roundQty(existing.quantity as number);
      let newQty: number;
      if (body.action === 'ADD') {
        newQty = roundQty(prevQty + qty);
      } else if (body.action === 'REDUCE') {
        if (prevQty - qty < -1e-9) {
          throw new BadRequestError(
            `Insufficient raw stock for ${existing.name as string}: available ${formatQty(prevQty)} ${existing.unit as string}, cannot reduce by ${formatQty(qty)} ${existing.unit as string}.`
          );
        }
        newQty = Math.max(0, roundQty(prevQty - qty));
      } else {
        newQty = qty;
      }

      const delta = roundQty(newQty - prevQty);
      db.prepare(
        `UPDATE raw_stock_items
         SET quantity = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ? AND branch_id = ?`
      ).run(newQty, request.actor!.userId, ts, id, branchId);

      const defaultReason =
        body.action === 'ADD'
          ? 'Manual stock addition'
          : body.action === 'REDUCE'
            ? 'Manual stock reduction'
            : 'Manual quantity override';

      insertMovement({
        branchId,
        stockType: 'RAW',
        itemId: id,
        itemName: existing.name as string,
        unit: existing.unit as string,
        movementType: body.action,
        delta,
        previousQuantity: prevQty,
        newQuantity: newQty,
        reason: body.reason || defaultReason,
        userId: request.actor!.userId,
        userName: request.actor!.fullName,
        createdAt: ts,
      });

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: `RAW_STOCK_${body.action}`,
        entityType: 'raw_stock_items',
        entityId: id,
        before: { quantity: prevQty },
        after: { quantity: newQty, delta },
        reason: body.reason ?? defaultReason,
        ipAddress: request.ip,
      });

      return loadRawItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'RAW' });
    return { item };
  });

  app.delete('/stock/raw/:id', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const query = z.object({ branchId: z.string().uuid().optional() }).parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);
    const ts = nowIso();

    withTransaction(db, () => {
      const existing = loadRawItem(id, branchId);
      if (!existing) throw new NotFoundError('Raw stock item not found');
      db.prepare(
        'UPDATE raw_stock_items SET deleted_at = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ? AND branch_id = ?'
      ).run(ts, request.actor!.userId, ts, id, branchId);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'RAW_STOCK_DELETED',
        entityType: 'raw_stock_items',
        entityId: id,
        before: { name: existing.name, quantity: existing.quantity, unit: existing.unit },
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'RAW' });
    return { ok: true, id };
  });

  // --- COOKED STOCK ---

  app.get('/stock/cooked', { preHandler: deskGuard }, async (request) => {
    const query = z
      .object({
        branchId: z.string().uuid().optional(),
        search: z.string().optional(),
      })
      .parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);
    const searchLike = query.search?.trim() ? `%${query.search.trim()}%` : null;

    const items = db
      .prepare(
        `SELECT c.*, d.name as dish_name, dp.name as portion_name,
                u_upd.full_name as updated_by_name, u_crt.full_name as created_by_name
         FROM cooked_stock_items c
         LEFT JOIN dishes d ON d.id = c.dish_id
         LEFT JOIN dish_portions dp ON dp.id = c.dish_portion_id
         LEFT JOIN users u_upd ON u_upd.id = c.updated_by
         LEFT JOIN users u_crt ON u_crt.id = c.created_by
         WHERE c.branch_id = ? AND c.deleted_at IS NULL
           AND (? IS NULL OR c.name LIKE ? OR COALESCE(d.name, '') LIKE ? OR c.unit LIKE ?)
         ORDER BY lower(c.name) ASC`
      )
      .all(branchId, searchLike, searchLike, searchLike, searchLike);

    return { branchId, items };
  });

  app.post('/stock/cooked', { preHandler: deskGuard }, async (request, reply) => {
    const body = z
      .object({
        branchId: z.string().uuid().optional(),
        name: z.string().trim().min(1).max(120),
        unit: z.string().trim().min(1).max(40).default('portions'),
        quantity: z.coerce.number().finite().min(0).default(0),
        dishId: z.string().uuid().optional().nullable(),
        dishPortionId: z.string().uuid().optional().nullable(),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const ts = nowIso();
    const qty = roundQty(body.quantity);

    const item = withTransaction(db, () => {
      const dup = db
        .prepare('SELECT id FROM cooked_stock_items WHERE branch_id = ? AND lower(name) = lower(?) AND deleted_at IS NULL')
        .get(branchId, body.name);
      if (dup) {
        throw new ConflictError(`Cooked stock item "${body.name}" already exists in this branch`);
      }

      const mapping = validateDishMapping(branchId, body.dishId, body.dishPortionId);
      assertNoDuplicateCookedMapping(branchId, mapping.dishId, mapping.dishPortionId);

      const id = randomUUID();
      db.prepare(
        `INSERT INTO cooked_stock_items
          (id, branch_id, dish_id, dish_portion_id, name, unit, quantity, notes, created_by, updated_by, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(
        id,
        branchId,
        mapping.dishId,
        mapping.dishPortionId,
        body.name,
        body.unit,
        qty,
        body.notes ?? null,
        request.actor!.userId,
        request.actor!.userId,
        ts,
        ts
      );

      insertMovement({
        branchId,
        stockType: 'COOKED',
        itemId: id,
        itemName: body.name,
        unit: body.unit,
        movementType: 'INITIAL',
        delta: qty,
        previousQuantity: 0,
        newQuantity: qty,
        reason: body.notes ?? 'Initial cooked stock entry',
        userId: request.actor!.userId,
        userName: request.actor!.fullName,
        createdAt: ts,
      });

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'COOKED_STOCK_CREATED',
        entityType: 'cooked_stock_items',
        entityId: id,
        after: { name: body.name, unit: body.unit, quantity: qty, ...mapping },
        ipAddress: request.ip,
      });

      return loadCookedItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'COOKED' });
    return reply.status(201).send({ item });
  });

  app.patch('/stock/cooked/:id', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        branchId: z.string().uuid().optional(),
        name: z.string().trim().min(1).max(120).optional(),
        unit: z.string().trim().min(1).max(40).optional(),
        dishId: z.string().uuid().optional().nullable(),
        dishPortionId: z.string().uuid().optional().nullable(),
        notes: z.string().trim().max(300).optional().nullable(),
      })
      .parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const ts = nowIso();

    const item = withTransaction(db, () => {
      const existing = loadCookedItem(id, branchId);
      if (!existing) throw new NotFoundError('Cooked stock item not found');

      const nextName = body.name ?? (existing.name as string);
      const nextUnit = body.unit ?? (existing.unit as string);
      const nextNotes = body.notes !== undefined ? body.notes : (existing.notes as string | null);

      if (nextName.toLowerCase() !== (existing.name as string).toLowerCase()) {
        const dup = db
          .prepare(
            'SELECT id FROM cooked_stock_items WHERE branch_id = ? AND lower(name) = lower(?) AND id != ? AND deleted_at IS NULL'
          )
          .get(branchId, nextName, id);
        if (dup) throw new ConflictError(`Cooked stock item "${nextName}" already exists in this branch`);
      }

      const rawDishId = body.dishId !== undefined ? body.dishId : (existing.dish_id as string | null);
      const rawPortionId =
        body.dishPortionId !== undefined ? body.dishPortionId : (existing.dish_portion_id as string | null);
      const mapping = validateDishMapping(branchId, rawDishId, rawPortionId);
      assertNoDuplicateCookedMapping(branchId, mapping.dishId, mapping.dishPortionId, id);

      db.prepare(
        `UPDATE cooked_stock_items
         SET name = ?, unit = ?, dish_id = ?, dish_portion_id = ?, notes = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ? AND branch_id = ?`
      ).run(nextName, nextUnit, mapping.dishId, mapping.dishPortionId, nextNotes, request.actor!.userId, ts, id, branchId);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'COOKED_STOCK_UPDATED',
        entityType: 'cooked_stock_items',
        entityId: id,
        before: { name: existing.name, unit: existing.unit, dishId: existing.dish_id, dishPortionId: existing.dish_portion_id },
        after: { name: nextName, unit: nextUnit, ...mapping },
        ipAddress: request.ip,
      });

      return loadCookedItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'COOKED' });
    return { item };
  });

  app.post('/stock/cooked/:id/adjust', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = AdjustSchema.parse(request.body);
    const branchId = resolveBranchId(db, request.actor, body.branchId);
    const qty = roundQty(body.quantity);

    if ((body.action === 'ADD' || body.action === 'REDUCE') && qty <= 0) {
      throw new BadRequestError('Adjustment quantity must be greater than 0');
    }

    const ts = nowIso();
    const item = withTransaction(db, () => {
      const existing = loadCookedItem(id, branchId);
      if (!existing) throw new NotFoundError('Cooked stock item not found');

      const prevQty = roundQty(existing.quantity as number);
      let newQty: number;
      if (body.action === 'ADD') {
        newQty = roundQty(prevQty + qty);
      } else if (body.action === 'REDUCE') {
        if (prevQty - qty < -1e-9) {
          throw new BadRequestError(
            `Insufficient cooked stock for ${existing.name as string}: available ${formatQty(prevQty)} ${existing.unit as string}, cannot reduce by ${formatQty(qty)} ${existing.unit as string}.`
          );
        }
        newQty = Math.max(0, roundQty(prevQty - qty));
      } else {
        newQty = qty;
      }

      const delta = roundQty(newQty - prevQty);
      db.prepare(
        `UPDATE cooked_stock_items
         SET quantity = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ? AND branch_id = ?`
      ).run(newQty, request.actor!.userId, ts, id, branchId);

      const defaultReason =
        body.action === 'ADD'
          ? 'Prepared batch added'
          : body.action === 'REDUCE'
            ? 'Manual stock reduction'
            : 'Manual quantity override';

      insertMovement({
        branchId,
        stockType: 'COOKED',
        itemId: id,
        itemName: existing.name as string,
        unit: existing.unit as string,
        movementType: body.action,
        delta,
        previousQuantity: prevQty,
        newQuantity: newQty,
        reason: body.reason || defaultReason,
        userId: request.actor!.userId,
        userName: request.actor!.fullName,
        createdAt: ts,
      });

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: `COOKED_STOCK_${body.action}`,
        entityType: 'cooked_stock_items',
        entityId: id,
        before: { quantity: prevQty },
        after: { quantity: newQty, delta },
        reason: body.reason ?? defaultReason,
        ipAddress: request.ip,
      });

      return loadCookedItem(id, branchId);
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'COOKED' });
    return { item };
  });

  app.delete('/stock/cooked/:id', { preHandler: deskGuard }, async (request) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const query = z.object({ branchId: z.string().uuid().optional() }).parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);
    const ts = nowIso();

    withTransaction(db, () => {
      const existing = loadCookedItem(id, branchId);
      if (!existing) throw new NotFoundError('Cooked stock item not found');
      db.prepare(
        'UPDATE cooked_stock_items SET deleted_at = ?, updated_by = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ? AND branch_id = ?'
      ).run(ts, request.actor!.userId, ts, id, branchId);

      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'COOKED_STOCK_DELETED',
        entityType: 'cooked_stock_items',
        entityId: id,
        before: { name: existing.name, quantity: existing.quantity, unit: existing.unit },
        ipAddress: request.ip,
      });
    });

    realtime.emitBranch(branchId, 'inventory:changed', { branchId, stockType: 'COOKED' });
    return { ok: true, id };
  });

  // --- MOVEMENT HISTORY & MENU MAPPING OPTIONS ---

  app.get('/stock/movements', { preHandler: deskGuard }, async (request) => {
    const query = z
      .object({
        branchId: z.string().uuid().optional(),
        stockType: z.enum(['RAW', 'COOKED']).optional(),
        itemId: z.string().uuid().optional(),
        movementType: z.enum(['INITIAL', 'ADD', 'REDUCE', 'SET', 'SALE_DEDUCTION']).optional(),
        limit: z.coerce.number().int().min(1).max(500).default(200),
      })
      .parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);

    const movements = db
      .prepare(
        `SELECT m.*
         FROM stock_movements m
         WHERE m.branch_id = ?
           AND (? IS NULL OR m.stock_type = ?)
           AND (? IS NULL OR m.item_id = ?)
           AND (? IS NULL OR m.movement_type = ?)
         ORDER BY m.created_at DESC
         LIMIT ?`
      )
      .all(
        branchId,
        query.stockType ?? null,
        query.stockType ?? null,
        query.itemId ?? null,
        query.itemId ?? null,
        query.movementType ?? null,
        query.movementType ?? null,
        query.limit
      );

    return { branchId, movements };
  });

  app.get('/stock/menu-options', { preHandler: deskGuard }, async (request) => {
    const query = z.object({ branchId: z.string().uuid().optional() }).parse(request.query);
    const branchId = resolveBranchId(db, request.actor, query.branchId);

    const dishes = db
      .prepare(
        `SELECT d.id, d.name, c.name as category_name
         FROM dishes d
         JOIN categories c ON c.id = d.category_id
         WHERE d.branch_id = ? AND d.deleted_at IS NULL AND c.deleted_at IS NULL
         ORDER BY c.display_order ASC, d.display_order ASC, lower(d.name) ASC`
      )
      .all(branchId) as Array<{ id: string; name: string; category_name: string }>;

    const portions = db
      .prepare(
        `SELECT dp.id, dp.dish_id, dp.name, dp.price
         FROM dish_portions dp
         JOIN dishes d ON d.id = dp.dish_id
         WHERE d.branch_id = ? AND d.deleted_at IS NULL AND dp.deleted_at IS NULL
         ORDER BY dp.display_order ASC, lower(dp.name) ASC`
      )
      .all(branchId) as Array<{ id: string; dish_id: string; name: string; price: number }>;

    const mappings = db
      .prepare(
        'SELECT id, name, dish_id, dish_portion_id FROM cooked_stock_items WHERE branch_id = ? AND deleted_at IS NULL AND (dish_id IS NOT NULL OR dish_portion_id IS NOT NULL)'
      )
      .all(branchId) as Array<{ id: string; name: string; dish_id: string | null; dish_portion_id: string | null }>;

    const portionsByDish = new Map<string, Array<Record<string, unknown>>>();
    for (const p of portions) {
      const list = portionsByDish.get(p.dish_id) ?? [];
      list.push(p);
      portionsByDish.set(p.dish_id, list);
    }

    return {
      branchId,
      dishes: dishes.map((d) => ({
        ...d,
        portions: portionsByDish.get(d.id) ?? [],
      })),
      mappings,
    };
  });
}
