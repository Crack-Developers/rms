import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/backend_config.dart';
import '../../core/network/backend_client.dart';
import '../../core/providers.dart';
import '../../core/storage/secure_store.dart';
import '../auth/session_controller.dart';
import 'data/service_models.dart';
import 'data/service_repository.dart';

class OrderViewState {
  final FloorTable? table;
  final OrderRecord? order;
  final List<KotTicket> kots;
  final BillRecord? bill;
  final List<MenuCategory> categories;
  final List<MenuDish> dishes;
  final String selectedItemType; // FOOD | BOTTLE
  final String? selectedCategoryId;
  final String menuSearch;
  final bool isLoading;
  final bool isBusy;
  final String? errorMessage;

  const OrderViewState({
    this.table,
    this.order,
    this.kots = const [],
    this.bill,
    this.categories = const [],
    this.dishes = const [],
    this.selectedItemType = 'FOOD',
    this.selectedCategoryId,
    this.menuSearch = '',
    this.isLoading = false,
    this.isBusy = false,
    this.errorMessage,
  });

  List<MenuCategory> get filteredCategories =>
      categories.where((c) => c.itemType == selectedItemType).toList();

  int get foodCount => dishes.where((d) => d.itemType != 'BOTTLE').length;
  int get bottleCount => dishes.where((d) => d.itemType == 'BOTTLE').length;

  List<MenuDish> get filteredDishes {
    final q = menuSearch.trim().toLowerCase();
    return dishes.where((d) {
      if (d.itemType != selectedItemType) {
        return false;
      }
      if (selectedCategoryId != null && d.categoryId != selectedCategoryId) {
        return false;
      }
      if (q.isNotEmpty) {
        return d.name.toLowerCase().contains(q) ||
            d.categoryName.toLowerCase().contains(q);
      }
      return true;
    }).toList();
  }

  OrderViewState copyWith({
    FloorTable? table,
    bool clearTable = false,
    OrderRecord? order,
    bool clearOrder = false,
    List<KotTicket>? kots,
    BillRecord? bill,
    bool clearBill = false,
    List<MenuCategory>? categories,
    List<MenuDish>? dishes,
    String? selectedItemType,
    String? selectedCategoryId,
    bool clearCategory = false,
    String? menuSearch,
    bool? isLoading,
    bool? isBusy,
    String? errorMessage,
    bool clearError = false,
  }) {
    return OrderViewState(
      table: clearTable ? null : (table ?? this.table),
      order: clearOrder ? null : (order ?? this.order),
      kots: kots ?? this.kots,
      bill: clearBill ? null : (bill ?? this.bill),
      categories: categories ?? this.categories,
      dishes: dishes ?? this.dishes,
      selectedItemType: selectedItemType ?? this.selectedItemType,
      selectedCategoryId:
          clearCategory ? null : (selectedCategoryId ?? this.selectedCategoryId),
      menuSearch: menuSearch ?? this.menuSearch,
      isLoading: isLoading ?? this.isLoading,
      isBusy: isBusy ?? this.isBusy,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class OrderController extends StateNotifier<OrderViewState> {
  OrderController({
    required this.ref,
    required ServiceRepository repo,
    required LocalCacheStore cache,
    required BackendClient client,
  })  : _repo = repo,
        _cache = cache,
        super(const OrderViewState()) {
    _sub = client.socketEvents.listen(_onSocketEvent);
  }

  final Ref ref;
  final ServiceRepository _repo;
  final LocalCacheStore _cache;
  StreamSubscription<SocketRealtimeEvent>? _sub;

  void _onSocketEvent(SocketRealtimeEvent evt) {
    final cur = state.order;
    if (evt.name == 'menu:changed' || evt.name == 'stock:changed') {
      unawaited(loadMenu(silent: true));
      return;
    }
    if (cur == null) return;

    if (evt.name == 'table:status_changed' && state.table != null) {
      unawaited(_refreshTable());
    }
    if (evt.name == 'order:updated' ||
        evt.name == 'kot:fired' ||
        evt.name.startsWith('bill:')) {
      if (evt.payload is Map) {
        final m = Map<String, dynamic>.from(evt.payload as Map);
        final oid = (m['order_id'] ?? m['id'])?.toString();
        if (oid == cur.id || oid == state.bill?.id) {
          unawaited(refreshOrder());
        }
      }
    }
  }

  Future<void> _refreshTable() async {
    final t = state.table;
    if (t == null) return;
    try {
      final latest = await _repo.getTable(t.id);
      state = state.copyWith(table: latest);
    } catch (_) {}
  }

  Future<void> loadMenu({bool silent = false}) async {
    if (!silent && state.dishes.isEmpty) {
      final cached = await _cache.readMenu();
      if (cached != null) {
        final cats = (cached['categories'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => MenuCategory.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final dishes = (cached['dishes'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => MenuDish.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        if (dishes.isNotEmpty) {
          state = state.copyWith(categories: cats, dishes: dishes);
        }
      }
    }

    try {
      final res = await Future.wait([
        _repo.getCategories(),
        _repo.getDishes(),
      ]);
      final cats = (res[0] as List<MenuCategory>)
          .where((c) => c.isActive)
          .toList()
        ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
      final dishes = (res[1] as List<MenuDish>)
        ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));

      state = state.copyWith(categories: cats, dishes: dishes);
      await _cache.saveMenu(
        categories: cats.map((c) => c.toJson()).toList(),
        dishes: dishes.map((d) => d.toJson()).toList(),
      );
    } catch (_) {}
  }

  Future<OrderRecord> openForTable({
    required FloorTable table,
    int guestCount = 2,
    String? partyLabel,
    bool forceNewParty = false,
  }) async {
    state = state.copyWith(
      table: table,
      isLoading: true,
      clearError: true,
      clearBill: true,
    );
    unawaited(loadMenu());
    try {
      OrderRecord resolved;
      if (!forceNewParty) {
        final existing = await _repo.ordersForTable(table.id);
        final active = existing
            .where((o) => o.status == 'OPEN' || o.status == 'FIRED' || o.status == 'BILLED')
            .toList();
        resolved = active.isNotEmpty
            ? active.first
            : await _repo.openOrder(
                tableId: table.id,
                serviceType: 'DINE_IN',
                guestCount: guestCount,
                partyLabel: partyLabel,
              );
      } else {
        resolved = await _repo.openOrder(
          tableId: table.id,
          serviceType: 'DINE_IN',
          guestCount: guestCount,
          partyLabel: partyLabel,
        );
      }

      await _loadOrderDetails(resolved);
      return state.order!;
    } on BackendException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
      rethrow;
    }
  }

  Future<OrderRecord> openExistingOrder(String orderId) async {
    state = state.copyWith(isLoading: true, clearError: true, clearBill: true);
    unawaited(loadMenu());
    try {
      final order = await _repo.getOrder(orderId);
      if (order.tableId != null) {
        try {
          final t = await _repo.getTable(order.tableId!);
          state = state.copyWith(table: t);
        } catch (_) {}
      }
      await _loadOrderDetails(order);
      return state.order!;
    } on BackendException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
      rethrow;
    }
  }

  Future<void> _loadOrderDetails(OrderRecord order) async {
    final res = await Future.wait([
      _repo.kotsForOrder(order.id),
      _repo.billForOrder(order.id),
    ]);
    state = state.copyWith(
      order: order,
      kots: res[0] as List<KotTicket>,
      bill: res[1] as BillRecord?,
      clearBill: res[1] == null,
      isLoading: false,
    );
  }

  Future<void> refreshOrder() async {
    final cur = state.order;
    if (cur == null) return;
    try {
      final order = await _repo.getOrder(cur.id);
      await _loadOrderDetails(order);
      await _refreshTable();
    } catch (_) {}
  }

  void selectItemType(String itemType) {
    state = state.copyWith(
      selectedItemType: itemType,
      clearCategory: true,
    );
  }

  void selectCategory(String? catId) {
    state = state.copyWith(
      selectedCategoryId: catId,
      clearCategory: catId == null,
    );
  }

  void setMenuSearch(String q) {
    state = state.copyWith(menuSearch: q);
  }

  Future<void> addLine({
    String? dishId,
    required String dishPortionId,
    required int quantity,
    String? note,
  }) async {
    final cur = state.order;
    if (cur == null) return;
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final updated = await _repo.addLine(
        orderId: cur.id,
        dishId: dishId,
        dishPortionId: dishPortionId,
        quantity: quantity,
        note: note,
      );
      await _loadOrderDetails(updated);
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<void> updateLine({
    required OrderLine line,
    int? quantity,
    String? note,
  }) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final updated = quantity != null && quantity <= 0
          ? await _repo.removeLine(line.id)
          : await _repo.updateLine(lineId: line.id, quantity: quantity, note: note);
      await _loadOrderDetails(updated);
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<void> removeLine(OrderLine line) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final updated = await _repo.removeLine(line.id);
      await _loadOrderDetails(updated);
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<void> cancelLine({
    required OrderLine line,
    required int quantity,
    required String reason,
  }) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final updated = await _repo.cancelLine(
        lineId: line.id,
        quantity: quantity,
        reason: reason,
      );
      await _loadOrderDetails(updated);
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<OrderRecord> cancelOrder({String? reason}) async {
    final cur = state.order;
    if (cur == null) {
      throw const BackendException(code: 'NO_ORDER', message: 'No active order.');
    }
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final cancelled = await _repo.cancelOrder(cur.id, reason: reason);
      await _loadOrderDetails(cancelled);
      await _refreshTable();
      return cancelled;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<KotTicket> fireKot() async {
    final cur = state.order;
    if (cur == null) {
      throw const BackendException(code: 'NO_ORDER', message: 'No active order.');
    }
    final deviceId = ref.read(sessionControllerProvider).pairing?.deviceId;
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final kot = await _repo.fireOrder(orderId: cur.id, deviceId: deviceId);
      await refreshOrder();
      return kot;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<FloorTable> toggleHold() async {
    final t = state.table;
    if (t == null) {
      throw const BackendException(code: 'NO_TABLE', message: 'No table linked.');
    }
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final updated = await _repo.setHold(t.id, !t.onHold);
      state = state.copyWith(table: updated);
      return updated;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<BillRecord> generateBill({bool? waiterMarkedPaid, bool? save}) async {
    final cur = state.order;
    if (cur == null) {
      throw const BackendException(code: 'NO_ORDER', message: 'No active order.');
    }
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final bill = await _repo.generateBill(
        orderId: cur.id,
        waiterMarkedPaid: waiterMarkedPaid,
        save: save,
      );
      await refreshOrder();
      return bill;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<BillRecord> settleBill({
    required String billId,
    required List<({String method, int amount, String? reference})> tenders,
  }) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final res = await _repo.settleBill(billId, tenders);
      await refreshOrder();
      return res;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<BillRecord> voidBill({
    required String billId,
    required String reason,
  }) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final res = await _repo.voidBill(billId, reason);
      await refreshOrder();
      return res;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<BillRecord> refundBill({
    required String billId,
    required String paymentId,
    required int amount,
    required String reason,
  }) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final res = await _repo.refundBill(
        billId: billId,
        paymentId: paymentId,
        amount: amount,
        reason: reason,
      );
      await refreshOrder();
      return res;
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  void clear() {
    state = OrderViewState(
      categories: state.categories,
      dishes: state.dishes,
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

final orderControllerProvider =
    StateNotifierProvider<OrderController, OrderViewState>((ref) {
  return OrderController(
    ref: ref,
    repo: ref.watch(serviceRepositoryProvider),
    cache: ref.watch(localCacheStoreProvider),
    client: ref.watch(backendClientProvider),
  );
});
