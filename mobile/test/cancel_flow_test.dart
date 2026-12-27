import 'package:campee_waiter/core/network/backend_client.dart';
import 'package:campee_waiter/core/network/wifi_guard.dart';
import 'package:campee_waiter/core/storage/secure_store.dart';
import 'package:campee_waiter/features/order/bill_dialogs.dart';
import 'package:campee_waiter/features/service/data/service_models.dart';
import 'package:campee_waiter/features/service/data/service_repository.dart';
import 'package:campee_waiter/features/service/order_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

OrderLine _sampleLine({required bool fired}) => OrderLine(
      id: fired ? 'line-fired' : 'line-pending',
      orderId: 'ord-1',
      dishId: 'dish-1',
      dishPortionId: 'port-1',
      dishName: 'Masala Dosa',
      portionName: 'Regular',
      unitPrice: 12000,
      quantity: 2,
      lineTotal: 24000,
      billableQuantity: 2,
      billableTotal: 24000,
      status: fired ? 'FIRED' : 'PENDING',
      kotId: fired ? 'kot-1' : null,
      roundNumber: 1,
      cancelledQuantity: 0,
    );

OrderRecord _sampleOrder({required bool fired}) => OrderRecord(
      id: 'ord-1',
      branchId: 'branch-1',
      orderNumber: 'ORD-001',
      tableId: 'tbl-1',
      tableNumber: 'T1',
      serviceType: 'DINE_IN',
      status: fired ? 'FIRED' : 'OPEN',
      subtotal: 24000,
      taxAmount: 1200,
      cgstAmount: 600,
      sgstAmount: 600,
      grandTotal: 25200,
      lines: [_sampleLine(fired: fired)],
    );

class _FakeOrderController extends OrderController {
  _FakeOrderController(Ref ref, OrderRecord initial)
      : super(
          ref: ref,
          repo: ServiceRepository(
            BackendClient(wifiGuard: WifiGuard(bypassForTest: true)),
          ),
          cache: LocalCacheStore(),
          client: BackendClient(wifiGuard: WifiGuard(bypassForTest: true)),
        ) {
    state = OrderViewState(order: initial);
  }

  String? lastCancelReason;
  int cancelOrderCalls = 0;

  @override
  Future<OrderRecord> cancelOrder({String? reason}) async {
    cancelOrderCalls++;
    lastCancelReason = reason;
    final cancelled = _sampleOrder(fired: false);
    state = state.copyWith(order: cancelled);
    return cancelled;
  }

  @override
  Future<void> refreshOrder() async {}
}

void main() {
  testWidgets('Pre-KOT cancel order submits without a reason', (tester) async {
    late _FakeOrderController controller;
    final order = _sampleOrder(fired: false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderControllerProvider.overrideWith((ref) {
            controller = _FakeOrderController(ref, order);
            return controller;
          }),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showCancelOrderSheet(context, ref, order),
                child: const Text('OPEN CANCEL'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN CANCEL'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('Nothing has gone to the kitchen yet'), findsOneWidget);

    await tester.tap(find.text('CANCEL ORDER'));
    await tester.pumpAndSettle();

    expect(controller.cancelOrderCalls, 1);
    expect(controller.lastCancelReason, isNull);
  });

  testWidgets('Post-KOT cancel order requires reason of at least 2 chars', (tester) async {
    _FakeOrderController? controller;
    final order = _sampleOrder(fired: true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderControllerProvider.overrideWith((ref) {
            final c = _FakeOrderController(ref, order);
            controller = c;
            return c;
          }),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showCancelOrderSheet(context, ref, order),
                child: const Text('OPEN CANCEL'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN CANCEL'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);

    // Empty reason rejected
    await tester.tap(find.text('CANCEL ORDER'));
    await tester.pumpAndSettle();
    expect(controller?.cancelOrderCalls ?? 0, 0);
    expect(find.textContaining('at least 2 characters'), findsOneWidget);

    // 1-char reason rejected
    await tester.enterText(find.byType(TextField), 'x');
    await tester.tap(find.text('CANCEL ORDER'));
    await tester.pumpAndSettle();
    expect(controller?.cancelOrderCalls ?? 0, 0);

    // Valid reason succeeds
    await tester.enterText(find.byType(TextField), 'Guest left');
    await tester.tap(find.text('CANCEL ORDER'));
    await tester.pumpAndSettle();
    expect(controller?.cancelOrderCalls, 1);
    expect(controller?.lastCancelReason, 'Guest left');
  });

  testWidgets('Line cancel sheet hides reason pre-KOT and requires reason post-KOT', (tester) async {
    ({int quantity, String? reason})? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  onPressed: () async {
                    result = await showLineReasonSheet(
                      context,
                      line: _sampleLine(fired: false),
                    );
                  },
                  child: const Text('PRE LINE'),
                ),
                ElevatedButton(
                  onPressed: () async {
                    result = await showLineReasonSheet(
                      context,
                      line: _sampleLine(fired: true),
                    );
                  },
                  child: const Text('POST LINE'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('PRE LINE'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(result?.reason, isNull);
    expect(result?.quantity, 2);

    await tester.tap(find.text('POST LINE'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(find.textContaining('at least 2 characters'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Spilled');
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(result?.reason, 'Spilled');
  });
}
