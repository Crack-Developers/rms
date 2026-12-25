import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { buildApp, type CampbeeServer } from '../../src/app.js';

describe('Waiter performance stats (orders, amount, dishes)', () => {
  let server: CampbeeServer;
  let dbFile: string;
  let deskToken = '';
  let table1Id = '';
  let table2Id = '';
  let waiter1Id = '';
  let waiter2Id = '';
  let dish1Id = '';
  let portion1Id = '';
  let dish2Id = '';
  let portion2Id = '';

  beforeAll(async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'campbee-waiter-stats-'));
    dbFile = path.join(tmpDir, 'test.db');
    server = await buildApp({
      NODE_ENV: 'test',
      LOG_LEVEL: 'silent',
      DB_PATH: dbFile,
      JWT_SECRET: 'test-jwt-secret-must-be-long-enough-1234',
    });

    const setup = await server.app.inject({
      method: 'POST',
      url: '/setup',
      payload: {
        restaurantName: 'Test Kitchen',
        branchCode: 'TK01',
        sections: [{ name: 'Main', tableCount: 2, seatsPerTable: 4 }],
      },
    });
    expect(setup.statusCode).toBe(201);
    const setupBody = setup.json();
    deskToken = setupBody.token;
    table1Id = setupBody.tables[0].id;
    table2Id = setupBody.tables[1].id;

    const auth = { authorization: `Bearer ${deskToken}` };

    const cat = await server.app.inject({
      method: 'POST',
      url: '/categories',
      headers: auth,
      payload: { name: 'Mains' },
    });
    const categoryId = cat.json().category.id;

    const d1 = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: auth,
      payload: {
        categoryId,
        name: 'Chicken Mandi',
        taxRate: 5,
        portions: [{ name: 'Full', price: 30000, isDefault: true }],
      },
    });
    dish1Id = d1.json().dish.id;
    portion1Id = d1.json().dish.portions[0].id;

    const d2 = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: auth,
      payload: {
        categoryId,
        name: 'Mint Lime',
        taxRate: 5,
        portions: [{ name: 'Glass', price: 10000, isDefault: true }],
      },
    });
    dish2Id = d2.json().dish.id;
    portion2Id = d2.json().dish.portions[0].id;

    const w1 = await server.app.inject({
      method: 'POST',
      url: '/waiters',
      headers: auth,
      payload: { fullName: 'Ameer', username: 'ameer', employeeCode: 'W01', pin: '1234' },
    });
    waiter1Id = w1.json().waiter.id;
    expect(w1.json().waiter.order_count).toBe(0);
    expect(w1.json().waiter.dish_count).toBe(0);
    expect(w1.json().waiter.total_amount).toBe(0);

    const w2 = await server.app.inject({
      method: 'POST',
      url: '/waiters',
      headers: auth,
      payload: { fullName: 'Bala', username: 'bala', employeeCode: 'W02', pin: '5678' },
    });
    waiter2Id = w2.json().waiter.id;
  });

  afterAll(async () => {
    await server.shutdown();
    try {
      fs.rmSync(path.dirname(dbFile), { recursive: true, force: true });
    } catch {
      // ignore cleanup
    }
  });

  it('aggregates orders, amount, dishes, and top dishes per waiter and excludes cancelled orders', async () => {
    const auth = { authorization: `Bearer ${deskToken}` };

    // Order 1 for Ameer: 2x Chicken Mandi + 3x Mint Lime = 600 + 300 = 900 (+ 5% tax = 945.00 = 94500)
    const o1 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: auth,
      payload: {
        tableId: table1Id,
        serviceType: 'DINE_IN',
        waiterId: waiter1Id,
        lines: [
          { dishId: dish1Id, dishPortionId: portion1Id, quantity: 2 },
          { dishId: dish2Id, dishPortionId: portion2Id, quantity: 3 },
        ],
      },
    });
    expect(o1.statusCode).toBe(201);
    const order1Total = o1.json().order.grand_total as number;
    expect(order1Total).toBe(94500);

    // Order 2 for Ameer (takeaway): 1x Chicken Mandi = 300 (+ 5% tax = 315.00 = 31500)
    const o2 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: auth,
      payload: {
        serviceType: 'TAKEAWAY',
        waiterId: waiter1Id,
        lines: [{ dishId: dish1Id, dishPortionId: portion1Id, quantity: 1 }],
      },
    });
    expect(o2.statusCode).toBe(201);
    const order2Total = o2.json().order.grand_total as number;
    expect(order2Total).toBe(31500);

    // Order 3 for Ameer (cancelled - should NOT count in active orders/dishes/amount)
    const o3 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: auth,
      payload: {
        serviceType: 'TAKEAWAY',
        waiterId: waiter1Id,
        lines: [{ dishId: dish2Id, dishPortionId: portion2Id, quantity: 5 }],
      },
    });
    expect(o3.statusCode).toBe(201);
    const cancelRes = await server.app.inject({
      method: 'POST',
      url: `/orders/${o3.json().order.id}/cancel`,
      headers: auth,
      payload: { reason: 'Customer changed mind' },
    });
    expect(cancelRes.statusCode).toBe(200);

    // Order 4 for Bala: 1x Mint Lime = 100 (+ 5% tax = 105.00 = 10500)
    const o4 = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: auth,
      payload: {
        tableId: table2Id,
        serviceType: 'DINE_IN',
        waiterId: waiter2Id,
        lines: [{ dishId: dish2Id, dishPortionId: portion2Id, quantity: 1 }],
      },
    });
    expect(o4.statusCode).toBe(201);
    const order4Total = o4.json().order.grand_total as number;
    expect(order4Total).toBe(10500);

    // Verify GET /waiters returns stats per waiter + overall totals
    const listRes = await server.app.inject({
      method: 'GET',
      url: '/waiters?preset=today',
      headers: auth,
    });
    expect(listRes.statusCode).toBe(200);
    const body = listRes.json();

    expect(body.totals.order_count).toBe(3);
    expect(body.totals.dish_count).toBe(7); // (2+3+1) + 1
    expect(body.totals.total_amount).toBe(order1Total + order2Total + order4Total);

    const ameer = body.waiters.find((w: Record<string, unknown>) => w.id === waiter1Id);
    expect(ameer.order_count).toBe(2);
    expect(ameer.live_order_count).toBe(2);
    expect(ameer.cancelled_order_count).toBe(1);
    expect(ameer.dish_count).toBe(6);
    expect(ameer.unique_dish_count).toBe(2);
    expect(ameer.total_amount).toBe(order1Total + order2Total);
    expect(ameer.average_order_value).toBe(Math.round((order1Total + order2Total) / 2));
    expect(ameer.top_dishes).toHaveLength(2);
    // Ordered by qty DESC, amount DESC -> Chicken Mandi (3, 90000) before Mint Lime (3, 30000)
    expect(ameer.top_dishes[0].dish_name).toBe('Chicken Mandi');
    expect(ameer.top_dishes[0].qty_sold).toBe(3);
    expect(ameer.top_dishes[1].dish_name).toBe('Mint Lime');
    expect(ameer.top_dishes[1].qty_sold).toBe(3);

    const bala = body.waiters.find((w: Record<string, unknown>) => w.id === waiter2Id);
    expect(bala.order_count).toBe(1);
    expect(bala.dish_count).toBe(1);
    expect(bala.total_amount).toBe(order4Total);

    // Verify GET /waiters/:id/summary returns detailed dishes & orders with lines
    const sumRes = await server.app.inject({
      method: 'GET',
      url: `/waiters/${waiter1Id}/summary?preset=all`,
      headers: auth,
    });
    expect(sumRes.statusCode).toBe(200);
    const summary = sumRes.json();
    expect(summary.stats.order_count).toBe(2);
    expect(summary.stats.cancelled_order_count).toBe(1);
    expect(summary.stats.dish_count).toBe(6);
    expect(summary.stats.total_amount).toBe(order1Total + order2Total);
    expect(summary.dishes).toHaveLength(2);
    expect(summary.orders).toHaveLength(3); // includes cancelled order in history list
    const nonCancelled = summary.orders.find((o: Record<string, unknown>) => o.id === o1.json().order.id);
    expect(nonCancelled.lines).toHaveLength(2);
    expect(nonCancelled.dish_count).toBe(5);
    expect(nonCancelled.table_number).toBe('MAIN-1');
  });

  it('returns empty stats for yesterday when all orders are today', async () => {
    const auth = { authorization: `Bearer ${deskToken}` };
    const res = await server.app.inject({
      method: 'GET',
      url: '/waiters?preset=yesterday',
      headers: auth,
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.totals.order_count).toBe(0);
    expect(body.totals.dish_count).toBe(0);
    expect(body.totals.total_amount).toBe(0);
  });
});
