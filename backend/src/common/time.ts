const IST_OFFSET_MS = 5.5 * 60 * 60 * 1000;

export function nowIso(): string {
  return new Date().toISOString();
}

export interface IstParts {
  date: string; // YYYY-MM-DD
  time: string; // HH:MM
  year: number;
  month: number;
  day: number;
  hours: number;
  minutes: number;
}

export function getIstParts(date: Date = new Date()): IstParts {
  const ist = new Date(date.getTime() + IST_OFFSET_MS);
  const year = ist.getUTCFullYear();
  const month = ist.getUTCMonth() + 1;
  const day = ist.getUTCDate();
  const hours = ist.getUTCHours();
  const minutes = ist.getUTCMinutes();
  const pad = (n: number) => String(n).padStart(2, '0');
  return {
    date: `${year}-${pad(month)}-${pad(day)}`,
    time: `${pad(hours)}:${pad(minutes)}`,
    year,
    month,
    day,
    hours,
    minutes,
  };
}

export function addDaysToYmd(ymd: string, deltaDays: number): string {
  const [y, m, d] = ymd.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${dt.getUTCFullYear()}-${pad(dt.getUTCMonth() + 1)}-${pad(dt.getUTCDate())}`;
}

export function computeBusinessDate(date: Date = new Date(), businessDayStart = '03:00'): string {
  const parts = getIstParts(date);
  const [startH, startM] = businessDayStart.split(':').map(Number);
  const currentMinutes = parts.hours * 60 + parts.minutes;
  const boundaryMinutes = (startH || 0) * 60 + (startM || 0);
  if (currentMinutes < boundaryMinutes) {
    return addDaysToYmd(parts.date, -1);
  }
  return parts.date;
}

export type BillNumberPeriod = 'DAILY' | 'MONTHLY' | 'FINANCIAL_YEAR' | 'CALENDAR_YEAR' | 'NONE';

export function getBillSequencePeriod(businessDate: string, period: BillNumberPeriod): string {
  switch (period) {
    case 'DAILY':
      return businessDate; // YYYY-MM-DD
    case 'MONTHLY':
      return businessDate.slice(0, 7); // YYYY-MM
    case 'CALENDAR_YEAR':
      return businessDate.slice(0, 4); // YYYY
    case 'FINANCIAL_YEAR': {
      const year = Number(businessDate.slice(0, 4));
      const month = Number(businessDate.slice(5, 7));
      const startYear = month >= 4 ? year : year - 1;
      return `${startYear}-${String((startYear + 1) % 100).padStart(2, '0')}`;
    }
    case 'NONE':
      return 'ALL';
  }
}

export function formatIstDisplay(isoString: string): string {
  const parts = getIstParts(new Date(isoString));
  const [y, m, d] = parts.date.split('-');
  return `${d}/${m}/${y} ${parts.time}`;
}
