import type { SqliteDb } from '../db/connection.js';
import { BadRequestError } from './errors.js';
import { type BillNumberPeriod, getBillSequencePeriod, nowIso } from './time.js';

export type SequenceType = 'BILL' | 'ORDER' | 'KOT';

export function nextSequence(
  db: SqliteDb,
  branchId: string,
  sequenceType: SequenceType,
  period = 'ALL'
): number {
  const ts = nowIso();
  const row = db
    .prepare(
      `INSERT INTO sequences (branch_id, sequence_type, period, last_number, updated_at)
       VALUES (?, ?, ?, 1, ?)
       ON CONFLICT(branch_id, sequence_type, period)
       DO UPDATE SET last_number = last_number + 1, updated_at = excluded.updated_at
       RETURNING last_number`
    )
    .get(branchId, sequenceType, period, ts) as { last_number: number };
  return row.last_number;
}

const COUNTER_TOKEN = /^N+$/;

export function validateBillNumberTemplate(template: string): string | null {
  const trimmed = template.trim();
  if (!trimmed) return 'Template cannot be empty';
  const matches = Array.from(trimmed.matchAll(/\{([^{}]*)\}/g));
  const hasCounter = matches.some((m) => COUNTER_TOKEN.test(m[1]));
  if (!hasCounter) {
    return 'Template must include a counter such as {NNNN}, or every bill would carry the same number';
  }
  return null;
}

export function formatBillNumber(input: {
  template?: string | null;
  prefix: string;
  floorCode?: string | null;
  branchCode: string;
  businessDate: string;
  sequence: number;
}): string {
  const defaultTemplate = input.floorCode
    ? '{PREFIX}-{YYYY}{MM}{DD}-{NNNN}'
    : '{PREFIX}-{YYYY}{MM}{DD}-{NNNN}';
  const template = (input.template && input.template.trim()) || defaultTemplate;

  const err = validateBillNumberTemplate(template);
  if (err) {
    throw new BadRequestError(err, 'INVALID_BILL_FORMAT');
  }

  const year = input.businessDate.slice(0, 4);
  const month = input.businessDate.slice(5, 7);
  const day = input.businessDate.slice(8, 10);
  const startYear = Number(month) >= 4 ? Number(year) : Number(year) - 1;
  const fyShort = `${startYear}-${String((startYear + 1) % 100).padStart(2, '0')}`;

  return template.replace(/\{([^{}]*)\}/g, (whole, token: string) => {
    if (COUNTER_TOKEN.test(token)) {
      return String(input.sequence).padStart(token.length, '0');
    }
    switch (token.toUpperCase()) {
      case 'PREFIX':
        return input.prefix || 'INV';
      case 'FLOOR':
        return input.floorCode || '';
      case 'BRANCH':
        return input.branchCode;
      case 'YYYY':
        return year;
      case 'YY':
        return year.slice(2);
      case 'MM':
        return month;
      case 'DD':
        return day;
      case 'FY':
        return fyShort;
      default:
        return whole;
    }
  });
}

export function allocateBillNumber(
  db: SqliteDb,
  params: {
    branchId: string;
    branchCode: string;
    businessDate: string;
    periodType: BillNumberPeriod;
    prefix: string;
    floorCode?: string | null;
    template?: string | null;
  }
): string {
  const period = getBillSequencePeriod(params.businessDate, params.periodType);
  const seq = nextSequence(db, params.branchId, 'BILL', period);
  return formatBillNumber({
    template: params.template,
    prefix: params.prefix,
    floorCode: params.floorCode,
    branchCode: params.branchCode,
    businessDate: params.businessDate,
    sequence: seq,
  });
}

export function allocateOrderNumber(db: SqliteDb, branchId: string): string {
  const seq = nextSequence(db, branchId, 'ORDER', 'ALL');
  return `ORD-${String(seq).padStart(4, '0')}`;
}

export function allocateKotNumber(db: SqliteDb, branchId: string): string {
  const seq = nextSequence(db, branchId, 'KOT', 'ALL');
  return `KOT-${String(seq).padStart(4, '0')}`;
}
