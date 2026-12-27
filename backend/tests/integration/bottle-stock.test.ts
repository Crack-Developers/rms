import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { buildApp, type CampbeeServer } from '../../src/app.js';

describe('RestoBar Bottle Menu & Bottle Stock Management', () => {
  let server: CampbeeServer;
  let dbFile: string;
  let tmpDir: string;

  let deskToken = '';
  let barCategoryId = '';
  let rumDishId = '';
  let rum30Id = '';
  let rum60Id = '';
  let rum750Id = '';
  let rumStockId = '';

  let beerDishId = '';
  let beerBottleId = '';
  let beerStockId = '';

  let biryaniDishId = '';
  let biryaniPortionId = '';
  let biryaniStockId = '';

  let fractionDishId = '';
  let fraction60Id = '';
  let fractionStockId = '';

  beforeAll(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'campbee-bottle-stock-test-'));
    dbFile = path.join(tmpDir, 'test.db');
    server = await buildApp({
      NODE_ENV: 'test',
      LOG_LEVEL: 'silent',
      DB_PATH: dbFile,
      JWT_SECRET: 'test-jwt-secret-must-be-long-enough-1234',
    });

    const setupRes = await server.app.inject({
      method: 'POST',
      url: '/setup',
      payload: {
        restaurantName: 'CampBee RestoBar',
        branchCode: 'CBR',
        sections: [{ name: 'Bar Lounge', tableCount: 4, seatsPerTable: 4 }],
      },
    });
    expect(setupRes.statusCode).toBe(201);
    deskToken = setupRes.json().token;

    const catRes = await server.app.inject({
      method: 'POST',
      url: '/categories',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: { name: 'Spirits & Bottles' },
    });
    expect(catRes.statusCode).toBe(201);
    barCategoryId = catRes.json().category.id;

    // 1. Add a food dish + cooked stock for coexistence test
    const foodRes = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        categoryId: barCategoryId,
        name: 'Chicken Biryani',
        portions: [{ name: 'Full', price: 25000, isDefault: true }],
      },
    });
    expect(foodRes.statusCode).toBe(201);
    biryaniDishId = foodRes.json().dish.id;
    biryaniPortionId = foodRes.json().dish.portions[0].id;

    const cookedRes = await server.app.inject({
      method: 'POST',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        name: 'Chicken Biryani',
        unit: 'portions',
        quantity: 10,
        dishId: biryaniDishId,
      },
    });
    expect(cookedRes.statusCode).toBe(201);
    biryaniStockId = cookedRes.json().item.id;
  });

  afterAll(async () => {
    await server.app.close();
    server.db.close();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  async function createAndSettleOrder(lines: Array<{ dishId: string; dishPortionId: string; quantity: number }>) {
    const orderRes = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: { serviceType: 'TAKEAWAY' },
    });
    expect(orderRes.statusCode).toBe(201);
    const orderId = orderRes.json().order.id as string;

    for (const line of lines) {
      const addRes = await server.app.inject({
        method: 'POST',
        url: `/orders/${orderId}/lines`,
        headers: { authorization: `Bearer ${deskToken}` },
        payload: line,
      });
      expect(addRes.statusCode).toBe(201);
    }

    const billRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: { orderId },
    });
    expect(billRes.statusCode).toBe(201);
    const bill = billRes.json().bill;

    const settleRes = await server.app.inject({
      method: 'POST',
      url: `/bills/${bill.id}/settle`,
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        payments: [{ method: 'CASH', amount: bill.grand_total }],
      },
    });
    expect(settleRes.statusCode).toBe(200);
    return { orderId, billId: bill.id as string, settle: settleRes.json() };
  }

  it('creates a BOTTLE menu item with linked ML bottle stock in one transaction', async () => {
    const res = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        categoryId: barCategoryId,
        name: 'Old Monk Rum',
        itemType: 'BOTTLE',
        bottleSizeMl: 750,
        portions: [
          { name: '30ml Peg', price: 12000, serveMl: 30, isDefault: false },
          { name: '60ml Peg', price: 22000, serveMl: 60, isDefault: true },
          { name: 'Full Bottle', price: 180000, serveMl: 750, isDefault: false },
        ],
        bottleStock: {
          enabled: true,
          trackingMode: 'ML',
          bottleSizeMl: 750,
          unit: 'ml',
          initialQuantity: 5,
          inputUnit: 'BOTTLES',
          lowStockThreshold: 1500,
        },
      },
    });

    expect(res.statusCode).toBe(201);
    const dish = res.json().dish;
    expect(dish.item_type).toBe('BOTTLE');
    expect(dish.bottle_size_ml).toBe(750);
    expect(dish.bottle_stock).toBeTruthy();
    expect(dish.bottle_stock.quantity).toBe(3750);

    rumDishId = dish.id;
    rumStockId = dish.bottle_stock.id;
    rum30Id = dish.portions.find((p: { name: string }) => p.name === '30ml Peg').id;
    rum60Id = dish.portions.find((p: { name: string }) => p.name === '60ml Peg').id;
    rum750Id = dish.portions.find((p: { name: string }) => p.name === 'Full Bottle').id;

    // Filter dishes by itemType=BOTTLE
    const listRes = await server.app.inject({
      method: 'GET',
      url: '/dishes?itemType=BOTTLE',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    expect(listRes.statusCode).toBe(200);
    expect(listRes.json().dishes.length).toBe(1);
    expect(listRes.json().dishes[0].bottle_stock.equivalent_bottles).toBe(5);
  });

  it('deducts exact ml for pegs & full bottles plus cooked stock in the same order (idempotent)', async () => {
    const { orderId, settle } = await createAndSettleOrder([
      { dishId: rumDishId, dishPortionId: rum30Id, quantity: 1 }, // 30 ml
      { dishId: rumDishId, dishPortionId: rum60Id, quantity: 2 }, // 120 ml
      { dishId: rumDishId, dishPortionId: rum750Id, quantity: 1 }, // 750 ml -> total 900 ml
      { dishId: biryaniDishId, dishPortionId: biryaniPortionId, quantity: 2 }, // 2 portions
    ]);

    expect(settle.stockDeductionCount).toBe(2);
    expect(settle.stockTypes).toContain('COOKED');
    expect(settle.stockTypes).toContain('BOTTLE');

    const bottleList = await server.app.inject({
      method: 'GET',
      url: '/stock/bottle',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    const rum = bottleList.json().items.find((i: { id: string }) => i.id === rumStockId);
    expect(rum.quantity).toBe(2850); // 3750 - 900
    expect(rum.equivalent_bottles).toBe(3.8);

    const cookedList = await server.app.inject({
      method: 'GET',
      url: '/stock/cooked',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    const biryani = cookedList.json().items.find((i: { id: string }) => i.id === biryaniStockId);
    expect(biryani.quantity).toBe(8);

    // Calling close on already-settled order must be strictly idempotent
    const closeAgain = await server.app.inject({
      method: 'POST',
      url: `/orders/${orderId}/close`,
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {},
    });
    expect(closeAgain.statusCode).toBe(200);
    expect(closeAgain.json().stockDeductionCount).toBe(0);

    const bottleList2 = await server.app.inject({
      method: 'GET',
      url: '/stock/bottle',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    expect(bottleList2.json().items.find((i: { id: string }) => i.id === rumStockId).quantity).toBe(2850);
  });

  it('restocks ML bottle stock using inputUnit=BOTTLES and records movement history', async () => {
    const adjRes = await server.app.inject({
      method: 'POST',
      url: `/stock/bottle/${rumStockId}/adjust`,
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        action: 'ADD',
        quantity: 2,
        inputUnit: 'BOTTLES',
        reason: 'Distributor delivery',
      },
    });
    expect(adjRes.statusCode).toBe(200);
    expect(adjRes.json().item.quantity).toBe(4350); // 2850 + 1500
    expect(adjRes.json().item.equivalent_bottles).toBe(5.8);

    const movRes = await server.app.inject({
      method: 'GET',
      url: `/stock/movements?stockType=BOTTLE&itemId=${rumStockId}`,
      headers: { authorization: `Bearer ${deskToken}` },
    });
    expect(movRes.statusCode).toBe(200);
    expect(movRes.json().movements.length).toBe(3); // INITIAL, SALE_DEDUCTION, ADD
  });

  it('supports whole bottle UNIT tracking and shortage clamping at 0', async () => {
    const res = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        categoryId: barCategoryId,
        name: 'Kingfisher Ultra',
        itemType: 'BOTTLE',
        bottleSizeMl: 650,
        portions: [{ name: 'Bottle 650ml', price: 28000, isDefault: true }],
        bottleStock: {
          enabled: true,
          trackingMode: 'UNIT',
          bottleSizeMl: 650,
          unit: 'bottles',
          initialQuantity: 3,
          lowStockThreshold: 1,
        },
      },
    });
    expect(res.statusCode).toBe(201);
    beerDishId = res.json().dish.id;
    beerBottleId = res.json().dish.portions[0].id;
    beerStockId = res.json().dish.bottle_stock.id;

    // Sell 5 bottles when only 3 are available -> clamps at 0 with shortage warning
    const { settle } = await createAndSettleOrder([
      { dishId: beerDishId, dishPortionId: beerBottleId, quantity: 5 },
    ]);
    expect(settle.stockWarnings.length).toBe(1);
    expect(settle.stockWarnings[0].stockType).toBe('BOTTLE');
    expect(settle.stockWarnings[0].shortageQuantity).toBe(2);

    const bottleList = await server.app.inject({
      method: 'GET',
      url: '/stock/bottle',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    const beer = bottleList.json().items.find((i: { id: string }) => i.id === beerStockId);
    expect(beer.quantity).toBe(0);
    expect(beer.is_out_of_stock).toBe(true);
  });

  it('supports fractional bottle deduction in UNIT mode when serve_ml is set', async () => {
    const res = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: { authorization: `Bearer ${deskToken}` },
      payload: {
        categoryId: barCategoryId,
        name: 'Blenders Pride',
        itemType: 'BOTTLE',
        bottleSizeMl: 750,
        portions: [{ name: '60ml Peg', price: 24000, serveMl: 60, isDefault: true }],
        bottleStock: {
          enabled: true,
          trackingMode: 'UNIT',
          bottleSizeMl: 750,
          unit: 'bottles',
          initialQuantity: 2,
        },
      },
    });
    expect(res.statusCode).toBe(201);
    fractionDishId = res.json().dish.id;
    fraction60Id = res.json().dish.portions[0].id;
    fractionStockId = res.json().dish.bottle_stock.id;

    await createAndSettleOrder([
      { dishId: fractionDishId, dishPortionId: fraction60Id, quantity: 1 }, // 60/750 = 0.08 bottle
    ]);

    const bottleList = await server.app.inject({
      method: 'GET',
      url: '/stock/bottle',
      headers: { authorization: `Bearer ${deskToken}` },
    });
    const bp = bottleList.json().items.find((i: { id: string }) => i.id === fractionStockId);
    expect(bp.quantity).toBe(1.92);
  });
});
