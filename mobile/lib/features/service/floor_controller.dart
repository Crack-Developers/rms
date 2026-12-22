import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/backend_config.dart';
import '../../core/network/backend_client.dart';
import '../../core/providers.dart';
import '../../core/storage/secure_store.dart';
import '../auth/session_controller.dart';
import 'data/service_models.dart';
import 'data/service_repository.dart';

class FloorState {
  final List<FloorGroup> groups;
  final List<FloorTable> tables;
  final String? selectedSectionId;
  final String searchQuery;
  final bool isLoading;
  final bool fromCache;
  final String? errorMessage;

  const FloorState({
    this.groups = const [],
    this.tables = const [],
    this.selectedSectionId,
    this.searchQuery = '',
    this.isLoading = false,
    this.fromCache = false,
    this.errorMessage,
  });

  int get onHoldCount => tables.where((t) => t.onHold).length;

  List<FloorTable> get filteredTables {
    final q = searchQuery.trim().toLowerCase();
    return tables.where((t) {
      if (selectedSectionId != null && t.sectionId != selectedSectionId) {
        return false;
      }
      if (q.isNotEmpty) {
        final matchNum = t.tableNumber.toLowerCase().contains(q);
        final matchSec = t.sectionName.toLowerCase().contains(q);
        if (!matchNum && !matchSec) return false;
      }
      return true;
    }).toList();
  }

  Map<FloorGroup, List<FloorTable>> get groupedTables {
    final list = filteredTables;
    final map = <FloorGroup, List<FloorTable>>{};
    for (final g in groups) {
      final matching = list.where((t) => t.sectionId == g.id).toList();
      if (matching.isNotEmpty || selectedSectionId == g.id) {
        map[g] = matching;
      }
    }
    return map;
  }

  FloorState copyWith({
    List<FloorGroup>? groups,
    List<FloorTable>? tables,
    String? selectedSectionId,
    bool clearSection = false,
    String? searchQuery,
    bool? isLoading,
    bool? fromCache,
    String? errorMessage,
    bool clearError = false,
  }) {
    return FloorState(
      groups: groups ?? this.groups,
      tables: tables ?? this.tables,
      selectedSectionId:
          clearSection ? null : (selectedSectionId ?? this.selectedSectionId),
      searchQuery: searchQuery ?? this.searchQuery,
      isLoading: isLoading ?? this.isLoading,
      fromCache: fromCache ?? this.fromCache,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class FloorController extends StateNotifier<FloorState> {
  FloorController({
    required ServiceRepository repo,
    required LocalCacheStore cache,
    required BackendClient client,
  })  : _repo = repo,
        _cache = cache,
        super(const FloorState()) {
    _sub = client.socketEvents.listen(_onSocketEvent);
  }

  final ServiceRepository _repo;
  final LocalCacheStore _cache;
  StreamSubscription<SocketRealtimeEvent>? _sub;
  Timer? _debounce;

  Future<void> load({bool silent = false}) async {
    if (!silent) {
      state = state.copyWith(isLoading: state.tables.isEmpty, clearError: true);
    }

    if (state.tables.isEmpty) {
      final cached = await _cache.readFloor();
      if (cached != null) {
        final gs = (cached['sections'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => FloorGroup.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final ts = (cached['tables'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => FloorTable.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        if (ts.isNotEmpty) {
          state = state.copyWith(groups: gs, tables: ts, fromCache: true);
        }
      }
    }

    try {
      final res = await Future.wait([
        _repo.getSections(),
        _repo.getTables(),
      ]);
      final groups = (res[0] as List<FloorGroup>)
        ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
      final tables = (res[1] as List<FloorTable>)
        ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));

      state = state.copyWith(
        groups: groups,
        tables: tables,
        isLoading: false,
        fromCache: false,
        clearError: true,
      );

      await _cache.saveFloor(
        sections: groups.map((g) => g.toJson()).toList(),
        tables: tables.map((t) => t.toJson()).toList(),
      );
    } on BackendException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
    } catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: 'Cannot load the floor: $e');
    }
  }

  void selectSection(String? sectionId) {
    state = state.copyWith(
      selectedSectionId: sectionId,
      clearSection: sectionId == null,
    );
  }

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  void _onSocketEvent(SocketRealtimeEvent evt) {
    const watch = {
      'table:status_changed',
      'order:created',
      'order:updated',
      'kot:fired',
      'layout:changed',
      'bill:generated',
      'bill:marked_paid',
      'bill:settled',
      'bill:voided',
      'bill:discarded',
      'reservation:changed',
      'reservation:auto_released',
    };
    if (!watch.contains(evt.name)) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () {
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

final floorControllerProvider =
    StateNotifierProvider<FloorController, FloorState>((ref) {
  final ctrl = FloorController(
    repo: ref.watch(serviceRepositoryProvider),
    cache: ref.watch(localCacheStoreProvider),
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
