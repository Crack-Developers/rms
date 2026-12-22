import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/backend_config.dart';
import '../../core/network/backend_client.dart';
import '../../core/providers.dart';
import '../auth/session_controller.dart';
import 'data/service_models.dart';
import 'data/service_repository.dart';

class ActiveOrdersState {
  final List<OrderRecord> orders;
  final List<KotTicket> kots;
  final bool isLoading;
  final String? errorMessage;

  const ActiveOrdersState({
    this.orders = const [],
    this.kots = const [],
    this.isLoading = false,
    this.errorMessage,
  });

  ActiveOrdersState copyWith({
    List<OrderRecord>? orders,
    List<KotTicket>? kots,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ActiveOrdersState(
      orders: orders ?? this.orders,
      kots: kots ?? this.kots,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class ActiveOrdersController extends StateNotifier<ActiveOrdersState> {
  ActiveOrdersController({
    required ServiceRepository repo,
    required BackendClient client,
  })  : _repo = repo,
        super(const ActiveOrdersState()) {
    _sub = client.socketEvents.listen(_onSocketEvent);
  }

  final ServiceRepository _repo;
  StreamSubscription<SocketRealtimeEvent>? _sub;
  Timer? _debounce;

  Future<void> load({bool silent = false}) async {
    if (!silent) {
      state = state.copyWith(isLoading: state.orders.isEmpty && state.kots.isEmpty, clearError: true);
    }
    try {
      final res = await Future.wait([
        _repo.activeOrders(),
        _repo.activeKots(),
      ]);
      final allOrders = res[0] as List<OrderRecord>;
      final activeOrders = allOrders
          .where((o) => o.status == 'OPEN' || o.status == 'FIRED' || o.status == 'BILLED')
          .toList();
      final kots = res[1] as List<KotTicket>;

      state = state.copyWith(
        orders: activeOrders,
        kots: kots,
        isLoading: false,
        clearError: true,
      );
    } on BackendException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
    } catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  void _onSocketEvent(SocketRealtimeEvent evt) {
    const watch = {
      'order:created',
      'order:updated',
      'kot:fired',
      'kot:print_result',
      'bill:generated',
      'bill:marked_paid',
      'bill:settled',
      'bill:voided',
      'bill:discarded',
    };
    if (!watch.contains(evt.name)) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 140), () {
      unawaited(load(silent: true));
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}

final activeOrdersControllerProvider =
    StateNotifierProvider<ActiveOrdersController, ActiveOrdersState>((ref) {
  final ctrl = ActiveOrdersController(
    repo: ref.watch(serviceRepositoryProvider),
    client: ref.watch(backendClientProvider),
  );
  ref.listen<SessionState>(sessionControllerProvider, (prev, next) {
    if (next.status == SessionStatus.authenticated &&
        prev?.status != SessionStatus.authenticated) {
      unawaited(ctrl.load());
    }
  });
  if (ref.read(sessionControllerProvider).status == SessionStatus.authenticated) {
    unawaited(ctrl.load());
  }
  return ctrl;
});
