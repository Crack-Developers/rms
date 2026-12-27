import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

String _fmt(double v) {
  final r = (v * 1000).round() / 1000;
  return r == r.roundToDouble() ? r.round().toString() : r.toString();
}

/// Lists all `BOTTLE` items defined in the Menu directly inside the Bottle Stock
/// tab so staff can enter opening/added stock (in Bottles or ml) without re-typing names.
class MenuBottlesStockPanel extends StatefulWidget {
  const MenuBottlesStockPanel({
    super.key,
    required this.api,
    required this.menuDishes,
    required this.bottleItems,
    required this.onChanged,
    this.branchId,
  });

  final ApiClient api;
  final List<dynamic> menuDishes;
  final List<dynamic> bottleItems;
  final VoidCallback onChanged;
  final String? branchId;

  @override
  State<MenuBottlesStockPanel> createState() => _MenuBottlesStockPanelState();
}

class _MenuBottlesStockPanelState extends State<MenuBottlesStockPanel> {
  final Map<String, TextEditingController> _qtyCtrls = {};
  final Map<String, String> _inputUnitByDish = {}; // BOTTLES | DEFAULT (ml)
  final Set<String> _savingIds = {};
  bool _savingAll = false;
  String _mode = 'ADD'; // ADD | SET
  String _search = '';

  @override
  void dispose() {
    for (final c in _qtyCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrlFor(String dishId) =>
      _qtyCtrls.putIfAbsent(dishId, () => TextEditingController());

  String _unitFor(Map<String, dynamic> dish, Map<String, dynamic>? linked) {
    final id = dish['id'] as String;
    final hasSize = ((linked?['bottle_size_ml'] ?? dish['bottle_size_ml']) as num?)?.toInt() != null;
    return _inputUnitByDish[id] ?? (hasSize ? 'BOTTLES' : 'DEFAULT');
  }

  double _entered(String dishId) {
    final t = _ctrlFor(dishId).text.trim();
    if (t.isEmpty) return 0;
    return double.tryParse(t) ?? 0;
  }

  Map<String, dynamic>? _findLinked(String dishId, String dishName) {
    for (final raw in widget.bottleItems) {
      if (raw is Map<String, dynamic> && raw['dish_id'] == dishId) return raw;
    }
    final lower = dishName.trim().toLowerCase();
    for (final raw in widget.bottleItems) {
      if (raw is Map<String, dynamic> &&
          ((raw['name'] as String?)?.trim().toLowerCase() == lower)) {
        return raw;
      }
    }
    return null;
  }

  void _step(String dishId, int delta) {
    final next = (_entered(dishId) + delta).clamp(0, 999999).toDouble();
    _ctrlFor(dishId).text = next == 0 ? '' : _fmt(next);
    setState(() {});
  }

  Future<bool> _saveBottle(Map<String, dynamic> dish, {bool silent = false}) async {
    final dishId = dish['id'] as String;
    final name = dish['name'] as String;
    final qty = _entered(dishId);
    if (qty < 0 || (_mode == 'ADD' && qty <= 0)) {
      if (!silent && mounted) {
        showAppToast(context, 'Enter a quantity greater than 0 for $name', isError: true);
      }
      return false;
    }

    final linked = _findLinked(dishId, name);
    final sizeMl = ((linked?['bottle_size_ml'] ?? dish['bottle_size_ml']) as num?)?.toInt();
    final trackingMode = (linked?['tracking_mode'] as String?) ?? (sizeMl != null && sizeMl > 0 ? 'ML' : 'UNIT');
    final inputUnit = trackingMode == 'ML' ? _unitFor(dish, linked) : 'DEFAULT';

    if (trackingMode == 'ML' && inputUnit == 'BOTTLES' && (sizeMl == null || sizeMl <= 0)) {
      if (!silent && mounted) {
        showAppToast(context, 'Set Bottle Size (ml) on $name in Menu or enter in ml.', isError: true);
      }
      return false;
    }

    if (!silent) setState(() => _savingIds.add(dishId));
    try {
      if (linked != null) {
        await widget.api.post('/stock/bottle/${linked['id']}/adjust', data: {
          if (widget.branchId != null) 'branchId': widget.branchId,
          'action': _mode,
          'quantity': qty,
          'inputUnit': inputUnit,
          'reason': 'Menu bottle stock update',
        });
      } else {
        await widget.api.post('/stock/bottle', data: {
          if (widget.branchId != null) 'branchId': widget.branchId,
          'name': name,
          'trackingMode': trackingMode,
          if (sizeMl != null && sizeMl > 0) 'bottleSizeMl': sizeMl,
          'quantity': qty,
          'inputUnit': inputUnit,
          'dishId': dishId,
          'notes': 'Added from Bottle Menu',
        });
      }
      _ctrlFor(dishId).clear();
      if (!silent && mounted) {
        final unitLabel = inputUnit == 'BOTTLES' ? 'bottle(s)' : (trackingMode == 'ML' ? 'ml' : 'unit(s)');
        showAppToast(
          context,
          _mode == 'ADD'
              ? 'Added ${_fmt(qty)} $unitLabel to $name'
              : 'Set $name stock to ${_fmt(qty)} $unitLabel',
        );
      }
      return true;
    } catch (e) {
      if (!silent && mounted) showAppToast(context, '$name: $e', isError: true);
      return false;
    } finally {
      if (!silent && mounted) setState(() => _savingIds.remove(dishId));
    }
  }

  Future<void> _saveAll(List<dynamic> bottles) async {
    final changed = bottles.where((raw) {
      final id = (raw as Map<String, dynamic>)['id'] as String;
      final t = _ctrlFor(id).text.trim();
      if (t.isEmpty) return false;
      final q = double.tryParse(t);
      return q != null && (_mode == 'SET' ? q >= 0 : q > 0);
    }).toList();
    if (changed.isEmpty) return;

    setState(() => _savingAll = true);
    int ok = 0;
    int fail = 0;
    for (final raw in changed) {
      final success = await _saveBottle(raw as Map<String, dynamic>, silent: true);
      if (success) {
        ok++;
      } else {
        fail++;
      }
    }
    widget.onChanged();
    if (mounted) {
      setState(() => _savingAll = false);
      showAppToast(
        context,
        fail == 0 ? 'Updated bottle stock for $ok item(s).' : 'Updated $ok, $fail failed.',
        isError: fail > 0,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final allMenuBottles = widget.menuDishes
        .where((d) => d is Map<String, dynamic> && (d['item_type'] as String?) == 'BOTTLE')
        .toList();
    if (allMenuBottles.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: EmptyStateView(
          icon: Icons.liquor_outlined,
          title: 'No bottles in your Menu yet',
          subtitle: 'Add bottles in Menu → Bottles or click "Import Excel" / "+ Add Bottle" above to start tracking bottle stock.',
        ),
      );
    }

    final filtered = allMenuBottles.where((raw) {
      if (_search.trim().isEmpty) return true;
      final q = _search.trim().toLowerCase();
      final d = raw as Map<String, dynamic>;
      return (d['name'] as String? ?? '').toLowerCase().contains(q) ||
          (d['category_name'] as String? ?? '').toLowerCase().contains(q);
    }).toList();

    final changedCount = allMenuBottles.where((raw) {
      final id = (raw as Map<String, dynamic>)['id'] as String;
      final t = _ctrlFor(id).text.trim();
      if (t.isEmpty) return false;
      final q = double.tryParse(t);
      return q != null && (_mode == 'SET' ? q >= 0 : q > 0);
    }).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search bottles...',
                  prefixIcon: Icon(Icons.search, size: 17),
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                onChanged: (v) => setState(() => _search = v),
              ),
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
              onPressed: (_savingAll || changedCount == 0) ? null : () => _saveAll(allMenuBottles),
              icon: const Icon(Icons.save_outlined, size: 16),
              label: Text(_savingAll ? 'Saving...' : (changedCount > 0 ? 'Save All ($changedCount)' : 'Save All')),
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
              columnSpacing: 24,
              dataRowMinHeight: 58,
              dataRowMaxHeight: 66,
              columns: [
                const DataColumn(label: Text('Bottle Name')),
                const DataColumn(label: Text('Category')),
                const DataColumn(label: Text('Size')),
                const DataColumn(label: Text('In Stock'), numeric: true),
                const DataColumn(label: Text('Unit')),
                DataColumn(label: Text(_mode == 'ADD' ? 'Add Qty (+)' : 'Set Total (=)')),
                const DataColumn(label: Text('Save')),
              ],
              rows: filtered.map((raw) {
                final dish = raw as Map<String, dynamic>;
                final dishId = dish['id'] as String;
                final name = dish['name'] as String;
                final cat = (dish['category_name'] as String?) ?? '—';
                final linked = _findLinked(dishId, name);
                final sizeMl = ((linked?['bottle_size_ml'] ?? dish['bottle_size_ml']) as num?)?.toInt();
                final trackingMode = (linked?['tracking_mode'] as String?) ?? (sizeMl != null && sizeMl > 0 ? 'ML' : 'UNIT');
                final currentQty = ((linked?['quantity'] as num?) ?? 0).toDouble();
                final stockUnit = (linked?['unit'] as String?) ?? (trackingMode == 'ML' ? 'ml' : 'bottles');
                final inputUnit = _unitFor(dish, linked);
                final ctrl = _ctrlFor(dishId);
                final isSaving = _savingIds.contains(dishId);
                final hasVal = ctrl.text.trim().isNotEmpty;

                return DataRow(cells: [
                  DataCell(Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
                  DataCell(Text(cat, style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary))),
                  DataCell(Text(sizeMl != null && sizeMl > 0 ? '${sizeMl}ml' : '—', style: const TextStyle(fontSize: 12.5))),
                  DataCell(
                    linked == null
                        ? const Text('Not set', style: TextStyle(fontSize: 12, color: AppColors.textSecondary))
                        : StatusPill(
                            label: '${_fmt(currentQty)} $stockUnit',
                            fg: currentQty <= 0 ? AppColors.danger : AppColors.billingFg,
                            bg: currentQty <= 0 ? const Color(0xFFFEE2E2) : AppColors.billingBg,
                            dot: false,
                          ),
                  ),
                  DataCell(
                    trackingMode == 'ML' && sizeMl != null && sizeMl > 0
                        ? DropdownButton<String>(
                            value: inputUnit,
                            isDense: true,
                            items: const [
                              DropdownMenuItem(value: 'BOTTLES', child: Text('Bottles', style: TextStyle(fontSize: 12))),
                              DropdownMenuItem(value: 'DEFAULT', child: Text('ml', style: TextStyle(fontSize: 12))),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _inputUnitByDish[dishId] = v);
                            },
                          )
                        : Text(trackingMode == 'ML' ? 'ml' : 'bottles', style: const TextStyle(fontSize: 12.5)),
                  ),
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          padding: EdgeInsets.zero,
                          onPressed: () => _step(dishId, -1),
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
                              final ok = await _saveBottle(dish);
                              if (ok) widget.onChanged();
                            },
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          padding: EdgeInsets.zero,
                          onPressed: () => _step(dishId, 1),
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
                      onPressed: (isSaving || !hasVal)
                          ? null
                          : () async {
                              final ok = await _saveBottle(dish);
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
