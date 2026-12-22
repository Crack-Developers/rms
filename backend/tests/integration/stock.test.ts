import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import bcrypt from 'bcryptjs';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { buildApp, type CampbeeServer } from '../../src/app.js';
import { signUserToken } from '../../src/middleware/auth.js';
import { deductCookedStockForOrder } from '../../src/modules/stock/stock.service.js';

describe('Raw & Cooked Stock Management', () => {
  let server: CampbeeServer;
  let dbFile: string;

  let branchAId = '';
  let deskAToken = '';
  let waiterAToken = '';
  let adminToken = '';

  let branchBId = '';
  let deskBToken = '';

  let categoryId = '';
  let biryaniDishId = '';
  let biryaniFullId = '';
  let biryaniHalfId = '';
  let unmappedDishId = '';
  let unmappedPortionId = '';

  beforeAll(async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'campbee-stock-test-'));
    dbFile = path.join(tmpDir, 'test.db');
    server = await buildApp({
      NODE_ENV: 'test',
      LOG_LEVEL: 'silent',
      DB_PATH: dbFile,
      JWT_SECRET: 'test-jwt-secret-must-be-long-enough-1234',
    });

    // Setup Branch A
    const setupRes = await server.app.inject({
      method: 'POST',
      url: '/setup',
      payload: {
        restaurantName: 'Branch A Kitchen',
        branchCode: 'BRA',
        sections: [{ name: 'Main', tableCount: 4, seatsPerTable: 4 }],
      },
    });
    expect(setupRes.statusCode).toBe(201);
    branchAId = setupRes.json().branch.id;
    deskAToken = setupRes.json().token;

    // Create Admin user (cross-branch)
    const adminId = randomUUID();
    const ts = new Date().toISOString();
    const pwHash = bcrypt.hashSync('admin1234', 10);
    server.db
      .prepare(
        `INSERT INTO users (id, branch_id, username, email, full_name, role, password_hash, is_active, created_at, updated_at)
         VALUES (?, NULL, 'admin_test', 'admin@test.local', 'Super Admin', 'ADMIN', ?, 1, ?, ?)`
      )
      .run(adminId, pwHash, ts, ts);
    adminToken = signUserToken(
      { userId: adminId, role: 'ADMIN', branchId: null, deviceId: null, fullName: 'Super Admin', username: 'admin_test' },
      server.config
    );

    // Create Branch B + Desk B
    branchBId = randomUUID();
    server.db
      .prepare(
        `INSERT INTO branches (id, code, name, timezone, currency, opens_at, closes_at, is_active, created_at, updated_at)
         VALUES (?, 'BRB', 'Branch B Kitchen', 'Asia/Kolkata', 'INR', '11:30', '23:30', 1, ?, ?)`
      )
      .run(branchBId, ts, ts);
    server.db
      .prepare(
        `INSERT INTO branch_settings (branch_id, updated_at) VALUES (?, ?)`
      )
      .run(branchBId, ts);
    const deskBId = randomUUID();
    server.db
      .prepare(
        `INSERT INTO users (id, branch_id, username, full_name, role, password_hash, is_active, created_at, updated_at)
         VALUES (?, ?, 'desk_b', 'Desk B', 'RECEPTIONIST', ?, 1, ?, ?)`
      )
      .run(deskBId, branchBId, pwHash, ts, ts);
    deskBToken = signUserToken(
      { userId: deskBId, role: 'RECEPTIONIST', branchId: branchBId, deviceId: null, fullName: 'Desk B', username: 'desk_b' },
      server.config
    );

    // Create Waiter A
    const waiterRes = await server.app.inject({
      method: 'POST',
      url: '/waiters',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { fullName: 'Waiter One', username: 'waiter1', pin: '1234' },
    });
    expect(waiterRes.statusCode).toBe(201);
    const waiterUser = waiterRes.json().waiter;
    waiterAToken = signUserToken(
      { userId: waiterUser.id, role: 'WAITER', branchId: branchAId, deviceId: null, fullName: 'Waiter One', username: 'waiter1' },
      server.config
    );

    // Create Category & Dishes in Branch A
    const catRes = await server.app.inject({
      method: 'POST',
      url: '/categories',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { name: 'Mains' },
    });
    categoryId = catRes.json().category.id;

    const biryRes = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        categoryId,
        name: 'Chicken Biryani',
        taxRate: 5,
        portions: [
          { name: 'Half', price: 18000, isDefault: false },
          { name: 'Full', price: 28000, isDefault: true },
        ],
      },
    });
    biryaniDishId = biryRes.json().dish.id;
    const biryPortions = biryRes.json().dish.portions as Array<{ id: string; name: string }>;
    biryaniHalfId = biryPortions.find((p) => p.name === 'Half')!.id;
    biryaniFullId = biryPortions.find((p) => p.name === 'Full')!.id;

    const sodaRes = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        categoryId,
        name: 'Fresh Lime Soda',
        taxRate: 5,
        portions: [{ name: 'Regular', price: 6000, isDefault: true }],
      },
    });
    unmappedDishId = sodaRes.json().dish.id;
    unmappedPortionId = sodaRes.json().dish.portions[0].id;
  });

  afterAll(async () => {
    await server.shutdown();
    try {
      fs.rmSync(path.dirname(dbFile), { recursive: true, force: true });
    } catch {
      // ignore cleanup
    }
  });

  it('enforces role permissions and branch isolation', async () => {
    const waiterGet = await server.app.inject({
      method: 'GET',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${waiterAToken}` },
    });
    expect(waiterGet.statusCode).toBe(403);

    const waiterPost = await server.app.inject({
      method: 'POST',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${waiterAToken}` },
      payload: { name: 'Salt', unit: 'kg', quantity: 2 },
    });
    expect(waiterPost.statusCode).toBe(403);

    // Receptionist A cannot access Branch B
    const crossBranch = await server.app.inject({
      method: 'GET',
      url: `/stock/raw?branchId=${branchBId}`,
      headers: { authorization: `Bearer ${deskAToken}` },
    });
    expect(crossBranch.statusCode).toBe(403);

    // Admin can add to Branch B separately
    const addB = await server.app.inject({
      method: 'POST',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${adminToken}` },
      payload: { branchId: branchBId, name: 'Chicken', unit: 'kg', quantity: 50 },
    });
    expect(addB.statusCode).toBe(201);

    const listA = await server.app.inject({
      method: 'GET',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${deskAToken}` },
    });
    expect(listA.json().items).toHaveLength(0);

    const listB = await server.app.inject({
      method: 'GET',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${deskBToken}` },
    });
    expect(listB.json().items).toHaveLength(1);
    expect(listB.json().items[0].quantity).toBe(50);
  });

  it('manages raw stock manually with history and prevents negative quantity', async () => {
    const createRes = await server.app.inject({
      method: 'POST',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { name: 'Chicken', unit: 'kg', quantity: 10, notes: 'Fresh morning delivery' },
    });
    expect(createRes.statusCode).toBe(201);
    const rawId = createRes.json().item.id;
    expect(createRes.json().item.quantity).toBe(10);

    // Duplicate name rejected
    const dupRes = await server.app.inject({
      method: 'POST',
      url: '/stock/raw',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { name: 'chicken', unit: 'kg', quantity: 2 },
    });
    expect(dupRes.statusCode).toBe(409);

    // Increase by 5.5
    const addRes = await server.app.inject({
      method: 'POST',
      url: `/stock/raw/${rawId}/adjust`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { action: 'ADD', quantity: 5.5, reason: 'Afternoon restock' },
    });
    expect(addRes.statusCode).toBe(200);
    expect(addRes.json().item.quantity).toBe(15.5);

    // Decrease by 3
    const redRes = await server.app.inject({
      method: 'POST',
      url: `/stock/raw/${rawId}/adjust`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { action: 'REDUCE', quantity: 3, reason: 'Kitchen prep' },
    });
    expect(redRes.statusCode).toBe(200);
    expect(redRes.json().item.quantity).toBe(12.5);

    // Prevent negative stock
    const badRed = await server.app.inject({
      method: 'POST',
      url: `/stock/raw/${rawId}/adjust`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { action: 'REDUCE', quantity: 20 },
    });
    expect(badRed.statusCode).toBe(400);
    expect(badRed.json().message).toContain('Insufficient raw stock');

    // Set exact
    const setRes = await server.app.inject({
      method: 'POST',
      url: `/stock/raw/${rawId}/adjust`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { action: 'SET', quantity: 11, reason: 'Physical count' },
    });
    expect(setRes.statusCode).toBe(200);
    expect(setRes.json().item.quantity).toBe(11);

    // Check movement history
    const movRes = await server.app.inject({
      method: 'GET',
      url: `/stock/movements?stockType=RAW&itemId=${rawId}`,
      headers: { authorization: `Bearer ${deskAToken}` },
    });
    expect(movRes.statusCode).toBe(200);
    const types = (movRes.json().movements as Array<{ movement_type: string; performed_by_name: string }>).map(
      (m) => m.movement_type
    );
    expect(types).toEqual(['SET', 'REDUCE', 'ADD', 'INITIAL']);
    expect(movRes.json().movements[0].performed_by_name).toBeTruthy();
  });

  it('auto-deducts cooked stock once on settlement, respects mappings & cancellations, never deducts raw stock, and warns on shortage', async () => {
    // Capture raw Chicken qty before sales
    const rawBefore = (
      await server.app.inject({ method: 'GET', url: '/stock/raw', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items[0].quantity as number;

    // Create dish-wide cooked stock for Chicken Biryani = 20
    const cookedAllRes = await server.app.inject({
      method: 'POST',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        name: 'Chicken Biryani',
        unit: 'portions',
        quantity: 20,
        dishId: biryaniDishId,
      },
    });
    expect(cookedAllRes.statusCode).toBe(201);
    const biryaniStockId = cookedAllRes.json().item.id;

    // Create unrelated cooked stock item (no mapping to Fresh Lime Soda)
    const cooked65Res = await server.app.inject({
      method: 'POST',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { name: 'Chicken 65', unit: 'portions', quantity: 15 },
    });
    expect(cooked65Res.statusCode).toBe(201);
    const chicken65StockId = cooked65Res.json().item.id;

    // Order 1: 3 Chicken Biryani Full + 2 Fresh Lime Soda (unmapped)
    const o1 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        serviceType: 'TAKEAWAY',
        lines: [
          { dishId: biryaniDishId, dishPortionId: biryaniFullId, quantity: 3 },
          { dishId: unmappedDishId, dishPortionId: unmappedPortionId, quantity: 2 },
        ],
      },
    });
    expect(o1.statusCode).toBe(201);
    const order1Id = o1.json().order.id;

    // Before settlement, cooked stock must NOT be deducted
    let listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items as Array<{ id: string; quantity: number }>;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(20);

    // Issue bill for Order 1
    const b1 = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { orderId: order1Id },
    });
    expect(b1.statusCode).toBe(201);
    const bill1Id = b1.json().bill.id;
    const bill1Total = b1.json().bill.grand_total as number;

    // Waiter mark paid does NOT settle or deduct
    const waiterMark = await server.app.inject({
      method: 'POST',
      url: `/bills/${bill1Id}/settle`,
      headers: { authorization: `Bearer ${waiterAToken}` },
      payload: { payments: [{ method: 'CASH', amount: bill1Total }] },
    });
    expect(waiterMark.statusCode).toBe(200);
    expect(waiterMark.json().settled).toBe(false);
    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(20);

    // Partial payment does NOT settle or deduct
    const partial = await server.app.inject({
      method: 'POST',
      url: `/bills/${bill1Id}/settle`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { payments: [{ method: 'CASH', amount: 10000 }] },
    });
    expect(partial.json().settled).toBe(false);
    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(20);

    // Full settlement deducts 3 from Chicken Biryani, leaves Chicken 65 & raw Chicken untouched
    const settle1 = await server.app.inject({
      method: 'POST',
      url: `/bills/${bill1Id}/settle`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { payments: [{ method: 'UPI', amount: bill1Total - 10000 }] },
    });
    expect(settle1.json().settled).toBe(true);
    expect(settle1.json().stockWarnings).toEqual([]);

    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(17);
    expect(listCooked.find((i) => i.id === chicken65StockId)!.quantity).toBe(15);

    // Calling close again and invoking service directly must NOT double-deduct
    const closeAgain = await server.app.inject({
      method: 'POST',
      url: `/orders/${order1Id}/close`,
      headers: { authorization: `Bearer ${deskAToken}` },
    });
    expect(closeAgain.statusCode).toBe(200);
    const directAgain = deductCookedStockForOrder(server.db, { branchId: branchAId, orderId: order1Id });
    expect(directAgain.alreadyDeducted).toBe(true);

    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(17);

    // Order 2: Cancelled before completion — must NOT deduct
    const o2 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        serviceType: 'TAKEAWAY',
        lines: [{ dishId: biryaniDishId, dishPortionId: biryaniHalfId, quantity: 4 }],
      },
    });
    const order2Id = o2.json().order.id;
    const cancelO2 = await server.app.inject({
      method: 'POST',
      url: `/orders/${order2Id}/cancel`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { reason: 'Guest changed mind' },
    });
    expect(cancelO2.statusCode).toBe(200);
    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(17);

    // Reduce Chicken Biryani to 2, then settle an order selling 5 -> clamps at 0 and emits warning!
    await server.app.inject({
      method: 'POST',
      url: `/stock/cooked/${biryaniStockId}/adjust`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { action: 'SET', quantity: 2, reason: 'Prep count' },
    });

    const o3 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        serviceType: 'TAKEAWAY',
        lines: [{ dishId: biryaniDishId, dishPortionId: biryaniFullId, quantity: 5 }],
      },
    });
    const order3Id = o3.json().order.id;
    const b3 = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { orderId: order3Id },
    });
    const settle3 = await server.app.inject({
      method: 'POST',
      url: `/bills/${b3.json().bill.id}/settle`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { payments: [{ method: 'CASH', amount: b3.json().bill.grand_total }] },
    });
    expect(settle3.json().settled).toBe(true);
    expect(settle3.json().stockWarnings).toHaveLength(1);
    expect(settle3.json().stockWarnings[0].shortageQuantity).toBe(3);

    listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items;
    expect(listCooked.find((i) => i.id === biryaniStockId)!.quantity).toBe(0);

    // Raw stock must be completely untouched by all sales
    const rawAfter = (
      await server.app.inject({ method: 'GET', url: '/stock/raw', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items[0].quantity as number;
    expect(rawAfter).toBe(rawBefore);
    expect(unmappedDishId).toBeTruthy();

    // Cooked stock movement history has SALE_DEDUCTION entries
    const cookedMovs = (
      await server.app.inject({
        method: 'GET',
        url: `/stock/movements?stockType=COOKED&itemId=${biryaniStockId}`,
        headers: { authorization: `Bearer ${deskAToken}` },
      })
    ).json().movements as Array<{ movement_type: string; delta: number; order_number: string | null }>;
    const saleMovs = cookedMovs.filter((m) => m.movement_type === 'SALE_DEDUCTION');
    expect(saleMovs).toHaveLength(2);
    expect(saleMovs.map((m) => m.delta).sort((a, b) => a - b)).toEqual([-3, -2]);
    expect(saleMovs.every((m) => Boolean(m.order_number))).toBe(true);
  });

  it('prefers portion-specific cooked mapping over dish-wide mapping and ignores cancelled lines', async () => {
    // Map Chicken Biryani Half specifically
    const halfStockRes = await server.app.inject({
      method: 'POST',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        name: 'Chicken Biryani (Half)',
        unit: 'portions',
        quantity: 12,
        dishId: biryaniDishId,
        dishPortionId: biryaniHalfId,
      },
    });
    expect(halfStockRes.statusCode).toBe(201);
    const halfStockId = halfStockRes.json().item.id;

    // Duplicate portion mapping rejected
    const dupMap = await server.app.inject({
      method: 'POST',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        name: 'Duplicate Biryani Half',
        unit: 'portions',
        quantity: 5,
        dishId: biryaniDishId,
        dishPortionId: biryaniHalfId,
      },
    });
    expect(dupMap.statusCode).toBe(409);

    // Order with 4 Half portions, cancel 1 line item (qty 1) before settlement -> should deduct 3 from Half only
    const o = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: {
        serviceType: 'TAKEAWAY',
        lines: [{ dishId: biryaniDishId, dishPortionId: biryaniHalfId, quantity: 4 }],
      },
    });
    const orderId = o.json().order.id;
    const lineId = o.json().lines[0].id;

    await server.app.inject({
      method: 'POST',
      url: `/order-lines/${lineId}/cancel`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { quantity: 1, reason: 'Guest reduced qty' },
    });

    const b = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { orderId },
    });
    const settle = await server.app.inject({
      method: 'POST',
      url: `/bills/${b.json().bill.id}/settle`,
      headers: { authorization: `Bearer ${deskAToken}` },
      payload: { payments: [{ method: 'CASH', amount: b.json().bill.grand_total }] },
    });
    expect(settle.json().settled).toBe(true);

    const listCooked = (
      await server.app.inject({ method: 'GET', url: '/stock/cooked', headers: { authorization: `Bearer ${deskAToken}` } })
    ).json().items as Array<{ id: string; quantity: number }>;
    expect(listCooked.find((i) => i.id === halfStockId)!.quantity).toBe(9);
  });
});
