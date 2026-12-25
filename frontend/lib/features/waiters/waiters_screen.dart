import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

class WaitersScreen extends ConsumerStatefulWidget {
  const WaitersScreen({super.key});

  @override
  ConsumerState<WaitersScreen> createState() => _WaitersScreenState();
}

class _WaitersScreenState extends ConsumerState<WaitersScreen> {
  static const Set<String> _refreshEvents = {
    'staff:changed',
    'order:created',
    'order:updated',
    'order:changed',
    'bill:generated',
    'bill:settled',
    'bill:voided',
    'bill:refunded',
  };

  bool _loading = true;
  String? _error;
  List<dynamic> _waiters = [];
  Map<String, dynamic> _totals = {};
  String _search = '';
  String _preset = 'today'; // today | yesterday | all | custom
  String? _fromDate;
  String? _toDate;
  StreamSubscription<RealtimeEvent>? _sub;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (_refreshEvents.contains(evt.name)) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 300), () {
          if (mounted) _load(silent: true);
        });
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Map<String, dynamic> get _periodQuery {
    final q = <String, dynamic>{'preset': _preset};
    if (_preset == 'custom' && _fromDate != null && _toDate != null) {
      q['fromDate'] = _fromDate;
      q['toDate'] = _toDate;
    }
    return q;
  }

  String get _periodLabel {
    switch (_preset) {
      case 'yesterday':
        return 'Yesterday';
      case 'all':
        return 'All time';
      case 'custom':
        if (_fromDate != null && _toDate != null) {
          return _fromDate == _toDate ? _fromDate! : '$_fromDate → $_toDate';
        }
        return 'Custom range';
      case 'today':
      default:
        return 'Today';
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final res = await ref.read(apiClientProvider).get('/waiters', query: _periodQuery);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _waiters = (res['waiters'] as List<dynamic>?) ?? [];
          _totals = (res['totals'] as Map<String, dynamic>?) ?? {};
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _pickCustomRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (range != null) {
      setState(() {
        _preset = 'custom';
        _fromDate = DateFormat('yyyy-MM-dd').format(range.start);
        _toDate = DateFormat('yyyy-MM-dd').format(range.end);
      });
      await _load();
    }
  }

  Future<void> _openWaiterForm({Map<String, dynamic>? existing}) async {
    final nameCtrl = TextEditingController(text: (existing?['full_name'] as String?) ?? '');
    final userCtrl = TextEditingController(text: (existing?['username'] as String?) ?? '');
    final codeCtrl = TextEditingController(text: (existing?['employee_code'] as String?) ?? '');
    final pinCtrl = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add Waiter' : 'Edit Waiter'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full name *')),
              const SizedBox(height: 10),
              TextField(controller: userCtrl, decoration: const InputDecoration(labelText: 'Username *')),
              const SizedBox(height: 10),
              TextField(controller: codeCtrl, decoration: const InputDecoration(labelText: 'Employee code (optional)')),
              if (existing == null) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '4-8 digit PIN *'),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              try {
                final api = ref.read(apiClientProvider);
                if (existing == null) {
                  await api.post('/waiters', data: {
                    'fullName': nameCtrl.text.trim(),
                    'username': userCtrl.text.trim(),
                    'employeeCode': codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                    'pin': pinCtrl.text.trim(),
                  });
                } else {
                  await api.patch('/waiters/${existing['id']}', data: {
                    'fullName': nameCtrl.text.trim(),
                    'username': userCtrl.text.trim(),
                    'employeeCode': codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                  });
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
              }
            },
            child: Text(existing == null ? 'Add Waiter' : 'Save'),
          ),
        ],
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _showResetPinDialog(Map<String, dynamic> waiter) async {
    final pinCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reset PIN for ${waiter['full_name']}'),
        content: TextField(
          controller: pinCtrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'New 4-8 digit PIN *'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              try {
                await ref.read(apiClientProvider).post('/waiters/${waiter['id']}/reset-pin', data: {'pin': pinCtrl.text.trim()});
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
              }
            },
            child: const Text('Reset PIN'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) showAppToast(context, 'PIN reset successfully');
  }

  Future<void> _showQrDialog(Map<String, dynamic> waiter) async {
    try {
      final res = await ref.read(apiClientProvider).post('/waiters/${waiter['id']}/pair-token');
      if (!mounted) return;
      final qrPayload = res['qrPayload'] as String;
      final token = res['token'] as String;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Pair Device · ${waiter['full_name']}'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Scan this QR code from the waiter handheld device within 10 minutes. Single-use only.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: QrImageView(data: qrPayload, size: 210),
                ),
                const SizedBox(height: 12),
                SelectableText(
                  'Token: $token',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: qrPayload));
                showAppToast(ctx, 'Pairing payload copied');
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copy Payload'),
            ),
            ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  Future<void> _openWaiterDetails(Map<String, dynamic> waiter) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _WaiterDetailsDialog(
        waiter: waiter,
        initialPreset: _preset,
        initialFromDate: _fromDate,
        initialToDate: _toDate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _waiters.where((w) {
      if (_search.trim().isEmpty) return true;
      final q = _search.trim().toLowerCase();
      return (w['full_name'] as String).toLowerCase().contains(q) ||
          (w['username'] as String).toLowerCase().contains(q) ||
          ((w['employee_code'] as String?) ?? '').toLowerCase().contains(q);
    }).toList();

    final totalOrders = (_totals['order_count'] as num?)?.toInt() ?? 0;
    final totalDishes = (_totals['dish_count'] as num?)?.toInt() ?? 0;
    final totalAmount = (_totals['total_amount'] as num?)?.toInt() ?? 0;
    final settledAmount = (_totals['settled_amount'] as num?)?.toInt() ?? 0;

    return Column(
      children: [
        // Top Toolbar
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 260,
                child: TextField(
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search by name, username, or code',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 13),
                    prefixIcon: Icon(Icons.search, color: Colors.white.withValues(alpha: 0.65), size: 18),
                    filled: true,
                    fillColor: AppColors.navyDark,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
              ),
              const SizedBox(width: 12),
              PopupMenuButton<String>(
                tooltip: 'Select period',
                onSelected: (v) async {
                  if (v == 'custom') {
                    await _pickCustomRange();
                  } else {
                    setState(() => _preset = v);
                    await _load();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'today', child: Text('Today')),
                  PopupMenuItem(value: 'yesterday', child: Text('Yesterday')),
                  PopupMenuItem(value: 'all', child: Text('All time')),
                  PopupMenuItem(value: 'custom', child: Text('Custom range...')),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.navyDark,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.calendar_today_outlined, size: 15, color: AppColors.gold),
                      const SizedBox(width: 8),
                      Text(
                        _periodLabel,
                        style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down, size: 18, color: Colors.white.withValues(alpha: 0.75)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Refresh',
                onPressed: () => _load(),
                icon: Icon(Icons.refresh, color: Colors.white.withValues(alpha: 0.8), size: 20),
              ),
              const SizedBox(width: 8),
              Text(
                '${filtered.length} waiter${filtered.length == 1 ? '' : 's'}',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: () => _openWaiterForm(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add waiter'),
              ),
            ],
          ),
        ),
        // Summary Strip
        if (!_loading && _error == null && _waiters.isNotEmpty)
          Container(
            width: double.infinity,
            color: AppColors.surface,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _SummaryChip(
                  icon: Icons.people_outline_rounded,
                  label: 'Waiters',
                  value: '${_waiters.length}',
                ),
                _SummaryChip(
                  icon: Icons.receipt_long_outlined,
                  label: 'Orders ($_periodLabel)',
                  value: '$totalOrders',
                ),
                _SummaryChip(
                  icon: Icons.restaurant_outlined,
                  label: 'Dishes',
                  value: '$totalDishes',
                ),
                _SummaryChip(
                  icon: Icons.payments_outlined,
                  label: 'Total Amount',
                  value: formatPaise(totalAmount),
                  subtitle: settledAmount != totalAmount ? 'Settled ${formatPaise(settledAmount)}' : null,
                  accent: true,
                ),
              ],
            ),
          ),
        const Divider(),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading waiters...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _load)
                  : filtered.isEmpty
                      ? EmptyStateView(
                          icon: Icons.people_outline,
                          title: 'No waiters yet',
                          subtitle: 'Add waiters and pair their handheld phones with single-use QR tokens.',
                          action: ElevatedButton.icon(
                            onPressed: () => _openWaiterForm(),
                            icon: const Icon(Icons.add),
                            label: const Text('Add waiter'),
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(18),
                          child: Wrap(
                            spacing: 16,
                            runSpacing: 16,
                            children: filtered.map((w) {
                              final waiter = w as Map<String, dynamic>;
                              final active = waiter['is_active'] == 1;
                              final devices = (waiter['devices'] as List<dynamic>?) ?? [];
                              final initials = (waiter['full_name'] as String).isNotEmpty
                                  ? (waiter['full_name'] as String)[0].toUpperCase()
                                  : 'W';

                              final orderCount = (waiter['order_count'] as num?)?.toInt() ?? 0;
                              final liveOrderCount = (waiter['live_order_count'] as num?)?.toInt() ?? 0;
                              final settledOrderCount = (waiter['settled_order_count'] as num?)?.toInt() ?? 0;
                              final dishCount = (waiter['dish_count'] as num?)?.toInt() ?? 0;
                              final uniqueDishCount = (waiter['unique_dish_count'] as num?)?.toInt() ?? 0;
                              final waiterAmount = (waiter['total_amount'] as num?)?.toInt() ?? 0;
                              final waiterSettled = (waiter['settled_amount'] as num?)?.toInt() ?? 0;
                              final topDishes = (waiter['top_dishes'] as List<dynamic>?) ?? [];
                              final extraDishCount = uniqueDishCount > topDishes.length ? uniqueDishCount - topDishes.length : 0;

                              final orderSub = liveOrderCount > 0
                                  ? '$liveOrderCount live'
                                  : (settledOrderCount > 0 ? '$settledOrderCount settled' : '—');
                              final dishSub = uniqueDishCount > 0
                                  ? '$uniqueDishCount item${uniqueDishCount == 1 ? '' : 's'}'
                                  : '—';
                              final amountSub = waiterAmount > 0 && waiterSettled != waiterAmount
                                  ? 'Paid ${formatPaise(waiterSettled)}'
                                  : _periodLabel;

                              return SizedBox(
                                width: 390,
                                child: Card(
                                  child: Padding(
                                    padding: const EdgeInsets.all(18),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Stack(
                                              children: [
                                                CircleAvatar(
                                                  backgroundColor: AppColors.goldHover,
                                                  foregroundColor: Colors.white,
                                                  child: Text(initials, style: const TextStyle(fontWeight: FontWeight.w700)),
                                                ),
                                                Positioned(
                                                  right: 0,
                                                  bottom: 0,
                                                  child: Container(
                                                    width: 11,
                                                    height: 11,
                                                    decoration: BoxDecoration(
                                                      color: active ? AppColors.success : AppColors.textSecondary,
                                                      shape: BoxShape.circle,
                                                      border: Border.all(color: Colors.white, width: 2),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    waiter['full_name'] as String,
                                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                  Text(
                                                    '${(waiter['username'] as String).toUpperCase()}${waiter['employee_code'] != null ? ' · ${waiter['employee_code']}' : ''} · ${devices.length} phone${devices.length == 1 ? '' : 's'}',
                                                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            StatusPill(
                                              label: active ? 'Active' : 'Inactive',
                                              fg: active ? AppColors.billingFg : AppColors.availableFg,
                                              bg: active ? AppColors.billingBg : AppColors.availableBg,
                                              border: active ? AppColors.billingBorder : AppColors.availableBorder,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 14),
                                        // Stats Grid: Orders, Amount, Dishes
                                        Container(
                                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                                          decoration: BoxDecoration(
                                            color: AppColors.background,
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(color: AppColors.border),
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: _WaiterStatCell(
                                                  label: 'ORDERS',
                                                  value: '$orderCount',
                                                  sublabel: orderSub,
                                                ),
                                              ),
                                              Container(width: 1, height: 38, color: AppColors.border),
                                              Expanded(
                                                flex: 2,
                                                child: _WaiterStatCell(
                                                  label: 'AMOUNT',
                                                  value: formatPaise(waiterAmount),
                                                  sublabel: amountSub,
                                                  highlight: true,
                                                ),
                                              ),
                                              Container(width: 1, height: 38, color: AppColors.border),
                                              Expanded(
                                                child: _WaiterStatCell(
                                                  label: 'DISHES',
                                                  value: '$dishCount',
                                                  sublabel: dishSub,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        // Top Dishes Preview
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.all(10),
                                          decoration: BoxDecoration(
                                            color: AppColors.goldSoft.withValues(alpha: 0.45),
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: AppColors.gold.withValues(alpha: 0.22)),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  const Icon(Icons.restaurant_menu_rounded, size: 13, color: AppColors.goldHover),
                                                  const SizedBox(width: 5),
                                                  Text(
                                                    'DISHES · ${_periodLabel.toUpperCase()}',
                                                    style: const TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.w700,
                                                      letterSpacing: 0.4,
                                                      color: AppColors.goldHover,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 6),
                                              if (topDishes.isEmpty)
                                                const Text(
                                                  'No dishes ordered in this period',
                                                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                                )
                                              else ...[
                                                ...topDishes.map((d) {
                                                  final dish = d as Map<String, dynamic>;
                                                  final name = dish['dish_name'] as String? ?? '';
                                                  final portion = dish['portion_name'] as String? ?? '';
                                                  final qty = (dish['qty_sold'] as num?)?.toInt() ?? 0;
                                                  final amt = (dish['amount'] as num?)?.toInt() ?? 0;
                                                  return Padding(
                                                    padding: const EdgeInsets.only(bottom: 4),
                                                    child: Row(
                                                      children: [
                                                        Expanded(
                                                          child: Text(
                                                            portion.isNotEmpty ? '$name ($portion)' : name,
                                                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                                                            overflow: TextOverflow.ellipsis,
                                                          ),
                                                        ),
                                                        const SizedBox(width: 6),
                                                        Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                          decoration: BoxDecoration(
                                                            color: AppColors.surface,
                                                            borderRadius: BorderRadius.circular(6),
                                                            border: Border.all(color: AppColors.border),
                                                          ),
                                                          child: Text(
                                                            '×$qty',
                                                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                                          ),
                                                        ),
                                                        const SizedBox(width: 8),
                                                        Text(
                                                          formatPaise(amt),
                                                          style: const TextStyle(
                                                            fontSize: 11.5,
                                                            color: AppColors.textSecondary,
                                                            fontWeight: FontWeight.w600,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                }),
                                                if (extraDishCount > 0)
                                                  Text(
                                                    '+$extraDishCount more dish${extraDishCount == 1 ? '' : 'es'}',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      color: AppColors.goldHover,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                              ],
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        SizedBox(
                                          width: double.infinity,
                                          child: OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor: AppColors.goldSoft,
                                              side: BorderSide(color: AppColors.gold.withValues(alpha: 0.45)),
                                              foregroundColor: AppColors.goldHover,
                                              minimumSize: const Size(0, 40),
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                            ),
                                            onPressed: () => _openWaiterDetails(waiter),
                                            icon: const Icon(Icons.bar_chart_rounded, size: 17),
                                            label: const Text('View orders & dishes', style: TextStyle(fontSize: 13)),
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  minimumSize: const Size(0, 40),
                                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                                ),
                                                onPressed: active ? () => _showQrDialog(waiter) : null,
                                                icon: const Icon(Icons.qr_code_2, size: 16, color: AppColors.goldHover),
                                                label: const Text('Show QR', style: TextStyle(fontSize: 12.5)),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  minimumSize: const Size(0, 40),
                                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                                ),
                                                onPressed: () => _openWaiterForm(existing: waiter),
                                                icon: const Icon(Icons.edit_outlined, size: 16, color: AppColors.goldHover),
                                                label: const Text('Edit', style: TextStyle(fontSize: 12.5)),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                                          children: [
                                            TextButton.icon(
                                              onPressed: () => _showResetPinDialog(waiter),
                                              icon: const Icon(Icons.password, size: 15),
                                              label: const Text('Reset PIN', style: TextStyle(fontSize: 12.5)),
                                            ),
                                            TextButton.icon(
                                              onPressed: () async {
                                                await ref.read(apiClientProvider).patch('/waiters/${waiter['id']}', data: {
                                                  'isActive': !active,
                                                });
                                                await _load();
                                              },
                                              icon: Icon(active ? Icons.pause_circle_outline : Icons.play_circle_outline, size: 15),
                                              label: Text(active ? 'Deactivate' : 'Activate', style: const TextStyle(fontSize: 12.5)),
                                            ),
                                          ],
                                        ),
                                        Center(
                                          child: TextButton.icon(
                                            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                                            onPressed: () async {
                                              final ok = await confirmDestructiveDialog(
                                                context,
                                                title: 'Delete ${waiter['full_name']}?',
                                                message: 'Waiter access and paired devices will be permanently removed.',
                                                confirmLabel: 'Delete waiter',
                                              );
                                              if (ok) {
                                                try {
                                                  await ref.read(apiClientProvider).delete('/waiters/${waiter['id']}');
                                                  await _load();
                                                } catch (e) {
                                                  if (mounted) showAppToast(context, e.toString(), isError: true);
                                                }
                                              }
                                            },
                                            icon: const Icon(Icons.delete_outline, size: 15),
                                            label: const Text('Delete waiter', style: TextStyle(fontSize: 12.5)),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
        ),
      ],
    );
  }
}

class _SummaryChip extends StatelessWidget {
  const _SummaryChip({
    required this.icon,
    required this.label,
    required this.value,
    this.subtitle,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? subtitle;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: accent ? AppColors.goldSoft : AppColors.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent ? AppColors.gold.withValues(alpha: 0.4) : AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: accent ? AppColors.goldHover : AppColors.textSecondary),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(fontSize: 10.5, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: accent ? AppColors.navyDark : AppColors.textPrimary,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      '($subtitle)',
                      style: const TextStyle(fontSize: 11, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WaiterStatCell extends StatelessWidget {
  const _WaiterStatCell({
    required this.label,
    required this.value,
    required this.sublabel,
    this.highlight = false,
  });

  final String label;
  final String value;
  final String sublabel;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: highlight ? 14 : 15,
                fontWeight: FontWeight.w800,
                color: highlight ? AppColors.navyDark : AppColors.textPrimary,
              ),
            ),
          ),
          Text(
            sublabel,
            style: const TextStyle(fontSize: 10, color: AppColors.textSecondary),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _WaiterDetailsDialog extends ConsumerStatefulWidget {
  const _WaiterDetailsDialog({
    required this.waiter,
    required this.initialPreset,
    this.initialFromDate,
    this.initialToDate,
  });

  final Map<String, dynamic> waiter;
  final String initialPreset;
  final String? initialFromDate;
  final String? initialToDate;

  @override
  ConsumerState<_WaiterDetailsDialog> createState() => _WaiterDetailsDialogState();
}

class _WaiterDetailsDialogState extends ConsumerState<_WaiterDetailsDialog> {
  late String _preset = widget.initialPreset;
  late String? _fromDate = widget.initialFromDate;
  late String? _toDate = widget.initialToDate;

  bool _loading = true;
  String? _error;
  Map<String, dynamic> _stats = {};
  List<dynamic> _dishes = [];
  List<dynamic> _orders = [];
  String _dishSearch = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Map<String, dynamic> get _query {
    final q = <String, dynamic>{'preset': _preset};
    if (_preset == 'custom' && _fromDate != null && _toDate != null) {
      q['fromDate'] = _fromDate;
      q['toDate'] = _toDate;
    }
    return q;
  }

  String get _periodLabel {
    switch (_preset) {
      case 'yesterday':
        return 'Yesterday';
      case 'all':
        return 'All time';
      case 'custom':
        if (_fromDate != null && _toDate != null) {
          return _fromDate == _toDate ? _fromDate! : '$_fromDate → $_toDate';
        }
        return 'Custom range';
      case 'today':
      default:
        return 'Today';
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final res = await ref.read(apiClientProvider).get(
            '/waiters/${widget.waiter['id']}/summary',
            query: _query,
          );
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _stats = (res['stats'] as Map<String, dynamic>?) ?? {};
          _dishes = (res['dishes'] as List<dynamic>?) ?? [];
          _orders = (res['orders'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _pickCustomRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (range != null) {
      setState(() {
        _preset = 'custom';
        _fromDate = DateFormat('yyyy-MM-dd').format(range.start);
        _toDate = DateFormat('yyyy-MM-dd').format(range.end);
      });
      await _load();
    }
  }

  StatusPill _orderStatusPill(String status) {
    switch (status.toUpperCase()) {
      case 'SETTLED':
        return const StatusPill(label: 'Settled', fg: AppColors.billingFg, bg: AppColors.billingBg, border: AppColors.billingBorder);
      case 'BILLED':
        return const StatusPill(label: 'Billed', fg: AppColors.reservedFg, bg: AppColors.reservedBg, border: AppColors.reservedBorder);
      case 'FIRED':
        return const StatusPill(label: 'Fired', fg: AppColors.occupiedFg, bg: AppColors.occupiedBg, border: AppColors.occupiedBorder);
      case 'CANCELLED':
        return StatusPill(label: 'Cancelled', fg: AppColors.danger, bg: AppColors.danger.withValues(alpha: 0.1));
      case 'OPEN':
      default:
        return const StatusPill(label: 'Open', fg: AppColors.availableFg, bg: AppColors.availableBg, border: AppColors.availableBorder);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderCount = (_stats['order_count'] as num?)?.toInt() ?? 0;
    final liveCount = (_stats['live_order_count'] as num?)?.toInt() ?? 0;
    final settledCount = (_stats['settled_order_count'] as num?)?.toInt() ?? 0;
    final cancelledCount = (_stats['cancelled_order_count'] as num?)?.toInt() ?? 0;
    final dishCount = (_stats['dish_count'] as num?)?.toInt() ?? 0;
    final uniqueDishCount = (_stats['unique_dish_count'] as num?)?.toInt() ?? 0;
    final totalAmount = (_stats['total_amount'] as num?)?.toInt() ?? 0;
    final avgOrder = (_stats['average_order_value'] as num?)?.toInt() ?? 0;

    final filteredDishes = _dishes.where((d) {
      if (_dishSearch.trim().isEmpty) return true;
      final q = _dishSearch.trim().toLowerCase();
      final name = ((d['dish_name'] as String?) ?? '').toLowerCase();
      final portion = ((d['portion_name'] as String?) ?? '').toLowerCase();
      return name.contains(q) || portion.contains(q);
    }).toList();

    return Dialog(
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 680),
        child: DefaultTabController(
          length: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 16, 12),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: AppColors.goldHover,
                      foregroundColor: Colors.white,
                      child: Text(
                        (widget.waiter['full_name'] as String).isNotEmpty
                            ? (widget.waiter['full_name'] as String)[0].toUpperCase()
                            : 'W',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.waiter['full_name'] as String,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            '${(widget.waiter['username'] as String).toUpperCase()}${widget.waiter['employee_code'] != null ? ' · ${widget.waiter['employee_code']}' : ''} · $_periodLabel',
                            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v == 'custom') {
                          await _pickCustomRange();
                        } else {
                          setState(() => _preset = v);
                          await _load();
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'today', child: Text('Today')),
                        PopupMenuItem(value: 'yesterday', child: Text('Yesterday')),
                        PopupMenuItem(value: 'all', child: Text('All time')),
                        PopupMenuItem(value: 'custom', child: Text('Custom range...')),
                      ],
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 38),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        ),
                        onPressed: null,
                        icon: const Icon(Icons.calendar_today_outlined, size: 14),
                        label: Text(_periodLabel, style: const TextStyle(fontSize: 12.5)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              if (_loading)
                const Expanded(child: LoadingStateView(message: 'Loading waiter performance...'))
              else if (_error != null)
                Expanded(child: ErrorStateView(message: _error!, onRetry: _load))
              else ...[
                // KPI Strip
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      _SummaryChip(
                        icon: Icons.receipt_long_outlined,
                        label: 'Orders',
                        value: '$orderCount',
                        subtitle: '$liveCount live · $settledCount settled${cancelledCount > 0 ? ' · $cancelledCount cancelled' : ''}',
                      ),
                      _SummaryChip(
                        icon: Icons.restaurant_outlined,
                        label: 'Dishes',
                        value: '$dishCount',
                        subtitle: '$uniqueDishCount unique',
                      ),
                      _SummaryChip(
                        icon: Icons.payments_outlined,
                        label: 'Total Amount',
                        value: formatPaise(totalAmount),
                        accent: true,
                      ),
                      _SummaryChip(
                        icon: Icons.trending_up_rounded,
                        label: 'Avg Order',
                        value: formatPaise(avgOrder),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                TabBar(
                  labelColor: AppColors.navyDark,
                  unselectedLabelColor: AppColors.textSecondary,
                  indicatorColor: AppColors.gold,
                  tabs: [
                    Tab(text: 'Dishes (${_dishes.length})'),
                    Tab(text: 'Orders (${_orders.length})'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      // Dishes Tab
                      Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(22, 12, 22, 8),
                            child: TextField(
                              decoration: const InputDecoration(
                                hintText: 'Filter dishes...',
                                prefixIcon: Icon(Icons.search, size: 17),
                              ),
                              onChanged: (v) => setState(() => _dishSearch = v),
                            ),
                          ),
                          Expanded(
                            child: filteredDishes.isEmpty
                                ? const EmptyStateView(
                                    icon: Icons.restaurant_outlined,
                                    title: 'No dishes found',
                                    subtitle: 'Orders served by this waiter in the selected period will appear here.',
                                  )
                                : ListView.separated(
                                    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 6),
                                    itemCount: filteredDishes.length,
                                    separatorBuilder: (_, __) => const Divider(),
                                    itemBuilder: (_, i) {
                                      final d = filteredDishes[i] as Map<String, dynamic>;
                                      final qty = (d['qty_sold'] as num?)?.toInt() ?? 0;
                                      final ordCnt = (d['order_count'] as num?)?.toInt() ?? 0;
                                      final amt = (d['amount'] as num?)?.toInt() ?? 0;
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 10),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    (d['dish_name'] as String?) ?? '',
                                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                                  ),
                                                  Text(
                                                    '${d['portion_name'] ?? ''} · $ordCnt order${ordCnt == 1 ? '' : 's'}',
                                                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                              decoration: BoxDecoration(
                                                color: AppColors.background,
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(color: AppColors.border),
                                              ),
                                              child: Text(
                                                'Qty $qty',
                                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                                              ),
                                            ),
                                            const SizedBox(width: 14),
                                            SizedBox(
                                              width: 110,
                                              child: Text(
                                                formatPaise(amt),
                                                textAlign: TextAlign.right,
                                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                      // Orders Tab
                      _orders.isEmpty
                          ? const EmptyStateView(
                              icon: Icons.receipt_long_outlined,
                              title: 'No orders found',
                              subtitle: 'No orders assigned to this waiter in the selected period.',
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(18),
                              itemCount: _orders.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 10),
                              itemBuilder: (_, i) {
                                final o = _orders[i] as Map<String, dynamic>;
                                final lines = (o['lines'] as List<dynamic>?) ?? [];
                                final tableNum = o['table_number'] as String?;
                                final serviceType = (o['service_type'] as String?) ?? 'DINE_IN';
                                final location = tableNum != null && tableNum.isNotEmpty
                                    ? 'Table $tableNum'
                                    : serviceType.replaceAll('_', ' ');
                                final oDishCount = (o['dish_count'] as num?)?.toInt() ?? 0;
                                final oTotal = (o['grand_total'] as num?)?.toInt() ?? 0;
                                final billNumber = o['bill_number'] as String?;
                                final status = (o['status'] as String?) ?? 'OPEN';

                                return Card(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    side: const BorderSide(color: AppColors.border),
                                  ),
                                  child: ExpansionTile(
                                    tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                                    childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                                    shape: const Border(),
                                    collapsedShape: const Border(),
                                    title: Row(
                                      children: [
                                        Text(
                                          (o['order_number'] as String?) ?? 'Order',
                                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                        ),
                                        const SizedBox(width: 8),
                                        _orderStatusPill(status),
                                        const Spacer(),
                                        Text(
                                          formatPaise(oTotal),
                                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                                        ),
                                      ],
                                    ),
                                    subtitle: Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        '$location · $oDishCount dish${oDishCount == 1 ? '' : 'es'} · ${formatIstDateTime(o['opened_at'] as String?)}${billNumber != null ? ' · Bill $billNumber' : ''}',
                                        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                      ),
                                    ),
                                    children: lines.isEmpty
                                        ? [
                                            const Align(
                                              alignment: Alignment.centerLeft,
                                              child: Text(
                                                'No active dish lines',
                                                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                              ),
                                            ),
                                          ]
                                        : lines.map((l) {
                                            final line = l as Map<String, dynamic>;
                                            final qty = (line['billable_quantity'] as num?)?.toInt() ?? 0;
                                            final lineAmt = (line['billable_total'] as num?)?.toInt() ?? 0;
                                            return Padding(
                                              padding: const EdgeInsets.symmetric(vertical: 4),
                                              child: Row(
                                                children: [
                                                  const Icon(Icons.circle, size: 5, color: AppColors.gold),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      '${line['dish_name']} (${line['portion_name']})',
                                                      style: const TextStyle(fontSize: 12.5),
                                                    ),
                                                  ),
                                                  Text(
                                                    '×$qty',
                                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                                  ),
                                                  const SizedBox(width: 12),
                                                  SizedBox(
                                                    width: 84,
                                                    child: Text(
                                                      formatPaise(lineAmt),
                                                      textAlign: TextAlign.right,
                                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          }).toList(),
                                  ),
                                );
                              },
                            ),
                    ],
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
