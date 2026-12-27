import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../service/data/service_models.dart';
import '../service/order_controller.dart';
import 'bill_action_sheets.dart';
import 'bill_dialogs.dart';

class OrderScreen extends ConsumerStatefulWidget {
  const OrderScreen({super.key});

  @override
  ConsumerState<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends ConsumerState<OrderScreen> {
  final _searchCtrl = TextEditingController();
  bool _showCartMobile = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openPortionPicker(MenuDish dish) async {
    if (!dish.isAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Not available right now.')),
      );
      return;
    }
    if (dish.portions.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That dish has no portion to order.')),
      );
      return;
    }

    DishPortion selected = dish.defaultPortion ?? dish.portions.first;
    int qty = 1;
    final noteCtrl = TextEditingController();

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            18,
            18,
            18,
            18 + MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                dish.name,
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
              ),
              if (dish.description != null && dish.description!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  dish.description!,
                  style: const TextStyle(
                    fontSize: 15,
                    color: CampeePalette.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: dish.portions.map((p) {
                  return ChoiceChip(
                    label: Text(
                      p.isAvailable
                          ? '${p.name} • ${formatPaise(p.price)}'
                          : '${p.name} (Out)',
                    ),
                    selected: p.id == selected.id,
                    onSelected: p.isAvailable
                        ? (_) => setSheetState(() => selected = p)
                        : null,
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Add note (optional)',
                  hintText: 'Less spicy, no onion...',
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: CampeePalette.border),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          onPressed: qty > 1 ? () => setSheetState(() => qty--) : null,
                          icon: const Icon(Icons.remove),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            '$qty',
                            style: const TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => setSheetState(() => qty++),
                          icon: const Icon(Icons.add),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: selected.isAvailable
                          ? () => Navigator.pop(ctx, true)
                          : null,
                      child: Text('+ ADD • ${formatPaise(selected.price * qty)}'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final note = noteCtrl.text.trim();
    noteCtrl.dispose();

    if (ok == true) {
      final did = selected.dishId.isNotEmpty ? selected.dishId : dish.id;
      await _addPortion(did, selected, qty, note.isEmpty ? null : note);
    }
  }

  Future<void> _addPortion(
    String dishId,
    DishPortion portion,
    int qty,
    String? note,
  ) async {
    try {
      await ref.read(orderControllerProvider.notifier).addLine(
            dishId: dishId,
            dishPortionId: portion.id,
            quantity: qty,
            note: note,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added $qty × ${portion.name}'),
          duration: const Duration(milliseconds: 900),
          backgroundColor: CampeePalette.navy,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    }
  }

  Future<void> _editNote(OrderLine line) async {
    final ctrl = TextEditingController(text: line.note ?? '');
    final nextNote = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(line.note?.isNotEmpty == true ? 'Edit note' : 'Add note'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Kitchen note...'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('GO BACK'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('SAVE'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (nextNote != null) {
      try {
        await ref.read(orderControllerProvider.notifier).updateLine(
              line: line,
              note: nextNote,
            );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
        );
      }
    }
  }

  Future<void> _removeOrCancelLine(OrderLine line) async {
    if (line.isPending) {
      final res = await showLineReasonSheet(context, line: line);
      if (res == null) return;
      try {
        final notifier = ref.read(orderControllerProvider.notifier);
        if (res.quantity < line.quantity) {
          await notifier.updateLine(
            line: line,
            quantity: line.quantity - res.quantity,
          );
        } else {
          await notifier.removeLine(line);
        }
      } catch (e) {
        // Handle race condition: line may have been fired concurrently
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e.toString().contains('fired')
                  ? 'Food went to the kitchen while this was open. Cancel again and say why.'
                  : e.toString(),
            ),
            backgroundColor: CampeePalette.danger,
          ),
        );
        await ref.read(orderControllerProvider.notifier).refreshOrder();
      }
      return;
    }

    final res = await showLineReasonSheet(context, line: line);
    if (res == null || res.reason == null || res.reason!.trim().length < 2) return;
    try {
      await ref.read(orderControllerProvider.notifier).cancelLine(
            line: line,
            quantity: res.quantity,
            reason: res.reason!.trim(),
          );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    }
  }

  Future<void> _fireKot() async {
    try {
      final kot = await ref.read(orderControllerProvider.notifier).fireKot();
      if (!mounted) return;
      final printedOk = kot.printStatus.toUpperCase() != 'FAILED' &&
          kot.printStatus.toUpperCase() != 'REPRINT_NEEDED';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            printedOk
                ? '${kot.kotNumber} sent to KOT (Round ${kot.roundNumber})'
                : '${kot.kotNumber} recorded, but it did not print. Tell the kitchen directly and ask the desk to reprint.',
          ),
          backgroundColor:
              printedOk ? CampeePalette.billingFg : CampeePalette.occupiedFg,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    }
  }

  Future<void> _toggleHold() async {
    try {
      final table = await ref.read(orderControllerProvider.notifier).toggleHold();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            table.onHold
                ? 'Table ${table.tableNumber} is on hold.'
                : 'Table ${table.tableNumber} hold released.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(orderControllerProvider);
    final order = state.order;
    final table = state.table;
    final isWide = MediaQuery.of(context).size.width >= 820;

    if (order == null && state.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (order == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Order')),
        body: Center(child: Text(state.errorMessage ?? 'Order not found.')),
      );
    }

    final pending = order.pendingLines;
    final pendingQty = pending.fold<int>(0, (s, l) => s + l.quantity);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 8,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Table ${order.tableNumber ?? '-'} • ${order.orderNumber}',
              style: const TextStyle(fontSize: 18.5, fontWeight: FontWeight.w800),
            ),
            Text(
              '${order.status}${order.partyLabel != null && order.partyLabel!.isNotEmpty ? ' • ${order.partyLabel}' : ''}${table?.onHold == true ? ' • On hold' : ''}',
              style: const TextStyle(fontSize: 13.5, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          if (table != null)
            IconButton(
              tooltip: table.onHold ? 'Release Hold' : 'Hold Table',
              icon: Icon(
                table.onHold ? Icons.pause_circle_filled : Icons.pause_circle_outline,
                color: table.onHold ? CampeePalette.gold : Colors.white,
              ),
              onPressed: state.isBusy ? null : _toggleHold,
            ),
          PopupMenuButton<String>(
            onSelected: (action) async {
              if (action == 'cancel') {
                final nav = Navigator.of(context);
                final done = await showCancelOrderSheet(context, ref, order);
                if (done && mounted) {
                  nav.pop();
                }
              } else if (action == 'refresh') {
                await ref.read(orderControllerProvider.notifier).refreshOrder();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'refresh', child: Text('Refresh order')),
              const PopupMenuItem(
                value: 'cancel',
                child: Text('CANCEL ORDER', style: TextStyle(color: CampeePalette.danger)),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (!isWide)
            Container(
              color: CampeePalette.surface,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<bool>(
                      segments: [
                        const ButtonSegment(value: false, label: Text('Menu')),
                        ButtonSegment(
                          value: true,
                          label: Text(
                            pendingQty > 0
                                ? 'CART ($pendingQty)'
                                : 'CART (${order.lines.length})',
                          ),
                        ),
                      ],
                      selected: {_showCartMobile},
                      onSelectionChanged: (s) =>
                          setState(() => _showCartMobile = s.first),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: isWide
                ? Row(
                    children: [
                      Expanded(flex: 6, child: _buildMenuPane(state)),
                      const VerticalDivider(width: 1),
                      Expanded(flex: 4, child: _buildCartAndBillPane(state)),
                    ],
                  )
                : (_showCartMobile
                    ? _buildCartAndBillPane(state)
                    : _buildMenuPane(state)),
          ),
        ],
      ),
      bottomNavigationBar: _FireBar(
        order: order,
        bill: state.bill,
        pendingQty: pendingQty,
        isBusy: state.isBusy,
        onReviewCart: !isWide && !_showCartMobile
            ? () => setState(() => _showCartMobile = true)
            : null,
        onFireKot: _fireKot,
      ),
    );
  }

  Widget _buildMenuPane(OrderViewState state) {
    final ctrl = ref.read(orderControllerProvider.notifier);
    final dishes = state.filteredDishes;
    final visibleCats = state.filteredCategories;
    final isBottleTab = state.selectedItemType == 'BOTTLE';

    return Column(
      children: [
        Container(
          color: CampeePalette.surface,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Food vs Bottles switcher (separate categories & items)
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'FOOD',
                    icon: const Icon(Icons.restaurant_menu_rounded, size: 17),
                    label: Text('Food (${state.foodCount})'),
                  ),
                  ButtonSegment(
                    value: 'BOTTLE',
                    icon: const Icon(Icons.liquor_rounded, size: 17),
                    label: Text('Bottles (${state.bottleCount})'),
                  ),
                ],
                selected: {state.selectedItemType},
                onSelectionChanged: (s) => ctrl.selectItemType(s.first),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                onChanged: ctrl.setMenuSearch,
                style: const TextStyle(fontSize: 16.5),
                decoration: InputDecoration(
                  hintText: isBottleTab ? 'Search bottles & drinks' : 'Search food dishes',
                  prefixIcon: const Icon(Icons.search, size: 24),
                  suffixIcon: state.menuSearch.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 22),
                          onPressed: () {
                            _searchCtrl.clear();
                            ctrl.setMenuSearch('');
                          },
                        )
                      : null,
                ),
              ),
              if (visibleCats.isNotEmpty) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 46,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: const Text('All'),
                          selected: state.selectedCategoryId == null,
                          onSelected: (_) => ctrl.selectCategory(null),
                        ),
                      ),
                      ...visibleCats.map(
                        (c) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(c.name),
                            selected: state.selectedCategoryId == c.id,
                            onSelected: (_) => ctrl.selectCategory(c.id),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: dishes.isEmpty
              ? Center(
                  child: Text(
                    isBottleTab ? 'No bottles match.' : 'No food dishes match.',
                    style: const TextStyle(fontSize: 16, color: CampeePalette.textSecondary),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: dishes.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, idx) {
                    final d = dishes[idx];
                    final def = d.defaultPortion;
                    final hasVariants = d.portions.length > 1;
                    return Card(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => _openPortionPicker(d),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      d.name,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 17.5,
                                        color: d.isAvailable
                                            ? CampeePalette.textPrimary
                                            : CampeePalette.textSecondary,
                                        decoration: d.isAvailable
                                            ? null
                                            : TextDecoration.lineThrough,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      d.isAvailable
                                          ? d.categoryName
                                          : '${d.categoryName} • Not available',
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: d.isAvailable
                                            ? CampeePalette.textSecondary
                                            : CampeePalette.danger,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (def != null) ...[
                                Text(
                                  formatPaise(def.price),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 17,
                                  ),
                                ),
                                const SizedBox(width: 12),
                              ],
                              if (d.isAvailable && def != null)
                                FilledButton.tonal(
                                  onPressed: hasVariants
                                      ? () => _openPortionPicker(d)
                                      : () => _addPortion(d.id, def, 1, null),
                                  style: FilledButton.styleFrom(
                                    backgroundColor:
                                        CampeePalette.gold.withValues(alpha: 0.22),
                                    foregroundColor: CampeePalette.navy,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    minimumSize: const Size(0, 44),
                                    textStyle: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  child: Text(hasVariants ? 'Portions' : '+ ADD'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCartAndBillPane(OrderViewState state) {
    final order = state.order!;
    final pending = order.pendingLines;
    final fired = order.firedLines;
    final bill = state.bill;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        if (order.lines.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Nothing on this table yet. Add dishes from the menu.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: CampeePalette.textSecondary),
              ),
            ),
          ),
        if (pending.isNotEmpty) ...[
          const Text(
            'CURRENT KOT CART',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: CampeePalette.occupiedFg,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 10),
          ...pending.map(
            (line) => Card(
              margin: const EdgeInsets.only(bottom: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: CampeePalette.occupiedBorder),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${line.dishName} (${line.portionName})',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          formatPaise(line.lineTotal),
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                        ),
                      ],
                    ),
                    if (line.note != null && line.note!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text(
                          'Note: ${line.note}',
                          style: const TextStyle(
                            fontSize: 14.5,
                            color: CampeePalette.textSecondary,
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        IconButton.outlined(
                          icon: const Icon(Icons.remove, size: 22),
                          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                          onPressed: state.isBusy
                              ? null
                              : () => ref
                                  .read(orderControllerProvider.notifier)
                                  .updateLine(
                                    line: line,
                                    quantity: line.quantity - 1,
                                  ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            '${line.quantity}',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                          ),
                        ),
                        IconButton.outlined(
                          icon: const Icon(Icons.add, size: 22),
                          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                          onPressed: state.isBusy
                              ? null
                              : () => ref
                                  .read(orderControllerProvider.notifier)
                                  .updateLine(
                                    line: line,
                                    quantity: line.quantity + 1,
                                  ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: state.isBusy ? null : () => _editNote(line),
                          child: Text(
                            line.note?.isNotEmpty == true ? 'Edit note' : 'Add note',
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(
                            Icons.delete_outline,
                            size: 25,
                            color: CampeePalette.danger,
                          ),
                          onPressed: state.isBusy
                              ? null
                              : () => _removeOrCancelLine(line),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (fired.isNotEmpty) ...[
          const Text(
            'SENT TO KOT',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: CampeePalette.billingFg,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 8),
          ...fired.map(
            (line) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              color: CampeePalette.billingBg.withValues(alpha: 0.45),
              child: ListTile(
                title: Text(
                  '${line.billableQuantity} × ${line.dishName} (${line.portionName})',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                ),
                subtitle: Text(
                  'Round ${line.roundNumber}${line.note?.isNotEmpty == true ? ' • Note: ${line.note}' : ''}',
                  style: const TextStyle(fontSize: 14),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      formatPaise(line.billableTotal),
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.cancel_outlined,
                        color: CampeePalette.danger,
                        size: 24,
                      ),
                      onPressed: state.isBusy
                          ? null
                          : () => _removeOrCancelLine(line),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        _BillPanel(order: order, bill: bill, isBusy: state.isBusy),
      ],
    );
  }
}

class _BillPanel extends ConsumerWidget {
  const _BillPanel({
    required this.order,
    required this.bill,
    required this.isBusy,
  });

  final OrderRecord order;
  final BillRecord? bill;
  final bool isBusy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = bill;
    final hasActiveBill = b != null && !b.isVoided;
    final statusBadge = !hasActiveBill
        ? 'ORDER TOTAL'
        : (b.isPaid
            ? 'PAID BILL'
            : (b.isSaved ? 'Saved bill' : 'UNPAID BILL'));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  statusBadge,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: CampeePalette.textSecondary,
                  ),
                ),
                const Spacer(),
                if (hasActiveBill && b.billNumber != null)
                  Text(
                    b.billNumber!,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: CampeePalette.navy,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _PriceLine('Subtotal', formatPaise(b?.subtotal ?? order.subtotal)),
            _PriceLine(
              'CGST + SGST',
              formatPaise((b?.cgstAmount ?? order.cgstAmount) +
                  (b?.sgstAmount ?? order.sgstAmount)),
            ),
            if ((b?.discountAmount ?? 0) > 0)
              _PriceLine('Discount', '-${formatPaise(b!.discountAmount)}'),
            const Divider(height: 14),
            _PriceLine(
              'Bill total',
              formatPaise(b?.grandTotal ?? order.grandTotal),
              bold: true,
            ),
            const SizedBox(height: 12),
            if (order.canBill) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!hasActiveBill || !b.isPaid)
                    OutlinedButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => showTakePaymentSheet(context, ref, order, b),
                      icon: const Icon(Icons.payments_outlined, size: 18),
                      label: const Text('TAKE PAYMENT'),
                    ),
                  if (hasActiveBill && !b.isPaid)
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: CampeePalette.danger,
                        side: const BorderSide(color: CampeePalette.danger),
                      ),
                      onPressed: isBusy
                          ? null
                          : () => showVoidBillSheet(context, ref, b),
                      child: const Text('CANCEL THE BILL'),
                    ),
                  if (hasActiveBill && b.isPaid && b.payments.isNotEmpty)
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: CampeePalette.danger,
                        side: const BorderSide(color: CampeePalette.danger),
                      ),
                      onPressed: isBusy
                          ? null
                          : () => showRefundBillSheet(context, ref, b),
                      child: const Text('REFUND'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PriceLine extends StatelessWidget {
  const _PriceLine(this.label, this.value, {this.bold = false});

  final String label;
  final String value;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
              fontSize: bold ? 18 : 15.5,
            ),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              fontSize: bold ? 19 : 15.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _FireBar extends StatelessWidget {
  const _FireBar({
    required this.order,
    required this.bill,
    required this.pendingQty,
    required this.isBusy,
    this.onReviewCart,
    required this.onFireKot,
  });

  final OrderRecord order;
  final BillRecord? bill;
  final int pendingQty;
  final bool isBusy;
  final VoidCallback? onReviewCart;
  final VoidCallback onFireKot;

  @override
  Widget build(BuildContext context) {
    final canFire = pendingQty > 0 && !isBusy;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: const BoxDecoration(
          color: CampeePalette.surface,
          border: Border(top: BorderSide(color: CampeePalette.border)),
        ),
        child: Row(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatPaise(bill?.grandTotal ?? order.grandTotal),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: CampeePalette.textPrimary,
                  ),
                ),
                Text(
                  pendingQty > 0 ? '$pendingQty in KOT cart' : 'Sent to KOT',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: pendingQty > 0
                        ? CampeePalette.occupiedFg
                        : CampeePalette.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            if (onReviewCart != null) ...[
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                ),
                onPressed: onReviewCart,
                child: const Text('CART'),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                ),
                onPressed: canFire ? onFireKot : null,
                icon: isBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: CampeePalette.navy,
                        ),
                      )
                    : Icon(
                        canFire
                            ? Icons.local_fire_department_rounded
                            : Icons.check_circle_outline_rounded,
                      ),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    isBusy
                        ? 'WORKING...'
                        : (canFire ? 'SEND TO KOT ($pendingQty)' : 'SENT TO KOT'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
