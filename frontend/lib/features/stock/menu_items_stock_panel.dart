import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

String _fmtQty(double v) {
  final r = (v * 1000).round() / 1000;
  return r == r.roundToDouble() ? r.round().toString() : r.toString();
}

/// Lists every menu item inside the Stock screen so staff can quickly enter
/// quantities/counts (`+` / `-` or type any number) and save individually or in bulk.
class MenuItemsStockPanel extends StatefulWidget {
  const MenuItemsStockPanel({
    super.key,
    required this.api,
    required this.menuDishes,
    required this.cookedItems,
    required this.bottleItems,
    required this.onChanged,
    this.branchId,
  });

  final ApiClient api;
  final List<dynamic> menuDishes;
  final List<dynamic> cookedItems;
  final List<dynamic> bottleItems;
  final VoidCallback onChanged;
  final String? branchId;

  @override
  State<MenuItemsStockPanel> createState() => _MenuItemsStockPanelState();
}

class _MenuItemsStockPanelState extends State<MenuItemsStockPanel> {
  final Map<String, TextEditingController> _qtyCtrls = {};
  final Set<String> _savingIds = {};
  bool _savingAll = false;
  String _search = '';
  String _categoryFilter = 'ALL';
  String _mode = 'ADD'; // ADD | SET

  @override
  void dispose() {
    for (final c in _qtyCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrlFor(String dishId) {
    return _qtyCtrls.putIfAbsent(dishId, () => TextEditingController());
  }

  double _enteredValue(String dishId) {
    final text = _ctrlFor(dishId).text.trim();
    if (text.isEmpty) return 0;
    return double.tryParse(text) ?? 0;
  }

  Map<String, dynamic>? _findLinkedCooked(String dishId) {
    for (final raw in widget.cookedItems) {
      if (raw is Map<String, dynamic> && raw['dish_id'] == dishId) {
        return raw;
      }
    }
    return null;
  }

  Map<String, dynamic>? _findLinkedBottle(String dishId) {
    for (final raw in widget.bottleItems) {
      if (raw is Map<String, dynamic> && raw['dish_id'] == dishId) {
        return raw;
      }
    }
    return null;
  }

  void _stepQty(String dishId, int delta) {
    final current = _enteredValue(dishId);
    final next = (current + delta).clamp(0, 999999).toDouble();
    final ctrl = _ctrlFor(dishId);
    ctrl.text = next == 0 ? '' : _fmtQty(next);
    setState(() {});
  }

  Future<bool> _saveDish(Map<String, dynamic> dish, {bool silent = false}) async {
    final dishId = dish['id'] as String;
    final dishName = dish['name'] as String;
    final isBottle = (dish['item_type'] as String?) == 'BOTTLE';
    final qty = _enteredValue(dishId);
    if (qty < 0 || (_mode == 'ADD' && qty <= 0)) {
      if (!silent && mounted) {
        showAppToast(context, 'Enter a quantity greater than 0 for $dishName', isError: true);
      }
      return false;
    }

    if (!silent) setState(() => _savingIds.add(dishId));
    try {
      final linkedBottle = _findLinkedBottle(dishId);
      final linkedCooked = _findLinkedCooked(dishId);

      if (isBottle && linkedBottle != null) {
        await widget.api.post('/stock/bottle/${linkedBottle['id']}/adjust', data: {
          if (widget.branchId != null) 'branchId': widget.branchId,
          'action': _mode,
          'quantity': qty,
          'reason': 'Quick menu stock update',
        });
      } else if (linkedCooked != null) {
        await widget.api.post('/stock/cooked/${linkedCooked['id']}/adjust', data: {
          if (widget.branchId != null) 'branchId': widget.branchId,
          'action': _mode,
          'quantity': qty,
          'reason': 'Quick menu stock update',
        });
      } else {
        // Auto-create a linked cooked stock record for this menu dish so sales deduct automatically.
        await widget.api.post('/stock/cooked', data: {
          if (widget.branchId != null) 'branchId': widget.branchId,
          'name': dishName,
          'unit': isBottle ? 'bottles' : 'portions',
          'quantity': qty,
          'dishId': dishId,
          'notes': 'Added from Menu Items stock list',
        });
      }

      _ctrlFor(dishId).clear();
      if (!silent && mounted) {
        showAppToast(
          context,
          _mode == 'ADD'
              ? 'Added ${_fmtQty(qty)} to $dishName'
              : 'Set $dishName stock to ${_fmtQty(qty)}',
        );
      }
      return true;
    } catch (e) {
      if (!silent && mounted) {
        showAppToast(context, '$dishName: $e', isError: true);
      }
      return false;
    } finally {
      if (!silent && mounted) {
        setState(() => _savingIds.remove(dishId));
      }
    }
  }

  Future<void> _saveAllChanged(List<dynamic> dishes) async {
    final changed = dishes.where((raw) {
      final dish = raw as Map<String, dynamic>;
      final id = dish['id'] as String;
      final text = _ctrlFor(id).text.trim();
      if (text.isEmpty) return false;
      final q = double.tryParse(text);
      return q != null && (_mode == 'SET' ? q >= 0 : q > 0);
    }).toList();

    if (changed.isEmpty) return;

    setState(() => _savingAll = true);
    int okCount = 0;
    int failCount = 0;
    for (final raw in changed) {
      final ok = await _saveDish(raw as Map<String, dynamic>, silent: true);
      if (ok) {
        okCount++;
      } else {
        failCount++;
      }
    }
    widget.onChanged();
    if (mounted) {
      setState(() => _savingAll = false);
      showAppToast(
        context,
        failCount == 0
            ? 'Updated stock count for $okCount menu item(s).'
            : 'Updated $okCount item(s), $failCount failed.',
        isError: failCount > 0,
      );
    }
  }

  List<dynamic> get _foodDishes => widget.menuDishes
      .where((raw) => raw is Map<String, dynamic> && (raw['item_type'] as String?) != 'BOTTLE')
      .toList();

  @override
  Widget build(BuildContext context) {
    final foodDishes = _foodDishes;
    final categories = <String>{
      for (final raw in foodDishes)
        if (raw is Map && (raw['category_name'] as String?)?.isNotEmpty == true)
          raw['category_name'] as String,
    }.toList()
      ..sort();

    final filtered = foodDishes.where((raw) {
      if (raw is! Map<String, dynamic>) return false;
      final cat = (raw['category_name'] as String?) ?? '';
      if (_categoryFilter != 'ALL' && cat != _categoryFilter) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        final name = (raw['name'] as String? ?? '').toLowerCase();
        if (!name.contains(q) && !cat.toLowerCase().contains(q)) return false;
      }
      return true;
    }).toList();

    final changedCount = foodDishes.where((raw) {
      final id = (raw as Map<String, dynamic>)['id'] as String;
      final text = _ctrlFor(id).text.trim();
      if (text.isEmpty) return false;
      final q = double.tryParse(text);
      return q != null && (_mode == 'SET' ? q >= 0 : q > 0);
    }).length;

    if (foodDishes.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: EmptyStateView(
          icon: Icons.restaurant_menu_outlined,
          title: 'No menu items found',
          subtitle: 'Add categories and dishes in the Menu tab first — they will appear here automatically so you can enter their stock counts.',
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Clean single-row toolbar: search, category filter, Add vs Set, Save All
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search food dishes...',
                  prefixIcon: Icon(Icons.search, size: 17),
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
            DropdownButton<String>(
              value: _categoryFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Categories')),
                ...categories.map((c) => DropdownMenuItem(value: c, child: Text(c))),
              ],
              onChanged: (v) => setState(() => _categoryFilter = v ?? 'ALL'),
            ),
            const SizedBox(width: 4),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'ADD', label: Text('Add (+)', style: TextStyle(fontSize: 12))),
                ButtonSegment(value: 'SET', label: Text('Set (=)', style: TextStyle(fontSize: 12))),
              ],
              selected: {_mode},
              onSelectionChanged: (s) => setState(() => _mode = s.first),
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(0, 38),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              ),
              onPressed: (_savingAll || changedCount == 0)
                  ? null
                  : () => _saveAllChanged(foodDishes),
              icon: const Icon(Icons.save_outlined, size: 16),
              label: Text(
                _savingAll
                    ? 'Saving...'
                    : (changedCount > 0 ? 'Save All ($changedCount)' : 'Save All'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowColor: const WidgetStatePropertyAll(AppColors.background),
              columnSpacing: 28,
              dataRowMinHeight: 58,
              dataRowMaxHeight: 66,
              columns: [
                const DataColumn(label: Text('Dish Name')),
                const DataColumn(label: Text('Category')),
                const DataColumn(label: Text('In Stock'), numeric: true),
                DataColumn(label: Text(_mode == 'ADD' ? 'Add Qty (+)' : 'Set Total (=)')),
                const DataColumn(label: Text('Save')),
              ],
              rows: filtered.map((raw) {
                final dish = raw as Map<String, dynamic>;
                final dishId = dish['id'] as String;
                final name = dish['name'] as String;
                final cat = (dish['category_name'] as String?) ?? '—';
                final isBottle = (dish['item_type'] as String?) == 'BOTTLE';
                final linkedBottle = _findLinkedBottle(dishId);
                final linkedCooked = _findLinkedCooked(dishId);
                final linked = isBottle ? linkedBottle : linkedCooked;
                final currentQty = ((linked?['quantity'] as num?) ?? 0).toDouble();
                final unit = (linked?['unit'] as String?) ?? 'portions';
                final isSaving = _savingIds.contains(dishId);
                final ctrl = _ctrlFor(dishId);
                final hasValue = ctrl.text.trim().isNotEmpty;

                return DataRow(cells: [
                  DataCell(Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
                  DataCell(Text(cat, style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5))),
                  DataCell(
                    linked == null
                        ? const Text('Not set', style: TextStyle(fontSize: 12, color: AppColors.textSecondary))
                        : StatusPill(
                            label: '${_fmtQty(currentQty)} $unit',
                            fg: currentQty <= 0 ? AppColors.danger : AppColors.billingFg,
                            bg: currentQty <= 0 ? const Color(0xFFFEE2E2) : AppColors.billingBg,
                            dot: false,
                          ),
                  ),
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          padding: EdgeInsets.zero,
                          onPressed: () => _stepQty(dishId, -1),
                          icon: const Icon(Icons.remove_circle_outline, size: 19),
                        ),
                        SizedBox(
                          width: 82,
                          child: TextField(
                            controller: ctrl,
                            textAlign: TextAlign.center,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}')),
                            ],
                            decoration: const InputDecoration(
                              hintText: '0',
                              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                            ),
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) async {
                              final ok = await _saveDish(dish);
                              if (ok) widget.onChanged();
                            },
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          padding: EdgeInsets.zero,
                          onPressed: () => _stepQty(dishId, 1),
                          icon: const Icon(Icons.add_circle_outline, size: 19),
                        ),
                      ],
                    ),
                  ),
                  DataCell(
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                      onPressed: (isSaving || !hasValue)
                          ? null
                          : () async {
                              final ok = await _saveDish(dish);
                              if (ok) widget.onChanged();
                            },
                      child: Text(isSaving ? '...' : (_mode == 'ADD' ? 'Add' : 'Set')),
                    ),
                  ),
                ]);
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }
}
