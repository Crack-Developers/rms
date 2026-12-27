import 'package:campbee_rms/features/staff_payments/staff_payment_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StaffPaymentCalculator', () {
    test('Time-based calculations respect pro-rata, round-up, and completed-only', () {
      const base = StaffPaymentConfig(
        sectionId: 'sec-1',
        enabled: true,
        paymentType: StaffPaymentType.timeBased,
        timeRatePaise: 6000, // ₹60 per 30 min
        interval: PaymentInterval.m30,
        calculationMethod: TimeCalculationMethod.proRata,
      );

      // 45 min at ₹60 / 30 min -> pro-rata = ₹90 (9000p)
      expect(
        StaffPaymentCalculator.calculateTimeEarningsPaise(durationMinutes: 45, config: base),
        9000,
      );

      // Round up -> 2 intervals = ₹120 (12000p)
      expect(
        StaffPaymentCalculator.calculateTimeEarningsPaise(
          durationMinutes: 45,
          config: base.copyWith(calculationMethod: TimeCalculationMethod.roundUp),
        ),
        12000,
      );

      // Completed only -> 1 interval = ₹60 (6000p)
      expect(
        StaffPaymentCalculator.calculateTimeEarningsPaise(
          durationMinutes: 45,
          config: base.copyWith(calculationMethod: TimeCalculationMethod.completedOnly),
        ),
        6000,
      );
    });

    test('Hybrid calculation excludes cancelled orders, deduplicates IDs, and stops on close', () {
      const hybrid = StaffPaymentConfig(
        sectionId: 'sec-1',
        enabled: true,
        paymentType: StaffPaymentType.hybrid,
        timeRatePaise: 4000, // ₹40 per 1 hour
        interval: PaymentInterval.m60,
        calculationMethod: TimeCalculationMethod.proRata,
        perOrderRatePaise: 1500, // ₹15 per order
      );

      final seatedAt = DateTime.utc(2026, 12, 27, 10, 0);
      final closedAt = DateTime.utc(2026, 12, 27, 11, 30); // 90 min
      final muchLaterNow = DateTime.utc(2026, 12, 27, 18, 0); // must NOT extend closed table

      final session = TableOccupancySession(
        id: 'sess-1',
        sectionId: 'sec-1',
        sectionName: 'Main Hall',
        tableId: 't-1',
        tableNumber: 'T1',
        waiterId: 'w-1',
        waiterName: 'Arun',
        seatedAt: seatedAt,
        closedAt: closedAt,
        orderIds: const ['o-1', 'o-2', 'o-1', 'o-cancelled'], // duplicate o-1 + cancelled
        cancelledOrderIds: const ['o-cancelled'],
        status: 'SETTLED',
      );

      final rec = StaffPaymentCalculator.calculateForSession(
        session: session,
        sectionConfigs: {'sec-1': hybrid},
        overrides: const [],
        now: muchLaterNow,
      );

      expect(rec.durationMinutes, 90);
      expect(rec.ordersCount, 2); // only unique valid orders o-1, o-2
      expect(rec.cancelledCount, 1);
      expect(rec.timeEarningsPaise, 6000); // 1.5h * ₹40 = ₹60
      expect(rec.orderEarningsPaise, 3000); // 2 * ₹15 = ₹30
      expect(rec.totalEarningsPaise, 9000);
      expect(rec.usedOverride, isFalse);
    });

    test('Override precedence: waiter+section beats waiter-global beats section default', () {
      const secCfg = StaffPaymentConfig(
        sectionId: 'sec-1',
        enabled: true,
        paymentType: StaffPaymentType.orderBased,
        perOrderRatePaise: 1000,
      );
      final globalOv = StaffPaymentOverride(
        id: 'ov-global',
        waiterId: 'w-1',
        waiterName: 'Arun',
        sectionId: null,
        config: const StaffPaymentConfig(
          sectionId: 'ALL',
          enabled: true,
          paymentType: StaffPaymentType.orderBased,
          perOrderRatePaise: 2000,
        ),
        updatedAt: DateTime.utc(2026, 12, 27),
      );
      final secOv = StaffPaymentOverride(
        id: 'ov-sec',
        waiterId: 'w-1',
        waiterName: 'Arun',
        sectionId: 'sec-1',
        sectionName: 'VIP',
        config: const StaffPaymentConfig(
          sectionId: 'sec-1',
          enabled: true,
          paymentType: StaffPaymentType.orderBased,
          perOrderRatePaise: 3500,
        ),
        reason: 'Senior captain',
        updatedAt: DateTime.utc(2026, 12, 27),
      );

      final r1 = StaffPaymentCalculator.resolveConfig(
        sectionId: 'sec-1',
        waiterId: 'w-1',
        sectionConfigs: {'sec-1': secCfg},
        overrides: [globalOv, secOv],
      );
      expect(r1.usedOverride, isTrue);
      expect(r1.config.perOrderRatePaise, 3500);
      expect(r1.overrideReason, 'Senior captain');

      final r2 = StaffPaymentCalculator.resolveConfig(
        sectionId: 'sec-2',
        waiterId: 'w-1',
        sectionConfigs: {'sec-1': secCfg},
        overrides: [globalOv, secOv],
      );
      expect(r2.usedOverride, isTrue);
      expect(r2.config.perOrderRatePaise, 2000);

      final r3 = StaffPaymentCalculator.resolveConfig(
        sectionId: 'sec-1',
        waiterId: 'w-other',
        sectionConfigs: {'sec-1': secCfg},
        overrides: [globalOv, secOv],
      );
      expect(r3.usedOverride, isFalse);
      expect(r3.config.perOrderRatePaise, 1000);
    });
  });
}
