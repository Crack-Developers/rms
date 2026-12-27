export type DiscountType = 'NONE' | 'AMOUNT' | 'PERCENT';

export interface BillableLineInput {
  billableTotal: number; // integer paise
  taxRate: number; // percentage e.g. 5.0
}

export interface BillTaxLineResult {
  taxRate: number;
  taxableValue: number;
  cgstRate: number;
  cgstAmount: number;
  sgstRate: number;
  sgstAmount: number;
}

export interface BillCalculationResult {
  subtotal: number;
  discountAmount: number;
  taxableValue: number;
  cgstAmount: number;
  sgstAmount: number;
  taxAmount: number;
  roundingAdjustment: number;
  grandTotal: number;
  taxLines: BillTaxLineResult[];
}

export function rupeesToPaise(rupees: number): number {
  return Math.round(rupees * 100);
}

export function formatInr(paise: number): string {
  const sign = paise < 0 ? '-' : '';
  const abs = Math.abs(paise);
  const whole = Math.floor(abs / 100);
  const frac = String(abs % 100).padStart(2, '0');
  return `${sign}₹${whole.toLocaleString('en-IN')}.${frac}`;
}

export function computeDiscountPaise(
  discountType: DiscountType,
  discountValue: number,
  subtotal: number
): number {
  if (subtotal <= 0 || discountType === 'NONE' || discountValue <= 0) return 0;
  let raw = 0;
  if (discountType === 'AMOUNT') {
    raw = Math.round(discountValue);
  } else if (discountType === 'PERCENT') {
    // discountValue is basis points or integer percent; support percent * 100 or percent <= 100
    const pct = discountValue > 100 ? discountValue / 100 : discountValue;
    raw = Math.round((subtotal * pct) / 100);
  }
  return Math.max(0, Math.min(raw, subtotal));
}

/**
 * Largest-remainder pro-rata apportionment so sum(result) === total.
 */
export function apportionPaise(total: number, weights: number[]): number[] {
  if (weights.length === 0) return [];
  if (total === 0) return weights.map(() => 0);
  const weightSum = weights.reduce((a, b) => a + b, 0);
  if (weightSum <= 0) return weights.map(() => 0);

  const exact = weights.map((w) => (total * w) / weightSum);
  const floors = exact.map((e) => Math.floor(e));
  let remainder = total - floors.reduce((a, b) => a + b, 0);

  const indexedRemainders = exact
    .map((e, i) => ({ i, frac: e - floors[i] }))
    .sort((a, b) => b.frac - a.frac);

  for (let k = 0; k < remainder; k++) {
    floors[indexedRemainders[k].i] += 1;
  }
  return floors;
}

export function splitLineTax(
  netPaise: number,
  taxRate: number,
  taxInclusive: boolean
): { taxable: number; tax: number } {
  if (netPaise <= 0 || taxRate <= 0) {
    return { taxable: Math.max(0, netPaise), tax: 0 };
  }
  if (taxInclusive) {
    const taxable = Math.round((netPaise * 100) / (100 + taxRate));
    return { taxable, tax: netPaise - taxable };
  }
  const tax = Math.round((netPaise * taxRate) / 100);
  return { taxable: netPaise, tax };
}

export function calculateBill(input: {
  lines: BillableLineInput[];
  discountType: DiscountType;
  discountValue: number;
  taxInclusive: boolean;
  roundGrandTotal: boolean;
  gstEnabled?: boolean;
}): BillCalculationResult {
  const gstEnabled = input.gstEnabled ?? true;
  const subtotal = input.lines.reduce((s, l) => s + l.billableTotal, 0);
  const discountAmount = computeDiscountPaise(input.discountType, input.discountValue, subtotal);
  const shares = apportionPaise(
    discountAmount,
    input.lines.map((l) => l.billableTotal)
  );

  const byRate = new Map<number, { taxable: number; tax: number }>();

  input.lines.forEach((line, idx) => {
    const net = line.billableTotal - (shares[idx] ?? 0);
    const effectiveRate = gstEnabled ? line.taxRate : 0;
    const { taxable, tax } = splitLineTax(net, effectiveRate, input.taxInclusive);
    const bucket = byRate.get(effectiveRate) ?? { taxable: 0, tax: 0 };
    bucket.taxable += taxable;
    bucket.tax += tax;
    byRate.set(effectiveRate, bucket);
  });

  const taxLines: BillTaxLineResult[] = [];
  let taxableValue = 0;
  let cgstAmount = 0;
  let sgstAmount = 0;

  for (const [rate, bucket] of Array.from(byRate.entries()).sort((a, b) => a[0] - b[0])) {
    const cgst = Math.floor(bucket.tax / 2);
    const sgst = bucket.tax - cgst;
    taxableValue += bucket.taxable;
    cgstAmount += cgst;
    sgstAmount += sgst;
    if (gstEnabled || rate > 0) {
      taxLines.push({
        taxRate: rate,
        taxableValue: bucket.taxable,
        cgstRate: rate / 2,
        cgstAmount: cgst,
        sgstRate: rate / 2,
        sgstAmount: sgst,
      });
    }
  }

  const taxAmount = cgstAmount + sgstAmount;
  const rawTotal = taxableValue + taxAmount;
  const grandTotal = input.roundGrandTotal ? Math.round(rawTotal / 100) * 100 : rawTotal;
  const roundingAdjustment = grandTotal - rawTotal;

  return {
    subtotal,
    discountAmount,
    taxableValue,
    cgstAmount,
    sgstAmount,
    taxAmount,
    roundingAdjustment,
    grandTotal,
    taxLines,
  };
}
