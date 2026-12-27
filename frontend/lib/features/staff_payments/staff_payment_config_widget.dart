import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import 'staff_payment_models.dart';

/// Mutable form controller for editing a [StaffPaymentConfig] inside a dialog
/// (Create Section, Edit Section, or Individual Waiter Override).
class StaffPaymentFormController {
  StaffPaymentFormController({StaffPaymentConfig? initial}) {
    enabled = initial?.enabled ?? false;
    paymentType = initial?.paymentType ?? StaffPaymentType.timeBased;
    interval = initial?.interval ?? PaymentInterval.m30;
    calculationMethod = initial?.calculationMethod ?? TimeCalculationMethod.proRata;

    final timeRupees = (initial?.timeRatePaise ?? 0) / 100.0;
    final orderRupees = (initial?.perOrderRatePaise ?? 0) / 100.0;

    timeRateCtrl = TextEditingController(
      text: timeRupees > 0
          ? (timeRupees % 1 == 0 ? timeRupees.toInt().toString() : timeRupees.toStringAsFixed(2))
          : '',
    );
    perOrderRateCtrl = TextEditingController(
      text: orderRupees > 0
          ? (orderRupees % 1 == 0 ? orderRupees.toInt().toString() : orderRupees.toStringAsFixed(2))
          : '',
    );
  }

  late bool enabled;
  late StaffPaymentType paymentType;
  late PaymentInterval interval;
  late TimeCalculationMethod calculationMethod;
  late final TextEditingController timeRateCtrl;
  late final TextEditingController perOrderRateCtrl;

  String? validationError;

  int get _parsedTimePaise {
    final val = double.tryParse(timeRateCtrl.text.trim());
    if (val == null || val.isNaN || val.isInfinite || val < 0) return 0;
    return (val * 100).round();
  }

  int get _parsedOrderPaise {
    final val = double.tryParse(perOrderRateCtrl.text.trim());
    if (val == null || val.isNaN || val.isInfinite || val < 0) return 0;
    return (val * 100).round();
  }

  bool validate() {
    if (!enabled) {
      validationError = null;
      return true;
    }
    if (paymentType.usesTime) {
      final raw = timeRateCtrl.text.trim();
      final val = double.tryParse(raw);
      if (raw.isEmpty || val == null || val.isNaN || val.isInfinite || val <= 0) {
        validationError = 'Enter a valid time-based payment amount (> ₹0).';
        return false;
      }
    }
    if (paymentType.usesOrders) {
      final raw = perOrderRateCtrl.text.trim();
      final val = double.tryParse(raw);
      if (raw.isEmpty || val == null || val.isNaN || val.isInfinite || val <= 0) {
        validationError = 'Enter a valid payment per order (> ₹0).';
        return false;
      }
    }
    validationError = null;
    return true;
  }

  StaffPaymentConfig buildConfig(String sectionId) {
    return StaffPaymentConfig(
      sectionId: sectionId,
      enabled: enabled,
      paymentType: paymentType,
      timeRatePaise: paymentType.usesTime ? _parsedTimePaise : 0,
      interval: interval,
      calculationMethod: calculationMethod,
      perOrderRatePaise: paymentType.usesOrders ? _parsedOrderPaise : 0,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  void dispose() {
    timeRateCtrl.dispose();
    perOrderRateCtrl.dispose();
  }
}

/// Reusable dynamic Staff Payment Configuration section matching the CampBee RMS
/// visual language. Conditionally renders fields based on the selected payment type.
class StaffPaymentConfigPanel extends StatelessWidget {
  const StaffPaymentConfigPanel({
    super.key,
    required this.controller,
    required this.onChanged,
    this.title = 'Staff Payment Configuration',
    this.alwaysEnabled = false,
  });

  final StaffPaymentFormController controller;
  final VoidCallback onChanged;
  final String title;
  final bool alwaysEnabled;

  @override
  Widget build(BuildContext context) {
    final previewCfg = controller.buildConfig('preview');
    const sampleMinutes = 45;
    const sampleOrders = 3;
    final sampleTimePaise = StaffPaymentCalculator.calculateTimeEarningsPaise(
      durationMinutes: sampleMinutes,
      config: previewCfg,
    );
    final sampleOrderPaise = StaffPaymentCalculator.calculateOrderEarningsPaise(
      validOrdersCount: sampleOrders,
      config: previewCfg,
    );
    final sampleTotalPaise = sampleTimePaise + sampleOrderPaise;

    final isEnabled = alwaysEnabled || controller.enabled;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isEnabled ? AppColors.gold.withValues(alpha: 0.5) : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: isEnabled ? AppColors.goldSoft : AppColors.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isEnabled ? AppColors.gold.withValues(alpha: 0.45) : AppColors.border,
                  ),
                ),
                child: Icon(
                  Icons.payments_outlined,
                  size: 18,
                  color: isEnabled ? AppColors.goldHover : AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const Text(
                      'Calculate waiter pay from table occupancy & valid orders',
                      style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              if (!alwaysEnabled)
                Switch(
                  value: controller.enabled,
                  activeThumbColor: AppColors.gold,
                  activeTrackColor: AppColors.goldSoft,
                  onChanged: (v) {
                    controller.enabled = v;
                    controller.validationError = null;
                    onChanged();
                  },
                ),
            ],
          ),
          if (isEnabled) ...[
            const SizedBox(height: 14),
            DropdownButtonFormField<StaffPaymentType>(
              initialValue: controller.paymentType,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Payment Type *',
                fillColor: AppColors.surface,
              ),
              items: StaffPaymentType.values
                  .map(
                    (type) => DropdownMenuItem(
                      value: type,
                      child: Text(
                        type.label,
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v == null) return;
                controller.paymentType = v;
                controller.validationError = null;
                onChanged();
              },
            ),
            const SizedBox(height: 6),
            Text(
              controller.paymentType.description,
              style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),

            // Dynamic fields for Time-Based or Hybrid
            if (controller.paymentType.usesTime) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: controller.timeRateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                      ],
                      decoration: InputDecoration(
                        labelText: controller.paymentType == StaffPaymentType.hybrid
                            ? 'Payment per interval (₹) *'
                            : 'Payment amount (₹) *',
                        prefixText: '₹ ',
                        hintText: 'e.g. 50',
                        fillColor: AppColors.surface,
                      ),
                      onChanged: (_) {
                        controller.validationError = null;
                        onChanged();
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<PaymentInterval>(
                      initialValue: controller.interval,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Time Interval *',
                        fillColor: AppColors.surface,
                      ),
                      items: PaymentInterval.values
                          .map((i) => DropdownMenuItem(value: i, child: Text(i.label)))
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        controller.interval = v;
                        onChanged();
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<TimeCalculationMethod>(
                initialValue: controller.calculationMethod,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Payment Calculation Method',
                  fillColor: AppColors.surface,
                ),
                items: TimeCalculationMethod.values
                    .map((m) => DropdownMenuItem(value: m, child: Text(m.label)))
                    .toList(),
                onChanged: (v) {
                  if (v == null) return;
                  controller.calculationMethod = v;
                  onChanged();
                },
              ),
              const SizedBox(height: 4),
              Text(
                controller.calculationMethod.description,
                style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            ],

            if (controller.paymentType == StaffPaymentType.hybrid) const SizedBox(height: 12),

            // Dynamic field for Order-Based or Hybrid
            if (controller.paymentType.usesOrders) ...[
              TextField(
                controller: controller.perOrderRateCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Payment per order (₹) *',
                  prefixText: '₹ ',
                  hintText: 'e.g. 20',
                  helperText: 'Cancelled orders are excluded automatically',
                  fillColor: AppColors.surface,
                ),
                onChanged: (_) {
                  controller.validationError = null;
                  onChanged();
                },
              ),
            ],

            if (controller.validationError != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(Icons.error_outline, size: 16, color: AppColors.danger),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      controller.validationError!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.danger,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 12),
            // Live Calculation Preview
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.goldSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.calculate_outlined, size: 15, color: AppColors.textAccent),
                      SizedBox(width: 6),
                      Text(
                        'EXAMPLE PREVIEW (45 min · 3 valid orders)',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                          color: AppColors.textAccent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (controller.paymentType.usesTime)
                        Text(
                          'Time: ${formatPaise(sampleTimePaise)}',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                        ),
                      if (controller.paymentType.usesOrders)
                        Text(
                          'Orders: ${formatPaise(sampleOrderPaise)}',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                        ),
                      Text(
                        'Total: ${formatPaise(sampleTotalPaise)}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.navyDark),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Compact clickable summary badge rendered in each Section Header on the Floor / Section view.
class SectionPaymentSummaryBadge extends StatelessWidget {
  const SectionPaymentSummaryBadge({
    super.key,
    required this.config,
    this.overrideCount = 0,
    this.onTap,
  });

  final StaffPaymentConfig? config;
  final int overrideCount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final active = config != null && config!.enabled;
    final label = active
        ? '${config!.paymentType.apiValue == 'HYBRID' ? 'Hybrid' : config!.paymentType.apiValue == 'ORDER_BASED' ? 'Order' : 'Time'}: ${config!.shortSummary}'
        : 'Staff pay: Not set';

    return Tooltip(
      message: active
          ? '${config!.detailedSummary}${overrideCount > 0 ? '\n$overrideCount individual waiter override(s)' : ''}\nClick to edit section payment configuration'
          : 'Click to configure staff payment for this section',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: active ? AppColors.goldSoft : AppColors.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? AppColors.gold.withValues(alpha: 0.55) : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.payments_outlined,
                size: 13,
                color: active ? AppColors.textAccent : AppColors.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: active ? AppColors.textAccent : AppColors.textSecondary,
                ),
              ),
              if (overrideCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: AppColors.navyDark,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '+$overrideCount',
                    style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
