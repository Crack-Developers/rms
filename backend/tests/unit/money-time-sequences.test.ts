import { describe, expect, it } from 'vitest';
import { calculateBill } from '../../src/common/money.js';
import { formatBillNumber, validateBillNumberTemplate } from '../../src/common/sequences.js';
import { computeBusinessDate, getBillSequencePeriod } from '../../src/common/time.js';

describe('Money & GST calculations (integer paise)', () => {
  it('computes GST-exclusive 5% tax and rounding matching specimen bill', () => {
    const res = calculateBill({
      lines: [
        { billableTotal: 45000, taxRate: 5.0 },
        { billableTotal: 24000, taxRate: 5.0 },
      ],
      discountType: 'NONE',
      discountValue: 0,
      taxInclusive: false,
      roundGrandTotal: true,
    });
    expect(res.subtotal).toBe(69000);
    expect(res.taxableValue).toBe(69000);
    expect(res.cgstAmount).toBe(1725);
    expect(res.sgstAmount).toBe(1725);
    expect(res.roundingAdjustment).toBe(50);
    expect(res.grandTotal).toBe(72500);
  });

  it('computes GST-inclusive back-calculation without losing paise', () => {
    const res = calculateBill({
      lines: [{ billableTotal: 10500, taxRate: 5.0 }],
      discountType: 'NONE',
      discountValue: 0,
      taxInclusive: true,
      roundGrandTotal: false,
    });
    expect(res.taxableValue + res.cgstAmount + res.sgstAmount).toBe(10500);
    expect(res.taxableValue).toBe(10000);
    expect(res.cgstAmount).toBe(250);
    expect(res.sgstAmount).toBe(250);
    expect(res.grandTotal).toBe(10500);
  });

  it('apportions discount pro-rata across mixed tax-rate lines', () => {
    const res = calculateBill({
      lines: [
        { billableTotal: 30000, taxRate: 5.0 },
        { billableTotal: 10000, taxRate: 18.0 },
      ],
      discountType: 'PERCENT',
      discountValue: 10,
      taxInclusive: false,
      roundGrandTotal: false,
    });
    expect(res.subtotal).toBe(40000);
    expect(res.discountAmount).toBe(4000);
    expect(res.taxableValue).toBe(36000);
    expect(res.taxLines).toHaveLength(2);
    // 5% on 27000 = 1350 (675+675); 18% on 9000 = 1620 (810+810)
    expect(res.cgstAmount + res.sgstAmount).toBe(1350 + 1620);
  });
});

describe('Business date & Bill numbering', () => {
  it('assigns pre-03:00 IST timestamps to previous business date', () => {
    // 2026-12-18 01:30 IST = 2026-12-17T20:00:00Z
    const preBoundary = new Date('2026-12-17T20:00:00.000Z');
    expect(computeBusinessDate(preBoundary, '03:00')).toBe('2026-12-17');

    // 2026-12-18 03:05 IST = 2026-12-17T21:35:00Z
    const postBoundary = new Date('2026-12-17T21:35:00.000Z');
    expect(computeBusinessDate(postBoundary, '03:00')).toBe('2026-12-18');
  });

  it('computes financial year and daily/monthly sequence periods accurately', () => {
    expect(getBillSequencePeriod('2026-03-31', 'FINANCIAL_YEAR')).toBe('2025-26');
    expect(getBillSequencePeriod('2026-04-01', 'FINANCIAL_YEAR')).toBe('2026-27');
    expect(getBillSequencePeriod('2026-12-18', 'DAILY')).toBe('2026-12-18');
    expect(getBillSequencePeriod('2026-12-18', 'MONTHLY')).toBe('2026-12');
    expect(getBillSequencePeriod('2026-12-18', 'CALENDAR_YEAR')).toBe('2026');
    expect(getBillSequencePeriod('2026-12-18', 'NONE')).toBe('ALL');
  });

  it('formats bill numbers with tokens and validates counter requirement', () => {
    expect(validateBillNumberTemplate('INV-{YYYY}')).toContain('counter');
    expect(validateBillNumberTemplate('{PREFIX}-{FY}-{NNNN}')).toBeNull();
    const num = formatBillNumber({
      template: '{PREFIX}/{FY}/{NNNN}',
      prefix: 'INV-F1',
      floorCode: 'F1',
      branchCode: 'JN01',
      businessDate: '2026-12-18',
      sequence: 42,
    });
    expect(num).toBe('INV-F1/2026-27/0042');
  });
});
