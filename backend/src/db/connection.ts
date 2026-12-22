import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import Database from 'better-sqlite3';
import type { FastifyBaseLogger } from 'fastify';

export type SqliteDb = Database.Database;

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

export function resolveMigrationsDir(): string {
  const candidates = [
    path.resolve(process.cwd(), '../database/migrations'),
    path.resolve(process.cwd(), 'database/migrations'),
    path.resolve(__dirname, '../../../database/migrations'),
  ];
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  throw new Error(`Unable to locate database/migrations directory from ${process.cwd()}`);
}

export function openDatabase(dbPath: string, logger?: FastifyBaseLogger): SqliteDb {
  if (dbPath !== ':memory:') {
    fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  }

  const db = new Database(dbPath);
  db.pragma('foreign_keys = ON');
  if (dbPath !== ':memory:') {
    db.pragma('journal_mode = WAL');
  }
  db.pragma('synchronous = NORMAL');
  db.pragma('busy_timeout = 5000');

  logger?.info({ path: dbPath }, 'sqlite opened');
  runMigrations(db, logger);
  return db;
}

export function runMigrations(db: SqliteDb, logger?: FastifyBaseLogger): void {
  db.exec(`
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version    INTEGER PRIMARY KEY,
      name       TEXT NOT NULL,
      applied_at TEXT NOT NULL
    );
  `);

  const applied = new Set<number>(
    (db.prepare('SELECT version FROM schema_migrations').all() as Array<{ version: number }>).map(
      (r) => r.version
    )
  );

  const migrationsDir = resolveMigrationsDir();
  const files = fs
    .readdirSync(migrationsDir)
    .filter((f) => /^\d+_.*\.sql$/.test(f))
    .sort();

  for (const file of files) {
    const match = file.match(/^(\d+)_(.*)\.sql$/);
    if (!match) continue;
    const version = Number(match[1]);
    const name = match[2];
    if (applied.has(version)) continue;

    const sql = fs.readFileSync(path.join(migrationsDir, file), 'utf-8');
    const apply = db.transaction(() => {
      db.exec(sql);
      db.prepare('INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?)').run(
        version,
        name,
        new Date().toISOString()
      );
    });
    apply.immediate();
    logger?.info({ version, name }, 'migration applied');
  }
}

export function withTransaction<T>(db: SqliteDb, fn: () => T): T {
  const tx = db.transaction(fn);
  return tx.immediate();
}

export function checkDatabaseIntegrity(db: SqliteDb): { ok: boolean; result: string } {
  const row = db.prepare('PRAGMA integrity_check').get() as { integrity_check: string } | undefined;
  const result = row?.integrity_check ?? 'unknown';
  return { ok: result === 'ok', result };
}
