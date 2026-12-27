import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'staff_payment_models.dart';

/// Backend-ready repository contract for Section-Based Staff Payment Configuration.
///
/// TODO(backend): Implement `ApiStaffPaymentRepository` targeting:
/// - `GET    /sections/payment-configs`
/// - `PUT    /sections/:sectionId/payment-config`
/// - `GET    /staff-payments/overrides`
/// - `POST   /staff-payments/overrides`
/// - `DELETE /staff-payments/overrides/:id`
/// - `GET    /staff-payments/records?period=daily|weekly|monthly`
/// - `POST   /staff-payments/records/recalculate`
abstract class StaffPaymentRepository {
  Future<Map<String, StaffPaymentConfig>> loadSectionConfigs();
  Future<void> saveSectionConfig(StaffPaymentConfig config);
  Future<void> deleteSectionConfig(String sectionId);

  Future<List<StaffPaymentOverride>> loadOverrides();
  Future<void> saveOverride(StaffPaymentOverride override);
  Future<void> deleteOverride(String overrideId);

  Future<List<StaffEarningRecord>> loadSavedRecords();
  Future<void> saveRecords(List<StaffEarningRecord> records);

  Future<Set<String>> loadClearedSessionIds();
  Future<void> addClearedSessionIds(Iterable<String> sessionIds);
}

/// Local SharedPreferences-backed implementation for UI development and preview.
/// Does NOT modify any existing RMS backend tables or API contracts.
class LocalStaffPaymentRepository implements StaffPaymentRepository {
  static const _kConfigsKey = 'staff_payment_section_configs_v1';
  static const _kOverridesKey = 'staff_payment_overrides_v1';
  static const _kRecordsKey = 'staff_payment_records_v1';
  static const _kClearedKey = 'staff_payment_cleared_sessions_v1';

  @override
  Future<Map<String, StaffPaymentConfig>> loadSectionConfigs() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kConfigsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (key, value) => MapEntry(
          key,
          StaffPaymentConfig.fromJson(value as Map<String, dynamic>),
        ),
      );
    } catch (_) {
      return {};
    }
  }

  @override
  Future<void> saveSectionConfig(StaffPaymentConfig config) async {
    final all = await loadSectionConfigs();
    all[config.sectionId] = config.copyWith(updatedAt: DateTime.now().toUtc());
    await _persistConfigs(all);
  }

  @override
  Future<void> deleteSectionConfig(String sectionId) async {
    final all = await loadSectionConfigs();
    if (all.remove(sectionId) != null) {
      await _persistConfigs(all);
    }
  }

  Future<void> _persistConfigs(Map<String, StaffPaymentConfig> map) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = map.map((k, v) => MapEntry(k, v.toJson()));
    await prefs.setString(_kConfigsKey, jsonEncode(payload));
  }

  @override
  Future<List<StaffPaymentOverride>> loadOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kOverridesKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => StaffPaymentOverride.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> saveOverride(StaffPaymentOverride override) async {
    final list = await loadOverrides();
    final idx = list.indexWhere(
      (o) =>
          o.id == override.id ||
          (o.waiterId == override.waiterId && o.sectionId == override.sectionId),
    );
    if (idx >= 0) {
      list[idx] = override;
    } else {
      list.add(override);
    }
    await _persistOverrides(list);
  }

  @override
  Future<void> deleteOverride(String overrideId) async {
    final list = await loadOverrides();
    list.removeWhere((o) => o.id == overrideId);
    await _persistOverrides(list);
  }

  Future<void> _persistOverrides(List<StaffPaymentOverride> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kOverridesKey,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  @override
  Future<List<StaffEarningRecord>> loadSavedRecords() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kRecordsKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      // Stored purely for future audit/sync preview. Records are recomputed cleanly
      // from occupancy sessions when opening Staff Earnings so config edits reflect.
      jsonDecode(raw);
      return [];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> saveRecords(List<StaffEarningRecord> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kRecordsKey,
      jsonEncode(records.map((r) => r.toJson()).toList()),
    );
  }

  @override
  Future<Set<String>> loadClearedSessionIds() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_kClearedKey) ?? const <String>[];
    return list.toSet();
  }

  @override
  Future<void> addClearedSessionIds(Iterable<String> sessionIds) async {
    final existing = await loadClearedSessionIds();
    existing.addAll(sessionIds);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kClearedKey, existing.toList());
  }
}

/// Converts raw orders/tables from the existing read-only RMS API into
/// deduplicated [TableOccupancySession] objects for live calculation.
List<TableOccupancySession> buildSessionsFromRmsOrders({
  required List<dynamic> orders,
  required List<dynamic> tables,
  required List<dynamic> sections,
}) {
  final sectionById = <String, String>{};
  for (final s in sections) {
    if (s is Map) {
      final id = s['id'] as String?;
      final name = s['name'] as String?;
      if (id != null && name != null) sectionById[id] = name;
    }
  }

  final tableById = <String, Map<String, dynamic>>{};
  for (final t in tables) {
    if (t is Map<String, dynamic>) {
      final id = t['id'] as String?;
      if (id != null) tableById[id] = t;
    }
  }

  final seenOrderIds = <String>{};
  final sessions = <TableOccupancySession>[];

  for (final raw in orders) {
    if (raw is! Map<String, dynamic>) continue;
    final orderId = raw['id'] as String?;
    final tableId = raw['table_id'] as String?;
    if (orderId == null || tableId == null) continue; // dine-in table orders only
    if (!seenOrderIds.add(orderId)) continue; // never count the same order twice

    final table = tableById[tableId];
    final sectionId = (table?['section_id'] as String?) ?? (raw['section_id'] as String?) ?? 'unassigned';
    final sectionName = (table?['section_name'] as String?) ?? sectionById[sectionId] ?? 'Floor';
    final tableNumber = (raw['table_number'] as String?) ?? (table?['table_number'] as String?) ?? 'Table';
    final waiterId = (raw['waiter_id'] as String?) ?? 'desk';
    final waiterName = (raw['waiter_name'] as String?) ?? 'Desk / Reception';
    final status = (raw['status'] as String?) ?? 'OPEN';
    final seatedAt = DateTime.tryParse((raw['opened_at'] as String?) ?? '') ??
        DateTime.tryParse((raw['created_at'] as String?) ?? '') ??
        DateTime.now().toUtc();
    final closedAtIso = (raw['closed_at'] as String?) ?? (status == 'SETTLED' || status == 'CANCELLED' ? raw['updated_at'] as String? : null);
    final closedAt = closedAtIso != null ? DateTime.tryParse(closedAtIso) : null;

    final isCancelled = status == 'CANCELLED';

    sessions.add(
      TableOccupancySession(
        id: 'session_$orderId',
        sectionId: sectionId,
        sectionName: sectionName,
        tableId: tableId,
        tableNumber: tableNumber,
        waiterId: waiterId,
        waiterName: waiterName,
        seatedAt: seatedAt,
        closedAt: closedAt,
        orderIds: isCancelled ? const [] : [orderId],
        cancelledOrderIds: isCancelled ? [orderId] : const [],
        orderNumber: raw['order_number'] as String?,
        status: status,
      ),
    );
  }

  sessions.sort((a, b) => b.seatedAt.compareTo(a.seatedAt));
  return sessions;
}

/// Optional sample preview sessions for testing Daily / Weekly / Monthly
/// summaries before backend historical tracking is connected.
List<TableOccupancySession> buildSamplePreviewSessions({
  required List<dynamic> sections,
  required List<dynamic> waiters,
}) {
  final now = DateTime.now();
  String secId(int i) =>
      sections.isNotEmpty ? ((sections[i % sections.length] as Map)['id'] as String) : 'sample-sec-${i + 1}';
  String secName(int i) =>
      sections.isNotEmpty ? ((sections[i % sections.length] as Map)['name'] as String) : (i.isEven ? 'Main Hall' : 'Outdoor Patio');
  String wId(int i) =>
      waiters.isNotEmpty ? ((waiters[i % waiters.length] as Map)['id'] as String) : 'sample-waiter-${i + 1}';
  String wName(int i) =>
      waiters.isNotEmpty ? ((waiters[i % waiters.length] as Map)['full_name'] as String) : ['Arun Kumar', 'Meera Nair', 'Karthik R.'][i % 3];

  return [
    TableOccupancySession(
      id: 'sample_1',
      sectionId: secId(0),
      sectionName: secName(0),
      tableId: 'sample_t1',
      tableNumber: 'T1',
      waiterId: wId(0),
      waiterName: wName(0),
      seatedAt: now.subtract(const Duration(minutes: 48)),
      orderIds: const ['S-ORD-101', 'S-ORD-102'],
      orderNumber: 'ORD-S101',
      status: 'OPEN',
      isSamplePreview: true,
    ),
    TableOccupancySession(
      id: 'sample_2',
      sectionId: secId(0),
      sectionName: secName(0),
      tableId: 'sample_t3',
      tableNumber: 'T3',
      waiterId: wId(1),
      waiterName: wName(1),
      seatedAt: now.subtract(const Duration(hours: 3, minutes: 20)),
      closedAt: now.subtract(const Duration(hours: 2, minutes: 5)),
      orderIds: const ['S-ORD-103', 'S-ORD-104', 'S-ORD-105'],
      cancelledOrderIds: const ['S-ORD-106'],
      orderNumber: 'ORD-S103',
      status: 'SETTLED',
      isSamplePreview: true,
    ),
    TableOccupancySession(
      id: 'sample_3',
      sectionId: secId(1),
      sectionName: secName(1),
      tableId: 'sample_p2',
      tableNumber: 'T5',
      waiterId: wId(2),
      waiterName: wName(2),
      seatedAt: now.subtract(const Duration(days: 3, hours: 2)),
      closedAt: now.subtract(const Duration(days: 3, minutes: 35)),
      orderIds: const ['S-ORD-201', 'S-ORD-202', 'S-ORD-203', 'S-ORD-204'],
      orderNumber: 'ORD-S201',
      status: 'SETTLED',
      isSamplePreview: true,
    ),
    TableOccupancySession(
      id: 'sample_4',
      sectionId: secId(0),
      sectionName: secName(0),
      tableId: 'sample_t4',
      tableNumber: 'T4',
      waiterId: wId(0),
      waiterName: wName(0),
      seatedAt: now.subtract(const Duration(days: 12, hours: 4)),
      closedAt: now.subtract(const Duration(days: 12, hours: 2, minutes: 45)),
      orderIds: const ['S-ORD-301', 'S-ORD-302'],
      cancelledOrderIds: const ['S-ORD-303'],
      orderNumber: 'ORD-S301',
      status: 'SETTLED',
      isSamplePreview: true,
    ),
  ];
}

/// Immutable state container for staff payment configurations and overrides.
class StaffPaymentState {
  const StaffPaymentState({
    this.loading = true,
    this.sectionConfigs = const {},
    this.overrides = const [],
    this.clearedSessionIds = const {},
    this.showSamplePreview = false,
  });

  final bool loading;
  final Map<String, StaffPaymentConfig> sectionConfigs;
  final List<StaffPaymentOverride> overrides;
  final Set<String> clearedSessionIds;
  final bool showSamplePreview;

  StaffPaymentState copyWith({
    bool? loading,
    Map<String, StaffPaymentConfig>? sectionConfigs,
    List<StaffPaymentOverride>? overrides,
    Set<String>? clearedSessionIds,
    bool? showSamplePreview,
  }) {
    return StaffPaymentState(
      loading: loading ?? this.loading,
      sectionConfigs: sectionConfigs ?? this.sectionConfigs,
      overrides: overrides ?? this.overrides,
      clearedSessionIds: clearedSessionIds ?? this.clearedSessionIds,
      showSamplePreview: showSamplePreview ?? this.showSamplePreview,
    );
  }
}

class StaffPaymentNotifier extends StateNotifier<StaffPaymentState> {
  StaffPaymentNotifier(this._repo) : super(const StaffPaymentState()) {
    load();
  }

  final StaffPaymentRepository _repo;

  Future<void> load() async {
    final results = await Future.wait([
      _repo.loadSectionConfigs(),
      _repo.loadOverrides(),
      _repo.loadClearedSessionIds(),
    ]);
    state = state.copyWith(
      loading: false,
      sectionConfigs: results[0] as Map<String, StaffPaymentConfig>,
      overrides: results[1] as List<StaffPaymentOverride>,
      clearedSessionIds: results[2] as Set<String>,
    );
  }

  Future<void> clearSessionCharges(Iterable<String> sessionIds) async {
    final ids = sessionIds.where((id) => id.isNotEmpty).toList();
    if (ids.isEmpty) return;
    await _repo.addClearedSessionIds(ids);
    state = state.copyWith(
      clearedSessionIds: {...state.clearedSessionIds, ...ids},
    );
  }

  Future<void> saveSectionConfig(StaffPaymentConfig config) async {
    await _repo.saveSectionConfig(config);
    final next = Map<String, StaffPaymentConfig>.from(state.sectionConfigs);
    next[config.sectionId] = config.copyWith(updatedAt: DateTime.now().toUtc());
    state = state.copyWith(sectionConfigs: next);
  }

  Future<void> deleteSectionConfig(String sectionId) async {
    await _repo.deleteSectionConfig(sectionId);
    final next = Map<String, StaffPaymentConfig>.from(state.sectionConfigs);
    next.remove(sectionId);
    state = state.copyWith(sectionConfigs: next);
  }

  Future<void> saveOverride(StaffPaymentOverride override) async {
    await _repo.saveOverride(override);
    final next = List<StaffPaymentOverride>.from(state.overrides);
    final idx = next.indexWhere(
      (o) =>
          o.id == override.id ||
          (o.waiterId == override.waiterId && o.sectionId == override.sectionId),
    );
    if (idx >= 0) {
      next[idx] = override;
    } else {
      next.add(override);
    }
    state = state.copyWith(overrides: next);
  }

  Future<void> deleteOverride(String overrideId) async {
    await _repo.deleteOverride(overrideId);
    final next = state.overrides.where((o) => o.id != overrideId).toList();
    state = state.copyWith(overrides: next);
  }

  Future<void> persistRecordsSnapshot(List<StaffEarningRecord> records) async {
    await _repo.saveRecords(records);
  }

  void setSamplePreview(bool value) {
    state = state.copyWith(showSamplePreview: value);
  }
}

final staffPaymentRepositoryProvider = Provider<StaffPaymentRepository>((ref) {
  // TODO(backend): Return ApiStaffPaymentRepository(ref.watch(apiClientProvider)) once backend endpoints exist.
  return LocalStaffPaymentRepository();
});

final staffPaymentProvider = StateNotifierProvider<StaffPaymentNotifier, StaffPaymentState>((ref) {
  return StaffPaymentNotifier(ref.watch(staffPaymentRepositoryProvider));
});
