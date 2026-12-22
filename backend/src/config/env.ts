import os from 'node:os';
import path from 'node:path';
import dotenv from 'dotenv';
import { z } from 'zod';

dotenv.config();

const EnvSchema = z.object({
  PORT: z.coerce.number().int().min(1).max(65535).default(3001),
  HOST: z.string().default('0.0.0.0'),
  NODE_ENV: z.enum(['development', 'production', 'test']).default('development'),
  LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'trace', 'silent']).default('info'),
  DB_PATH: z.string().default('./data/campbee.db'),
  JWT_SECRET: z.string().min(16).default('campbee-rms-local-dev-secret-key-change-me'),
  JWT_EXPIRES_IN: z.string().default('7d'),
  DEVICE_TOKEN_EXPIRES_IN: z.string().default('365d'),
  CLOUD_DATABASE_URL: z.string().optional().default(''),
  APP_VERSION: z.string().default('1.0.0'),
});

export type AppConfig = z.infer<typeof EnvSchema> & {
  resolvedDbPath: string;
  lanIp: string | null;
};

export function detectLanIpv4(): string | null {
  const nets = os.networkInterfaces();
  for (const name of Object.keys(nets)) {
    const addrs = nets[name];
    if (!addrs) continue;
    for (const addr of addrs) {
      if (addr.family === 'IPv4' && !addr.internal) {
        return addr.address;
      }
    }
  }
  return null;
}

export function loadConfig(overrides: Partial<Record<string, string>> = {}): AppConfig {
  const parsed = EnvSchema.parse({ ...process.env, ...overrides });
  const resolvedDbPath =
    parsed.DB_PATH === ':memory:'
      ? ':memory:'
      : path.isAbsolute(parsed.DB_PATH)
        ? parsed.DB_PATH
        : path.resolve(process.cwd(), parsed.DB_PATH);

  return {
    ...parsed,
    resolvedDbPath,
    lanIp: detectLanIpv4(),
  };
}
