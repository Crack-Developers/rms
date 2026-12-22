import assert from 'node:assert/strict';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const root = path.resolve(import.meta.dirname, '..');
const { buildApp } = await import(pathToFileURL(path.join(root, 'backend/dist/app.js')).href);
const { io } = await import(pathToFileURL(path.join(root, 'backend/node_modules/socket.io-client/build/esm/index.js')).href);

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'campbee-e2e-'));
const dbPath = path.join(tmpDir, 'e2e.db');

const server = await buildApp({
  NODE_ENV: 'test',
  LOG_LEVEL: 'silent',
  DB_PATH: dbPath,
  PORT: '3456',
  HOST: '127.0.0.1',
  JWT_SECRET: 'e2e-live-smoke-secret-key-min-32-chars',
});

const address = await server.app.listen({ port: 0, host: '127.0.0.1' });

try {
  // 1. Setup
  const setupRes = await fetch(`${address}/setup`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      restaurantName: 'CampBee Live E2E',
      branchCode: 'E2E1',
      sections: [{ name: 'Main Hall', tableCount: 2, seatsPerTable: 4 }],
    }),
  });
  assert.equal(setupRes.status, 201);
  const setupBody = await setupRes.json();
  const token = setupBody.token;
  const tableId = setupBody.tables[0].id;
  const headers = { 'content-type': 'application/json', authorization: `Bearer ${token}` };

  // 2. Socket.IO real-time listener
  const receivedEvents = [];
  const socket = io(address, { auth: { token }, transports: ['websocket'] });
  await new Promise((resolve, reject) => {
    socket.on('connect', resolve);
    socket.on('connect_error', reject);
  });
  socket.on('kot:fired', (p) => receivedEvents.push({ name: 'kot:fired', p }));
  socket.on('kot:print_result', (p) => receivedEvents.push({ name: 'kot:print_result', p }));
  socket.on('bill:settled', (p) => receivedEvents.push({ name: 'bill:settled', p }));

  // 3. Create Category & Dish
  const catRes = await fetch(`${address}/categories`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ name: 'Mandi' }),
  });
  const catId = (await catRes.json()).category.id;

  const dishRes = await fetch(`${address}/dishes`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      categoryId: catId,
      name: 'Chicken Mandi',
      taxRate: 5,
      portions: [{ name: 'Half', price: 45000, isDefault: true }],
    }),
  });
  const dish = (await dishRes.json()).dish;
  const portionId = dish.portions[0].id;

  // 4. Configure LAN printer pointing to a closed port first (simulates disconnected printer)
  const closedServer = net.createServer();
  await new Promise((r) => closedServer.listen(0, '127.0.0.1', r));
  const printerPort = closedServer.address().port;
  await new Promise((r) => closedServer.close(r));

  const prnRes = await fetch(`${address}/printers`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      name: 'Kitchen TCP',
      connectionType: 'LAN',
      ipAddress: '127.0.0.1',
      port: printerPort,
      role: 'KOT_AND_BILL',
      isDefaultKot: true,
      isDefaultBill: true,
    }),
  });
  assert.equal(prnRes.status, 201);

  // 5. Open order & fire KOT while printer is offline
  const ordRes = await fetch(`${address}/orders`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      tableId,
      guestCount: 2,
      lines: [{ dishId: dish.id, dishPortionId: portionId, quantity: 1 }],
    }),
  });
  const orderId = (await ordRes.json()).order.id;

  const fireRes = await fetch(`${address}/orders/${orderId}/fire`, {
    method: 'POST',
    headers,
    body: JSON.stringify({}),
  });
  assert.equal(fireRes.status, 201);

  // Trigger print worker attempts (3 attempts -> FAILED)
  for (let i = 0; i < 6; i++) {
    await new Promise((r) => setTimeout(r, 80));
    server.db.prepare("UPDATE print_jobs SET next_attempt_at = NULL WHERE status = 'QUEUED'").run();
    await server.printingService.processQueueTick();
    const curJobs = (await (await fetch(`${address}/print-jobs`, { headers })).json()).jobs;
    if (curJobs[0]?.status === 'FAILED') break;
  }

  let jobs = (await (await fetch(`${address}/print-jobs`, { headers })).json()).jobs;
  assert.equal(jobs[0].status, 'FAILED');
  const failedJobId = jobs[0].id;

  // 6. Reconnect printer (bind TCP listener), retry job, verify ESC/POS bytes arrive
  const receivedChunks = [];
  const livePrinter = net.createServer((sock) => {
    sock.on('data', (chunk) => receivedChunks.push(chunk));
  });
  await new Promise((r) => livePrinter.listen(printerPort, '127.0.0.1', r));

  const retryRes = await fetch(`${address}/print-jobs/${failedJobId}/retry`, {
    method: 'POST',
    headers,
    body: JSON.stringify({}),
  });
  assert.equal(retryRes.status, 200);
  await server.printingService.processQueueTick();

  jobs = (await (await fetch(`${address}/print-jobs`, { headers })).json()).jobs;
  assert.equal(jobs[0].status, 'PRINTED');
  const printedBytes = Buffer.concat(receivedChunks).toString('utf8');
  assert.ok(printedBytes.includes('Chicken Mandi'), 'ESC/POS ticket contains dish name');

  // 7. Issue & settle bill
  const billRes = await fetch(`${address}/bills`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ orderId, saveOnly: false }),
  });
  const bill = (await billRes.json()).bill;

  const settleRes = await fetch(`${address}/bills/${bill.id}/settle`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ payments: [{ method: 'UPI', amount: bill.grand_total }] }),
  });
  assert.equal((await settleRes.json()).settled, true);

  await new Promise((r) => setTimeout(r, 150));
  assert.ok(receivedEvents.some((e) => e.name === 'kot:fired'), 'Socket received kot:fired');
  assert.ok(receivedEvents.some((e) => e.name === 'bill:settled'), 'Socket received bill:settled');

  await new Promise((r) => livePrinter.close(r));
  socket.disconnect();
  console.log('E2E Live HTTP + Socket.IO + TCP ESC/POS Printer smoke test PASSED!');
} finally {
  await server.shutdown();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
