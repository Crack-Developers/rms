import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import '../staff_payments/staff_payment_config_widget.dart';
import '../staff_payments/staff_payment_repository.dart';
import 'pos_dialogs.dart';

class PosScreen extends ConsumerStatefulWidget {
  const PosScreen({super.key});

  @override
  ConsumerState<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends ConsumerState<PosScreen> {
  bool _loading = true;
  bool _openingTable = false;
  bool _compactLayout = false;
  String? _error;
  List<dynamic> _sections = [];
  List<dynamic> _tables = [];
  List<dynamic> _waiters = [];
  List<dynamic> _activeOrders = [];
  String _search = '';
  String? _statusFilter;
  StreamSubscription<RealtimeEvent>? _sub;
  Timer? _elapsedTicker;

  @override
  void initState() {
    super.initState();
    _loadAll();
    _elapsedTicker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (const {
        'table:status_changed',
        'layout:changed',
        'order:created',
        'order:updated',
        'order:changed',
        'bill:generated',
        'bill:settled',
        'bill:voided',
        'reservation:changed',
        'reservation:auto_released',
      }.contains(evt.name)) {
        _loadAll(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _elapsedTicker?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _loadAll({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final session = ref.read(sessionProvider);
      final results = await Future.wait([
        api.get('/sections'),
        api.get('/tables'),
        api.get('/orders', query: {'activeOnly': 'true'}),
        if (session.isDeskOrAdmin) api.get('/waiters') else Future.value({'waiters': []}),
      ]);

      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _sections = (results[0]['sections'] as List<dynamic>?) ?? [];
        _tables = (results[1]['tables'] as List<dynamic>?) ?? [];
        _activeOrders = (results[2]['orders'] as List<dynamic>?) ?? [];
        _waiters = (results[3]['waiters'] as List<dynamic>?) ?? [];
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  String _formatElapsed(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return '';
    final diff = DateTime.now().toUtc().difference(dt.toUtc());
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    return '${diff.inHours}h ${diff.inMinutes % 60}m';
  }

  Future<void> _onTableTap(Map<String, dynamic> table) async {
    final status = (table['status'] as String?) ?? 'AVAILABLE';
    final activeOrderId = table['active_order_id'] as String?;

    if (activeOrderId != null) {
      if (status == 'BILLING') {
        // Open billing/payment modal directly, with option to inspect order
        final detail = await ref.read(apiClientProvider).get('/orders/$activeOrderId');
        if (!mounted) return;
        await showBillSettlementDialog(
          context,
          api: ref.read(apiClientProvider),
          orderDetail: detail,
          isDeskOrAdmin: ref.read(sessionProvider).isDeskOrAdmin,
          onChanged: () => _loadAll(silent: true),
        );
        return;
      }
      if (mounted) context.go('/pos/order/$activeOrderId');
      return;
    }

    if (status == 'ON_HOLD') {
      final release = await confirmDestructiveDialog(
        context,
        title: 'Table ${table['table_number']} is On Hold',
        message: 'Release the hold on this table so it becomes Vacant?',
        confirmLabel: 'Release Hold',
      );
      if (release) {
        await ref.read(apiClientProvider).post('/tables/${table['id']}/hold', data: {'release': true});
        await _loadAll(silent: true);
      }
      return;
    }

    if (status == 'RESERVED') {
      final resId = table['pending_reservation_id'] as String?;
      if (resId != null) {
        final action = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Reserved · ${table['table_number']}'),
            content: Text(
              'Guest: ${table['reserved_guest_name'] ?? 'Guest'}\nReserved for: ${formatIstDateTime(table['reserved_for'] as String?)}',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, 'manage'),
                child: const Text('Manage Reservations'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, 'seat'),
                child: const Text('Seat Guests'),
              ),
            ],
          ),
        );
        if (action == 'seat') {
          try {
            final res = await ref.read(apiClientProvider).post('/reservations/$resId/seat');
            final oid = res['order']?['id'] as String?;
            await _loadAll(silent: true);
            if (oid != null && mounted) context.go('/pos/order/$oid');
          } catch (e) {
            if (mounted) showAppToast(context, e.toString(), isError: true);
          }
          return;
        } else if (action == 'manage' && mounted) {
          await showReservationsDialog(
            context,
            api: ref.read(apiClientProvider),
            tables: _tables,
            onSeated: () => _loadAll(silent: true),
          );
          return;
        }
      }
      return;
    }

    // Vacant table -> create order immediately with no confirmation modal
    if (_openingTable) return;
    _openingTable = true;
    try {
      final capacity = (table['capacity'] as int?) ?? 4;
      final defaultGuests = capacity >= 2 ? 2 : 1;
      final res = await ref.read(apiClientProvider).post('/orders', data: {
        'tableId': table['id'],
        'serviceType': 'DINE_IN',
        'guestCount': defaultGuests,
      });
      final order = res['order'] as Map<String, dynamic>;
      if (mounted) {
        context.go('/pos/order/${order['id']}');
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      _openingTable = false;
    }
  }

  Future<void> _addSectionDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final tablesCtrl = TextEditingController(text: '4');
    final seatsCtrl = TextEditingController(text: '4');
    final payCtrl = StaffPaymentFormController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Create Section'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: nameCtrl, autofocus: true, decoration: const InputDecoration(labelText: 'Section name *')),
                  const SizedBox(height: 10),
                  TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: tablesCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Initial tables'))),
                      const SizedBox(width: 10),
                      Expanded(child: TextField(controller: seatsCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seats each'))),
                    ],
                  ),
                  const SizedBox(height: 14),
                  StaffPaymentConfigPanel(
                    controller: payCtrl,
                    onChanged: () => setS(() {}),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) {
                  showAppToast(ctx, 'Enter a section name', isError: true);
                  return;
                }
                if (!payCtrl.validate()) {
                  setS(() {});
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Save Section'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      try {
        final res = await ref.read(apiClientProvider).post('/sections', data: {
          'name': nameCtrl.text.trim(),
          'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
          'tableCount': int.tryParse(tablesCtrl.text) ?? 0,
          'seatsPerTable': int.tryParse(seatsCtrl.text) ?? 4,
        });
        final newSectionId = (res['section'] as Map<String, dynamic>?)?['id'] as String?;
        if (newSectionId != null) {
          await ref
              .read(staffPaymentProvider.notifier)
              .saveSectionConfig(payCtrl.buildConfig(newSectionId));
        }
        await _loadAll(silent: true);
        if (mounted) {
          showAppToast(
            context,
            payCtrl.enabled
                ? 'Section created with ${payCtrl.paymentType.label.toLowerCase()} config'
                : 'Section created',
          );
        }
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
    nameCtrl.dispose();
    descCtrl.dispose();
    tablesCtrl.dispose();
    seatsCtrl.dispose();
    payCtrl.dispose();
  }

  Future<void> _editSectionDialog(Map<String, dynamic> sec) async {
    final secId = sec['id'] as String;
    final nameCtrl = TextEditingController(text: sec['name'] as String);
    final descCtrl = TextEditingController(text: (sec['description'] as String?) ?? '');
    final existingCfg = ref.read(staffPaymentProvider).sectionConfigs[secId];
    final payCtrl = StaffPaymentFormController(initial: existingCfg);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Edit Section'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: nameCtrl, autofocus: true, decoration: const InputDecoration(labelText: 'Section name *')),
                  const SizedBox(height: 10),
                  TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
                  const SizedBox(height: 14),
                  StaffPaymentConfigPanel(
                    controller: payCtrl,
                    onChanged: () => setS(() {}),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) {
                  showAppToast(ctx, 'Enter a section name', isError: true);
                  return;
                }
                if (!payCtrl.validate()) {
                  setS(() {});
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Save Changes'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      try {
        await ref.read(apiClientProvider).patch('/sections/$secId', data: {
          'name': nameCtrl.text.trim(),
          'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
        });
        await ref
            .read(staffPaymentProvider.notifier)
            .saveSectionConfig(payCtrl.buildConfig(secId));
        await _loadAll(silent: true);
        if (mounted) showAppToast(context, 'Section and payment configuration saved');
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
    nameCtrl.dispose();
    descCtrl.dispose();
    payCtrl.dispose();
  }

  Future<void> _reorderSection(int idx, int delta) async {
    final target = idx + delta;
    if (target < 0 || target >= _sections.length) return;
    final ids = _sections.map((s) => s['id'] as String).toList();
    final item = ids.removeAt(idx);
    ids.insert(target, item);
    try {
      await ref.read(apiClientProvider).put('/sections/order', data: {'sectionIds': ids});
      await _loadAll(silent: true);
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  Future<void> _addTableDialog(Map<String, dynamic> section) async {
    final numCtrl = TextEditingController(
      text: '${(section['name'] as String).toUpperCase()}-${((section['table_count'] as int?) ?? 0) + 1}',
    );
    final capCtrl = TextEditingController(text: '4');
    final descCtrl = TextEditingController();
    String selectedSecId = section['id'] as String;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Add Table'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: numCtrl, decoration: const InputDecoration(labelText: 'Table name/number *')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: selectedSecId,
                  decoration: const InputDecoration(labelText: 'Section'),
                  items: _sections
                      .map((s) => DropdownMenuItem<String>(value: s['id'] as String, child: Text(s['name'] as String)))
                      .toList(),
                  onChanged: (v) => setS(() => selectedSecId = v ?? selectedSecId),
                ),
                const SizedBox(height: 10),
                TextField(controller: capCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seating capacity *')),
                const SizedBox(height: 10),
                TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save Table')),
          ],
        ),
      ),
    );
    if (ok == true && numCtrl.text.trim().isNotEmpty) {
      try {
        await ref.read(apiClientProvider).post('/tables', data: {
          'sectionId': selectedSecId,
          'tableNumber': numCtrl.text.trim(),
          'capacity': int.tryParse(capCtrl.text) ?? 4,
          'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
        });
        await _loadAll(silent: true);
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _editTableDialog(Map<String, dynamic> table) async {
    final numCtrl = TextEditingController(text: table['table_number'] as String);
    final capCtrl = TextEditingController(text: '${table['capacity']}');
    String sectionId = table['section_id'] as String;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Edit ${table['table_number']}'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: numCtrl, decoration: const InputDecoration(labelText: 'Table name/number')),
                const SizedBox(height: 10),
                TextField(controller: capCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seating capacity')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: sectionId,
                  decoration: const InputDecoration(labelText: 'Section'),
                  items: _sections
                      .map((s) => DropdownMenuItem<String>(value: s['id'] as String, child: Text(s['name'] as String)))
                      .toList(),
                  onChanged: (v) => setS(() => sectionId = v ?? sectionId),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiClientProvider).patch('/tables/${table['id']}', data: {
          'tableNumber': numCtrl.text.trim(),
          'capacity': int.tryParse(capCtrl.text) ?? 4,
          'sectionId': sectionId,
        });
        await _loadAll(silent: true);
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _mergeOrdersDialog() async {
    final mergeable = _activeOrders.where((o) => o['status'] == 'OPEN' || o['status'] == 'FIRED').toList();
    if (mergeable.length < 2) {
      showAppToast(context, 'At least two open/fired active orders are needed to merge', isError: true);
      return;
    }
    String sourceId = mergeable[0]['id'] as String;
    String targetId = mergeable[1]['id'] as String;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Merge Tables / Orders'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: sourceId,
                  decoration: const InputDecoration(labelText: 'Source order (move items from)'),
                  items: mergeable
                      .map((o) => DropdownMenuItem<String>(
                            value: o['id'] as String,
                            child: Text('${o['table_number'] ?? o['service_type']} · ${o['order_number']} (${formatPaise(o['grand_total'])})'),
                          ))
                      .toList(),
                  onChanged: (v) => setS(() => sourceId = v ?? sourceId),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: targetId,
                  decoration: const InputDecoration(labelText: 'Target order (keep here)'),
                  items: mergeable
                      .map((o) => DropdownMenuItem<String>(
                            value: o['id'] as String,
                            child: Text('${o['table_number'] ?? o['service_type']} · ${o['order_number']} (${formatPaise(o['grand_total'])})'),
                          ))
                      .toList(),
                  onChanged: (v) => setS(() => targetId = v ?? targetId),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Merge')),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiClientProvider).post('/table-merges', data: {
          'sourceOrderId': sourceId,
          'targetOrderId': targetId,
        });
        await _loadAll(silent: true);
        if (mounted) {
          showAppToast(context, 'Orders merged');
          context.go('/pos/order/$targetId');
        }
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final staffPayments = ref.watch(staffPaymentProvider);
    final api = ref.read(apiClientProvider);

    final counts = {
      'AVAILABLE': _tables.where((t) => t['status'] == 'AVAILABLE').length,
      'OCCUPIED': _tables.where((t) => t['status'] == 'OCCUPIED').length,
      'BILLING': _tables.where((t) => t['status'] == 'BILLING').length,
      'RESERVED': _tables.where((t) => t['status'] == 'RESERVED').length,
      'ON_HOLD': _tables.where((t) => t['status'] == 'ON_HOLD').length,
    };

    final filteredTables = _tables.where((t) {
      if (_statusFilter != null && t['status'] != _statusFilter) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        final numMatch = (t['table_number'] as String).toLowerCase().contains(q);
        final secMatch = ((t['section_name'] as String?) ?? '').toLowerCase().contains(q);
        return numMatch || secMatch;
      }
      return true;
    }).toList();

    return Column(
      children: [
        // Horizontal Toolbar
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
          child: Row(
            children: [
              SizedBox(
                width: 300,
                child: TextField(
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Find a table — number or section',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 13.5),
                    prefixIcon: Icon(Icons.search, color: Colors.white.withValues(alpha: 0.8), size: 20),
                    filled: true,
                    fillColor: AppColors.navyDark,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _FilterChipPill(
                        label: '${counts['AVAILABLE']} Vacant',
                        selected: _statusFilter == 'AVAILABLE',
                        dotColor: const Color(0xFF94A3B8),
                        onTap: () => setState(() => _statusFilter = _statusFilter == 'AVAILABLE' ? null : 'AVAILABLE'),
                      ),
                      _FilterChipPill(
                        label: '${counts['OCCUPIED']} Occupied',
                        selected: _statusFilter == 'OCCUPIED',
                        dotColor: const Color(0xFFF59E0B),
                        onTap: () => setState(() => _statusFilter = _statusFilter == 'OCCUPIED' ? null : 'OCCUPIED'),
                      ),
                      _FilterChipPill(
                        label: '${counts['BILLING']} Billed',
                        selected: _statusFilter == 'BILLING',
                        dotColor: const Color(0xFF22C55E),
                        onTap: () => setState(() => _statusFilter = _statusFilter == 'BILLING' ? null : 'BILLING'),
                      ),
                      _FilterChipPill(
                        label: '${counts['RESERVED']} Reserved',
                        selected: _statusFilter == 'RESERVED',
                        dotColor: const Color(0xFF3B82F6),
                        onTap: () => setState(() => _statusFilter = _statusFilter == 'RESERVED' ? null : 'RESERVED'),
                      ),
                      _FilterChipPill(
                        label: '${counts['ON_HOLD']} On Hold',
                        selected: _statusFilter == 'ON_HOLD',
                        dotColor: const Color(0xFFA855F7),
                        onTap: () => setState(() => _statusFilter = _statusFilter == 'ON_HOLD' ? null : 'ON_HOLD'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: () => showReservationsDialog(
                  context,
                  api: api,
                  tables: _tables,
                  onSeated: () => _loadAll(silent: true),
                ),
                icon: const Icon(Icons.event_note_outlined, size: 17),
                label: const Text('Reservations'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: _mergeOrdersDialog,
                icon: const Icon(Icons.merge_type_rounded, size: 17),
                label: const Text('Merge'),
              ),
              const SizedBox(width: 6),
              if (session.isDeskOrAdmin)
                IconButton(
                  tooltip: 'Staff Earnings Report',
                  onPressed: () => context.go('/reports?tab=staff'),
                  icon: const Icon(Icons.payments_outlined, color: Colors.white70),
                ),
              IconButton(
                tooltip: 'Order History & Audit Log',
                onPressed: () => showOrderHistoryDialog(context, api: api),
                icon: const Icon(Icons.history_rounded, color: Colors.white70),
              ),
              IconButton(
                tooltip: _compactLayout ? 'Standard cards' : 'Compact grid',
                onPressed: () => setState(() => _compactLayout = !_compactLayout),
                icon: Icon(_compactLayout ? Icons.view_agenda_outlined : Icons.grid_view_rounded, color: Colors.white70),
              ),
              IconButton(
                tooltip: 'Refresh floor',
                onPressed: _loadAll,
                icon: const Icon(Icons.refresh, color: Colors.white70),
              ),
              if (session.isDeskOrAdmin) ...[
                const SizedBox(width: 6),
                ElevatedButton.icon(
                  onPressed: _addSectionDialog,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Section'),
                ),
              ],
            ],
          ),
        ),

        // Floor Body
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading restaurant floor...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _loadAll)
                  : ListView(
                      padding: const EdgeInsets.all(24),
                      children: [
                        if (_sections.isEmpty)
                          EmptyStateView(
                            icon: Icons.table_restaurant_outlined,
                            title: 'No sections configured',
                            subtitle: 'Create a floor section to start arranging tables.',
                            action: session.isDeskOrAdmin
                                ? ElevatedButton.icon(
                                    onPressed: _addSectionDialog,
                                    icon: const Icon(Icons.add),
                                    label: const Text('Add Section'),
                                  )
                                : null,
                          )
                        else
                          ..._sections.asMap().entries.map((entry) {
                            final secIdx = entry.key;
                            final secMap = entry.value as Map<String, dynamic>;
                            final secTables = filteredTables
                                .where((t) => t['section_id'] == secMap['id'])
                                .toList();
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 24),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Section Header
                                  Row(
                                    children: [
                                      if (session.isDeskOrAdmin) ...[
                                        IconButton(
                                          tooltip: 'Move section up',
                                          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                          padding: EdgeInsets.zero,
                                          onPressed: secIdx > 0 ? () => _reorderSection(secIdx, -1) : null,
                                          icon: const Icon(Icons.drag_indicator_rounded, size: 18, color: AppColors.textSecondary),
                                        ),
                                      ],
                                      const Icon(Icons.storefront_outlined, size: 17, color: AppColors.textSecondary),
                                      const SizedBox(width: 8),
                                      Text(
                                        (secMap['name'] as String).toUpperCase(),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 13.5,
                                          letterSpacing: 0.7,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: AppColors.surface,
                                          borderRadius: BorderRadius.circular(999),
                                          border: Border.all(color: AppColors.border),
                                        ),
                                        child: Text(
                                          '${secTables.length}',
                                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      if (session.isDeskOrAdmin) ...[
                                        const SizedBox(width: 8),
                                        SectionPaymentSummaryBadge(
                                          config: staffPayments.sectionConfigs[secMap['id'] as String],
                                          overrideCount: staffPayments.overrides
                                              .where((o) => o.sectionId == secMap['id'])
                                              .length,
                                          onTap: () => _editSectionDialog(secMap),
                                        ),
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: 'Edit section & payment config',
                                          onPressed: () => _editSectionDialog(secMap),
                                          icon: const Icon(Icons.edit_outlined, size: 16, color: AppColors.textSecondary),
                                        ),
                                        TextButton.icon(
                                          onPressed: () => _addTableDialog(secMap),
                                          icon: const Icon(Icons.add, size: 16),
                                          label: const Text('Table'),
                                        ),
                                        IconButton(
                                          tooltip: 'Delete section',
                                          onPressed: () async {
                                            final ok = await confirmDestructiveDialog(
                                              context,
                                              title: 'Delete ${secMap['name']}?',
                                              message: 'All vacant tables in this section will be removed. Active tables block deletion.',
                                              confirmLabel: 'Delete Section',
                                            );
                                            if (ok) {
                                              try {
                                                await api.delete('/sections/${secMap['id']}');
                                                await ref
                                                    .read(staffPaymentProvider.notifier)
                                                    .deleteSectionConfig(secMap['id'] as String);
                                                await _loadAll(silent: true);
                                              } catch (e) {
                                                if (mounted) showAppToast(context, e.toString(), isError: true);
                                              }
                                            }
                                          },
                                          icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  if (secTables.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.symmetric(vertical: 8),
                                      child: Text('No matching tables in this section.', style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                                    )
                                  else
                                    Wrap(
                                      spacing: 16,
                                      runSpacing: 16,
                                      children: secTables.map((t) {
                                        final table = t as Map<String, dynamic>;
                                        return _TableCard(
                                          table: table,
                                          compact: _compactLayout,
                                          isDeskOrAdmin: session.isDeskOrAdmin,
                                          elapsed: _formatElapsed(table['active_opened_at'] as String?),
                                          onTap: () => _onTableTap(table),
                                          onSeatWithDetails: () async {
                                            final created = await showSeatGuestsModal(
                                              context,
                                              api: api,
                                              table: table,
                                              waiters: _waiters,
                                              isDeskOrAdmin: session.isDeskOrAdmin,
                                            );
                                            if (created != null && mounted) {
                                              await _loadAll(silent: true);
                                              if (mounted) context.go('/pos/order/${created['id']}');
                                            }
                                          },
                                          onEdit: () => _editTableDialog(table),
                                          onHoldToggle: () async {
                                            try {
                                              await api.post('/tables/${table['id']}/hold', data: {
                                                'release': table['status'] == 'ON_HOLD',
                                                'durationMinutes': 30,
                                              });
                                              await _loadAll(silent: true);
                                            } catch (e) {
                                              if (mounted) showAppToast(context, e.toString(), isError: true);
                                            }
                                          },
                                          onDelete: () async {
                                            final ok = await confirmDestructiveDialog(
                                              context,
                                              title: 'Delete ${table['table_number']}?',
                                              message: 'This table will be removed from the floor.',
                                              confirmLabel: 'Delete',
                                            );
                                            if (ok) {
                                              try {
                                                await api.delete('/tables/${table['id']}');
                                                await _loadAll(silent: true);
                                              } catch (e) {
                                                if (mounted) showAppToast(context, e.toString(), isError: true);
                                              }
                                            }
                                          },
                                        );
                                      }).toList(),
                                    ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
        ),
      ],
    );
  }
}

class _TableCard extends StatelessWidget {
  const _TableCard({
    required this.table,
    required this.compact,
    required this.isDeskOrAdmin,
    required this.elapsed,
    required this.onTap,
    required this.onSeatWithDetails,
    required this.onEdit,
    required this.onHoldToggle,
    required this.onDelete,
  });

  final Map<String, dynamic> table;
  final bool compact;
  final bool isDeskOrAdmin;
  final String elapsed;
  final VoidCallback onTap;
  final VoidCallback onSeatWithDetails;
  final VoidCallback onEdit;
  final VoidCallback onHoldToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final status = (table['status'] as String?) ?? 'AVAILABLE';
    final style = TableStatusStyle.fromStatus(status);
    final amount = (table['current_amount'] as int?) ?? 0;
    final guestCount = table['active_guest_count'] as int?;
    final capacity = (table['capacity'] as int?) ?? 4;
    final isVacant = status == 'AVAILABLE';
    final isReserved = status == 'RESERVED';
    final isOnHold = status == 'ON_HOLD';

    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          width: compact ? 225 : 275,
          padding: EdgeInsets.all(compact ? 14 : 18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: style.border, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: AppColors.navyDark.withValues(alpha: 0.04),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      table['table_number'] as String,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (isDeskOrAdmin)
                    PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.edit_outlined, size: 16, color: AppColors.textSecondary),
                      onSelected: (act) {
                        if (act == 'seat') {
                          onSeatWithDetails();
                        } else if (act == 'edit') {
                          onEdit();
                        } else if (act == 'hold') {
                          onHoldToggle();
                        } else if (act == 'delete') {
                          onDelete();
                        }
                      },
                      itemBuilder: (_) => [
                        if (isVacant)
                          const PopupMenuItem(value: 'seat', child: Text('Seat with guest details...')),
                        const PopupMenuItem(value: 'edit', child: Text('Edit / Move table')),
                        PopupMenuItem(
                          value: 'hold',
                          child: Text(isOnHold ? 'Resume / Release hold' : 'Place On Hold'),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete table', style: TextStyle(color: AppColors.danger)),
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  StatusPill(
                    label: style.label,
                    fg: style.fg,
                    bg: style.bg,
                    border: style.border,
                  ),
                  const Spacer(),
                  if (elapsed.isNotEmpty)
                    Text(
                      elapsed,
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    guestCount != null ? Icons.groups_outlined : Icons.chair_outlined,
                    size: 15,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    guestCount != null ? '$guestCount / $capacity guests' : 'Capacity: $capacity',
                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
              if (isReserved && table['reserved_guest_name'] != null) ...[
                const SizedBox(height: 5),
                Text(
                  'Res: ${table['reserved_guest_name']} (${formatIstTime(table['reserved_for'] as String?)})',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.reservedFg, fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ] else if (isOnHold) ...[
                const SizedBox(height: 5),
                Text(
                  (table['hold_reason'] as String?)?.isNotEmpty == true
                      ? 'Hold: ${table['hold_reason']}'
                      : 'Paused — click to resume',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.onHoldFg, fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (isVacant)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: AppColors.goldSoft,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.add_shopping_cart_rounded, size: 14, color: AppColors.goldHover),
                          SizedBox(width: 5),
                          Text(
                            'Open Order',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.goldHover),
                          ),
                        ],
                      ),
                    )
                  else
                    Expanded(
                      child: Text(
                        (table['waiter_name'] as String?) ?? (table['active_order_number'] as String? ?? 'Active'),
                        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (amount > 0)
                    Text(
                      formatPaise(amount),
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                        color: AppColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.label,
    required this.selected,
    required this.dotColor,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color dotColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? dotColor.withValues(alpha: 0.22) : AppColors.navyDark,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? dotColor : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: Row(
            children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
