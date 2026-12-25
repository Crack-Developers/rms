import cors from '@fastify/cors';
import Fastify, { type FastifyBaseLogger, type FastifyInstance } from 'fastify';
import { ZodError } from 'zod';
import { AppError } from './common/errors.js';
import { loadConfig, type AppConfig } from './config/env.js';
import { openDatabase, type SqliteDb } from './db/connection.js';
import { registerAuthRoutes } from './modules/auth/auth.routes.js';
import { registerBillingRoutes } from './modules/billing/billing.routes.js';
import { registerBranchRoutes } from './modules/branches/branches.routes.js';
import { registerFloorRoutes } from './modules/floor/floor.routes.js';
import { registerMenuRoutes } from './modules/menu/menu.routes.js';
import { registerOrderRoutes } from './modules/orders/orders.routes.js';
import { registerPrintingRoutes } from './modules/printing/printing.routes.js';
import { PrintingService } from './modules/printing/printing.service.js';
import { registerReportRoutes } from './modules/reports/reports.routes.js';
import { registerSetupRoutes } from './modules/setup/setup.routes.js';
import { registerStockRoutes } from './modules/stock/stock.routes.js';
import { registerSyncRoutes } from './modules/sync/sync.routes.js';
import { registerWaiterRoutes } from './modules/waiters/waiters.routes.js';
import { createRealtimeHub, type RealtimeHub } from './realtime/socket.js';

export interface CampbeeServer {
  app: FastifyInstance;
  db: SqliteDb;
  config: AppConfig;
  realtime: RealtimeHub;
  printingService: PrintingService;
  shutdown: () => Promise<void>;
}

export async function buildApp(configOverrides: Partial<Record<string, string>> = {}): Promise<CampbeeServer> {
  const config = loadConfig(configOverrides);
  const app = Fastify({ logger: { level: config.LOG_LEVEL } });
  const logger: FastifyBaseLogger = app.log;
  const db = openDatabase(config.resolvedDbPath, logger);

  await app.register(cors, { origin: true, credentials: true });

  // Allow empty JSON bodies (e.g. DELETE requests sent with Content-Type: application/json)
  app.removeContentTypeParser('application/json');
  app.addContentTypeParser('application/json', { parseAs: 'string' }, (_req, body, done) => {
    const text = typeof body === 'string' ? body.trim() : '';
    if (!text) return done(null, undefined);
    try {
      done(null, JSON.parse(text));
    } catch (err) {
      const parseErr = err as Error & { statusCode?: number };
      parseErr.statusCode = 400;
      done(parseErr, undefined);
    }
  });

  app.setErrorHandler((error, _request, reply) => {
    if (error instanceof AppError) {
      return reply.status(error.statusCode).send({
        error: error.code,
        message: error.message,
        details: error.details,
      });
    }
    if (error instanceof ZodError) {
      return reply.status(400).send({
        error: 'VALIDATION_ERROR',
        message: error.issues.map((i) => `${i.path.join('.') || 'field'}: ${i.message}`).join('; '),
        issues: error.issues,
      });
    }
    const fastifyErr = error as { statusCode?: number; message?: string };
    if (fastifyErr.statusCode && fastifyErr.statusCode < 500) {
      return reply.status(fastifyErr.statusCode).send({
        error: 'BAD_REQUEST',
        message: fastifyErr.message ?? 'Invalid request',
      });
    }
    logger.error({ err: error }, 'unhandled server error');
    return reply.status(500).send({
      error: 'INTERNAL_ERROR',
      message: 'An unexpected internal error occurred',
    });
  });

  const realtime = createRealtimeHub(app.server, db, config, logger);
  const printingService = new PrintingService(db, realtime, logger);

  registerSetupRoutes(app, db, config, realtime);
  registerAuthRoutes(app, db, config, realtime);
  registerBranchRoutes(app, db, config, realtime);
  const { runBackgroundSweeps } = registerFloorRoutes(app, db, config, realtime);
  registerMenuRoutes(app, db, config, realtime);
  registerOrderRoutes(app, db, config, realtime, printingService);
  registerBillingRoutes(app, db, config, realtime, printingService);
  registerPrintingRoutes(app, db, config, realtime, printingService);
  registerWaiterRoutes(app, db, config, realtime);
  registerReportRoutes(app, db, config);
  registerStockRoutes(app, db, config, realtime);
  const { runSyncSweep } = registerSyncRoutes(app, db, config, logger);

  const branchCount = (
    db.prepare('SELECT COUNT(*) as cnt FROM branches WHERE deleted_at IS NULL').get() as { cnt: number }
  ).cnt;
  if (branchCount === 0) {
    logger.warn('no branches provisioned — login is unavailable until one exists');
  }

  let sweepTimer: NodeJS.Timeout | null = null;
  let syncTimer: NodeJS.Timeout | null = null;

  if (config.NODE_ENV !== 'test') {
    printingService.startWorker(1500);
    sweepTimer = setInterval(() => {
      try {
        runBackgroundSweeps();
      } catch (err) {
        logger.error({ err }, 'background floor sweep failed');
      }
    }, 30_000);
    syncTimer = setInterval(() => {
      try {
        runSyncSweep();
      } catch (err) {
        logger.error({ err }, 'sync sweep failed');
      }
    }, 60_000);
  }

  async function shutdown(): Promise<void> {
    if (sweepTimer) clearInterval(sweepTimer);
    if (syncTimer) clearInterval(syncTimer);
    printingService.stopWorker();
    await realtime.close();
    await app.close();
    db.close();
  }

  return { app, db, config, realtime, printingService, shutdown };
}
