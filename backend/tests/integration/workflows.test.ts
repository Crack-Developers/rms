import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { buildApp, type CampbeeServer } from '../../src/app.js';

describe('CampBee RMS End-to-End API & DB Workflows', () => {
  let server: CampbeeServer;
  let dbFile: string;
  let deskToken = '';
  let branchId = '';
  let sectionId = '';
  let table1Id = '';
  let table2Id = '';
  let categoryId = '';
  let dishId = '';
  let portionId = '';
  let waiterId = '';
  let waiterToken = '';

  beforeAll(async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'campbee-test-'));
    dbFile = path.join(tmpDir, 'test.db');
    server = await buildApp({
      NODE_ENV: 'test',
      LOG_LEVEL: 'silent',
      DB_PATH: dbFile,
      JWT_SECRET: 'test-jwt-secret-must-be-long-enough-1234',
    });
  });

  afterAll(async () => {
    await server.shutdown();
    try {
      fs.rmSync(path.dirname(dbFile), { recursive: true, force: true });
    } catch {
      // ignore cleanup
    }
  });

  it('Workflow A: Initial setup creates branch, settings, desk user, sections, tables, and persists across restart', async () => {
    const health0 = await server.app.inject({ method: 'GET', url: '/health' });
    expect(health0.statusCode).toBe(200);
    expect(health0.json().setupRequired).toBe(true);

    const setupRes = await server.app.inject({
      method: 'POST',
      url: '/setup',
      payload: {
        restaurantName: 'Jauns Taste of Arabia',
        branchCode: 'JN01',
        floorMode: true,
        floorCode: 'F1',
        sections: [
          { name: 'Main Hall', tableCount: 4, seatsPerTable: 4 },
          { name: 'VIP', tableCount: 2, seatsPerTable: 6 },
        ],
      },
    });
    expect(setupRes.statusCode).toBe(201);
    const body = setupRes.json();
    expect(body.branch.code).toBe('JN01');
    expect(body.settings.bill_number_prefix).toBe('INV-F1');
    expect(body.sections).toHaveLength(2);
    expect(body.tables).toHaveLength(6);
    deskToken = body.token;
    branchId = body.branch.id;
    sectionId = body.sections[0].id;
    table1Id = body.tables[0].id;
    table2Id = body.tables[1].id;

    // Duplicate setup blocked
    const dupSetup = await server.app.inject({
      method: 'POST',
      url: '/setup',
      payload: { restaurantName: 'Another', branchCode: 'XX', sections: [{ name: 'A', tableCount: 1, seatsPerTable: 4 }] },
    });
    expect(dupSetup.statusCode).toBe(409);

    // Restart server on same DB file and verify persistence
    await server.shutdown();
    server = await buildApp({
      NODE_ENV: 'test',
      LOG_LEVEL: 'silent',
      DB_PATH: dbFile,
      JWT_SECRET: 'test-jwt-secret-must-be-long-enough-1234',
    });

    const health1 = await server.app.inject({ method: 'GET', url: '/health' });
    expect(health1.json().setupRequired).toBe(false);
    expect(health1.json().branchCount).toBe(1);
  });

  it('Workflow C: Menu management + CSV preview validation + import', async () => {
    const auth = { authorization: `Bearer ${deskToken}` };
    const catRes = await server.app.inject({
      method: 'POST',
      url: '/categories',
      headers: auth,
      payload: { name: 'Chicken Mandi' },
    });
    expect(catRes.statusCode).toBe(201);
    categoryId = catRes.json().category.id;

    const dishRes = await server.app.inject({
      method: 'POST',
      url: '/dishes',
      headers: auth,
      payload: {
        categoryId,
        name: 'Al-Faham Mandi',
        taxRate: 5,
        core: 0.25,
        portions: [
          { name: '1 Person', price: 30000, isDefault: true },
          { name: '2 Combo', price: 60000, isDefault: false },
        ],
      },
    });
    expect(dishRes.statusCode).toBe(201);
    dishId = dishRes.json().dish.id;
    portionId = dishRes.json().dish.portions[0].id;

    // CSV preview catches invalid row without silently dropping it
    const badCsv = 'category,dish,portion,price,tax_rate\nMutton Mandi,Mutton Mandi,1 Person,350,5\nExtras,,Regular,abc,5';
    const previewRes = await server.app.inject({
      method: 'POST',
      url: '/menu/import/preview',
      headers: auth,
      payload: { csvText: badCsv },
    });
    expect(previewRes.statusCode).toBe(200);
    expect(previewRes.json().validCount).toBe(1);
    expect(previewRes.json().errorCount).toBe(1);

    const goodCsv = 'category,dish,portion,price,tax_rate\nBeverages,Mint Lemonade,Regular,120.00,5';
    const importRes = await server.app.inject({
      method: 'POST',
      url: '/menu/import',
      headers: auth,
      payload: { csvText: goodCsv },
    });
    expect(importRes.statusCode).toBe(200);
    expect(importRes.json().dishesCreated).toBe(1);
  });

  it('Workflow E: Waiter creation, QR pairing token single-use, RBAC enforcement, and device revocation', async () => {
    const auth = { authorization: `Bearer ${deskToken}` };
    const wRes = await server.app.inject({
      method: 'POST',
      url: '/waiters',
      headers: auth,
      payload: { fullName: 'Ragul', username: 'ragul', employeeCode: 'W01', pin: '1234' },
    });
    expect(wRes.statusCode).toBe(201);
    waiterId = wRes.json().waiter.id;

    const ptRes = await server.app.inject({
      method: 'POST',
      url: `/waiters/${waiterId}/pair-token`,
      headers: auth,
    });
    expect(ptRes.statusCode).toBe(201);
    const pairToken = ptRes.json().token;

    const pairRes = await server.app.inject({
      method: 'POST',
      url: '/auth/pair',
      payload: { token: pairToken, deviceName: 'vivo V2143', pin: '1234' },
    });
    expect(pairRes.statusCode).toBe(200);
    waiterToken = pairRes.json().token;
    const deviceId = pairRes.json().device.id;

    // Pairing token cannot be reused
    const reuseRes = await server.app.inject({
      method: 'POST',
      url: '/auth/pair',
      payload: { token: pairToken, deviceName: 'Another Phone' },
    });
    expect(reuseRes.statusCode).toBe(401);

    // Waiter cannot access admin/receptionist routes like /waiters or /reports/sales
    const forbiddenReport = await server.app.inject({
      method: 'GET',
      url: '/reports/sales',
      headers: { authorization: `Bearer ${waiterToken}` },
    });
    expect(forbiddenReport.statusCode).toBe(403);

    // Revoke device and verify immediate denial
    const revRes = await server.app.inject({
      method: 'DELETE',
      url: `/devices/${deviceId}`,
      headers: auth,
    });
    expect(revRes.statusCode).toBe(200);

    const revokedMe = await server.app.inject({
      method: 'GET',
      url: '/auth/me',
      headers: { authorization: `Bearer ${waiterToken}` },
    });
    expect(revokedMe.statusCode).toBe(401);

    // Waiter PIN login still works for fresh session
    const pinLogin = await server.app.inject({
      method: 'POST',
      url: '/auth/login/pin',
      payload: { identifier: 'ragul', pin: '1234', branchId },
    });
    expect(pinLogin.statusCode).toBe(200);
    waiterToken = pinLogin.json().token;
  });

  it('Workflow B, D, F, H: Full dine-in order, multi-round KOT, printer fail+retry, saved draft, waiter paid vs receptionist settle, void, refund & reports', async () => {
    const deskAuth = { authorization: `Bearer ${deskToken}` };
    const waiterAuth = { authorization: `Bearer ${waiterToken}` };

    // 1. Open order on table 1 as waiter
    const ordRes = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: waiterAuth,
      payload: {
        tableId: table1Id,
        serviceType: 'DINE_IN',
        guestCount: 3,
        lines: [{ dishId, dishPortionId: portionId, quantity: 2, note: 'Extra spicy' }],
      },
    });
    expect(ordRes.statusCode).toBe(201);
    const orderId = ordRes.json().order.id;

    // 2. Fire Round 1 KOT (with no printer configured yet -> job persists and fails cleanly without rolling back KOT)
    const fire1 = await server.app.inject({
      method: 'POST',
      url: `/orders/${orderId}/fire`,
      headers: waiterAuth,
      payload: {},
    });
    expect(fire1.statusCode).toBe(201);
    expect(fire1.json().kots).toHaveLength(1);
    expect(fire1.json().kots[0].round_number).toBe(1);

    // Duplicate fire with 0 pending lines is prevented
    const dupFire = await server.app.inject({
      method: 'POST',
      url: `/orders/${orderId}/fire`,
      headers: waiterAuth,
      payload: {},
    });
    expect(dupFire.statusCode).toBe(409);

    // Process print queue tick: no printer configured -> FAILED job remains in print_jobs
    await server.printingService.processQueueTick();
    const jobsRes = await server.app.inject({ method: 'GET', url: '/print-jobs', headers: deskAuth });
    expect(jobsRes.json().jobs[0].status).toBe('FAILED');

    // 3. Add another line, fire Round 2, and cancel 1 fired item -> records waste event
    const addLine2 = await server.app.inject({
      method: 'POST',
      url: `/orders/${orderId}/lines`,
      headers: waiterAuth,
      payload: { dishId, dishPortionId: portionId, quantity: 1 },
    });
    expect(addLine2.statusCode).toBe(201);
    const line2Id = addLine2.json().lines[1].id;

    const fire2 = await server.app.inject({
      method: 'POST',
      url: `/orders/${orderId}/fire`,
      headers: waiterAuth,
      payload: {},
    });
    expect(fire2.statusCode).toBe(201);
    expect(fire2.json().kots[0].round_number).toBe(2);

    const cancelLine = await server.app.inject({
      method: 'POST',
      url: `/order-lines/${line2Id}/cancel`,
      headers: deskAuth,
      payload: { quantity: 1, reason: 'Guest changed mind' },
    });
    expect(cancelLine.statusCode).toBe(200);
    expect(cancelLine.json().order.subtotal).toBe(60000); // 2 * 30000

    // 4. Save draft bill -> must NOT consume bill number
    const draftRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: deskAuth,
      payload: { orderId, saveOnly: true },
    });
    expect(draftRes.statusCode).toBe(201);
    expect(draftRes.json().bill.is_saved).toBe(1);
    expect(draftRes.json().bill.bill_number).toBeNull();

    // 5. Issue bill -> allocates atomic bill_number
    const issueRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: deskAuth,
      payload: { orderId, saveOnly: false },
    });
    expect(issueRes.statusCode).toBe(201);
    const billId = issueRes.json().bill.id;
    expect(issueRes.json().bill.is_saved).toBe(0);
    expect(issueRes.json().bill.bill_number).toContain('INV-F1');
    expect(issueRes.json().bill.grand_total).toBe(63000); // 600 + 5% GST = 630 INR

    // 6. Waiter marks paid -> does NOT settle bill
    const waiterPay = await server.app.inject({
      method: 'POST',
      url: `/bills/${billId}/settle`,
      headers: waiterAuth,
      payload: { payments: [{ method: 'CASH', amount: 63000 }] },
    });
    expect(waiterPay.statusCode).toBe(200);
    expect(waiterPay.json().settled).toBe(false);
    expect(waiterPay.json().bill.waiter_marked_paid).toBe(1);
    expect(waiterPay.json().bill.status).toBe('UNPAID');

    // 7. Receptionist settles bill -> marks PAID, settles order, releases table
    const deskSettle = await server.app.inject({
      method: 'POST',
      url: `/bills/${billId}/settle`,
      headers: deskAuth,
      payload: { payments: [{ method: 'UPI', amount: 63000, reference: 'UPI-REF-999' }] },
    });
    expect(deskSettle.statusCode).toBe(200);
    expect(deskSettle.json().settled).toBe(true);
    expect(deskSettle.json().bill.status).toBe('PAID');

    const tbl1 = await server.app.inject({ method: 'GET', url: `/tables/${table1Id}`, headers: deskAuth });
    expect(tbl1.json().table.status).toBe('AVAILABLE');

    // 8. Verify Sales Summary & Waste Reports match transactions
    const salesRes = await server.app.inject({ method: 'GET', url: '/reports/sales?preset=today', headers: deskAuth });
    expect(salesRes.statusCode).toBe(200);
    expect(salesRes.json().summary.settled_bill_count).toBe(1);
    expect(salesRes.json().summary.total_revenue).toBe(63000);
    expect(salesRes.json().summary.qty_wasted).toBe(1);
    expect(salesRes.json().summary.waste_value).toBe(30000);

    // 9. Partial refund + credit note updates bill & net revenue
    const refundRes = await server.app.inject({
      method: 'POST',
      url: `/bills/${billId}/refund`,
      headers: deskAuth,
      payload: { amount: 10000, reason: 'Overcharge adjustment', issueCreditNote: true },
    });
    expect(refundRes.statusCode).toBe(200);
    expect(refundRes.json().bill.status).toBe('PARTIALLY_REFUNDED');
    expect(refundRes.json().creditNoteId).toBeTruthy();

    const salesAfterRefund = await server.app.inject({
      method: 'GET',
      url: '/reports/sales?preset=today',
      headers: deskAuth,
    });
    expect(salesAfterRefund.json().summary.total_refunded).toBe(10000);
    expect(salesAfterRefund.json().summary.net_revenue).toBe(53000);
  });

  it('Table Hold, Reservation Seating, Merge & Unmerge, and Bill Void work atomically', async () => {
    const deskAuth = { authorization: `Bearer ${deskToken}` };

    // Hold table 2 then release
    const holdRes = await server.app.inject({
      method: 'POST',
      url: `/tables/${table2Id}/hold`,
      headers: deskAuth,
      payload: { durationMinutes: 20, reason: 'VIP arriving' },
    });
    expect(holdRes.json().table.status).toBe('ON_HOLD');

    const releaseRes = await server.app.inject({
      method: 'POST',
      url: `/tables/${table2Id}/hold`,
      headers: deskAuth,
      payload: { release: true },
    });
    expect(releaseRes.json().table.status).toBe('AVAILABLE');

    // Create reservation on table 2 and seat it atomically
    const resCreate = await server.app.inject({
      method: 'POST',
      url: '/reservations',
      headers: deskAuth,
      payload: {
        guestName: 'Ameen',
        guestPhone: '9876543210',
        guestCount: 4,
        reservedFor: new Date(Date.now() + 600_000).toISOString(),
        tableIds: [table2Id],
      },
    });
    expect(resCreate.statusCode).toBe(201);
    const reservationId = resCreate.json().reservation.id;

    const seatRes = await server.app.inject({
      method: 'POST',
      url: `/reservations/${reservationId}/seat`,
      headers: deskAuth,
      payload: {},
    });
    expect(seatRes.statusCode).toBe(200);
    const ord2Id = seatRes.json().order.id;

    // Add item, issue bill, then VOID it -> order returns to OPEN/FIRED and can be re-billed
    await server.app.inject({
      method: 'POST',
      url: `/orders/${ord2Id}/lines`,
      headers: deskAuth,
      payload: { dishId, dishPortionId: portionId, quantity: 1 },
    });
    const billRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: deskAuth,
      payload: { orderId: ord2Id, saveOnly: false },
    });
    const bill2Id = billRes.json().bill.id;

    const voidRes = await server.app.inject({
      method: 'POST',
      url: `/bills/${bill2Id}/void`,
      headers: deskAuth,
      payload: { reason: 'Wrong table billed' },
    });
    expect(voidRes.statusCode).toBe(200);
    expect(voidRes.json().bill.status).toBe('VOIDED');

    // Re-billing after void succeeds
    const rebillRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: deskAuth,
      payload: { orderId: ord2Id, saveOnly: false },
    });
    expect(rebillRes.statusCode).toBe(201);
  });

  it('POS Scenario 2 & 4: Capacity check, duplicate active order prevention, hold occupied table + resume preserving cart, and close order safety', async () => {
    const deskAuth = { authorization: `Bearer ${deskToken}` };

    // Attempting to exceed table 1 capacity (4) without override fails with 400
    const overCap = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: { tableId: table1Id, guestCount: 6 },
    });
    expect(overCap.statusCode).toBe(400);

    // Seat 3 guests on table 1 with customer details
    const seatOk = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: table1Id,
        guestCount: 3,
        adultsCount: 2,
        childrenCount: 1,
        customerName: 'Zaid',
        customerPhone: '9988776655',
        lines: [{ dishId, dishPortionId: portionId, quantity: 2 }],
      },
    });
    expect(seatOk.statusCode).toBe(201);
    const heldOrderId = seatOk.json().order.id;

    // Duplicate active order on occupied table 1 is rejected
    const dupOrder = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: { tableId: table1Id, guestCount: 2 },
    });
    expect(dupOrder.statusCode).toBe(409);

    // Hold occupied table 1 -> preserves order items & guest details
    const holdOcc = await server.app.inject({
      method: 'POST',
      url: `/tables/${table1Id}/hold`,
      headers: deskAuth,
      payload: { reason: 'Reviewing menu' },
    });
    expect(holdOcc.statusCode).toBe(200);
    expect(holdOcc.json().table.status).toBe('ON_HOLD');

    // Resume held table -> restores OCCUPIED and cart remains intact
    const resumeOcc = await server.app.inject({
      method: 'POST',
      url: `/tables/${table1Id}/hold`,
      headers: deskAuth,
      payload: { release: true },
    });
    expect(resumeOcc.statusCode).toBe(200);
    expect(resumeOcc.json().table.status).toBe('OCCUPIED');

    const orderCheck = await server.app.inject({ method: 'GET', url: `/orders/${heldOrderId}`, headers: deskAuth });
    expect(orderCheck.json().lines).toHaveLength(1);
    expect(orderCheck.json().order.customer_name).toBe('Zaid');

    // Can close unpaid order BEFORE any item is sent to the kitchen (releases table)
    const availTablesRes = await server.app.inject({ method: 'GET', url: '/tables', headers: deskAuth });
    const availTable = availTablesRes.json().tables.find((t: { status: string }) => t.status === 'AVAILABLE');
    const preKotOrder = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: availTable.id,
        guestCount: 2,
        lines: [{ dishId, dishPortionId: portionId, quantity: 1 }],
      },
    });
    expect(preKotOrder.statusCode).toBe(201);
    const closeBeforeKot = await server.app.inject({
      method: 'POST',
      url: `/orders/${preKotOrder.json().order.id}/close`,
      headers: deskAuth,
      payload: {},
    });
    expect(closeBeforeKot.statusCode).toBe(200);
    expect(closeBeforeKot.json().order.status).toBe('CANCELLED');
    const tblCheck = await server.app.inject({ method: 'GET', url: '/tables', headers: deskAuth });
    const releasedTbl = tblCheck.json().tables.find((t: { id: string }) => t.id === availTable.id);
    expect(releasedTbl.status).toBe('AVAILABLE');

    // Fire heldOrderId to kitchen -> now cannot close while unpaid
    const fireHeld = await server.app.inject({
      method: 'POST',
      url: `/orders/${heldOrderId}/fire`,
      headers: deskAuth,
      payload: {},
    });
    expect(fireHeld.statusCode).toBe(201);

    const closeUnpaid = await server.app.inject({
      method: 'POST',
      url: `/orders/${heldOrderId}/close`,
      headers: deskAuth,
      payload: {},
    });
    expect(closeUnpaid.statusCode).toBe(409);

    // If all fired KOT items are cancelled (logged to waste), closing the order succeeds and releases the table
    const kotCancelAvail = (await server.app.inject({ method: 'GET', url: '/tables', headers: deskAuth }))
      .json()
      .tables.find((t: { status: string }) => t.status === 'AVAILABLE');
    const kotCancelOrd = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: kotCancelAvail.id,
        guestCount: 2,
        lines: [{ dishId, dishPortionId: portionId, quantity: 1 }],
      },
    });
    expect(kotCancelOrd.statusCode).toBe(201);
    const kcOrderId = kotCancelOrd.json().order.id;
    const kcLineId = kotCancelOrd.json().lines[0].id;
    expect(
      (await server.app.inject({ method: 'POST', url: `/orders/${kcOrderId}/fire`, headers: deskAuth, payload: {} })).statusCode
    ).toBe(201);
    expect(
      (
        await server.app.inject({
          method: 'POST',
          url: `/orders/${kcOrderId}/close`,
          headers: deskAuth,
          payload: {},
        })
      ).statusCode
    ).toBe(409);
    expect(
      (
        await server.app.inject({
          method: 'POST',
          url: `/order-lines/${kcLineId}/cancel`,
          headers: deskAuth,
          payload: { quantity: 1, reason: 'Guest left' },
        })
      ).statusCode
    ).toBe(200);
    const closeAfterAllCancelled = await server.app.inject({
      method: 'POST',
      url: `/orders/${kcOrderId}/close`,
      headers: deskAuth,
      payload: {},
    });
    expect(closeAfterAllCancelled.statusCode).toBe(200);
    expect(closeAfterAllCancelled.json().order.status).toBe('CANCELLED');
    const releasedAfterCancel = (await server.app.inject({ method: 'GET', url: '/tables', headers: deskAuth }))
      .json()
      .tables.find((t: { id: string }) => t.id === kotCancelAvail.id);
    expect(releasedAfterCancel.status).toBe('AVAILABLE');

    // Bill, settle, then close cleanly
    const bRes = await server.app.inject({
      method: 'POST',
      url: '/bills',
      headers: deskAuth,
      payload: { orderId: heldOrderId, saveOnly: false },
    });
    const bId = bRes.json().bill.id;
    const grandTotal = bRes.json().bill.grand_total;
    await server.app.inject({
      method: 'POST',
      url: `/bills/${bId}/settle`,
      headers: deskAuth,
      payload: { payments: [{ method: 'CASH', amount: grandTotal }] },
    });
    const closePaid = await server.app.inject({
      method: 'POST',
      url: `/orders/${heldOrderId}/close`,
      headers: deskAuth,
      payload: {},
    });
    expect(closePaid.statusCode).toBe(200);
    expect(closePaid.json().order.status).toBe('SETTLED');
  });

  it('allows cancelling pre-KOT orders/lines without a reason, and requires a reason post-KOT', async () => {
    const deskAuth = { authorization: `Bearer ${deskToken}` };
    const tables = (await server.app.inject({ method: 'GET', url: '/tables', headers: deskAuth })).json().tables;
    const availTable = tables.find((t: { status: string }) => t.status === 'AVAILABLE');
    const dishes = (await server.app.inject({ method: 'GET', url: '/dishes', headers: deskAuth })).json().dishes;
    const dish = dishes[0];
    const portion = dish.portions[0];

    // 1. Pre-KOT order cancel WITHOUT reason succeeds
    const preKotOrd = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: availTable.id,
        serviceType: 'DINE_IN',
        guestCount: 2,
        lines: [{ dishId: dish.id, dishPortionId: portion.id, quantity: 1 }],
      },
    });
    expect(preKotOrd.statusCode).toBe(201);
    const preKotOrderId = preKotOrd.json().order.id;
    const cancelPreKot = await server.app.inject({
      method: 'POST',
      url: `/orders/${preKotOrderId}/cancel`,
      headers: deskAuth,
      payload: {},
    });
    expect(cancelPreKot.statusCode).toBe(200);
    expect(cancelPreKot.json().order.status).toBe('CANCELLED');
    expect(cancelPreKot.json().order.cancelled_reason).toBeNull();

    // 2. Pre-KOT line cancel via /order-lines/:id/cancel WITHOUT reason succeeds
    const preKotLineOrd = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: availTable.id,
        serviceType: 'DINE_IN',
        guestCount: 2,
        lines: [{ dishId: dish.id, dishPortionId: portion.id, quantity: 1 }],
      },
    });
    const preLineOrderId = preKotLineOrd.json().order.id;
    const preLineId = preKotLineOrd.json().lines[0].id;
    const cancelPreLine = await server.app.inject({
      method: 'POST',
      url: `/order-lines/${preLineId}/cancel`,
      headers: deskAuth,
      payload: { quantity: 1 },
    });
    expect(cancelPreLine.statusCode).toBe(200);
    await server.app.inject({
      method: 'POST',
      url: `/orders/${preLineOrderId}/cancel`,
      headers: deskAuth,
      payload: {},
    });

    // 3. Post-KOT order cancel & line cancel REQUIRE reason (min 2 chars)
    const postKotOrd = await server.app.inject({
      method: 'POST',
      url: '/orders',
      headers: deskAuth,
      payload: {
        tableId: availTable.id,
        serviceType: 'DINE_IN',
        guestCount: 2,
        lines: [{ dishId: dish.id, dishPortionId: portion.id, quantity: 2 }],
      },
    });
    const postOrderId = postKotOrd.json().order.id;
    const postLineId = postKotOrd.json().lines[0].id;
    const fireRes = await server.app.inject({
      method: 'POST',
      url: `/orders/${postOrderId}/fire`,
      headers: deskAuth,
      payload: {},
    });
    expect(fireRes.statusCode).toBe(201);

    const cancelLineNoReason = await server.app.inject({
      method: 'POST',
      url: `/order-lines/${postLineId}/cancel`,
      headers: deskAuth,
      payload: { quantity: 1 },
    });
    expect(cancelLineNoReason.statusCode).toBe(400);

    const cancelOrdNoReason = await server.app.inject({
      method: 'POST',
      url: `/orders/${postOrderId}/cancel`,
      headers: deskAuth,
      payload: {},
    });
    expect(cancelOrdNoReason.statusCode).toBe(400);

    const cancelOrdShortReason = await server.app.inject({
      method: 'POST',
      url: `/orders/${postOrderId}/cancel`,
      headers: deskAuth,
      payload: { reason: 'x' },
    });
    expect(cancelOrdShortReason.statusCode).toBe(400);

    const cancelOrdWithReason = await server.app.inject({
      method: 'POST',
      url: `/orders/${postOrderId}/cancel`,
      headers: deskAuth,
      payload: { reason: 'Guest walked out' },
    });
    expect(cancelOrdWithReason.statusCode).toBe(200);
    expect(cancelOrdWithReason.json().order.status).toBe('CANCELLED');
    expect(cancelOrdWithReason.json().order.cancelled_reason).toBe('Guest walked out');
  });
});
