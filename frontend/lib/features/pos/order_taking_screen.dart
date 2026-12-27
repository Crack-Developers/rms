import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import 'pos_dialogs.dart';

class OrderTakingScreen extends ConsumerStatefulWidget {
  const OrderTakingScreen({super.key, required this.orderId});
  final String orderId;

  @override
  ConsumerState<OrderTakingScreen> createState() => _OrderTakingScreenState();
}

class _OrderTakingScreenState extends ConsumerState<OrderTakingScreen> {
  bool _loading = true;
  bool _busy = false;
  String? _error;

  Map<String, dynamic>? _detail;
  List<dynamic> _categories = [];
  List<dynamic> _dishes = [];
  List<dynamic> _tables = [];
  List<dynamic> _waiters = [];

  String? _selectedCategoryId;
  String _itemTypeFilter = 'FOOD'; // FOOD | BOTTLE
  final _searchCtrl = TextEditingController();
  String _search = '';
  StreamSubscription<RealtimeEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _loadAll();
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (const {
        'order:updated',
        'order:changed',
        'kot:fired',
        'kot:print_result',
        'bill:generated',
        'bill:settled',
        'bill:voided',
        'table:status_changed',
        'menu:changed',
        'stock:changed',
      }.contains(evt.name)) {
        _loadAll(silent: true);
      }
    });
  }

  @override
  void didUpdateWidget(covariant OrderTakingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.orderId != widget.orderId) {
      _loadAll();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final session = ref.read(sessionProvider);
      final results = await Future.wait([
        api.get('/orders/${widget.orderId}'),
        api.get('/categories'),
        api.get('/dishes'),
        api.get('/tables'),
        if (session.isDeskOrAdmin) api.get('/waiters') else Future.value({'waiters': []}),
      ]);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _detail = results[0];
        _categories = (results[1]['categories'] as List<dynamic>?) ?? [];
        _dishes = (results[2]['dishes'] as List<dynamic>?) ?? [];
        _tables = (results[3]['tables'] as List<dynamic>?) ?? [];
        _waiters = (results[4]['waiters'] as List<dynamic>?) ?? [];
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

  Future<void> _addLine(
    Map<String, dynamic> dish,
    Map<String, dynamic> portion, {
    int quantity = 1,
    String? note,
  }) async {
    setState(() => _busy = true);
    try {
      final res = await ref.read(apiClientProvider).post('/orders/${widget.orderId}/lines', data: {
        'dishId': dish['id'],
        'dishPortionId': portion['id'],
        'quantity': quantity,
        'note': note,
      });
      if (mounted) {
        setState(() => _detail = res);
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openItemCustomizationModal(Map<String, dynamic> dish) async {
    final portions = (dish['portions'] as List<dynamic>?) ?? [];
    if (portions.isEmpty) {
      showAppToast(context, 'This dish has no available portions configured', isError: true);
      return;
    }

    // If only 1 portion and user clicked quick add, we can still show customization on card tap or quick add
    Map<String, dynamic> selectedPortion = portions.firstWhere(
      (p) => p['is_default'] == 1,
      orElse: () => portions.first,
    ) as Map<String, dynamic>;
    int quantity = 1;
    final noteCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final unitPrice = (selectedPortion['price'] as int?) ?? 0;
          return AlertDialog(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(dish['name'] as String, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                if ((dish['description'] as String?)?.isNotEmpty == true)
                  Text(
                    dish['description'] as String,
                    style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary, fontWeight: FontWeight.w400),
                  ),
              ],
            ),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('PORTION / VARIANT', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: portions.map((p) {
                      final pMap = p as Map<String, dynamic>;
                      final isSel = pMap['id'] == selectedPortion['id'];
                      return ChoiceChip(
                        label: Text('${pMap['name']} · ${formatPaise(pMap['price'])}'),
                        selected: isSel,
                        selectedColor: AppColors.gold,
                        labelStyle: TextStyle(
                          color: isSel ? Colors.white : AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        onSelected: (_) => setS(() => selectedPortion = pMap),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Text('Quantity', style: TextStyle(fontWeight: FontWeight.w700)),
                      const Spacer(),
                      IconButton(
                        onPressed: quantity > 1 ? () => setS(() => quantity--) : null,
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                      Text('$quantity', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                      IconButton(
                        onPressed: () => setS(() => quantity++),
                        icon: const Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Special instructions (optional)',
                      hintText: 'e.g. Less spicy, extra mayo, no onion',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('Add to Order · ${formatPaise(unitPrice * quantity)}'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true) {
      await _addLine(
        dish,
        selectedPortion,
        quantity: quantity,
        note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
      );
    }
  }

  Future<void> _updateLineQty(Map<String, dynamic> line, int delta) async {
    final currentQty = (line['quantity'] as int?) ?? 1;
    final newQty = currentQty + delta;
    setState(() => _busy = true);
    try {
      final api = ref.read(apiClientProvider);
      final Map<String, dynamic> res = newQty <= 0
          ? await api.delete('/order-lines/${line['id']}')
          : await api.patch('/order-lines/${line['id']}', data: {'quantity': newQty});
      if (mounted) setState(() => _detail = res);
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editLineNote(Map<String, dynamic> line) async {
    final ctrl = TextEditingController(text: (line['note'] as String?) ?? '');
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Special Instructions · ${line['dish_name']}'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Kitchen note'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (saved == null) return;
    try {
      final res = await ref.read(apiClientProvider).patch('/order-lines/${line['id']}', data: {'note': saved});
      if (mounted) setState(() => _detail = res);
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  Future<void> _cancelFiredLine(Map<String, dynamic> line) async {
    final billable = (line['billable_quantity'] as int?) ?? 0;
    if (billable <= 0) return;
    int cancelQty = 1;
    final reasonCtrl = TextEditingController();
    String? reasonError;
    const quickReasons = [
      'Customer changed mind',
      'Wrong item ordered',
      'Quality issue',
      'Preparation delay',
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Cancel ${line['dish_name']}'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This item was already sent to KOT. Cancelling requires a reason and will add the food to Waste.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('Quantity to cancel:'),
                    const Spacer(),
                    IconButton(
                      onPressed: cancelQty > 1 ? () => setS(() => cancelQty--) : null,
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    Text('$cancelQty / $billable', style: const TextStyle(fontWeight: FontWeight.w700)),
                    IconButton(
                      onPressed: cancelQty < billable ? () => setS(() => cancelQty++) : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: quickReasons.map((r) {
                    final selected = reasonCtrl.text.trim() == r;
                    return ActionChip(
                      label: Text(r, style: const TextStyle(fontSize: 11.5)),
                      backgroundColor: selected ? AppColors.goldSoft : null,
                      onPressed: () {
                        setS(() {
                          reasonCtrl.text = r;
                          reasonError = null;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Cancellation reason *',
                    errorText: reasonError,
                  ),
                  onChanged: (_) {
                    if (reasonError != null) setS(() => reasonError = null);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Back')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger, foregroundColor: Colors.white),
              onPressed: () {
                if (reasonCtrl.text.trim().length < 2) {
                  setS(() => reasonError = 'Please enter a reason (min 2 characters)');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Cancel & Add to Waste'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        final res = await ref.read(apiClientProvider).post('/order-lines/${line['id']}/cancel', data: {
          'quantity': cancelQty,
          'reason': reasonCtrl.text.trim(),
        });
        if (mounted) {
          setState(() => _detail = res);
          showAppToast(context, 'Cancelled $cancelQty × ${line['dish_name']} and added to waste');
        }
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _openDiscountModal() async {
    final order = _detail!['order'] as Map<String, dynamic>;
    String dType = (order['discount_type'] as String?) ?? 'NONE';
    final dValCtrl = TextEditingController(
      text: dType == 'AMOUNT'
          ? (((order['discount_value'] as int?) ?? 0) / 100).toStringAsFixed(0)
          : ((order['discount_value'] as int?) ?? 0).toString(),
    );
    final reasonCtrl = TextEditingController(text: (order['discount_reason'] as String?) ?? '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Apply Order Discount'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'NONE', label: Text('None')),
                    ButtonSegment(value: 'PERCENT', label: Text('Percent %')),
                    ButtonSegment(value: 'AMOUNT', label: Text('Amount ₹')),
                  ],
                  selected: {dType},
                  onSelectionChanged: (s) => setS(() => dType = s.first),
                ),
                const SizedBox(height: 12),
                if (dType != 'NONE') ...[
                  TextField(
                    controller: dValCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: dType == 'PERCENT' ? 'Percentage (0-100)' : 'Flat Discount (₹)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(labelText: 'Discount reason (optional)'),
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
                  final dVal = dType == 'NONE'
                      ? 0
                      : dType == 'AMOUNT'
                          ? ((double.tryParse(dValCtrl.text.trim()) ?? 0) * 100).round()
                          : (int.tryParse(dValCtrl.text.trim()) ?? 0);
                  final res = await ref.read(apiClientProvider).patch('/orders/${widget.orderId}', data: {
                    'discountType': dType,
                    'discountValue': dVal,
                    'discountReason': reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim(),
                  });
                  if (mounted) setState(() => _detail = res);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      showAppToast(context, 'Order discount updated');
    }
  }

  Future<void> _sendToKot() async {
    setState(() => _busy = true);
    try {
      final res = await ref.read(apiClientProvider).post('/orders/${widget.orderId}/fire');
      if (mounted) {
        setState(() => _detail = res['detail'] as Map<String, dynamic>);
        final kots = (res['kots'] as List<dynamic>?) ?? [];
        showAppToast(context, 'Sent ${kots.length} KOT ticket(s) to kitchen');
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _holdOrResumeTable(Map<String, dynamic> order) async {
    final tableId = order['table_id'] as String?;
    if (tableId == null) return;
    final isOnHold = order['table_status'] == 'ON_HOLD';

    if (isOnHold) {
      try {
        await ref.read(apiClientProvider).post('/tables/$tableId/hold', data: {'release': true});
        await _loadAll(silent: true);
        if (mounted) showAppToast(context, 'Order resumed — table is Occupied');
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
      return;
    }

    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Hold Table ${order['table_number']}?'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'All cart items, KOTs, and guest details will be preserved while the table is marked On Hold.',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(labelText: 'Hold reason (optional)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.onHoldFg, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hold Table'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiClientProvider).post('/tables/$tableId/hold', data: {
          'release': false,
          'reason': reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim(),
        });
        if (mounted) {
          showAppToast(context, 'Table placed On Hold; order preserved');
          context.go('/pos');
        }
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _closeOrder(Map<String, dynamic> order) async {
    try {
      final res = await ref.read(apiClientProvider).post('/orders/${widget.orderId}/close');
      if (mounted) {
        final warnings = (res['stockWarnings'] as List<dynamic>?) ?? const [];
        if (warnings.isNotEmpty) {
          final msg = warnings
              .map((w) => (w as Map<String, dynamic>)['message'] as String? ?? '')
              .where((s) => s.isNotEmpty)
              .join(' ');
          showAppToast(context, 'Order closed. Warning: $msg', isError: true);
        } else {
          showAppToast(context, 'Order closed and table released');
        }
        context.go('/pos');
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  Future<void> _splitOrderModal() async {
    if (_detail == null) return;
    final lines = ((_detail!['lines'] as List<dynamic>?) ?? [])
        .where((l) => (l['billable_quantity'] as int? ?? 0) > 0)
        .toList();
    if (lines.isEmpty) {
      showAppToast(context, 'Add items before splitting', isError: true);
      return;
    }

    final selected = <String, int>{};
    String? targetTableId = _detail!['order']?['table_id'] as String?;

    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Split Order Lines'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String?>(
                  initialValue: targetTableId,
                  decoration: const InputDecoration(labelText: 'Destination Table'),
                  items: _tables
                      .map((t) => DropdownMenuItem<String?>(
                            value: t['id'] as String,
                            child: Text('${t['table_number']} (${t['status']})'),
                          ))
                      .toList(),
                  onChanged: (v) => setS(() => targetTableId = v),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 240,
                  child: ListView.builder(
                    itemCount: lines.length,
                    itemBuilder: (_, idx) {
                      final l = lines[idx] as Map<String, dynamic>;
                      final maxQ = l['billable_quantity'] as int;
                      final curQ = selected[l['id']] ?? 0;
                      return ListTile(
                        dense: true,
                        title: Text('${l['dish_name']} (${l['portion_name']})'),
                        subtitle: Text('Max $maxQ'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              onPressed: curQ > 0 ? () => setS(() => selected[l['id'] as String] = curQ - 1) : null,
                              icon: const Icon(Icons.remove_circle_outline, size: 18),
                            ),
                            Text('$curQ', style: const TextStyle(fontWeight: FontWeight.w700)),
                            IconButton(
                              onPressed: curQ < maxQ ? () => setS(() => selected[l['id'] as String] = curQ + 1) : null,
                              icon: const Icon(Icons.add_circle_outline, size: 18),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final payloadLines = selected.entries
                    .where((e) => e.value > 0)
                    .map((e) => {'orderLineId': e.key, 'quantity': e.value})
                    .toList();
                if (payloadLines.isEmpty) {
                  showAppToast(ctx, 'Select at least one item to split', isError: true);
                  return;
                }
                try {
                  await ref.read(apiClientProvider).post('/order-splits', data: {
                    'sourceOrderId': widget.orderId,
                    'targetTableId': targetTableId,
                    'lines': payloadLines,
                  });
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: const Text('Split Order'),
            ),
          ],
        ),
      ),
    );
    if (done == true) {
      await _loadAll(silent: true);
      if (mounted) showAppToast(context, 'Order split created');
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final api = ref.read(apiClientProvider);

    if (_loading) {
      return const LoadingStateView(message: 'Loading order...');
    }
    if (_error != null || _detail == null) {
      return ErrorStateView(message: _error ?? 'Order not found', onRetry: _loadAll);
    }

    final order = _detail!['order'] as Map<String, dynamic>;
    final lines = (_detail!['lines'] as List<dynamic>?) ?? [];
    final kots = (_detail!['kots'] as List<dynamic>?) ?? [];
    final bill = _detail!['bill'] as Map<String, dynamic>?;
    final pendingLines = lines.where((l) => l['status'] == 'PENDING').toList();
    final hasCartItems = lines.any((l) => (l['billable_quantity'] as int? ?? 0) > 0 && l['status'] != 'CANCELLED');
    final hasActiveKitchenItems = lines.any(
      (l) =>
          (l['billable_quantity'] as int? ?? 0) > 0 &&
          l['status'] != 'CANCELLED' &&
          (l['status'] == 'FIRED' || l['kot_id'] != null),
    );
    final isOnHold = order['table_status'] == 'ON_HOLD';
    final isSettled = order['status'] == 'SETTLED' || bill?['status'] == 'PAID';
    final isCancelled = order['status'] == 'CANCELLED';
    final hasFinalUnpaidBill = bill != null && (bill['is_saved'] == 0 || bill['is_saved'] == false) && !isSettled;
    final canCloseOrder = !hasActiveKitchenItems && !isSettled && !isCancelled && !hasFinalUnpaidBill;
    final showHoldButton = order['table_id'] != null && !isSettled && (isOnHold || !hasCartItems);

    final visibleCategories = _categories
        .where((c) => ((c['item_type'] as String?) ?? 'FOOD') == _itemTypeFilter)
        .toList();
    final filteredDishes = _dishes.where((d) {
      final dType = (d['item_type'] as String?) ?? 'FOOD';
      if (dType != _itemTypeFilter) return false;
      if (_selectedCategoryId != null && d['category_id'] != _selectedCategoryId) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        final name = (d['name'] as String).toLowerCase();
        final cat = ((d['category_name'] as String?) ?? '').toLowerCase();
        final idCode = (d['id'] as String).toLowerCase();
        return name.contains(q) || cat.contains(q) || idCode.contains(q);
      }
      return true;
    }).toList();

    return Column(
      children: [
        // Dark Navy Order Header
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Row(
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: () => context.go('/pos'),
                icon: const Icon(Icons.arrow_back, size: 17),
                label: const Text('Floor'),
              ),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        order['table_number'] != null
                            ? '${order['section_name'] ?? 'FLOOR'} · TABLE ${order['table_number']}'
                            : '${order['service_type']} ORDER',
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.gold.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppColors.gold.withValues(alpha: 0.5)),
                        ),
                        child: Text(
                          order['order_number'] as String,
                          style: const TextStyle(color: AppColors.gold, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 8),
                      StatusPill(
                        label: isOnHold ? 'ON HOLD' : (order['status'] as String),
                        fg: isOnHold ? const Color(0xFFDDD6FE) : const Color(0xFFFDE68A),
                        bg: isOnHold ? const Color(0xFF4C1D95) : const Color(0xFF78350F),
                        dot: true,
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: isSettled
                            ? null
                            : () async {
                                int g = (order['guest_count'] as int?) ?? 2;
                                final updated = await showDialog<int>(
                                  context: context,
                                  builder: (ctx) => StatefulBuilder(
                                    builder: (ctx, setS) => AlertDialog(
                                      title: const Text('Update Guest Count'),
                                      content: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          IconButton(
                                            onPressed: g > 1 ? () => setS(() => g--) : null,
                                            icon: const Icon(Icons.remove_circle_outline),
                                          ),
                                          Text('$g', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                                          IconButton(
                                            onPressed: () => setS(() => g++),
                                            icon: const Icon(Icons.add_circle_outline),
                                          ),
                                        ],
                                      ),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                                        ElevatedButton(onPressed: () => Navigator.pop(ctx, g), child: const Text('Save')),
                                      ],
                                    ),
                                  ),
                                );
                                if (updated != null) {
                                  final res = await api.patch('/orders/${widget.orderId}', data: {'guestCount': updated});
                                  if (mounted) setState(() => _detail = res);
                                }
                              },
                        child: Text(
                          'Guests: ${order['guest_count'] ?? '-'} ✎',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        '  ·  Opened: ${formatIstTime(order['opened_at'] as String?)}  ·  KOTs fired: ${kots.length}',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
              const Spacer(),
              if (session.isDeskOrAdmin && _waiters.isNotEmpty) ...[
                DropdownButtonHideUnderline(
                  child: DropdownButton<String?>(
                    dropdownColor: AppColors.navyDark,
                    value: _waiters.any((w) => w['id'] == order['waiter_id']) ? order['waiter_id'] as String? : null,
                    hint: const Text('Assign Waiter', style: TextStyle(color: Colors.white70, fontSize: 13)),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    items: _waiters
                        .map((w) => DropdownMenuItem<String?>(
                              value: w['id'] as String,
                              child: Text('Waiter: ${w['full_name']}'),
                            ))
                        .toList(),
                    onChanged: (wid) async {
                      if (wid == null) return;
                      final res = await api.patch('/orders/${widget.orderId}', data: {'waiterId': wid});
                      if (mounted) setState(() => _detail = res);
                    },
                  ),
                ),
                const SizedBox(width: 10),
              ],
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: _splitOrderModal,
                icon: const Icon(Icons.call_split_rounded, size: 16),
                label: const Text('Split'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: () => showOrderHistoryDialog(context, api: api, singleOrderId: widget.orderId),
                icon: const Icon(Icons.history_rounded, size: 16),
                label: const Text('History'),
              ),
            ],
          ),
        ),

        // 72% Left Menu Browsing / 28% Right Order Cart
        Expanded(
          child: Row(
            children: [
              // LEFT SIDE (~68%): Menu Search, Category Chips, Menu Item Grid
              Expanded(
                flex: 68,
                child: Column(
                  children: [
                    Container(
                      color: AppColors.surface,
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _searchCtrl,
                                  decoration: InputDecoration(
                                    hintText: 'Search dishes by name, category, or item code...',
                                    prefixIcon: const Icon(Icons.search, size: 18),
                                    suffixIcon: _search.isNotEmpty
                                        ? IconButton(
                                            icon: const Icon(Icons.clear, size: 18),
                                            onPressed: () {
                                              _searchCtrl.clear();
                                              setState(() => _search = '');
                                            },
                                          )
                                        : null,
                                  ),
                                  onChanged: (v) => setState(() => _search = v),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                '${filteredDishes.length} items',
                                style: const TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 46,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: SegmentedButton<String>(
                                    segments: const [
                                      ButtonSegment(value: 'FOOD', label: Text('Food', style: TextStyle(fontSize: 12))),
                                      ButtonSegment(value: 'BOTTLE', icon: Icon(Icons.liquor, size: 14), label: Text('Bottles', style: TextStyle(fontSize: 12))),
                                    ],
                                    selected: {_itemTypeFilter},
                                    onSelectionChanged: (s) => setState(() {
                                      _itemTypeFilter = s.first;
                                      _selectedCategoryId = null;
                                    }),
                                    style: SegmentedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: const Text('All'),
                                    selected: _selectedCategoryId == null,
                                    selectedColor: AppColors.gold,
                                    labelStyle: TextStyle(
                                      color: _selectedCategoryId == null ? AppColors.navyDark : AppColors.textPrimary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                    ),
                                    onSelected: (_) => setState(() => _selectedCategoryId = null),
                                  ),
                                ),
                                ...visibleCategories.map((c) {
                                  final sel = _selectedCategoryId == c['id'];
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ChoiceChip(
                                      label: Text(c['name'] as String),
                                      selected: sel,
                                      selectedColor: AppColors.gold,
                                      labelStyle: TextStyle(
                                        color: sel ? AppColors.navyDark : AppColors.textPrimary,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12.5,
                                      ),
                                      onSelected: (_) => setState(() => _selectedCategoryId = c['id'] as String),
                                    ),
                                  );
                                }),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(),
                    Expanded(
                      child: _dishes.isEmpty
                          ? EmptyStateView(
                              icon: Icons.restaurant_menu_outlined,
                              title: 'NO DISHES YET',
                              subtitle: 'This branch has no menu yet. Add dishes from Menu & Price Manager.',
                              action: session.isDeskOrAdmin
                                  ? ElevatedButton.icon(
                                      onPressed: () => context.go('/menu'),
                                      icon: const Icon(Icons.restaurant_menu),
                                      label: const Text('Open Menu & Price Manager'),
                                    )
                                  : null,
                            )
                          : filteredDishes.isEmpty
                              ? const EmptyStateView(
                                  icon: Icons.search_off_rounded,
                                  title: 'No matching dishes',
                                  subtitle: 'Try another search term or clear the category filter.',
                                )
                              : GridView.builder(
                                  padding: const EdgeInsets.all(20),
                                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: 300,
                                    mainAxisSpacing: 14,
                                    crossAxisSpacing: 14,
                                    childAspectRatio: 1.08,
                                  ),
                                  itemCount: filteredDishes.length,
                                  itemBuilder: (_, idx) {
                                    final dish = filteredDishes[idx] as Map<String, dynamic>;
                                    final available = dish['is_available'] == 1;
                                    final portions = (dish['portions'] as List<dynamic>?) ?? [];
                                    final defPortion = portions.isNotEmpty
                                        ? (portions.firstWhere((p) => p['is_default'] == 1, orElse: () => portions.first)
                                            as Map<String, dynamic>)
                                        : null;

                                    return Card(
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: (!available || _busy || isSettled)
                                            ? null
                                            : () {
                                                if (portions.length > 1) {
                                                  _openItemCustomizationModal(dish);
                                                } else if (defPortion != null) {
                                                  _addLine(dish, defPortion);
                                                }
                                              },
                                        child: Opacity(
                                          opacity: available ? 1.0 : 0.55,
                                          child: Padding(
                                            padding: const EdgeInsets.all(16),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        dish['category_name'] as String,
                                                        style: const TextStyle(
                                                          fontSize: 11,
                                                          fontWeight: FontWeight.w700,
                                                          color: AppColors.textSecondary,
                                                        ),
                                                        overflow: TextOverflow.ellipsis,
                                                      ),
                                                    ),
                                                    Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: available ? AppColors.billingBg : AppColors.onHoldBg,
                                                        borderRadius: BorderRadius.circular(999),
                                                      ),
                                                      child: Text(
                                                        available ? 'In Stock' : 'Out',
                                                        style: TextStyle(
                                                          fontSize: 10.5,
                                                          fontWeight: FontWeight.w700,
                                                          color: available ? AppColors.billingFg : AppColors.danger,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 6),
                                                Text(
                                                  dish['name'] as String,
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                                ),
                                                if ((dish['description'] as String?)?.isNotEmpty == true)
                                                  Text(
                                                    dish['description'] as String,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                                  ),
                                                const Spacer(),
                                                Row(
                                                  children: [
                                                    Text(
                                                      defPortion != null ? formatPaise(defPortion['price']) : '—',
                                                      style: const TextStyle(
                                                        fontWeight: FontWeight.w800,
                                                        fontSize: 14.5,
                                                        fontFeatures: [FontFeature.tabularFigures()],
                                                      ),
                                                    ),
                                                    if (portions.length > 1)
                                                      Text(
                                                        ' (${portions.length} sizes)',
                                                        style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
                                                      ),
                                                    const Spacer(),
                                                    InkWell(
                                                      borderRadius: BorderRadius.circular(8),
                                                      onTap: (!available || _busy || isSettled)
                                                          ? null
                                                          : () => _openItemCustomizationModal(dish),
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                                        decoration: BoxDecoration(
                                                          color: AppColors.gold,
                                                          borderRadius: BorderRadius.circular(8),
                                                        ),
                                                        child: const Text(
                                                          '+ Add',
                                                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                    ),
                  ],
                ),
              ),

              // RIGHT SIDE (~32%): Order Cart & Billing Summary
              Expanded(
                flex: 32,
                child: Container(
                  decoration: const BoxDecoration(
                    color: AppColors.surface,
                    border: Border(left: BorderSide(color: AppColors.border)),
                  ),
                  child: Column(
                    children: [
                      // Cart Header
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: const BoxDecoration(
                          border: Border(bottom: BorderSide(color: AppColors.border)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Cart · ${order['order_number']}',
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                                ),
                                Text(
                                  order['table_number'] != null ? '${order['table_number']}' : '${order['service_type']}',
                                  style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.goldHover),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Guests: ${order['guest_count'] ?? '-'} · Waiter: ${order['waiter_name'] ?? 'Desk'}',
                              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ),

                      // Cart Lines
                      Expanded(
                        child: lines.isEmpty
                            ? const EmptyStateView(
                                icon: Icons.shopping_cart_outlined,
                                title: 'Cart is empty',
                                subtitle: 'Select dishes from the menu on the left to add them to this order.',
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: lines.length,
                                separatorBuilder: (_, __) => const Divider(height: 12),
                                itemBuilder: (_, idx) {
                                  final line = lines[idx] as Map<String, dynamic>;
                                  final status = line['status'] as String;
                                  final isPending = status == 'PENDING';
                                  final isCancelled = status == 'CANCELLED';

                                  return Opacity(
                                    opacity: isCancelled ? 0.48 : 1.0,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Padding(
                                              padding: const EdgeInsets.only(top: 5),
                                              child: Container(
                                                width: 8,
                                                height: 8,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: isPending
                                                      ? AppColors.gold
                                                      : (isCancelled ? AppColors.danger : AppColors.billingFg),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 7),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    '${line['dish_name']} (${line['portion_name']})',
                                                    style: TextStyle(
                                                      fontWeight: FontWeight.w700,
                                                      fontSize: 13,
                                                      decoration: isCancelled ? TextDecoration.lineThrough : null,
                                                    ),
                                                  ),
                                                  Text(
                                                    '${formatPaise(line['unit_price'])} · ${isPending ? 'Unsent' : (line['kot_number'] ?? 'Sent')}',
                                                    style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                                  ),
                                                  if ((line['note'] as String?)?.isNotEmpty == true)
                                                    Text(
                                                      'Note: ${line['note']}',
                                                      style: const TextStyle(fontSize: 11.5, color: AppColors.occupiedFg),
                                                    ),
                                                  if (((line['cancelled_quantity'] as int?) ?? 0) > 0)
                                                    Text(
                                                      'Cancelled: ${line['cancelled_quantity']}${(line['last_cancelled_reason'] as String?)?.isNotEmpty == true ? ' · ${line['last_cancelled_reason']}' : ''}${line['kot_id'] != null ? ' · Added to waste' : ''}',
                                                      style: const TextStyle(fontSize: 11, color: AppColors.danger, fontWeight: FontWeight.w500),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            Text(
                                              formatPaise(line['billable_total']),
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 13,
                                                fontFeatures: [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            if (isPending && !isSettled) ...[
                                              IconButton(
                                                tooltip: 'Special instructions',
                                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                                padding: EdgeInsets.zero,
                                                onPressed: () => _editLineNote(line),
                                                icon: const Icon(Icons.edit_note, size: 18, color: AppColors.textSecondary),
                                              ),
                                              IconButton(
                                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                                padding: EdgeInsets.zero,
                                                onPressed: _busy ? null : () => _updateLineQty(line, -1),
                                                icon: const Icon(Icons.remove_circle_outline, size: 18),
                                              ),
                                              Padding(
                                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                                child: Text('${line['quantity']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                                              ),
                                              IconButton(
                                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                                padding: EdgeInsets.zero,
                                                onPressed: _busy ? null : () => _updateLineQty(line, 1),
                                                icon: const Icon(Icons.add_circle_outline, size: 18),
                                              ),
                                              const Spacer(),
                                              IconButton(
                                                tooltip: 'Remove item',
                                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                                padding: EdgeInsets.zero,
                                                onPressed: _busy
                                                    ? null
                                                    : () => _updateLineQty(line, -(line['quantity'] as int)),
                                                icon: const Icon(Icons.delete_outline, size: 17, color: AppColors.danger),
                                              ),
                                            ] else if (!isCancelled && !isSettled && order['status'] != 'BILLED') ...[
                                              Text(
                                                'Qty: ${line['billable_quantity']}',
                                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                              ),
                                              const Spacer(),
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  foregroundColor: AppColors.danger,
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                  minimumSize: Size.zero,
                                                ),
                                                onPressed: () => _cancelFiredLine(line),
                                                icon: const Icon(Icons.cancel_outlined, size: 15),
                                                label: const Text('Cancel', style: TextStyle(fontSize: 12)),
                                              ),
                                            ] else if (!isCancelled) ...[
                                              Text(
                                                'Qty: ${line['billable_quantity']}',
                                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                      ),

                      // Cart Totals & Actions Footer
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: const BoxDecoration(
                          color: AppColors.background,
                          border: Border(top: BorderSide(color: AppColors.border)),
                        ),
                        child: Column(
                          children: [
                            _CartRow('Subtotal', formatPaise(order['subtotal'])),
                            if ((order['discount_amount'] as int? ?? 0) > 0)
                              _CartRow('Discount', '-${formatPaise(order['discount_amount'])}'),
                            if ((order['tax_amount'] as int? ?? 0) > 0)
                              _CartRow('Tax (GST)', formatPaise(order['tax_amount'])),
                            const Divider(height: 12),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Total', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
                                Text(
                                  formatPaise(order['grand_total']),
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (session.isDeskOrAdmin && !isSettled)
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: _openDiscountModal,
                                  icon: const Icon(Icons.discount_outlined, size: 15),
                                  label: Text((order['discount_amount'] as int? ?? 0) > 0 ? 'Edit Discount' : 'Add Discount'),
                                ),
                              ),
                            SizedBox(
                              width: double.infinity,
                              height: 50,
                              child: ElevatedButton.icon(
                                onPressed: (_busy || pendingLines.isEmpty || isSettled) ? null : _sendToKot,
                                icon: const Icon(Icons.local_fire_department_outlined, size: 20),
                                label: Text('Send Items to KOT (${pendingLines.length})'),
                              ),
                            ),
                            if (showHoldButton) ...[
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                height: 46,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: isOnHold ? AppColors.billingFg : AppColors.onHoldFg,
                                    side: BorderSide(color: isOnHold ? AppColors.billingBorder : AppColors.onHoldBorder),
                                  ),
                                  onPressed: _busy ? null : () => _holdOrResumeTable(order),
                                  icon: Icon(isOnHold ? Icons.play_arrow_rounded : Icons.pause_circle_outline, size: 18),
                                  label: Text(isOnHold ? 'Resume Order' : 'Hold Table'),
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: (lines.isEmpty || _busy)
                                        ? null
                                        : () async {
                                            Map<String, dynamic> detailToShow = _detail!;
                                            if (bill == null) {
                                              // Generate UNPAID bill immediately (no printing before payment)
                                              // and go straight into the Billing screen.
                                              setState(() => _busy = true);
                                              try {
                                                await api.post('/bills', data: {
                                                  'orderId': order['id'],
                                                  'saveOnly': false,
                                                  'autoPrint': false,
                                                });
                                                await _loadAll(silent: true);
                                                if (_detail != null) {
                                                  detailToShow = _detail!;
                                                }
                                              } catch (e) {
                                                if (mounted) showAppToast(context, e.toString(), isError: true);
                                                return;
                                              } finally {
                                                if (mounted) setState(() => _busy = false);
                                              }
                                            }
                                            if (!context.mounted) return;
                                            final closed = await showBillSettlementDialog(
                                              context,
                                              api: api,
                                              orderDetail: detailToShow,
                                              isDeskOrAdmin: session.isDeskOrAdmin,
                                              onChanged: () => _loadAll(silent: true),
                                            );
                                            if (closed && context.mounted) {
                                              context.go('/pos');
                                            }
                                          },
                                    icon: const Icon(Icons.receipt_long_rounded, size: 17),
                                    label: Text(bill != null ? 'Open Billing' : 'Generate Bill'),
                                  ),
                                ),
                                if (canCloseOrder) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: AppColors.textPrimary,
                                      ),
                                      onPressed: () => _closeOrder(order),
                                      icon: const Icon(Icons.check_circle_outline, size: 17),
                                      label: const Text('Close Order'),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CartRow extends StatelessWidget {
  const _CartRow(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          Text(
            value,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
