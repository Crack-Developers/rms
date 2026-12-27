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

const VIRTUAL_ADAPTER_PATTERN =
  /(vethernet|hyper-v|wsl|docker|virtualbox|vbox|vmware|vmnet|tailscale|zerotier|hamachi|wireguard|tun|tap|ppp|loopback|bluetooth|local area connection\*)/i;

function isPrivateLanIpv4(ip: string): boolean {
  const parts = ip.split('.').map(Number);
  if (parts.length !== 4 || parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) {
    return false;
  }
  const [a, b] = parts;
  return a === 10 || (a === 192 && b === 168) || (a === 172 && b >= 16 && b <= 31);
}

function ipRangeRank(ip: string): number {
  if (ip.startsWith('192.168.')) return 0;
  if (ip.startsWith('10.')) return 1;
  if (isPrivateLanIpv4(ip)) return 2;
  return 5;
}

function adapterRank(name: string): number {
  const lower = name.toLowerCase();
  if (VIRTUAL_ADAPTER_PATTERN.test(lower)) return 90;
  if (lower.includes('wi-fi') || lower.includes('wifi') || lower.startsWith('wlan')) return 0;
  if (lower.includes('ethernet') || lower.startsWith('eth') || lower.startsWith('en')) return 10;
  return 30;
}

export function selectPreferredLanIpv4(nets: NodeJS.Dict<os.NetworkInterfaceInfo[]>): string | null {
  const candidates: Array<{ address: string; score: number }> = [];
  for (const name of Object.keys(nets)) {
    const addrs = nets[name];
    if (!addrs) continue;
    const baseScore = adapterRank(name);
    for (const addr of addrs) {
      if (addr.family !== 'IPv4' || addr.internal) continue;
      if (addr.address.startsWith('169.254.') || addr.address.startsWith('0.')) continue;
      candidates.push({
        address: addr.address,
        score: baseScore + ipRangeRank(addr.address),
      });
    }
  }
  candidates.sort((a, b) => a.score - b.score);
  return candidates[0]?.address ?? null;
}

export function detectLanIpv4(): string | null {
  return selectPreferredLanIpv4(os.networkInterfaces());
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
