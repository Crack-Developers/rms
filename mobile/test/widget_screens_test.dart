import 'package:campee_waiter/core/network/wifi_guard.dart';
import 'package:campee_waiter/core/providers.dart';
import 'package:campee_waiter/core/storage/secure_store.dart';
import 'package:campee_waiter/features/auth/login_screen.dart';
import 'package:campee_waiter/features/auth/offline_screen.dart';
import 'package:campee_waiter/features/auth/session_controller.dart';
import 'package:campee_waiter/features/floor/floor_screen.dart';
import 'package:campee_waiter/features/order/order_screen.dart';
import 'package:campee_waiter/features/pairing/pairing_screen.dart';
import 'package:campee_waiter/features/service/data/service_models.dart';
import 'package:campee_waiter/features/service/floor_controller.dart';
import 'package:campee_waiter/features/service/order_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('OfflineScreen renders Waiting for restaurant WiFi state', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionControllerProvider.overrideWith(
            (ref) => _StaticSessionController(
              ref,
              const SessionState(
                status: SessionStatus.waitingWifi,
                wifiStatus: WifiStatus(transport: WifiTransportState.mobileBlocked),
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: OfflineScreen()),
      ),
    );
    expect(find.text('Waiting for restaurant WiFi'), findsOneWidget);
    expect(find.text('TRY AGAIN'), findsOneWidget);
  });

  testWidgets('PairingScreen renders QR scan without prompting for backend IP address',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionControllerProvider.overrideWith(
            (ref) => _StaticSessionController(
              ref,
              const SessionState(
                status: SessionStatus.unpaired,
                wifiStatus: WifiStatus(transport: WifiTransportState.wifiConnected),
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: PairingScreen()),
      ),
    );
    expect(find.text('Connect this phone'), findsOneWidget);
    expect(find.text('SCAN QR CODE'), findsOneWidget);
    expect(find.text('BACKEND IP AND PORT'), findsNothing);
    expect(find.text('TEST CONNECTION'), findsNothing);
  });

  testWidgets('LoginScreen renders waiter PIN entry and branch info', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionControllerProvider.overrideWith(
            (ref) => _StaticSessionController(
              ref,
              const SessionState(
                status: SessionStatus.pairedSignedOut,
                pairing: StoredPairing(
                  host: '10.0.1.7',
                  port: 3001,
                  branchId: 'b1',
                  branchName: 'JAUNS',
                ),
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    expect(find.text('Sign in with your username and PIN.'), findsOneWidget);
    expect(find.text('JAUNS'), findsOneWidget);
    expect(find.text('SIGN IN'), findsOneWidget);
    expect(find.text('SCAN A DIFFERENT CODE'), findsOneWidget);
  });

  testWidgets('FloorScreen renders section headers and table tiles', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          floorControllerProvider.overrideWith((ref) => _FakeFloorController()),
        ],
        child: const MaterialApp(home: Scaffold(body: FloorScreen())),
      ),
    );
    await tester.pump();
    expect(find.text('SHOW ALL SECTIONS'), findsOneWidget);
    expect(find.text('MAIN HALL'), findsOneWidget);
    expect(find.text('MH-1'), findsOneWidget);
    expect(find.text('Vacant'), findsOneWidget);
  });

  testWidgets('OrderScreen displays CURRENT KOT CART and SEND TO KOT button', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderControllerProvider.overrideWith((ref) => _FakeOrderController(ref)),
        ],
        child: const MaterialApp(home: OrderScreen()),
      ),
    );
    await tester.pump();
    expect(find.text('SEND TO KOT (2)'), findsOneWidget);
  });
}

class _StaticSessionController extends SessionController {
  _StaticSessionController(Ref ref, SessionState initial)
      : super(
          ref: ref,
          wifiGuard: WifiGuard(bypassForTest: true),
          store: SecurePairingStore(),
          authRepo: ref.read(authRepositoryProvider),
          discovery: ref.read(lanDiscoveryProvider),
          client: ref.read(backendClientProvider),
        ) {
    state = initial;
  }
}

class _FakeFloorController extends StateNotifier<FloorState> implements FloorController {
  _FakeFloorController()
      : super(
          const FloorState(
            groups: [
              FloorGroup(
                id: 's1',
                branchId: 'b1',
                name: 'Main Hall',
                displayOrder: 1,
                isActive: true,
              ),
            ],
            tables: [
              FloorTable(
                id: 't1',
                branchId: 'b1',
                sectionId: 's1',
                sectionName: 'Main Hall',
                tableNumber: 'MH-1',
                capacity: 4,
                status: TableStatus.available,
                liveOrderCount: 0,
                liveTotal: 0,
                liveParties: [],
              ),
            ],
          ),
        );

  @override
  Future<void> load({bool silent = false}) async {}

  @override
  void selectSection(String? sectionId) {}

  @override
  void setSearchQuery(String query) {}
}

class _FakeOrderController extends StateNotifier<OrderViewState>
    implements OrderController {
  _FakeOrderController(this.ref)
      : super(
          const OrderViewState(
            table: FloorTable(
              id: 't1',
              branchId: 'b1',
              sectionId: 's1',
              sectionName: 'Main Hall',
              tableNumber: 'MH-1',
              capacity: 4,
              status: TableStatus.occupied,
              liveOrderCount: 1,
              liveTotal: 70000,
              liveParties: [],
            ),
            order: OrderRecord(
              id: 'ord-1',
              branchId: 'b1',
              orderNumber: 'ORD-001',
              tableId: 't1',
              tableNumber: 'MH-1',
              serviceType: 'DINE_IN',
              status: 'OPEN',
              subtotal: 70000,
              taxAmount: 3500,
              cgstAmount: 1750,
              sgstAmount: 1750,
              grandTotal: 73500,
              lines: [
                OrderLine(
                  id: 'l1',
                  orderId: 'ord-1',
                  dishId: 'd1',
                  dishPortionId: 'p1',
                  dishName: 'Chicken Mandi',
                  portionName: '1 Person',
                  unitPrice: 35000,
                  quantity: 2,
                  lineTotal: 70000,
                  billableQuantity: 2,
                  billableTotal: 70000,
                  status: 'PENDING',
                  roundNumber: 1,
                  cancelledQuantity: 0,
                ),
              ],
            ),
          ),
        );

  @override
  final Ref ref;

  @override
  Future<void> addLine({
    String? dishId,
    required String dishPortionId,
    required int quantity,
    String? note,
  }) async {}

  @override
  Future<void> cancelLine({required OrderLine line, required int quantity, required String reason}) async {}

  @override
  Future<OrderRecord> cancelOrder({String? reason}) async => state.order!;

  @override
  void clear() {}

  @override
  Future<KotTicket> fireKot() async => throw UnimplementedError();

  @override
  Future<BillRecord> generateBill({bool? waiterMarkedPaid, bool? save}) async =>
      throw UnimplementedError();

  @override
  Future<void> loadMenu({bool silent = false}) async {}

  @override
  Future<OrderRecord> openExistingOrder(String orderId) async => state.order!;

  @override
  Future<OrderRecord> openForTable({
    required FloorTable table,
    int guestCount = 2,
    String? partyLabel,
    bool forceNewParty = false,
  }) async =>
      state.order!;

  @override
  Future<({String? jobId, String? printerId, bool queued})> printBill({
    required String billId,
    bool isReprint = false,
  }) async =>
      (queued: true, jobId: null, printerId: null);

  @override
  Future<void> refreshOrder() async {}

  @override
  Future<BillRecord> refundBill({
    required String billId,
    required String paymentId,
    required int amount,
    required String reason,
  }) async =>
      throw UnimplementedError();

  @override
  Future<void> removeLine(OrderLine line) async {}

  @override
  void selectCategory(String? catId) {}

  @override
  void setMenuSearch(String q) {}

  @override
  Future<BillRecord> settleBill({
    required String billId,
    required List<({int amount, String method, String? reference})> tenders,
  }) async =>
      throw UnimplementedError();

  @override
  Future<FloorTable> toggleHold() async => state.table!;

  @override
  Future<void> updateLine({required OrderLine line, int? quantity, String? note}) async {}

  @override
  Future<BillRecord> voidBill({required String billId, required String reason}) async =>
      throw UnimplementedError();
}
