import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { AppConfig } from '../../config/env.js';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { BadRequestError, ConflictError, NotFoundError } from '../../common/errors.js';
import { enqueueSync, recordAudit } from '../../common/audit.js';
import { rupeesToPaise } from '../../common/money.js';
import { nowIso } from '../../common/time.js';
import { createAuthMiddleware, resolveBranchId } from '../../middleware/auth.js';
import type { RealtimeHub } from '../../realtime/socket.js';

const PortionInputSchema = z.object({
  name: z.string().trim().min(1).max(60),
  price: z.coerce.number().int().min(0), // paise
  isDefault: z.boolean().default(false),
  isAvailable: z.boolean().default(true),
  displayOrder: z.coerce.number().int().min(0).optional(),
});

interface ParsedCsvRow {
  rowNumber: number;
  categoryName: string;
  dishName: string;
  description: string | null;
  portionName: string;
  pricePaise: number;
  taxRate: number;
  core: number | null;
  isAvailable: boolean;
}

function parseCsvLines(csvText: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let inQuotes = false;

  for (let i = 0; i < csvText.length; i++) {
    const ch = csvText[i];
    if (inQuotes) {
      if (ch === '"' && csvText[i + 1] === '"') {
        cell += '"';
        i++;
      } else if (ch === '"') {
        inQuotes = false;
      } else {
        cell += ch;
      }
    } else if (ch === '"') {
      inQuotes = true;
    } else if (ch === ',') {
      row.push(cell.trim());
      cell = '';
    } else if (ch === '\r' && csvText[i + 1] === '\n') {
      row.push(cell.trim());
      if (row.some((c) => c !== '')) rows.push(row);
      row = [];
      cell = '';
      i++;
    } else if (ch === '\n' || ch === '\r') {
      row.push(cell.trim());
      if (row.some((c) => c !== '')) rows.push(row);
      row = [];
      cell = '';
    } else {
      cell += ch;
    }
  }
  if (cell.length > 0 || row.length > 0) {
    row.push(cell.trim());
    if (row.some((c) => c !== '')) rows.push(row);
  }
  return rows;
}

function validateMenuCsv(csvText: string): {
  validRows: ParsedCsvRow[];
  errors: Array<{ rowNumber: number; message: string }>;
} {
  const rawRows = parseCsvLines(csvText);
  if (rawRows.length < 2) {
    return { validRows: [], errors: [{ rowNumber: 1, message: 'CSV must include header row and at least one data row' }] };
  }

  const headers = rawRows[0].map((h) => h.toLowerCase().replace(/[^a-z0-9]/g, ''));
  const col = (names: string[]) => headers.findIndex((h) => names.includes(h));

  const idxCat = col(['category', 'categoryname']);
  const idxDish = col(['dish', 'dishname', 'name', 'item']);
  const idxDesc = col(['description', 'desc']);
  const idxPortion = col(['portion', 'portionname', 'variant']);
  const idxPrice = col(['price', 'priceinr', 'rate']);
  const idxTax = col(['tax', 'taxrate', 'gst']);
  const idxCore = col(['core', 'baseqty']);
  const idxAvail = col(['available', 'isavailable', 'instock']);

  if (idxCat === -1 || idxDish === -1 || idxPrice === -1) {
    return {
      validRows: [],
      errors: [{ rowNumber: 1, message: 'Required headers: category, dish, price (optional: portion, tax_rate, core, description, available)' }],
    };
  }

  const validRows: ParsedCsvRow[] = [];
  const errors: Array<{ rowNumber: number; message: string }> = [];

  for (let i = 1; i < rawRows.length; i++) {
    const r = rawRows[i];
    const rowNumber = i + 1;
    const categoryName = r[idxCat]?.trim() ?? '';
    const dishName = r[idxDish]?.trim() ?? '';
    const priceStr = (r[idxPrice] ?? '').replace(/[₹,\s]/g, '');
    const portionName = (idxPortion !== -1 ? r[idxPortion]?.trim() : '') || 'Regular';
    const taxStr = idxTax !== -1 ? r[idxTax]?.trim() : '';
    const coreStr = idxCore !== -1 ? r[idxCore]?.trim() : '';
    const availStr = idxAvail !== -1 ? r[idxAvail]?.trim().toLowerCase() : 'true';
    const description = idxDesc !== -1 && r[idxDesc] ? r[idxDesc].trim() : null;

    if (!categoryName) {
      errors.push({ rowNumber, message: 'Missing category name' });
      continue;
    }
    if (!dishName) {
      errors.push({ rowNumber, message: 'Missing dish name' });
      continue;
    }
    const priceNum = Number(priceStr);
    if (!priceStr || Number.isNaN(priceNum) || priceNum < 0) {
      errors.push({ rowNumber, message: `Invalid price "${r[idxPrice] ?? ''}"` });
      continue;
    }
    const taxRate = taxStr ? Number(taxStr) : 5.0;
    if (Number.isNaN(taxRate) || taxRate < 0 || taxRate > 50) {
      errors.push({ rowNumber, message: `Invalid tax_rate "${taxStr}"` });
      continue;
    }
    const core = coreStr ? Number(coreStr) : null;
    if (core !== null && (Number.isNaN(core) || core < 0)) {
      errors.push({ rowNumber, message: `Invalid core "${coreStr}"` });
      continue;
    }

    validRows.push({
      rowNumber,
      categoryName,
      dishName,
      description,
      portionName,
      pricePaise: rupeesToPaise(priceNum),
      taxRate,
      core,
      isAvailable: !['false', '0', 'no', 'n'].includes(availStr),
    });
  }

  return { validRows, errors };
}

export function registerMenuRoutes(
  app: FastifyInstance,
  db: SqliteDb,
  config: AppConfig,
  realtime: RealtimeHub
): void {
  const { requireAuth, requireRole } = createAuthMiddleware(db, config);

  function bumpMenuVersion(branchId: string, ts: string): void {
    db.prepare('UPDATE branches SET menu_version = menu_version + 1, updated_at = ? WHERE id = ?').run(ts, branchId);
  }

  // --- CATEGORIES ---
  app.get('/categories', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const categories = db
      .prepare(
        `SELECT c.*,
                (SELECT COUNT(*) FROM dishes d WHERE d.category_id = c.id AND d.deleted_at IS NULL) as dish_count
         FROM categories c
         WHERE c.branch_id = ? AND c.deleted_at IS NULL
         ORDER BY c.display_order ASC, c.created_at ASC`
      )
      .all(branchId);
    return { categories };
  });

  app.post('/categories', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        name: z.string().trim().min(1).max(60),
        isActive: z.boolean().default(true),
      })
      .parse(request.body);

    const dup = db
      .prepare('SELECT id FROM categories WHERE branch_id = ? AND LOWER(name) = LOWER(?) AND deleted_at IS NULL')
      .get(branchId, body.name);
    if (dup) throw new ConflictError(`Category "${body.name}" already exists`);

    const maxOrder = (
      db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM categories WHERE branch_id = ? AND deleted_at IS NULL').get(branchId) as { m: number }
    ).m;
    const id = randomUUID();
    const ts = nowIso();

    const category = withTransaction(db, () => {
      db.prepare(
        'INSERT INTO categories (id, branch_id, name, display_order, is_active, created_at, updated_at, sync_version) VALUES (?, ?, ?, ?, ?, ?, ?, 1)'
      ).run(id, branchId, body.name, maxOrder + 1, body.isActive ? 1 : 0, ts, ts);
      bumpMenuVersion(branchId, ts);
      const row = db.prepare('SELECT * FROM categories WHERE id = ?').get(id);
      enqueueSync(db, 'categories', id, 'INSERT', row);
      return row;
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'CATEGORY_CREATED', categoryId: id });
    return reply.status(201).send({ category });
  });

  app.patch('/categories/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        name: z.string().trim().min(1).max(60).optional(),
        isActive: z.boolean().optional(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM categories WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Category not found');

    if (body.name) {
      const dup = db
        .prepare('SELECT id FROM categories WHERE branch_id = ? AND LOWER(name) = LOWER(?) AND id != ? AND deleted_at IS NULL')
        .get(branchId, body.name, id);
      if (dup) throw new ConflictError(`Category "${body.name}" already exists`);
    }

    const ts = nowIso();
    const category = withTransaction(db, () => {
      db.prepare(
        'UPDATE categories SET name = ?, is_active = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?'
      ).run(body.name ?? existing.name, body.isActive !== undefined ? (body.isActive ? 1 : 0) : existing.is_active, ts, id);
      bumpMenuVersion(branchId, ts);
      const row = db.prepare('SELECT * FROM categories WHERE id = ?').get(id);
      enqueueSync(db, 'categories', id, 'UPDATE', row);
      return row;
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'CATEGORY_UPDATED', categoryId: id });
    return { category };
  });

  app.delete('/categories/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db.prepare('SELECT id FROM categories WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!existing) throw new NotFoundError('Category not found');

    const activeDishes = (
      db.prepare('SELECT COUNT(*) as cnt FROM dishes WHERE category_id = ? AND deleted_at IS NULL').get(id) as { cnt: number }
    ).cnt;
    if (activeDishes > 0) {
      throw new ConflictError('Move or archive dishes in this category before deleting it');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE categories SET deleted_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(ts, ts, id);
      bumpMenuVersion(branchId, ts);
      enqueueSync(db, 'categories', id, 'DELETE', { id });
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'CATEGORY_DELETED', categoryId: id });
    return { ok: true, id };
  });

  // --- DISHES & PORTIONS ---
  function loadDishWithPortions(dishId: string, branchId: string) {
    const dish = db
      .prepare(
        `SELECT d.*, c.name as category_name
         FROM dishes d
         JOIN categories c ON c.id = d.category_id
         WHERE d.id = ? AND d.branch_id = ? AND d.deleted_at IS NULL`
      )
      .get(dishId, branchId) as Record<string, unknown> | undefined;
    if (!dish) throw new NotFoundError('Dish not found');
    const portions = db
      .prepare('SELECT * FROM dish_portions WHERE dish_id = ? AND deleted_at IS NULL ORDER BY display_order ASC, created_at ASC')
      .all(dishId);
    return { ...dish, portions };
  }

  app.get('/dishes', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const query = z
      .object({
        categoryId: z.string().uuid().optional(),
        search: z.string().optional(),
        onlyAvailable: z.enum(['true', 'false']).optional(),
      })
      .parse(request.query);

    const searchLike = query.search?.trim() ? `%${query.search.trim()}%` : null;
    const onlyAvail = query.onlyAvailable === 'true' ? 1 : null;

    const dishes = db
      .prepare(
        `SELECT d.*, c.name as category_name, c.display_order as category_order
         FROM dishes d
         JOIN categories c ON c.id = d.category_id
         WHERE d.branch_id = ? AND d.deleted_at IS NULL AND c.deleted_at IS NULL
           AND (? IS NULL OR d.category_id = ?)
           AND (? IS NULL OR d.name LIKE ? OR COALESCE(d.description, '') LIKE ?)
           AND (? IS NULL OR d.is_available = ?)
         ORDER BY c.display_order ASC, d.display_order ASC, d.name ASC`
      )
      .all(branchId, query.categoryId ?? null, query.categoryId ?? null, searchLike, searchLike, searchLike, onlyAvail, onlyAvail) as Array<
      Record<string, unknown>
    >;

    const portions = db
      .prepare(
        `SELECT dp.* FROM dish_portions dp
         JOIN dishes d ON d.id = dp.dish_id
         WHERE d.branch_id = ? AND d.deleted_at IS NULL AND dp.deleted_at IS NULL
         ORDER BY dp.display_order ASC, dp.created_at ASC`
      )
      .all(branchId) as Array<Record<string, unknown>>;

    const byDish = new Map<string, Array<Record<string, unknown>>>();
    for (const p of portions) {
      const list = byDish.get(p.dish_id as string) ?? [];
      list.push(p);
      byDish.set(p.dish_id as string, list);
    }

    return {
      dishes: dishes.map((d) => ({
        ...d,
        portions: byDish.get(d.id as string) ?? [],
      })),
    };
  });

  app.get('/dishes/:id', { preHandler: requireAuth }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    return { dish: loadDishWithPortions(id, branchId) };
  });

  app.post('/dishes', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        categoryId: z.string().uuid(),
        name: z.string().trim().min(1).max(120),
        description: z.string().trim().max(400).optional().nullable(),
        core: z.coerce.number().min(0).optional().nullable(),
        taxRate: z.coerce.number().min(0).max(50).optional(),
        kotPrinterId: z.string().uuid().optional().nullable(),
        isAvailable: z.boolean().default(true),
        portions: z.array(PortionInputSchema).min(1, 'At least one portion is required'),
      })
      .parse(request.body);

    const category = db.prepare('SELECT id FROM categories WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(body.categoryId, branchId);
    if (!category) throw new NotFoundError('Category not found');

    const settings = db.prepare('SELECT default_tax_rate FROM branch_settings WHERE branch_id = ?').get(branchId) as {
      default_tax_rate: number;
    };
    const dishId = randomUUID();
    const ts = nowIso();

    const dish = withTransaction(db, () => {
      const maxOrder = (
        db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM dishes WHERE category_id = ? AND deleted_at IS NULL').get(body.categoryId) as {
          m: number;
        }
      ).m;

      db.prepare(
        `INSERT INTO dishes
          (id, branch_id, category_id, name, description, core, tax_rate, kot_printer_id, is_available, source, display_order, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'MANUAL', ?, ?, ?, 1)`
      ).run(
        dishId,
        branchId,
        body.categoryId,
        body.name,
        body.description ?? null,
        body.core ?? null,
        body.taxRate ?? settings?.default_tax_rate ?? 5.0,
        body.kotPrinterId ?? null,
        body.isAvailable ? 1 : 0,
        maxOrder + 1,
        ts,
        ts
      );

      let hasDefault = body.portions.some((p) => p.isDefault);
      body.portions.forEach((p, idx) => {
        const isDef = p.isDefault || (!hasDefault && idx === 0);
        if (isDef) hasDefault = true;
        const pid = randomUUID();
        db.prepare(
          `INSERT INTO dish_portions
            (id, dish_id, name, price, is_default, display_order, is_available, created_at, updated_at, sync_version)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
        ).run(pid, dishId, p.name, p.price, isDef ? 1 : 0, p.displayOrder ?? idx, p.isAvailable ? 1 : 0, ts, ts);
      });

      bumpMenuVersion(branchId, ts);
      const full = loadDishWithPortions(dishId, branchId);
      enqueueSync(db, 'dishes', dishId, 'INSERT', full);
      return full;
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'DISH_CREATED', dishId });
    return reply.status(201).send({ dish });
  });

  app.patch('/dishes/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = z
      .object({
        categoryId: z.string().uuid().optional(),
        name: z.string().trim().min(1).max(120).optional(),
        description: z.string().trim().max(400).optional().nullable(),
        core: z.coerce.number().min(0).optional().nullable(),
        taxRate: z.coerce.number().min(0).max(50).optional(),
        kotPrinterId: z.string().uuid().optional().nullable(),
        isAvailable: z.boolean().optional(),
      })
      .parse(request.body);

    const existing = db.prepare('SELECT * FROM dishes WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId) as
      | Record<string, unknown>
      | undefined;
    if (!existing) throw new NotFoundError('Dish not found');

    const ts = nowIso();
    const dish = withTransaction(db, () => {
      db.prepare(
        `UPDATE dishes
         SET category_id = ?, name = ?, description = ?, core = ?, tax_rate = ?, kot_printer_id = ?, is_available = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        body.categoryId ?? existing.category_id,
        body.name ?? existing.name,
        body.description !== undefined ? body.description : existing.description,
        body.core !== undefined ? body.core : existing.core,
        body.taxRate ?? existing.tax_rate,
        body.kotPrinterId !== undefined ? body.kotPrinterId : existing.kot_printer_id,
        body.isAvailable !== undefined ? (body.isAvailable ? 1 : 0) : existing.is_available,
        ts,
        id
      );
      bumpMenuVersion(branchId, ts);
      const full = loadDishWithPortions(id, branchId);
      enqueueSync(db, 'dishes', id, 'UPDATE', full);
      return full;
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'DISH_UPDATED', dishId: id });
    return { dish };
  });

  app.patch('/dishes/:id/availability', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const { isAvailable } = z.object({ isAvailable: z.boolean() }).parse(request.body);
    const ts = nowIso();

    const existing = db.prepare('SELECT id FROM dishes WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!existing) throw new NotFoundError('Dish not found');

    withTransaction(db, () => {
      db.prepare('UPDATE dishes SET is_available = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(
        isAvailable ? 1 : 0,
        ts,
        id
      );
      bumpMenuVersion(branchId, ts);
    });

    realtime.emitBranch(branchId, 'stock:changed', { dishId: id, isAvailable });
    return { ok: true, dishId: id, isAvailable };
  });

  app.delete('/dishes/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db.prepare('SELECT id FROM dishes WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(id, branchId);
    if (!existing) throw new NotFoundError('Dish not found');

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE dish_portions SET deleted_at = ?, updated_at = ? WHERE dish_id = ? AND deleted_at IS NULL').run(ts, ts, id);
      db.prepare('UPDATE dishes SET deleted_at = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(ts, ts, id);
      bumpMenuVersion(branchId, ts);
      enqueueSync(db, 'dishes', id, 'DELETE', { id });
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'DISH_DELETED', dishId: id });
    return { ok: true, id };
  });

  app.post('/dishes/:id/portions', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request, reply) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id: dishId } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = PortionInputSchema.parse(request.body);

    const dish = db.prepare('SELECT id FROM dishes WHERE id = ? AND branch_id = ? AND deleted_at IS NULL').get(dishId, branchId);
    if (!dish) throw new NotFoundError('Dish not found');

    const pid = randomUUID();
    const ts = nowIso();
    const portion = withTransaction(db, () => {
      if (body.isDefault) {
        db.prepare('UPDATE dish_portions SET is_default = 0, updated_at = ? WHERE dish_id = ? AND deleted_at IS NULL').run(ts, dishId);
      }
      const maxOrder = (
        db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM dish_portions WHERE dish_id = ? AND deleted_at IS NULL').get(dishId) as {
          m: number;
        }
      ).m;
      db.prepare(
        `INSERT INTO dish_portions (id, dish_id, name, price, is_default, display_order, is_available, created_at, updated_at, sync_version)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)`
      ).run(pid, dishId, body.name, body.price, body.isDefault ? 1 : 0, body.displayOrder ?? maxOrder + 1, body.isAvailable ? 1 : 0, ts, ts);
      bumpMenuVersion(branchId, ts);
      return db.prepare('SELECT * FROM dish_portions WHERE id = ?').get(pid);
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'PORTION_CREATED', dishId, portionId: pid });
    return reply.status(201).send({ portion });
  });

  app.patch('/portions/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const body = PortionInputSchema.partial().parse(request.body);

    const existing = db
      .prepare(
        `SELECT dp.*, d.branch_id FROM dish_portions dp
         JOIN dishes d ON d.id = dp.dish_id
         WHERE dp.id = ? AND d.branch_id = ? AND dp.deleted_at IS NULL`
      )
      .get(id, branchId) as Record<string, unknown> | undefined;
    if (!existing) throw new NotFoundError('Portion not found');

    const ts = nowIso();
    const portion = withTransaction(db, () => {
      if (body.isDefault) {
        db.prepare('UPDATE dish_portions SET is_default = 0, updated_at = ? WHERE dish_id = ? AND id != ? AND deleted_at IS NULL').run(
          ts,
          existing.dish_id,
          id
        );
      }
      db.prepare(
        `UPDATE dish_portions
         SET name = ?, price = ?, is_default = ?, display_order = ?, is_available = ?, updated_at = ?, sync_version = sync_version + 1
         WHERE id = ?`
      ).run(
        body.name ?? existing.name,
        body.price ?? existing.price,
        body.isDefault !== undefined ? (body.isDefault ? 1 : 0) : existing.is_default,
        body.displayOrder ?? existing.display_order,
        body.isAvailable !== undefined ? (body.isAvailable ? 1 : 0) : existing.is_available,
        ts,
        id
      );
      bumpMenuVersion(branchId, ts);
      return db.prepare('SELECT * FROM dish_portions WHERE id = ?').get(id);
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'PORTION_UPDATED', portionId: id });
    return { portion };
  });

  app.delete('/portions/:id', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { id } = z.object({ id: z.string().uuid() }).parse(request.params);
    const existing = db
      .prepare(
        `SELECT dp.id, dp.dish_id FROM dish_portions dp
         JOIN dishes d ON d.id = dp.dish_id
         WHERE dp.id = ? AND d.branch_id = ? AND dp.deleted_at IS NULL`
      )
      .get(id, branchId) as { id: string; dish_id: string } | undefined;
    if (!existing) throw new NotFoundError('Portion not found');

    const count = (
      db.prepare('SELECT COUNT(*) as cnt FROM dish_portions WHERE dish_id = ? AND deleted_at IS NULL').get(existing.dish_id) as { cnt: number }
    ).cnt;
    if (count <= 1) {
      throw new ConflictError('A dish must retain at least one portion');
    }

    const ts = nowIso();
    withTransaction(db, () => {
      db.prepare('UPDATE dish_portions SET deleted_at = ?, is_default = 0, updated_at = ? WHERE id = ?').run(ts, ts, id);
      bumpMenuVersion(branchId, ts);
    });
    realtime.emitBranch(branchId, 'menu:changed', { type: 'PORTION_DELETED', portionId: id });
    return { ok: true, id };
  });

  app.patch('/menu/reorder', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const body = z
      .object({
        type: z.enum(['CATEGORY', 'DISH']),
        ids: z.array(z.string().uuid()).min(1),
      })
      .parse(request.body);
    const ts = nowIso();
    withTransaction(db, () => {
      const table = body.type === 'CATEGORY' ? 'categories' : 'dishes';
      const stmt = db.prepare(`UPDATE ${table} SET display_order = ?, updated_at = ? WHERE id = ? AND branch_id = ?`);
      body.ids.forEach((id, idx) => stmt.run(idx, ts, id, branchId));
      bumpMenuVersion(branchId, ts);
    });
    realtime.emitBranch(branchId, 'menu:changed', { type: 'REORDERED' });
    return { ok: true };
  });

  app.get('/menu/import/template', { preHandler: requireAuth }, async (_request, reply) => {
    const csv = [
      'category,dish,portion,price,tax_rate,core,description,available',
      'Chicken Mandi,Al-Faham/BBQ Mandi,1 Person,300.00,5,0.25,Charcoal grilled chicken with mandi rice,true',
      'Chicken Mandi,Al-Faham/BBQ Mandi,2 Combo,600.00,5,0.50,,true',
      'Mutton Mandi,Mutton Mandi,1 Person,350.00,5,,Slow cooked mutton mandi,true',
    ].join('\n');
    reply.header('Content-Type', 'text/csv; charset=utf-8');
    reply.header('Content-Disposition', 'attachment; filename="campbee-menu-template.csv"');
    return csv;
  });

  app.post('/menu/import/preview', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const { csvText } = z.object({ csvText: z.string().min(1) }).parse(request.body);
    const parsed = validateMenuCsv(csvText);
    return {
      totalRows: parsed.validRows.length + parsed.errors.length,
      validCount: parsed.validRows.length,
      errorCount: parsed.errors.length,
      validRows: parsed.validRows,
      errors: parsed.errors,
    };
  });

  app.post('/menu/import', { preHandler: [requireAuth, requireRole('ADMIN', 'RECEPTIONIST')] }, async (request) => {
    const branchId = resolveBranchId(db, request.actor);
    const { csvText } = z.object({ csvText: z.string().min(1) }).parse(request.body);
    const parsed = validateMenuCsv(csvText);
    if (parsed.errors.length > 0) {
      throw new BadRequestError('CSV contains validation errors; fix all invalid rows before importing', 'CSV_VALIDATION_FAILED', parsed.errors);
    }

    const ts = nowIso();
    const summary = withTransaction(db, () => {
      let categoriesCreated = 0;
      let dishesCreated = 0;
      let portionsUpserted = 0;

      for (const row of parsed.validRows) {
        let cat = db
          .prepare('SELECT id FROM categories WHERE branch_id = ? AND LOWER(name) = LOWER(?) AND deleted_at IS NULL')
          .get(branchId, row.categoryName) as { id: string } | undefined;
        if (!cat) {
          const catId = randomUUID();
          const maxCat = (
            db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM categories WHERE branch_id = ? AND deleted_at IS NULL').get(branchId) as { m: number }
          ).m;
          db.prepare(
            'INSERT INTO categories (id, branch_id, name, display_order, is_active, created_at, updated_at, sync_version) VALUES (?, ?, ?, ?, 1, ?, ?, 1)'
          ).run(catId, branchId, row.categoryName, maxCat + 1, ts, ts);
          cat = { id: catId };
          categoriesCreated++;
        }

        let dish = db
          .prepare('SELECT id FROM dishes WHERE branch_id = ? AND category_id = ? AND LOWER(name) = LOWER(?) AND deleted_at IS NULL')
          .get(branchId, cat.id, row.dishName) as { id: string } | undefined;
        if (!dish) {
          const dishId = randomUUID();
          const maxDish = (
            db.prepare('SELECT COALESCE(MAX(display_order), -1) as m FROM dishes WHERE category_id = ? AND deleted_at IS NULL').get(cat.id) as { m: number }
          ).m;
          db.prepare(
            `INSERT INTO dishes (id, branch_id, category_id, name, description, core, tax_rate, is_available, source, display_order, created_at, updated_at, sync_version)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'EXCEL', ?, ?, ?, 1)`
          ).run(
            dishId,
            branchId,
            cat.id,
            row.dishName,
            row.description,
            row.core,
            row.taxRate,
            row.isAvailable ? 1 : 0,
            maxDish + 1,
            ts,
            ts
          );
          dish = { id: dishId };
          dishesCreated++;
        }

        const existingPortion = db
          .prepare('SELECT id FROM dish_portions WHERE dish_id = ? AND LOWER(name) = LOWER(?) AND deleted_at IS NULL')
          .get(dish.id, row.portionName) as { id: string } | undefined;
        if (existingPortion) {
          db.prepare('UPDATE dish_portions SET price = ?, updated_at = ?, sync_version = sync_version + 1 WHERE id = ?').run(
            row.pricePaise,
            ts,
            existingPortion.id
          );
        } else {
          const hasAnyPortion = (
            db.prepare('SELECT COUNT(*) as cnt FROM dish_portions WHERE dish_id = ? AND deleted_at IS NULL').get(dish.id) as { cnt: number }
          ).cnt;
          db.prepare(
            `INSERT INTO dish_portions (id, dish_id, name, price, is_default, display_order, is_available, created_at, updated_at, sync_version)
             VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?, 1)`
          ).run(randomUUID(), dish.id, row.portionName, row.pricePaise, hasAnyPortion === 0 ? 1 : 0, hasAnyPortion, ts, ts);
        }
        portionsUpserted++;
      }

      bumpMenuVersion(branchId, ts);
      recordAudit(db, {
        branchId,
        userId: request.actor!.userId,
        action: 'MENU_IMPORTED',
        entityType: 'dishes',
        after: { categoriesCreated, dishesCreated, portionsUpserted },
        ipAddress: request.ip,
      });
      return { categoriesCreated, dishesCreated, portionsUpserted };
    });

    realtime.emitBranch(branchId, 'menu:changed', { type: 'IMPORTED', ...summary });
    return summary;
  });
}
