import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:campbee_rms/core/theme/app_theme.dart';
import 'package:campbee_rms/core/utils/formatters.dart';
import 'package:campbee_rms/core/widgets/common_widgets.dart';

void main() {
  test('formatPaise formats INR currency accurately', () {
    expect(formatPaise(35000), '₹350.00');
    expect(formatPaise(105000), '₹1,050.00');
    expect(formatPaise(50), '₹0.50');
  });

  test('TableStatusStyle maps all 5 POS lifecycle states cleanly', () {
    expect(TableStatusStyle.fromStatus('AVAILABLE').label, 'Vacant');
    expect(TableStatusStyle.fromStatus('OCCUPIED').label, 'Occupied');
    expect(TableStatusStyle.fromStatus('BILLING').label, 'Billed');
    expect(TableStatusStyle.fromStatus('RESERVED').label, 'Reserved');
    expect(TableStatusStyle.fromStatus('ON_HOLD').label, 'On Hold');
  });

  testWidgets('StatusPill renders status label', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const Scaffold(
          body: StatusPill(
            label: 'Vacant',
            fg: AppColors.availableFg,
            bg: AppColors.availableBg,
          ),
        ),
      ),
    );
    expect(find.text('Vacant'), findsOneWidget);
  });
}
