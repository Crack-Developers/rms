import 'package:flutter/foundation.dart';

/// How staff payment is calculated for a section (or individual override).
enum StaffPaymentType {
  timeBased('TIME_BASED', 'Time-Based Payment', 'Fixed amount based on customer occupancy duration'),
  orderBased('ORDER_BASED', 'Order-Based Payment', 'Fixed amount for every valid order placed at a table'),
  hybrid('HYBRID', 'Hybrid Payment', 'Combines occupancy duration and per-order payment');

  const StaffPaymentType(this.apiValue, this.label, this.description);

  final String apiValue;
  final String label;
  final String description;

  static StaffPaymentType fromApi(String? raw) {
    switch (raw?.toUpperCase()) {
      case 'ORDER_BASED':
        return StaffPaymentType.orderBased;
      case 'HYBRID':
        return StaffPaymentType.hybrid;
      case 'TIME_BASED':
      default:
        return StaffPaymentType.timeBased;
    }
  }

  bool get usesTime => this == timeBased || this == hybrid;
  bool get usesOrders => this == orderBased || this == hybrid;
}

/// Supported billing intervals for time-based & hybrid calculations.
enum PaymentInterval {
  m15(15, '15 minutes', '15m'),
  m30(30, '30 minutes', '30m'),
  m60(60, '1 hour', '1h');

  const PaymentInterval(this.minutes, this.label, this.shortLabel);

  final int minutes;
  final String label;
  final String shortLabel;

  static PaymentInterval fromMinutes(int? minutes) {
    switch (minutes) {
      case 15:
        return PaymentInterval.m15;
      case 60:
        return PaymentInterval.m60;
      case 30:
      default:
        return PaymentInterval.m30;
    }
  }
}

/// Rounding rule applied when converting occupancy duration into payable intervals.
enum TimeCalculationMethod {
  proRata(
    'PRO_RATA',
    'Pro-rata (exact minutes)',
    'Pay proportionally for every minute occupied',
  ),
  roundUp(
    'ROUND_UP',
    'Round up to next interval',
    'Any partial interval counts as one full interval',
  ),
  completedOnly(
    'COMPLETED_ONLY',
    'Completed intervals only',
    'Only full elapsed intervals are counted',
  );

  const TimeCalculationMethod(this.apiValue, this.label, this.description);

  final String apiValue;
  final String label;
  final String description;

  static TimeCalculationMethod fromApi(String? raw) {
    switch (raw?.toUpperCase()) {
      case 'ROUND_UP':
        return TimeCalculationMethod.roundUp;
      case 'COMPLETED_ONLY':
        return TimeCalculationMethod.completedOnly;
      case 'PRO_RATA':
      default:
        return TimeCalculationMethod.proRata;
    }
  }
}

/// Section-level staff payment rule. Amounts are stored in integer paise
/// to stay consistent with CampBee RMS financial conventions.
@immutable
class StaffPaymentConfig {
  const StaffPaymentConfig({
    required this.sectionId,
    this.enabled = true,
    this.paymentType = StaffPaymentType.timeBased,
    this.timeRatePaise = 0,
    this.interval = PaymentInterval.m30,
    this.calculationMethod = TimeCalculationMethod.proRata,
    this.perOrderRatePaise = 0,
    this.updatedAt,
  });

  final String sectionId;
  final bool enabled;
  final StaffPaymentType paymentType;
  final int timeRatePaise;
  final PaymentInterval interval;
  final TimeCalculationMethod calculationMethod;
  final int perOrderRatePaise;
  final DateTime? updatedAt;

  StaffPaymentConfig copyWith({
    String? sectionId,
    bool? enabled,
    StaffPaymentType? paymentType,
    int? timeRatePaise,
    PaymentInterval? interval,
    TimeCalculationMethod? calculationMethod,
    int? perOrderRatePaise,
    DateTime? updatedAt,
  }) {
    return StaffPaymentConfig(
      sectionId: sectionId ?? this.sectionId,
      enabled: enabled ?? this.enabled,
      paymentType: paymentType ?? this.paymentType,
      timeRatePaise: timeRatePaise ?? this.timeRatePaise,
      interval: interval ?? this.interval,
      calculationMethod: calculationMethod ?? this.calculationMethod,
      perOrderRatePaise: perOrderRatePaise ?? this.perOrderRatePaise,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Compact summary badge text for Section Management headers.
  String get shortSummary {
    if (!enabled) return 'Payment off';
    String rs(int paise) {
      if (paise % 100 == 0) return '₹${paise ~/ 100}';
      return '₹${(paise / 100).toStringAsFixed(2)}';
    }

    switch (paymentType) {
      case StaffPaymentType.timeBased:
        return '${rs(timeRatePaise)} / ${interval.shortLabel}';
      case StaffPaymentType.orderBased:
        return '${rs(perOrderRatePaise)} / order';
      case StaffPaymentType.hybrid:
        return '${rs(timeRatePaise)} / ${interval.shortLabel} + ${rs(perOrderRatePaise)} / order';
    }
  }

  /// Detailed rule label including calculation method where applicable.
  String get detailedSummary {
    if (!enabled) return 'Disabled for this section';
    switch (paymentType) {
      case StaffPaymentType.timeBased:
        return '$shortSummary · ${calculationMethod.label}';
      case StaffPaymentType.orderBased:
        return '$shortSummary (cancelled orders excluded)';
      case StaffPaymentType.hybrid:
        return '$shortSummary · ${calculationMethod.label}';
    }
  }

  Map<String, dynamic> toJson() => {
        'sectionId': sectionId,
        'enabled': enabled,
        'paymentType': paymentType.apiValue,
        'timeRatePaise': timeRatePaise,
        'intervalMinutes': interval.minutes,
        'calculationMethod': calculationMethod.apiValue,
        'perOrderRatePaise': perOrderRatePaise,
        'updatedAt': updatedAt?.toUtc().toIso8601String(),
      };

  factory StaffPaymentConfig.fromJson(Map<String, dynamic> json) {
    return StaffPaymentConfig(
      sectionId: (json['sectionId'] as String?) ?? '',
      enabled: (json['enabled'] as bool?) ?? true,
      paymentType: StaffPaymentType.fromApi(json['paymentType'] as String?),
      timeRatePaise: (json['timeRatePaise'] as num?)?.toInt() ?? 0,
      interval: PaymentInterval.fromMinutes((json['intervalMinutes'] as num?)?.toInt()),
      calculationMethod: TimeCalculationMethod.fromApi(json['calculationMethod'] as String?),
      perOrderRatePaise: (json['perOrderRatePaise'] as num?)?.toInt() ?? 0,
      updatedAt: json['updatedAt'] != null ? DateTime.tryParse(json['updatedAt'] as String) : null,
    );
  }
}

/// Optional waiter-specific override. If [sectionId] is null, the override
/// applies across all sections unless a more specific (waiter + section)
/// override exists.
@immutable
class StaffPaymentOverride {
  const StaffPaymentOverride({
    required this.id,
    required this.waiterId,
    required this.waiterName,
    this.sectionId,
    this.sectionName,
    required this.config,
    this.reason,
    required this.updatedAt,
  });

  final String id;
  final String waiterId;
  final String waiterName;
  final String? sectionId;
  final String? sectionName;
  final StaffPaymentConfig config;
  final String? reason;
  final DateTime updatedAt;

  String get scopeLabel => sectionId == null ? 'All Sections' : (sectionName ?? 'Section');

  Map<String, dynamic> toJson() => {
        'id': id,
        'waiterId': waiterId,
        'waiterName': waiterName,
        'sectionId': sectionId,
        'sectionName': sectionName,
        'config': config.toJson(),
        'reason': reason,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory StaffPaymentOverride.fromJson(Map<String, dynamic> json) {
    return StaffPaymentOverride(
      id: (json['id'] as String?) ?? '',
      waiterId: (json['waiterId'] as String?) ?? '',
      waiterName: (json['waiterName'] as String?) ?? 'Staff',
      sectionId: json['sectionId'] as String?,
      sectionName: json['sectionName'] as String?,
      config: StaffPaymentConfig.fromJson(
        (json['config'] as Map<String, dynamic>?) ?? const {},
      ),
      reason: json['reason'] as String?,
      updatedAt: DateTime.tryParse((json['updatedAt'] as String?) ?? '') ?? DateTime.now().toUtc(),
    );
  }
}

/// Occupancy session for a seated dine-in table, used to compute staff earnings.
@immutable
class TableOccupancySession {
  const TableOccupancySession({
    required this.id,
    required this.sectionId,
    required this.sectionName,
    required this.tableId,
    required this.tableNumber,
    required this.waiterId,
    required this.waiterName,
    required this.seatedAt,
    this.closedAt,
    this.orderIds = const [],
    this.cancelledOrderIds = const [],
    this.orderNumber,
    this.status = 'OPEN',
    this.isSamplePreview = false,
  });

  final String id;
  final String sectionId;
  final String sectionName;
  final String tableId;
  final String tableNumber;
  final String waiterId;
  final String waiterName;
  final DateTime seatedAt;
  final DateTime? closedAt;
  final List<String> orderIds;
  final List<String> cancelledOrderIds;
  final String? orderNumber;
  final String status;
  final bool isSamplePreview;

  bool get isClosed => closedAt != null || status == 'SETTLED' || status == 'CANCELLED' || status == 'CLOSED';
}

/// Persisted/reportable record of calculated staff payment for an occupancy session.
@immutable
class StaffEarningRecord {
  const StaffEarningRecord({
    required this.sessionId,
    required this.sectionId,
    required this.sectionName,
    required this.tableNumber,
    required this.waiterId,
    required this.waiterName,
    required this.seatedAt,
    this.closedAt,
    required this.isClosed,
    required this.durationMinutes,
    required this.validOrderIds,
    required this.cancelledOrderIds,
    required this.appliedConfig,
    required this.usedOverride,
    this.overrideReason,
    required this.timeEarningsPaise,
    required this.orderEarningsPaise,
    required this.totalEarningsPaise,
    required this.calculatedAt,
    this.orderNumber,
    this.isSamplePreview = false,
  });

  final String sessionId;
  final String sectionId;
  final String sectionName;
  final String tableNumber;
  final String waiterId;
  final String waiterName;
  final DateTime seatedAt;
  final DateTime? closedAt;
  final bool isClosed;
  final int durationMinutes;
  final List<String> validOrderIds;
  final List<String> cancelledOrderIds;
  final StaffPaymentConfig appliedConfig;
  final bool usedOverride;
  final String? overrideReason;
  final int timeEarningsPaise;
  final int orderEarningsPaise;
  final int totalEarningsPaise;
  final DateTime calculatedAt;
  final String? orderNumber;
  final bool isSamplePreview;

  int get ordersCount => validOrderIds.length;
  int get cancelledCount => cancelledOrderIds.length;

  Map<String, dynamic> toJson() => {
        'sessionId': sessionId,
        'sectionId': sectionId,
        'sectionName': sectionName,
        'tableNumber': tableNumber,
        'waiterId': waiterId,
        'waiterName': waiterName,
        'seatedAt': seatedAt.toUtc().toIso8601String(),
        'closedAt': closedAt?.toUtc().toIso8601String(),
        'isClosed': isClosed,
        'durationMinutes': durationMinutes,
        'validOrderIds': validOrderIds,
        'cancelledOrderIds': cancelledOrderIds,
        'appliedConfig': appliedConfig.toJson(),
        'usedOverride': usedOverride,
        'overrideReason': overrideReason,
        'timeEarningsPaise': timeEarningsPaise,
        'orderEarningsPaise': orderEarningsPaise,
        'totalEarningsPaise': totalEarningsPaise,
        'calculatedAt': calculatedAt.toUtc().toIso8601String(),
        'orderNumber': orderNumber,
        'isSamplePreview': isSamplePreview,
      };
}

/// Deterministic, integer-paise calculation engine enforcing all business rules:
/// - Cancelled orders never count toward order-based earnings
/// - Same order ID is never counted twice
/// - Occupancy duration stops when the table is billed & closed
/// - Override precedence: (waiter + section) -> (waiter global) -> section config
class StaffPaymentCalculator {
  const StaffPaymentCalculator._();

  static ({StaffPaymentConfig config, bool usedOverride, String? overrideReason}) resolveConfig({
    required String sectionId,
    required String waiterId,
    required Map<String, StaffPaymentConfig> sectionConfigs,
    required List<StaffPaymentOverride> overrides,
  }) {
    // 1. Specific (waiter + section) override
    for (final ov in overrides) {
      if (ov.waiterId == waiterId && ov.sectionId == sectionId) {
        return (
          config: ov.config,
          usedOverride: true,
          overrideReason: ov.reason,
        );
      }
    }
    // 2. Global waiter override (sectionId == null)
    for (final ov in overrides) {
      if (ov.waiterId == waiterId && ov.sectionId == null) {
        return (
          config: ov.config,
          usedOverride: true,
          overrideReason: ov.reason,
        );
      }
    }
    // 3. Section default config (or disabled zero config if not yet configured)
    final sectionCfg = sectionConfigs[sectionId] ??
        StaffPaymentConfig(
          sectionId: sectionId,
          enabled: false,
        );
    return (
      config: sectionCfg,
      usedOverride: false,
      overrideReason: null,
    );
  }

  /// Calculates time-based earnings in integer paise for the given duration.
  static int calculateTimeEarningsPaise({
    required int durationMinutes,
    required StaffPaymentConfig config,
  }) {
    if (!config.enabled || !config.paymentType.usesTime || durationMinutes <= 0 || config.timeRatePaise <= 0) {
      return 0;
    }
    final intervalMins = config.interval.minutes;
    switch (config.calculationMethod) {
      case TimeCalculationMethod.proRata:
        return ((durationMinutes * config.timeRatePaise) / intervalMins).round();
      case TimeCalculationMethod.roundUp:
        final intervals = (durationMinutes + intervalMins - 1) ~/ intervalMins;
        return intervals * config.timeRatePaise;
      case TimeCalculationMethod.completedOnly:
        final intervals = durationMinutes ~/ intervalMins;
        return intervals * config.timeRatePaise;
    }
  }

  /// Calculates order-based earnings in integer paise.
  static int calculateOrderEarningsPaise({
    required int validOrdersCount,
    required StaffPaymentConfig config,
  }) {
    if (!config.enabled || !config.paymentType.usesOrders || validOrdersCount <= 0 || config.perOrderRatePaise <= 0) {
      return 0;
    }
    return validOrdersCount * config.perOrderRatePaise;
  }

  static StaffEarningRecord calculateForSession({
    required TableOccupancySession session,
    required Map<String, StaffPaymentConfig> sectionConfigs,
    required List<StaffPaymentOverride> overrides,
    DateTime? now,
  }) {
    final effectiveNow = (now ?? DateTime.now()).toUtc();
    final startUtc = session.seatedAt.toUtc();
    // Occupancy stops strictly at closedAt once table is billed & closed.
    final endUtc = (session.closedAt ?? effectiveNow).toUtc();
    final rawMinutes = endUtc.difference(startUtc).inMinutes;
    final durationMinutes = rawMinutes < 0 ? 0 : rawMinutes;

    // Deduplicate order IDs and exclude any order marked cancelled.
    final cancelledSet = session.cancelledOrderIds.toSet();
    final validSet = <String>{
      for (final id in session.orderIds)
        if (id.isNotEmpty && !cancelledSet.contains(id)) id,
    };
    final validOrderIds = validSet.toList();
    final cancelledOrderIds = cancelledSet.toList();

    final resolved = resolveConfig(
      sectionId: session.sectionId,
      waiterId: session.waiterId,
      sectionConfigs: sectionConfigs,
      overrides: overrides,
    );

    // If a session was purely cancelled without any valid orders and has no active occupancy,
    // zero out time earnings too so cancelled tables don't pay out accidentally.
    final isFullyCancelled = session.status == 'CANCELLED' && validOrderIds.isEmpty;

    final timeEarnings = isFullyCancelled
        ? 0
        : calculateTimeEarningsPaise(
            durationMinutes: durationMinutes,
            config: resolved.config,
          );
    final orderEarnings = calculateOrderEarningsPaise(
      validOrdersCount: validOrderIds.length,
      config: resolved.config,
    );

    return StaffEarningRecord(
      sessionId: session.id,
      sectionId: session.sectionId,
      sectionName: session.sectionName,
      tableNumber: session.tableNumber,
      waiterId: session.waiterId,
      waiterName: session.waiterName,
      seatedAt: session.seatedAt,
      closedAt: session.closedAt,
      isClosed: session.isClosed,
      durationMinutes: durationMinutes,
      validOrderIds: validOrderIds,
      cancelledOrderIds: cancelledOrderIds,
      appliedConfig: resolved.config,
      usedOverride: resolved.usedOverride,
      overrideReason: resolved.overrideReason,
      timeEarningsPaise: timeEarnings,
      orderEarningsPaise: orderEarnings,
      totalEarningsPaise: timeEarnings + orderEarnings,
      calculatedAt: effectiveNow,
      orderNumber: session.orderNumber,
      isSamplePreview: session.isSamplePreview,
    );
  }
}

/// Formats minutes as concise human duration (e.g., `45m`, `1h 15m`, `2h`).
String formatOccupancyDuration(int minutes) {
  if (minutes <= 0) return '0m';
  if (minutes < 60) return '${minutes}m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}
