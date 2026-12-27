import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import 'staff_payment_config_widget.dart';
import 'staff_payment_models.dart';
import 'staff_payment_repository.dart';

/// Period filter for the Staff Earnings Report.
enum EarningsPeriod {
  daily('Daily'),
  weekly('Weekly'),
  monthly('Monthly');

  const EarningsPeriod(this.label);
  final String label;
}

/// Complete Staff Earnings Report & Payment Override management panel.
/// Designed to live inside ReportsScreen or standalone, pulling live read-only
/// orders/tables/sections from existing RMS endpoints without altering backend state.
class StaffEarningsPanel extends ConsumerStatefulWidget {
  const StaffEarningsPanel({super.key});

  @override
  ConsumerState<StaffEarningsPanel> createState() => _StaffEarningsPanelState();
}

class _StaffEarningsPanelState extends ConsumerState<StaffEarningsPanel> {
  bool _loading = true;
  String? _error;
  List<dynamic> _sections = [];
  List<dynamic> _tables = [];
  List<dynamic> _orders = [];
  List<dynamic> _waiters = [];

  EarningsPeriod _period = EarningsPeriod.daily;
  String _sectionFilter = 'ALL';
  String _search = '';
  Timer? _liveTicker;

  @override
  void initState() {
    super.initState();
    _loadData();
    // Refresh live occupancy timers every minute for active (unclosed) tables.
    _liveTicker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _liveTicker?.cancel();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final results = await Future.wait([
        api.get('/sections'),
        api.get('/tables'),
        api.get('/orders'),
        api.get('/waiters'),
      ]);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _sections = (results[0]['sections'] as List<dynamic>?) ?? [];
        _tables = (results[1]['tables'] as List<dynamic>?) ?? [];
        _orders = (results[2]['orders'] as List<dynamic>?) ?? [];
        _waiters = (results[3]['waiters'] as List<dynamic>?) ?? [];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  bool _matchesPeriod(DateTime dt, DateTime now) {
    final local = dt.toLocal();
    final todayStart = DateTime(now.year, now.month, now.day);
    switch (_period) {
      case EarningsPeriod.daily:
        return !local.isBefore(todayStart);
      case EarningsPeriod.weekly:
        final weekStart = todayStart.subtract(const Duration(days: 6));
        return !local.isBefore(weekStart);
      case EarningsPeriod.monthly:
        final monthStart = todayStart.subtract(const Duration(days: 29));
        return !local.isBefore(monthStart);
    }
  }

  Future<void> _openSectionConfigDialog(Map<String, dynamic> section) async {
    final secId = section['id'] as String;
    final secName = section['name'] as String;
    final existing = ref.read(staffPaymentProvider).sectionConfigs[secId];
    final ctrl = StaffPaymentFormController(initial: existing);

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Payment Config · $secName'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: StaffPaymentConfigPanel(
                controller: ctrl,
                onChanged: () => setS(() {}),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (!ctrl.validate()) {
                  setS(() {});
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Save Configuration'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      await ref.read(staffPaymentProvider.notifier).saveSectionConfig(ctrl.buildConfig(secId));
      if (mounted) showAppToast(context, 'Saved payment configuration for $secName');
    }
    ctrl.dispose();
  }

  Future<void> _openOverridesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dRef, _) {
          final sp = dRef.watch(staffPaymentProvider);
          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.tune_rounded, color: AppColors.goldHover),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Individual Staff Payment Overrides', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                      Text(
                        'Overrides take priority over section defaults (Waiter + Section → Waiter Global → Section Default)',
                        style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: () => _openAddEditOverrideDialog(),
                  icon: const Icon(Icons.add, size: 17),
                  label: const Text('Add Override'),
                ),
              ],
            ),
            content: SizedBox(
              width: 680,
              height: 380,
              child: sp.overrides.isEmpty
                  ? const EmptyStateView(
                      icon: Icons.person_outline_rounded,
                      title: 'No staff overrides configured',
                      subtitle: 'All waiters currently follow their assigned section payment rule. Click "Add Override" to customize a specific waiter.',
                    )
                  : ListView.separated(
                      itemCount: sp.overrides.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, idx) {
                        final ov = sp.overrides[idx];
                        return Card(
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: AppColors.goldSoft,
                              child: const Icon(Icons.person_outline, color: AppColors.textAccent, size: 20),
                            ),
                            title: Row(
                              children: [
                                Text(ov.waiterName, style: const TextStyle(fontWeight: FontWeight.w700)),
                                const SizedBox(width: 8),
                                StatusPill(
                                  label: ov.scopeLabel,
                                  fg: AppColors.reservedFg,
                                  bg: AppColors.reservedBg,
                                  dot: false,
                                ),
                              ],
                            ),
                            subtitle: Text(
                              '${ov.config.detailedSummary}${(ov.reason?.isNotEmpty ?? false) ? '\nReason: ${ov.reason}' : ''}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            isThreeLine: ov.reason?.isNotEmpty ?? false,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Edit override',
                                  onPressed: () => _openAddEditOverrideDialog(existing: ov),
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                ),
                                IconButton(
                                  tooltip: 'Remove override',
                                  onPressed: () async {
                                    await dRef.read(staffPaymentProvider.notifier).deleteOverride(ov.id);
                                    if (mounted) showAppToast(context, 'Override removed for ${ov.waiterName}');
                                  },
                                  icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openAddEditOverrideDialog({StaffPaymentOverride? existing}) async {
    if (_waiters.isEmpty && existing == null) {
      showAppToast(context, 'No waiters found. Create a waiter first under Waiters & QR.', isError: true);
      return;
    }

    String? selectedWaiterId = existing?.waiterId ?? (_waiters.isNotEmpty ? _waiters.first['id'] as String : null);
    String? selectedSectionId = existing?.sectionId; // null = All Sections
    final reasonCtrl = TextEditingController(text: existing?.reason ?? '');
    final formCtrl = StaffPaymentFormController(initial: existing?.config ?? const StaffPaymentConfig(sectionId: 'override', enabled: true));
    formCtrl.enabled = true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing == null ? 'Add Staff Payment Override' : 'Edit Override · ${existing.waiterName}'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (existing == null)
                    DropdownButtonFormField<String>(
                      initialValue: selectedWaiterId,
                      decoration: const InputDecoration(labelText: 'Waiter *'),
                      items: _waiters
                          .map((w) => DropdownMenuItem<String>(
                                value: w['id'] as String,
                                child: Text('${w['full_name']} (${w['username']})'),
                              ))
                          .toList(),
                      onChanged: (v) => setS(() => selectedWaiterId = v),
                    ),
                  if (existing == null) const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    initialValue: selectedSectionId,
                    decoration: const InputDecoration(labelText: 'Applies To Section'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('All Sections (Global override)')),
                      ..._sections.map((s) => DropdownMenuItem<String?>(
                            value: s['id'] as String,
                            child: Text(s['name'] as String),
                          )),
                    ],
                    onChanged: (v) => setS(() => selectedSectionId = v),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Override reason (optional)',
                      hintText: 'e.g. Senior captain rate, peak shift incentive',
                    ),
                  ),
                  const SizedBox(height: 14),
                  StaffPaymentConfigPanel(
                    controller: formCtrl,
                    title: 'Custom Payment Rule',
                    alwaysEnabled: true,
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
                if (selectedWaiterId == null) return;
                if (!formCtrl.validate()) {
                  setS(() {});
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Save Override'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && selectedWaiterId != null) {
      final waiterMatch = _waiters.where((w) => w['id'] == selectedWaiterId).toList();
      final waiterName = existing?.waiterName ??
          (waiterMatch.isNotEmpty ? waiterMatch.first['full_name'] as String : 'Staff');
      final secMatch = selectedSectionId == null
          ? const []
          : _sections.where((s) => s['id'] == selectedSectionId).toList();
      final secName = secMatch.isNotEmpty ? secMatch.first['name'] as String : existing?.sectionName;

      final ov = StaffPaymentOverride(
        id: existing?.id ?? 'ov_${DateTime.now().microsecondsSinceEpoch}',
        waiterId: selectedWaiterId!,
        waiterName: waiterName,
        sectionId: selectedSectionId,
        sectionName: secName,
        config: formCtrl.buildConfig(selectedSectionId ?? 'ALL'),
        reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim(),
        updatedAt: DateTime.now().toUtc(),
      );
      await ref.read(staffPaymentProvider.notifier).saveOverride(ov);
      if (mounted) showAppToast(context, 'Saved override for $waiterName');
    }
    reasonCtrl.dispose();
    formCtrl.dispose();
  }

  void _showCalculationBreakdownDialog(StaffEarningRecord r) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.calculate_outlined, color: AppColors.goldHover),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${r.waiterName} · Table ${r.tableNumber}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  Text('${r.sectionName}${r.orderNumber != null ? ' · ${r.orderNumber}' : ''}',
                      style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
            StatusPill(
              label: r.isClosed ? 'CLOSED' : 'ACTIVE',
              fg: r.isClosed ? AppColors.billingFg : AppColors.occupiedFg,
              bg: r.isClosed ? AppColors.billingBg : AppColors.occupiedBg,
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _DetailRow('Rule Applied', r.appliedConfig.detailedSummary),
              if (r.usedOverride)
                _DetailRow('Source', 'Waiter override${r.overrideReason != null ? ' (${r.overrideReason})' : ''}')
              else
                const _DetailRow('Source', 'Section default configuration'),
              const Divider(height: 20),
              _DetailRow('Seated At', formatIstDateTime(r.seatedAt.toIso8601String())),
              _DetailRow(
                'Closed At',
                r.closedAt != null ? formatIstDateTime(r.closedAt!.toIso8601String()) : 'Still occupied (live)',
              ),
              _DetailRow('Occupancy Duration', formatOccupancyDuration(r.durationMinutes)),
              const Divider(height: 20),
              _DetailRow('Valid Orders (deduplicated)', '${r.ordersCount}'),
              _DetailRow('Cancelled Orders (excluded)', '${r.cancelledCount}'),
              const Divider(height: 20),
              _DetailRow('Time-Based Earnings', formatPaise(r.timeEarningsPaise)),
              _DetailRow('Order-Based Earnings', formatPaise(r.orderEarningsPaise)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.goldSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('TOTAL STAFF EARNINGS', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                    Text(
                      formatPaise(r.totalEarningsPaise),
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: AppColors.navyDark),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sp = ref.watch(staffPaymentProvider);
    final now = DateTime.now();

    final liveSessions = buildSessionsFromRmsOrders(
      orders: _orders,
      tables: _tables,
      sections: _sections,
    );
    final sessions = [
      ...liveSessions,
      if (sp.showSamplePreview)
        ...buildSamplePreviewSessions(sections: _sections, waiters: _waiters),
    ];

    final allRecords = sessions
        .map(
          (s) => StaffPaymentCalculator.calculateForSession(
            session: s,
            sectionConfigs: sp.sectionConfigs,
            overrides: sp.overrides,
            now: now,
          ),
        )
        .toList();

    final filtered = allRecords.where((r) {
      if (!_matchesPeriod(r.seatedAt, now)) return false;
      if (_sectionFilter != 'ALL' && r.sectionId != _sectionFilter) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        final hit = r.waiterName.toLowerCase().contains(q) ||
            r.tableNumber.toLowerCase().contains(q) ||
            r.sectionName.toLowerCase().contains(q);
        if (!hit) return false;
      }
      return true;
    }).toList();

    final totalTimePaise = filtered.fold<int>(0, (s, r) => s + r.timeEarningsPaise);
    final totalOrderPaise = filtered.fold<int>(0, (s, r) => s + r.orderEarningsPaise);
    final totalPaise = filtered.fold<int>(0, (s, r) => s + r.totalEarningsPaise);
    final totalValidOrders = filtered.fold<int>(0, (s, r) => s + r.ordersCount);
    final totalCancelledOrders = filtered.fold<int>(0, (s, r) => s + r.cancelledCount);

    // Waiter rollup summary
    final waiterTotals = <String, ({String name, int time, int order, int total, int orders, int minutes, int sessions})>{};
    for (final r in filtered) {
      final prev = waiterTotals[r.waiterId];
      if (prev == null) {
        waiterTotals[r.waiterId] = (
          name: r.waiterName,
          time: r.timeEarningsPaise,
          order: r.orderEarningsPaise,
          total: r.totalEarningsPaise,
          orders: r.ordersCount,
          minutes: r.durationMinutes,
          sessions: 1,
        );
      } else {
        waiterTotals[r.waiterId] = (
          name: prev.name,
          time: prev.time + r.timeEarningsPaise,
          order: prev.order + r.orderEarningsPaise,
          total: prev.total + r.totalEarningsPaise,
          orders: prev.orders + r.ordersCount,
          minutes: prev.minutes + r.durationMinutes,
          sessions: prev.sessions + 1,
        );
      }
    }
    final sortedWaiters = waiterTotals.values.toList()..sort((a, b) => b.total.compareTo(a.total));

    final configuredCount = _sections.where((s) => sp.sectionConfigs[s['id']]?.enabled ?? false).length;

    return _loading
        ? const LoadingStateView(message: 'Loading staff earnings...')
        : _error != null
            ? ErrorStateView(message: _error!, onRetry: _loadData)
            : ListView(
                padding: const EdgeInsets.all(18),
                children: [
                  // Sub-toolbar for period, filters, overrides & preview toggle
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<EarningsPeriod>(
                        segments: EarningsPeriod.values
                            .map((p) => ButtonSegment(value: p, label: Text(p.label)))
                            .toList(),
                        selected: {_period},
                        onSelectionChanged: (s) => setState(() => _period = s.first),
                      ),
                      DropdownButton<String>(
                        value: _sectionFilter,
                        items: [
                          const DropdownMenuItem(value: 'ALL', child: Text('All Sections')),
                          ..._sections.map((s) => DropdownMenuItem(
                                value: s['id'] as String,
                                child: Text(s['name'] as String),
                              )),
                        ],
                        onChanged: (v) => setState(() => _sectionFilter = v ?? 'ALL'),
                      ),
                      SizedBox(
                        width: 240,
                        child: TextField(
                          decoration: const InputDecoration(
                            hintText: 'Search waiter or table...',
                            prefixIcon: Icon(Icons.search, size: 17),
                          ),
                          onChanged: (v) => setState(() => _search = v),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _openOverridesDialog,
                        icon: const Icon(Icons.tune_rounded, size: 17),
                        label: Text(
                          sp.overrides.isEmpty
                              ? 'Staff Overrides'
                              : 'Staff Overrides (${sp.overrides.length})',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          ref.read(staffPaymentProvider.notifier).setSamplePreview(!sp.showSamplePreview);
                        },
                        icon: Icon(
                          sp.showSamplePreview ? Icons.visibility_off_outlined : Icons.preview_outlined,
                          size: 17,
                        ),
                        label: Text(sp.showSamplePreview ? 'Hide Sample Data' : 'Preview Sample Data'),
                      ),
                      IconButton(
                        tooltip: 'Refresh orders & tables',
                        onPressed: _loadData,
                        icon: const Icon(Icons.refresh),
                      ),
                      const StatusPill(
                        label: 'Local Preview · Backend Pending',
                        fg: AppColors.textAccent,
                        bg: AppColors.goldSoft,
                        dot: false,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // KPI Summary Cards
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _SummaryKpiCard(
                        label: 'Total Staff Earnings (${_period.label})',
                        value: formatPaise(totalPaise),
                        icon: Icons.account_balance_wallet_outlined,
                        accent: true,
                      ),
                      _SummaryKpiCard(
                        label: 'Time-Based Earnings',
                        value: formatPaise(totalTimePaise),
                        icon: Icons.schedule_outlined,
                      ),
                      _SummaryKpiCard(
                        label: 'Order-Based Earnings',
                        value: formatPaise(totalOrderPaise),
                        icon: Icons.receipt_long_outlined,
                      ),
                      _SummaryKpiCard(
                        label: 'Valid Orders Handled',
                        value: '$totalValidOrders',
                        subtitle: totalCancelledOrders > 0 ? '$totalCancelledOrders cancelled excluded' : null,
                        icon: Icons.restaurant_outlined,
                      ),
                      _SummaryKpiCard(
                        label: 'Configured Sections',
                        value: '$configuredCount / ${_sections.length}',
                        icon: Icons.grid_view_rounded,
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Section Payment Configuration Overview Strip
                  if (_sections.isNotEmpty) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'SECTION PAYMENT CONFIGURATIONS',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary, letterSpacing: 0.7),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: _sections.map((s) {
                                final secMap = s as Map<String, dynamic>;
                                final id = secMap['id'] as String;
                                final cfg = sp.sectionConfigs[id];
                                final ovCount = sp.overrides.where((o) => o.sectionId == id).length;
                                return InkWell(
                                  onTap: () => _openSectionConfigDialog(secMap),
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    width: 240,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: (cfg?.enabled ?? false) ? AppColors.goldSoft : AppColors.background,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: (cfg?.enabled ?? false) ? AppColors.gold.withValues(alpha: 0.5) : AppColors.border,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                secMap['name'] as String,
                                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            const Icon(Icons.edit_outlined, size: 15, color: AppColors.textSecondary),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          cfg?.enabled == true ? cfg!.paymentType.label : 'Not configured',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: cfg?.enabled == true ? AppColors.textAccent : AppColors.textSecondary,
                                          ),
                                        ),
                                        Text(
                                          cfg?.enabled == true ? cfg!.shortSummary : 'Click to configure',
                                          style: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
                                        ),
                                        if (ovCount > 0)
                                          Padding(
                                            padding: const EdgeInsets.only(top: 4),
                                            child: Text(
                                              '$ovCount waiter override(s)',
                                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.reservedFg),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],

                  // Waiter Totals Summary Card
                  if (sortedWaiters.isNotEmpty) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'WAITER SUMMARY · ${_period.label.toUpperCase()}',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary, letterSpacing: 0.7),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: sortedWaiters.map((w) {
                                return Container(
                                  width: 240,
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: AppColors.background,
                                    borderRadius: BorderRadius.circular(11),
                                    border: Border.all(color: AppColors.border),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(w.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${w.sessions} tables · ${formatOccupancyDuration(w.minutes)} · ${w.orders} orders',
                                        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        formatPaise(w.total),
                                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.navyDark),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],

                  // Detailed Staff Earnings Table
                  Card(
                    child: filtered.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: EmptyStateView(
                              icon: Icons.payments_outlined,
                              title: 'No table sessions in ${_period.label.toLowerCase()} view',
                              subtitle: 'Seat guests at a table with a configured section payment rule, or click "Preview Sample Data" to inspect Daily / Weekly / Monthly summaries.',
                              action: OutlinedButton.icon(
                                onPressed: () => ref.read(staffPaymentProvider.notifier).setSamplePreview(true),
                                icon: const Icon(Icons.preview_outlined, size: 17),
                                label: const Text('Preview Sample Data'),
                              ),
                            ),
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              showCheckboxColumn: false,
                              columns: const [
                                DataColumn(label: Text('Waiter')),
                                DataColumn(label: Text('Table')),
                                DataColumn(label: Text('Section')),
                                DataColumn(label: Text('Status')),
                                DataColumn(label: Text('Occupancy')),
                                DataColumn(label: Text('Orders'), numeric: true),
                                DataColumn(label: Text('Time Earnings'), numeric: true),
                                DataColumn(label: Text('Order Earnings'), numeric: true),
                                DataColumn(label: Text('Total Earnings'), numeric: true),
                              ],
                              rows: filtered.map((r) {
                                return DataRow(
                                  onSelectChanged: (_) => _showCalculationBreakdownDialog(r),
                                  cells: [
                                    DataCell(
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(r.waiterName, style: const TextStyle(fontWeight: FontWeight.w700)),
                                          if (r.usedOverride) ...[
                                            const SizedBox(width: 6),
                                            const StatusPill(
                                              label: 'Override',
                                              fg: AppColors.reservedFg,
                                              bg: AppColors.reservedBg,
                                              dot: false,
                                            ),
                                          ],
                                          if (r.isSamplePreview) ...[
                                            const SizedBox(width: 6),
                                            const StatusPill(
                                              label: 'Sample',
                                              fg: AppColors.textSecondary,
                                              bg: AppColors.availableBg,
                                              dot: false,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    DataCell(Text(r.tableNumber, style: const TextStyle(fontWeight: FontWeight.w600))),
                                    DataCell(Text(r.sectionName)),
                                    DataCell(
                                      StatusPill(
                                        label: r.isClosed ? 'Closed' : 'Active',
                                        fg: r.isClosed ? AppColors.billingFg : AppColors.occupiedFg,
                                        bg: r.isClosed ? AppColors.billingBg : AppColors.occupiedBg,
                                      ),
                                    ),
                                    DataCell(Text(formatOccupancyDuration(r.durationMinutes))),
                                    DataCell(
                                      Tooltip(
                                        message: r.cancelledCount > 0
                                            ? '${r.ordersCount} valid order(s), ${r.cancelledCount} cancelled excluded'
                                            : '${r.ordersCount} valid order(s)',
                                        child: Text(
                                          r.cancelledCount > 0
                                              ? '${r.ordersCount} (-${r.cancelledCount})'
                                              : '${r.ordersCount}',
                                        ),
                                      ),
                                    ),
                                    DataCell(Text(formatPaise(r.timeEarningsPaise))),
                                    DataCell(Text(formatPaise(r.orderEarningsPaise))),
                                    DataCell(
                                      Text(
                                        formatPaise(r.totalEarningsPaise),
                                        style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.navyDark),
                                      ),
                                    ),
                                  ],
                                );
                              }).toList(),
                            ),
                          ),
                  ),
                ],
              );
  }
}

class _SummaryKpiCard extends StatelessWidget {
  const _SummaryKpiCard({
    required this.label,
    required this.value,
    required this.icon,
    this.subtitle,
    this.accent = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final String? subtitle;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 225,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: accent ? AppColors.goldSoft : AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: accent ? AppColors.gold.withValues(alpha: 0.55) : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: accent ? AppColors.textAccent : AppColors.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accent ? AppColors.textAccent : AppColors.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: const TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w800,
              color: AppColors.navyDark,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(subtitle!, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 175,
            child: Text(label, style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
          ),
        ],
      ),
    );
  }
}
