import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import '../stock/bottle_stock_excel_import_dialog.dart';
import '../stock/menu_bottles_stock_panel.dart';
import '../stock/menu_items_stock_panel.dart';
import '../stock/raw_stock_excel_import_dialog.dart';
import '../stock/raw_stock_sales_deduct_dialog.dart';

String _formatQty(num? value) {
  final v = (value ?? 0).toDouble();
  final rounded = (v * 1000).round() / 1000;
  if (rounded == rounded.roundToDouble()) {
    return rounded.round().toString();
  }
  return rounded.toString();
}

String _movementLabel(String type) {
  switch (type) {
    case 'INITIAL':
      return 'Initial';
    case 'ADD':
      return 'Added';
    case 'REDUCE':
      return 'Reduced';
    case 'SET':
      return 'Adjusted';
    case 'SALE_DEDUCTION':
      return 'Sale Deduction';
    default:
      return type;
  }
}

(Color fg, Color bg) _movementColors(String type, String? reason) {
  final isShortage = (reason ?? '').toLowerCase().contains('insufficient stock');
  if (isShortage) {
    return (AppColors.danger, const Color(0xFFFEE2E2));
  }
  switch (type) {
    case 'ADD':
    case 'INITIAL':
      return (AppColors.billingFg, AppColors.billingBg);
    case 'REDUCE':
      return (AppColors.occupiedFg, AppColors.occupiedBg);
    case 'SET':
      return (AppColors.onHoldFg, AppColors.onHoldBg);
    case 'SALE_DEDUCTION':
      return (AppColors.reservedFg, AppColors.reservedBg);
    default:
      return (AppColors.availableFg, AppColors.availableBg);
  }
}

class StockManagementSection extends ConsumerStatefulWidget {
  const StockManagementSection({super.key});

  @override
  ConsumerState<StockManagementSection> createState() => _StockManagementSectionState();
}

class _StockManagementSectionState extends ConsumerState<StockManagementSection> {
  String _activeTab = 'RAW'; // RAW | COOKED | BOTTLE
  bool _loading = true;
  String? _error;

  String? _selectedBranchId;
  List<dynamic> _branches = [];
  List<dynamic> _rawItems = [];
  List<dynamic> _cookedItems = [];
  List<dynamic> _bottleItems = [];
  List<dynamic> _menuDishes = [];
  List<dynamic> _recentDeductions = [];
  String _movementFilter = 'ALL'; // ALL | INITIAL | ADD | REDUCE | SET | SALE_DEDUCTION

  StreamSubscription<dynamic>? _socketSub;

  @override
  void initState() {
    super.initState();
    _initAndLoad();
    _socketSub = ref.read(socketServiceProvider).events.listen((evt) {
      if (evt.name == 'inventory:changed' && mounted) {
        _loadStock(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _socketSub?.cancel();
    super.dispose();
  }

  Future<void> _initAndLoad() async {
    final session = ref.read(sessionProvider);
    final defaultBranchId = session.branch?['id'] as String?;
    _selectedBranchId = defaultBranchId;

    if (session.role == 'ADMIN') {
      try {
        final res = await ref.read(apiClientProvider).get('/reports/branches');
        final list = (res['branches'] as List<dynamic>?) ?? [];
        if (mounted) {
          setState(() {
            _branches = list;
            if (_selectedBranchId == null && list.isNotEmpty) {
              _selectedBranchId = list.first['id'] as String?;
            }
          });
        }
      } catch (_) {}
    }

    await _loadStock();
  }

  Map<String, dynamic> get _branchQuery {
    final q = <String, dynamic>{};
    if (_selectedBranchId != null && _selectedBranchId!.isNotEmpty) {
      q['branchId'] = _selectedBranchId;
    }
    return q;
  }

  Future<void> _loadStock({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final api = ref.read(apiClientProvider);
      final movQuery = <String, dynamic>{
        ..._branchQuery,
        'stockType': _activeTab,
        'limit': 50,
      };
      if (_movementFilter != 'ALL') {
        movQuery['movementType'] = _movementFilter;
      }

      final results = await Future.wait([
        api.get('/stock/raw', query: _branchQuery),
        api.get('/stock/cooked', query: _branchQuery),
        api.get('/stock/bottle', query: _branchQuery),
        api.get('/stock/movements', query: movQuery),
        api.get('/stock/menu-options', query: _branchQuery),
      ]);

      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _selectedBranchId ??= results[0]['branchId'] as String?;
        _rawItems = (results[0]['items'] as List<dynamic>?) ?? [];
        _cookedItems = (results[1]['items'] as List<dynamic>?) ?? [];
        _bottleItems = (results[2]['items'] as List<dynamic>?) ?? [];
        final allMovs = (results[3]['movements'] as List<dynamic>?) ?? [];
        _recentDeductions = allMovs
            .where((m) =>
                m is Map &&
                (m['movement_type'] == 'SALE_DEDUCTION' || m['movement_type'] == 'REDUCE'))
            .take(10)
            .toList();
        _menuDishes = (results[4]['dishes'] as List<dynamic>?) ?? [];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _loadMovementsOnly() async {
    try {
      final api = ref.read(apiClientProvider);
      final movQuery = <String, dynamic>{
        ..._branchQuery,
        'stockType': _activeTab,
        'limit': 50,
      };
      if (_movementFilter != 'ALL') {
        movQuery['movementType'] = _movementFilter;
      }
      final res = await api.get('/stock/movements', query: movQuery);
      if (mounted) {
        final allMovs = (res['movements'] as List<dynamic>?) ?? [];
        setState(() {
          _recentDeductions = allMovs
              .where((m) =>
                  m is Map &&
                  (m['movement_type'] == 'SALE_DEDUCTION' || m['movement_type'] == 'REDUCE'))
              .take(10)
              .toList();
        });
      }
    } catch (_) {}
  }

  Future<void> _openCreateOrEditRawDialog({Map<String, dynamic>? existing}) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: (existing?['name'] as String?) ?? '');
    final unitCtrl = TextEditingController(text: (existing?['unit'] as String?) ?? 'kg');
    final qtyCtrl = TextEditingController(text: isEdit ? '' : '0');
    final notesCtrl = TextEditingController(text: (existing?['notes'] as String?) ?? '');
    final commonUnits = const ['kg', 'g', 'litres', 'ml', 'pcs', 'packets', 'bottles'];

    String? localError;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text(isEdit ? 'Edit Raw Stock Item' : 'Add Raw Stock Item'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Item Name *',
                    hintText: 'e.g. Chicken, Rice, Oil, Onion, Flour',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: unitCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Unit *',
                    hintText: 'e.g. kg, litres, pcs',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: commonUnits
                      .map(
                        (u) => ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 12)),
                          onPressed: () => setModalState(() => unitCtrl.text = u),
                        ),
                      )
                      .toList(),
                ),
                if (!isEdit) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: qtyCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Initial Available Quantity *',
                      hintText: 'e.g. 10',
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: notesCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Notes (optional)',
                    hintText: 'Supplier, storage info, etc.',
                  ),
                ),
                if (localError != null) ...[
                  const SizedBox(height: 10),
                  Text(localError!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final name = nameCtrl.text.trim();
                      final unit = unitCtrl.text.trim();
                      final qty = double.tryParse(qtyCtrl.text.trim());
                      if (name.isEmpty || unit.isEmpty) {
                        setModalState(() => localError = 'Item name and unit are required.');
                        return;
                      }
                      if (!isEdit && (qty == null || qty < 0)) {
                        setModalState(() => localError = 'Enter a valid non-negative initial quantity.');
                        return;
                      }
                      setModalState(() {
                        saving = true;
                        localError = null;
                      });
                      try {
                        final api = ref.read(apiClientProvider);
                        final payload = <String, dynamic>{
                          if (_selectedBranchId != null) 'branchId': _selectedBranchId,
                          'name': name,
                          'unit': unit,
                          'notes': notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                        };
                        if (isEdit) {
                          await api.patch('/stock/raw/${existing['id']}', data: payload);
                        } else {
                          payload['quantity'] = qty ?? 0;
                          await api.post('/stock/raw', data: payload);
                        }
                        await _loadStock(silent: true);
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                        }
                        if (mounted) {
                          showAppToast(context, isEdit ? 'Raw stock item updated' : 'Raw stock item added');
                        }
                      } catch (e) {
                        setModalState(() {
                          saving = false;
                          localError = e.toString();
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : (isEdit ? 'Save Changes' : 'Add Item')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openCreateOrEditCookedDialog({Map<String, dynamic>? existing}) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: (existing?['name'] as String?) ?? '');
    final unitCtrl = TextEditingController(text: (existing?['unit'] as String?) ?? 'portions');
    final qtyCtrl = TextEditingController(text: isEdit ? '' : '0');
    final notesCtrl = TextEditingController(text: (existing?['notes'] as String?) ?? '');
    String? selectedDishId = existing?['dish_id'] as String?;
    String? selectedPortionId = existing?['dish_portion_id'] as String?;
    final commonUnits = const ['portions', 'plates', 'bowls', 'pcs', 'trays'];

    String? localError;
    bool saving = false;

    List<dynamic> portionsForDish(String? dishId) {
      if (dishId == null) return const [];
      for (final d in _menuDishes) {
        if (d['id'] == dishId) {
          return (d['portions'] as List<dynamic>?) ?? const [];
        }
      }
      return const [];
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final availablePortions = portionsForDish(selectedDishId);
          return AlertDialog(
            title: Text(isEdit ? 'Edit Cooked Stock Item' : 'Add Cooked Stock Item'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String?>(
                      initialValue: _menuDishes.any((d) => d['id'] == selectedDishId) ? selectedDishId : null,
                      decoration: const InputDecoration(
                        labelText: 'Map to Menu Item (for auto-deduction)',
                        helperText: 'Unmapped items will not be deducted on sales.',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('— Not mapped —'),
                        ),
                        ..._menuDishes.map(
                          (d) => DropdownMenuItem<String?>(
                            value: d['id'] as String,
                            child: Text('${d['name']} (${d['category_name']})'),
                          ),
                        ),
                      ],
                      onChanged: (v) {
                        setModalState(() {
                          selectedDishId = v;
                          selectedPortionId = null;
                          if (!isEdit && nameCtrl.text.trim().isEmpty && v != null) {
                            final dish = _menuDishes.firstWhere(
                              (d) => d['id'] == v,
                              orElse: () => null,
                            );
                            if (dish != null) {
                              nameCtrl.text = dish['name'] as String;
                            }
                          }
                        });
                      },
                    ),
                    if (selectedDishId != null && availablePortions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        initialValue: availablePortions.any((p) => p['id'] == selectedPortionId)
                            ? selectedPortionId
                            : null,
                        decoration: const InputDecoration(
                          labelText: 'Specific Portion (optional)',
                          helperText: 'Leave as "All portions" to deduct for any portion of this dish.',
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('All portions of this dish'),
                          ),
                          ...availablePortions.map(
                            (p) => DropdownMenuItem<String?>(
                              value: p['id'] as String,
                              child: Text('${p['name']} (${formatPaise(p['price'])})'),
                            ),
                          ),
                        ],
                        onChanged: (v) => setModalState(() => selectedPortionId = v),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Stock Item Name *',
                        hintText: 'e.g. Chicken Biryani, Chicken 65',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: unitCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Unit *',
                        hintText: 'e.g. portions, plates, pcs',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: commonUnits
                          .map(
                            (u) => ActionChip(
                              label: Text(u, style: const TextStyle(fontSize: 12)),
                              onPressed: () => setModalState(() => unitCtrl.text = u),
                            ),
                          )
                          .toList(),
                    ),
                    if (!isEdit) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: qtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Initial Prepared Quantity *',
                          hintText: 'e.g. 20',
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: notesCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Notes (optional)',
                        hintText: 'Batch details, prep time, etc.',
                      ),
                    ),
                    if (localError != null) ...[
                      const SizedBox(height: 10),
                      Text(localError!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final name = nameCtrl.text.trim();
                        final unit = unitCtrl.text.trim();
                        final qty = double.tryParse(qtyCtrl.text.trim());
                        if (name.isEmpty || unit.isEmpty) {
                          setModalState(() => localError = 'Stock item name and unit are required.');
                          return;
                        }
                        if (!isEdit && (qty == null || qty < 0)) {
                          setModalState(() => localError = 'Enter a valid non-negative quantity.');
                          return;
                        }
                        setModalState(() {
                          saving = true;
                          localError = null;
                        });
                        try {
                          final api = ref.read(apiClientProvider);
                          final payload = <String, dynamic>{
                            if (_selectedBranchId != null) 'branchId': _selectedBranchId,
                            'name': name,
                            'unit': unit,
                            'dishId': selectedDishId,
                            'dishPortionId': selectedPortionId,
                            'notes': notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                          };
                          if (isEdit) {
                            await api.patch('/stock/cooked/${existing['id']}', data: payload);
                          } else {
                            payload['quantity'] = qty ?? 0;
                            await api.post('/stock/cooked', data: payload);
                          }
                          await _loadStock(silent: true);
                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                          if (mounted) {
                            showAppToast(
                              context,
                              isEdit ? 'Cooked stock item updated' : 'Cooked stock item added',
                            );
                          }
                        } catch (e) {
                          setModalState(() {
                            saving = false;
                            localError = e.toString();
                          });
                        }
                      },
                child: Text(saving ? 'Saving...' : (isEdit ? 'Save Changes' : 'Add Item')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openCreateOrEditBottleDialog({Map<String, dynamic>? existing}) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: (existing?['name'] as String?) ?? '');
    String trackingMode = (existing?['tracking_mode'] as String?) ?? 'ML'; // UNIT | ML
    final sizeCtrl = TextEditingController(
      text: existing?['bottle_size_ml'] != null ? '${existing!['bottle_size_ml']}' : '750',
    );
    final unitCtrl = TextEditingController(
      text: (existing?['unit'] as String?) ?? (trackingMode == 'ML' ? 'ml' : 'bottles'),
    );
    final qtyCtrl = TextEditingController(text: isEdit ? '' : '0');
    final thresholdCtrl = TextEditingController(
      text: existing?['low_stock_threshold'] != null ? _formatQty(existing!['low_stock_threshold'] as num?) : '',
    );
    final notesCtrl = TextEditingController(text: (existing?['notes'] as String?) ?? '');
    String? selectedDishId = existing?['dish_id'] as String?;
    String? selectedPortionId = existing?['dish_portion_id'] as String?;
    String inputUnit = trackingMode == 'ML' ? 'BOTTLES' : 'DEFAULT';
    final commonUnits = const ['bottles', 'cans', 'ml', 'pcs', 'pegs', 'glasses'];

    String? localError;
    bool saving = false;

    List<dynamic> portionsForDish(String? dishId) {
      if (dishId == null) return const [];
      for (final d in _menuDishes) {
        if (d['id'] == dishId) {
          return (d['portions'] as List<dynamic>?) ?? const [];
        }
      }
      return const [];
    }

    final sortedMenuDishes = [..._menuDishes]..sort((a, b) {
        final aBottle = (a['item_type'] as String?) == 'BOTTLE' ? 0 : 1;
        final bBottle = (b['item_type'] as String?) == 'BOTTLE' ? 0 : 1;
        return aBottle.compareTo(bBottle);
      });

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final availablePortions = portionsForDish(selectedDishId);
          final sizeMl = int.tryParse(sizeCtrl.text.trim());
          final enteredQty = double.tryParse(qtyCtrl.text.trim());
          final showBottlePreview = !isEdit &&
              trackingMode == 'ML' &&
              inputUnit == 'BOTTLES' &&
              sizeMl != null &&
              sizeMl > 0 &&
              enteredQty != null &&
              enteredQty >= 0;

          return AlertDialog(
            title: Text(isEdit ? 'Edit Bottle Stock Item' : 'Add Bottle Stock Item'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String?>(
                      initialValue: sortedMenuDishes.any((d) => d['id'] == selectedDishId) ? selectedDishId : null,
                      decoration: const InputDecoration(
                        labelText: 'Map to Menu Item (for auto-deduction)',
                        helperText: 'Unmapped bottles can still be adjusted manually.',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('— Not mapped —'),
                        ),
                        ...sortedMenuDishes.map(
                          (d) => DropdownMenuItem<String?>(
                            value: d['id'] as String,
                            child: Text(
                              '${(d['item_type'] as String?) == 'BOTTLE' ? '[Bottle] ' : ''}${d['name']} (${d['category_name']})',
                            ),
                          ),
                        ),
                      ],
                      onChanged: (v) {
                        setModalState(() {
                          selectedDishId = v;
                          selectedPortionId = null;
                          if (!isEdit && v != null) {
                            final dish = sortedMenuDishes.firstWhere((d) => d['id'] == v, orElse: () => null);
                            if (dish != null) {
                              if (nameCtrl.text.trim().isEmpty) {
                                nameCtrl.text = dish['name'] as String;
                              }
                              if (dish['bottle_size_ml'] != null) {
                                sizeCtrl.text = '${dish['bottle_size_ml']}';
                              }
                            }
                          }
                        });
                      },
                    ),
                    if (selectedDishId != null && availablePortions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        initialValue: availablePortions.any((p) => p['id'] == selectedPortionId)
                            ? selectedPortionId
                            : null,
                        decoration: const InputDecoration(
                          labelText: 'Specific Portion (optional)',
                          helperText: 'Leave as "All portions" to deduct pegs & full bottles from the same bottle stock.',
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('All portions of this bottle'),
                          ),
                          ...availablePortions.map(
                            (p) => DropdownMenuItem<String?>(
                              value: p['id'] as String,
                              child: Text(
                                '${p['name']}${p['serve_ml'] != null ? ' · ${p['serve_ml']}ml' : ''} (${formatPaise(p['price'])})',
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) => setModalState(() => selectedPortionId = v),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Bottle Stock Name *',
                        hintText: 'e.g. Old Monk Rum 750ml, Kingfisher Ultra',
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(
                            value: 'ML',
                            icon: Icon(Icons.water_drop_outlined, size: 16),
                            label: Text('By ML (pegs & bottles)'),
                          ),
                          ButtonSegment(
                            value: 'UNIT',
                            icon: Icon(Icons.local_bar_outlined, size: 16),
                            label: Text('By Bottle / Unit'),
                          ),
                        ],
                        selected: {trackingMode},
                        onSelectionChanged: (s) => setModalState(() {
                          trackingMode = s.first;
                          if (trackingMode == 'ML') {
                            unitCtrl.text = 'ml';
                            inputUnit = 'BOTTLES';
                          } else {
                            if (unitCtrl.text.trim() == 'ml') unitCtrl.text = 'bottles';
                            inputUnit = 'DEFAULT';
                          }
                        }),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: sizeCtrl,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setModalState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Bottle Size (ml)',
                              hintText: 'e.g. 750',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: unitCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Unit *',
                              hintText: 'ml, bottles, cans',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sz in const ['330', '500', '650', '750', '1000'])
                          ActionChip(
                            label: Text('${sz}ml', style: const TextStyle(fontSize: 11.5)),
                            onPressed: () => setModalState(() => sizeCtrl.text = sz),
                          ),
                        for (final u in commonUnits)
                          ActionChip(
                            label: Text(u, style: const TextStyle(fontSize: 11.5)),
                            onPressed: () => setModalState(() => unitCtrl.text = u),
                          ),
                      ],
                    ),
                    if (!isEdit) ...[
                      const SizedBox(height: 12),
                      if (trackingMode == 'ML' && sizeMl != null && sizeMl > 0) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(value: 'BOTTLES', label: Text('Enter in Bottles')),
                              ButtonSegment(value: 'DEFAULT', label: Text('Enter in ml')),
                            ],
                            selected: {inputUnit},
                            onSelectionChanged: (s) => setModalState(() => inputUnit = s.first),
                          ),
                        ),
                      ],
                      TextField(
                        controller: qtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        onChanged: (_) => setModalState(() {}),
                        decoration: InputDecoration(
                          labelText: trackingMode == 'ML' && inputUnit == 'BOTTLES'
                              ? 'Initial Bottle Count *'
                              : 'Initial Available Quantity (${unitCtrl.text.trim().isEmpty ? (trackingMode == 'ML' ? 'ml' : 'bottles') : unitCtrl.text.trim()}) *',
                          hintText: trackingMode == 'ML' && inputUnit == 'BOTTLES' ? 'e.g. 12' : 'e.g. 750',
                        ),
                      ),
                      if (showBottlePreview)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Stored as: ${_formatQty(enteredQty * sizeMl)} ml (${_formatQty(enteredQty)} × ${sizeMl}ml)',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.goldHover),
                          ),
                        ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: thresholdCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Low Stock Alert Threshold (${unitCtrl.text.trim().isEmpty ? (trackingMode == 'ML' ? 'ml' : 'bottles') : unitCtrl.text.trim()})',
                        hintText: trackingMode == 'ML' ? 'e.g. 1500 (2 bottles)' : 'e.g. 2',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: notesCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Notes (optional)',
                        hintText: 'Brand, rack/bar location, supplier, etc.',
                      ),
                    ),
                    if (localError != null) ...[
                      const SizedBox(height: 10),
                      Text(localError!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final name = nameCtrl.text.trim();
                        final unit = unitCtrl.text.trim();
                        final qty = double.tryParse(qtyCtrl.text.trim());
                        final bottleSizeMl = sizeCtrl.text.trim().isEmpty ? null : int.tryParse(sizeCtrl.text.trim());
                        final lowThreshold = thresholdCtrl.text.trim().isEmpty ? null : double.tryParse(thresholdCtrl.text.trim());
                        if (name.isEmpty || unit.isEmpty) {
                          setModalState(() => localError = 'Bottle name and unit are required.');
                          return;
                        }
                        if (!isEdit && (qty == null || qty < 0)) {
                          setModalState(() => localError = 'Enter a valid non-negative quantity.');
                          return;
                        }
                        if (trackingMode == 'ML' && !isEdit && inputUnit == 'BOTTLES' && (bottleSizeMl == null || bottleSizeMl <= 0)) {
                          setModalState(() => localError = 'Enter a valid bottle size (ml) when adding in bottles.');
                          return;
                        }
                        setModalState(() {
                          saving = true;
                          localError = null;
                        });
                        try {
                          final api = ref.read(apiClientProvider);
                          final payload = <String, dynamic>{
                            if (_selectedBranchId != null) 'branchId': _selectedBranchId,
                            'name': name,
                            'trackingMode': trackingMode,
                            'bottleSizeMl': bottleSizeMl,
                            'unit': unit,
                            'lowStockThreshold': lowThreshold,
                            'dishId': selectedDishId,
                            'dishPortionId': selectedPortionId,
                            'notes': notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                          };
                          if (isEdit) {
                            await api.patch('/stock/bottle/${existing['id']}', data: payload);
                          } else {
                            payload['quantity'] = qty ?? 0;
                            payload['inputUnit'] = trackingMode == 'ML' ? inputUnit : 'DEFAULT';
                            await api.post('/stock/bottle', data: payload);
                          }
                          await _loadStock(silent: true);
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            showAppToast(
                              context,
                              isEdit ? 'Bottle stock item updated' : 'Bottle stock item added',
                            );
                          }
                        } catch (e) {
                          setModalState(() {
                            saving = false;
                            localError = e.toString();
                          });
                        }
                      },
                child: Text(saving ? 'Saving...' : (isEdit ? 'Save Changes' : 'Add Bottle Stock')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openAdjustDialog(String stockType, Map<String, dynamic> item) async {
    final currentQty = ((item['quantity'] as num?) ?? 0).toDouble();
    final unit = (item['unit'] as String?) ?? '';
    final name = (item['name'] as String?) ?? '';
    final isBottleMl = stockType == 'BOTTLE' &&
        (item['tracking_mode'] as String?) == 'ML' &&
        item['bottle_size_ml'] != null &&
        (item['bottle_size_ml'] as int) > 0;
    final bottleSizeMl = isBottleMl ? (item['bottle_size_ml'] as int) : 0;
    final eqBottles = item['equivalent_bottles'] as num?;

    String action = 'ADD'; // ADD | REDUCE | SET
    String inputUnit = isBottleMl ? 'BOTTLES' : 'DEFAULT'; // DEFAULT | BOTTLES
    final qtyCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String? localError;
    bool saving = false;

    double? computeEffectiveEntered() {
      final entered = double.tryParse(qtyCtrl.text.trim());
      if (entered == null) return null;
      if (isBottleMl && inputUnit == 'BOTTLES') {
        return (entered * bottleSizeMl * 1000).round() / 1000;
      }
      return entered;
    }

    double? computePreview() {
      final entered = computeEffectiveEntered();
      if (entered == null) return null;
      if (action == 'ADD') return ((currentQty + entered) * 1000).round() / 1000;
      if (action == 'REDUCE') return ((currentQty - entered) * 1000).round() / 1000;
      return (entered * 1000).round() / 1000;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final preview = computePreview();
          final isNegative = preview != null && preview < 0;
          final effectiveEntered = computeEffectiveEntered();
          final displayInputLabel = isBottleMl && inputUnit == 'BOTTLES' ? 'bottles (${bottleSizeMl}ml each)' : unit;

          return AlertDialog(
            title: Text('Update Stock — $name'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Current Available',
                          style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
                        ),
                        Text(
                          isBottleMl && eqBottles != null
                              ? '${_formatQty(currentQty)} $unit (${_formatQty(eqBottles)} btl)'
                              : '${_formatQty(currentQty)} $unit',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<String>(
                      segments: [
                        ButtonSegment(
                          value: 'ADD',
                          icon: const Icon(Icons.add, size: 16),
                          label: Text(
                            stockType == 'COOKED'
                                ? 'Add Prepared'
                                : (stockType == 'BOTTLE' ? 'Restock' : 'Increase'),
                          ),
                        ),
                        const ButtonSegment(
                          value: 'REDUCE',
                          icon: Icon(Icons.remove, size: 16),
                          label: Text('Decrease'),
                        ),
                        const ButtonSegment(
                          value: 'SET',
                          icon: Icon(Icons.edit_outlined, size: 16),
                          label: Text('Set Exact'),
                        ),
                      ],
                      selected: {action},
                      onSelectionChanged: (s) => setModalState(() {
                        action = s.first;
                        localError = null;
                      }),
                    ),
                  ),
                  if (isBottleMl) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: [
                          ButtonSegment(value: 'BOTTLES', label: Text('By Bottles (${bottleSizeMl}ml)')),
                          ButtonSegment(value: 'DEFAULT', label: Text('By $unit')),
                        ],
                        selected: {inputUnit},
                        onSelectionChanged: (s) => setModalState(() {
                          inputUnit = s.first;
                          localError = null;
                        }),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextField(
                    controller: qtyCtrl,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setModalState(() => localError = null),
                    decoration: InputDecoration(
                      labelText: action == 'SET'
                          ? 'New Available Quantity ($displayInputLabel) *'
                          : 'Quantity ($displayInputLabel) *',
                      hintText: isBottleMl && inputUnit == 'BOTTLES' ? 'e.g. 3' : 'e.g. 5',
                    ),
                  ),
                  if (preview != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: isNegative ? const Color(0xFFFEE2E2) : AppColors.goldSoft,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isNegative ? AppColors.danger.withValues(alpha: 0.4) : AppColors.gold.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isNegative ? Icons.warning_amber_rounded : Icons.calculate_outlined,
                            size: 16,
                            color: isNegative ? AppColors.danger : AppColors.goldHover,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isNegative
                                  ? 'Insufficient stock! Quantity cannot go below 0 (${_formatQty(preview)} $unit).'
                                  : (isBottleMl
                                      ? 'New Available: ${_formatQty(preview)} $unit (${_formatQty(preview / bottleSizeMl)} btl)${inputUnit == 'BOTTLES' && effectiveEntered != null ? ' · Δ ${_formatQty(effectiveEntered)} ml' : ''}'
                                      : 'New Available: ${_formatQty(preview)} $unit'),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: isNegative ? AppColors.danger : AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    decoration: InputDecoration(
                      labelText: 'Reason / Note (optional)',
                      hintText: action == 'ADD'
                          ? (stockType == 'COOKED'
                              ? 'e.g. Lunch batch prepared'
                              : (stockType == 'BOTTLE' ? 'e.g. Distributor delivery' : 'e.g. Supplier delivery'))
                          : (action == 'REDUCE' ? 'e.g. Breakage / spoilage / wastage' : 'e.g. Physical stock count'),
                    ),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 10),
                    Text(localError!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: saving || isNegative
                    ? null
                    : () async {
                        final entered = double.tryParse(qtyCtrl.text.trim());
                        if (entered == null || (action == 'SET' ? entered < 0 : entered <= 0)) {
                          setModalState(() => localError = action == 'SET'
                              ? 'Enter a valid non-negative quantity.'
                              : 'Enter a quantity greater than 0.');
                          return;
                        }
                        setModalState(() {
                          saving = true;
                          localError = null;
                        });
                        try {
                          final endpoint = stockType == 'RAW'
                              ? '/stock/raw/${item['id']}/adjust'
                              : (stockType == 'COOKED'
                                  ? '/stock/cooked/${item['id']}/adjust'
                                  : '/stock/bottle/${item['id']}/adjust');
                          await ref.read(apiClientProvider).post(endpoint, data: {
                            if (_selectedBranchId != null) 'branchId': _selectedBranchId,
                            'action': action,
                            'quantity': entered,
                            if (stockType == 'BOTTLE') 'inputUnit': isBottleMl ? inputUnit : 'DEFAULT',
                            'reason': reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim(),
                          });
                          await _loadStock(silent: true);
                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                          if (mounted) {
                            showAppToast(context, 'Stock updated for $name');
                          }
                        } catch (e) {
                          setModalState(() {
                            saving = false;
                            localError = e.toString();
                          });
                        }
                      },
                child: Text(saving ? 'Updating...' : 'Save Stock Update'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _deleteItem(String stockType, Map<String, dynamic> item) async {
    final name = item['name'] as String;
    final label = stockType == 'RAW' ? 'raw' : (stockType == 'COOKED' ? 'cooked' : 'bottle');
    final confirmed = await confirmDestructiveDialog(
      context,
      title: 'Remove "$name"?',
      message: 'This removes "$name" from active $label stock. Past movement history will be preserved.',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;

    try {
      final query = _selectedBranchId != null ? '?branchId=$_selectedBranchId' : '';
      final endpoint = stockType == 'RAW'
          ? '/stock/raw/${item['id']}$query'
          : (stockType == 'COOKED'
              ? '/stock/cooked/${item['id']}$query'
              : '/stock/bottle/${item['id']}$query');
      await ref.read(apiClientProvider).delete(endpoint);
      await _loadStock(silent: true);
      if (mounted) showAppToast(context, '$name removed');
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  Future<void> _openHistoryDialog({String? itemId, String? itemName}) async {
    final api = ref.read(apiClientProvider);
    final query = <String, dynamic>{
      ..._branchQuery,
      'limit': 200,
      if (itemId != null) 'itemId': itemId else 'stockType': _activeTab,
    };

    List<dynamic> rows = [];
    String? loadErr;
    try {
      final res = await api.get('/stock/movements', query: query);
      rows = (res['movements'] as List<dynamic>?) ?? [];
    } catch (e) {
      loadErr = e.toString();
    }
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          itemName != null
              ? 'Stock History — $itemName'
              : '${_activeTab == 'RAW' ? 'Raw' : (_activeTab == 'COOKED' ? 'Cooked' : 'Bottle')} Stock Movement History',
        ),
        content: SizedBox(
          width: 820,
          height: 440,
          child: loadErr != null
              ? Center(child: Text(loadErr, style: const TextStyle(color: AppColors.danger)))
              : rows.isEmpty
                  ? const EmptyStateView(
                      icon: Icons.history,
                      title: 'No stock movements recorded yet',
                      subtitle: 'Additions, reductions, adjustments, and sale deductions will appear here.',
                    )
                  : SingleChildScrollView(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _buildMovementsTable(rows),
                      ),
                    ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _buildMovementsTable(List<dynamic> rows) {
    return DataTable(
      columnSpacing: 20,
      columns: const [
        DataColumn(label: Text('Date / Time')),
        DataColumn(label: Text('Item')),
        DataColumn(label: Text('Type')),
        DataColumn(label: Text('Change'), numeric: true),
        DataColumn(label: Text('Before → After')),
        DataColumn(label: Text('User / Order')),
        DataColumn(label: Text('Notes')),
      ],
      rows: rows.map((m) {
        final type = (m['movement_type'] as String?) ?? '';
        final reason = m['reason'] as String?;
        final delta = ((m['delta'] as num?) ?? 0).toDouble();
        final unit = (m['unit'] as String?) ?? '';
        final (fg, bg) = _movementColors(type, reason);
        final deltaStr = '${delta > 0 ? '+' : ''}${_formatQty(delta)} $unit';
        final orderNo = m['order_number'] as String?;
        final userName = (m['performed_by_name'] as String?) ?? 'System';
        return DataRow(cells: [
          DataCell(Text(formatIstDateTime(m['created_at'] as String?), style: const TextStyle(fontSize: 12.5))),
          DataCell(Text((m['item_name'] as String?) ?? '', style: const TextStyle(fontWeight: FontWeight.w600))),
          DataCell(StatusPill(label: _movementLabel(type), fg: fg, bg: bg, dot: false)),
          DataCell(
            Text(
              deltaStr,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: delta > 0 ? AppColors.billingFg : (delta < 0 ? AppColors.danger : AppColors.textSecondary),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          DataCell(
            Text(
              '${_formatQty(m['previous_quantity'] as num?)} → ${_formatQty(m['new_quantity'] as num?)} $unit',
              style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()], fontSize: 12.5),
            ),
          ),
          DataCell(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(userName, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500)),
                if (orderNo != null && orderNo.isNotEmpty)
                  Text(orderNo, style: const TextStyle(fontSize: 11, color: AppColors.reservedFg)),
              ],
            ),
          ),
          DataCell(
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                reason ?? '—',
                overflow: TextOverflow.ellipsis,
                maxLines: 2,
                style: TextStyle(
                  fontSize: 12,
                  color: (reason ?? '').toLowerCase().contains('insufficient stock')
                      ? AppColors.danger
                      : AppColors.textSecondary,
                ),
              ),
            ),
          ),
        ]);
      }).toList(),
    );
  }

  Future<void> _quickEditRawQtyDialog(Map<String, dynamic> item) async {
    final currentQty = ((item['quantity'] as num?) ?? 0).toDouble();
    final qtyCtrl = TextEditingController(text: _formatQty(currentQty));
    final unit = item['unit'] as String;
    String? err;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Change Quantity · ${item['name']}'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Current available stock: ${_formatQty(currentQty)} $unit',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: qtyCtrl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'New Quantity ($unit) *',
                    suffixText: unit,
                  ),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: const TextStyle(color: AppColors.danger, fontSize: 12.5)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final newQty = double.tryParse(qtyCtrl.text.trim());
                      if (newQty == null || newQty < 0) {
                        setS(() => err = 'Enter a valid non-negative number.');
                        return;
                      }
                      setS(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        await ref.read(apiClientProvider).post(
                          '/stock/raw/${item['id']}/adjust',
                          data: {
                            if (_selectedBranchId != null) 'branchId': _selectedBranchId,
                            'action': 'SET',
                            'quantity': newQty,
                            'reason': 'Manual quantity edit from stock table',
                          },
                        );
                        await _loadStock(silent: true);
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          showAppToast(context, '${item['name']} updated to ${_formatQty(newQty)} $unit');
                        }
                      } catch (e) {
                        setS(() {
                          saving = false;
                          err = e.toString();
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save Quantity'),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
  }

  Widget _buildRawTable() {
    if (_rawItems.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: EmptyStateView(
          icon: Icons.egg_alt_outlined,
          title: 'No raw stock items added yet',
          subtitle: 'Track ingredients like Chicken (kg), Rice (kg), Oil (litres), Onion (kg), and Flour (kg). Raw stock changes only through manual updates.',
          action: Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  final ok = await showRawStockExcelImportDialog(
                    context,
                    api: ref.read(apiClientProvider),
                    existingRawItems: _rawItems,
                    branchId: _selectedBranchId,
                  );
                  if (ok && mounted) await _loadStock(silent: true);
                },
                icon: const Icon(Icons.upload_file_rounded, size: 17),
                label: const Text('Import Excel / CSV'),
              ),
              ElevatedButton.icon(
                onPressed: () => _openCreateOrEditRawDialog(),
                icon: const Icon(Icons.add, size: 17),
                label: const Text('Add Raw Stock Item'),
              ),
            ],
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 24,
        columns: const [
          DataColumn(label: Text('Item Name')),
          DataColumn(label: Text('Available Qty'), numeric: true),
          DataColumn(label: Text('Unit')),
          DataColumn(label: Text('Last Updated')),
          DataColumn(label: Text('Actions')),
        ],
        rows: _rawItems.map((raw) {
          final item = raw as Map<String, dynamic>;
          final qty = ((item['quantity'] as num?) ?? 0).toDouble();
          final updatedBy = item['updated_by_name'] as String?;
          final notes = item['notes'] as String?;
          return DataRow(cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(item['name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (notes != null && notes.isNotEmpty)
                    Text(
                      notes,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            DataCell(
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _quickEditRawQtyDialog(item),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _formatQty(qty),
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: qty <= 0 ? AppColors.danger : AppColors.textPrimary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.edit_outlined, size: 14, color: AppColors.textSecondary),
                      if (qty <= 0) ...[
                        const SizedBox(width: 8),
                        const StatusPill(
                          label: 'Empty',
                          fg: AppColors.danger,
                          bg: Color(0xFFFEE2E2),
                          dot: false,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            DataCell(Text(item['unit'] as String)),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(formatIstDateTime(item['updated_at'] as String?), style: const TextStyle(fontSize: 12.5)),
                  if (updatedBy != null && updatedBy.isNotEmpty)
                    Text('by $updatedBy', style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                ],
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _openAdjustDialog('RAW', item),
                    icon: const Icon(Icons.tune, size: 15),
                    label: const Text('Update Stock'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Movement history',
                    icon: const Icon(Icons.history, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openHistoryDialog(
                      itemId: item['id'] as String,
                      itemName: item['name'] as String,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit item',
                    icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openCreateOrEditRawDialog(existing: item),
                  ),
                  IconButton(
                    tooltip: 'Remove item',
                    icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                    onPressed: () => _deleteItem('RAW', item),
                  ),
                ],
              ),
            ),
          ]);
        }).toList(),
      ),
    );
  }

  Widget _buildCookedTable() {
    if (_cookedItems.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: EmptyStateView(
          icon: Icons.rice_bowl_outlined,
          title: 'No cooked stock items added yet',
          subtitle: 'Add prepared items like Chicken Biryani (20 portions) and link them to menu items so completed sales auto-deduct stock.',
          action: ElevatedButton.icon(
            onPressed: () => _openCreateOrEditCookedDialog(),
            icon: const Icon(Icons.add, size: 17),
            label: const Text('Add Cooked Stock Item'),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 22,
        columns: const [
          DataColumn(label: Text('Item Name')),
          DataColumn(label: Text('Menu Mapping')),
          DataColumn(label: Text('Available Qty'), numeric: true),
          DataColumn(label: Text('Unit')),
          DataColumn(label: Text('Last Updated')),
          DataColumn(label: Text('Actions')),
        ],
        rows: _cookedItems.map((raw) {
          final item = raw as Map<String, dynamic>;
          final qty = ((item['quantity'] as num?) ?? 0).toDouble();
          final dishName = item['dish_name'] as String?;
          final portionName = item['portion_name'] as String?;
          final updatedBy = item['updated_by_name'] as String?;
          final notes = item['notes'] as String?;
          return DataRow(cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(item['name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (notes != null && notes.isNotEmpty)
                    Text(
                      notes,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            DataCell(
              dishName != null
                  ? StatusPill(
                      label: portionName != null ? '$dishName ($portionName)' : '$dishName (All portions)',
                      fg: AppColors.reservedFg,
                      bg: AppColors.reservedBg,
                      dot: false,
                    )
                  : const StatusPill(
                      label: 'Not mapped',
                      fg: AppColors.occupiedFg,
                      bg: AppColors.occupiedBg,
                      dot: false,
                    ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _formatQty(qty),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: qty <= 0 ? AppColors.danger : AppColors.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (qty <= 0) ...[
                    const SizedBox(width: 8),
                    const StatusPill(
                      label: 'Out of Stock',
                      fg: AppColors.danger,
                      bg: Color(0xFFFEE2E2),
                      dot: false,
                    ),
                  ],
                ],
              ),
            ),
            DataCell(Text(item['unit'] as String)),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(formatIstDateTime(item['updated_at'] as String?), style: const TextStyle(fontSize: 12.5)),
                  if (updatedBy != null && updatedBy.isNotEmpty)
                    Text('by $updatedBy', style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                ],
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _openAdjustDialog('COOKED', item),
                    icon: const Icon(Icons.tune, size: 15),
                    label: const Text('Update Stock'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Movement history',
                    icon: const Icon(Icons.history, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openHistoryDialog(
                      itemId: item['id'] as String,
                      itemName: item['name'] as String,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit item & mapping',
                    icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openCreateOrEditCookedDialog(existing: item),
                  ),
                  IconButton(
                    tooltip: 'Remove item',
                    icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                    onPressed: () => _deleteItem('COOKED', item),
                  ),
                ],
              ),
            ),
          ]);
        }).toList(),
      ),
    );
  }

  Widget _buildBottleTable() {
    if (_bottleItems.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: EmptyStateView(
          icon: Icons.liquor_outlined,
          title: 'No bottle stock items added yet',
          subtitle: 'Track restobar bottles by whole bottle/can or by ml (for 30ml / 60ml / 180ml pegs & full bottles). Link to menu items for auto-deduction on settled bills.',
          action: ElevatedButton.icon(
            onPressed: () => _openCreateOrEditBottleDialog(),
            icon: const Icon(Icons.add, size: 17),
            label: const Text('Add Bottle Stock Item'),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 20,
        columns: const [
          DataColumn(label: Text('Bottle / Item')),
          DataColumn(label: Text('Menu Mapping')),
          DataColumn(label: Text('Tracking')),
          DataColumn(label: Text('Available Qty'), numeric: true),
          DataColumn(label: Text('Unit')),
          DataColumn(label: Text('Last Updated')),
          DataColumn(label: Text('Actions')),
        ],
        rows: _bottleItems.map((raw) {
          final item = raw as Map<String, dynamic>;
          final qty = ((item['quantity'] as num?) ?? 0).toDouble();
          final trackingMode = (item['tracking_mode'] as String?) ?? 'UNIT';
          final bottleSizeMl = item['bottle_size_ml'] as int?;
          final eqBottles = item['equivalent_bottles'] as num?;
          final isOut = item['is_out_of_stock'] == true || qty <= 0;
          final isLow = item['is_low_stock'] == true;
          final dishName = item['dish_name'] as String?;
          final portionName = item['portion_name'] as String?;
          final updatedBy = item['updated_by_name'] as String?;
          final notes = item['notes'] as String?;

          return DataRow(cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.liquor, size: 15, color: AppColors.goldHover),
                      const SizedBox(width: 6),
                      Text(item['name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                  if (notes != null && notes.isNotEmpty)
                    Text(
                      notes,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            DataCell(
              dishName != null
                  ? StatusPill(
                      label: portionName != null ? '$dishName ($portionName)' : '$dishName (All portions)',
                      fg: AppColors.reservedFg,
                      bg: AppColors.reservedBg,
                      dot: false,
                    )
                  : const StatusPill(
                      label: 'Not mapped',
                      fg: AppColors.occupiedFg,
                      bg: AppColors.occupiedBg,
                      dot: false,
                    ),
            ),
            DataCell(
              StatusPill(
                label: trackingMode == 'ML'
                    ? (bottleSizeMl != null ? 'ML · ${bottleSizeMl}ml btl' : 'ML')
                    : (bottleSizeMl != null ? 'UNIT · ${bottleSizeMl}ml' : 'UNIT'),
                fg: AppColors.goldHover,
                bg: AppColors.goldSoft,
                dot: false,
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _formatQty(qty),
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: isOut ? AppColors.danger : (isLow ? AppColors.occupiedFg : AppColors.textPrimary),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (trackingMode == 'ML' && eqBottles != null)
                        Text(
                          '${_formatQty(eqBottles)} btl',
                          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
                        ),
                    ],
                  ),
                  if (isOut) ...[
                    const SizedBox(width: 8),
                    const StatusPill(
                      label: 'Out of Stock',
                      fg: AppColors.danger,
                      bg: Color(0xFFFEE2E2),
                      dot: false,
                    ),
                  ] else if (isLow) ...[
                    const SizedBox(width: 8),
                    const StatusPill(
                      label: 'Low',
                      fg: AppColors.occupiedFg,
                      bg: AppColors.occupiedBg,
                      dot: false,
                    ),
                  ],
                ],
              ),
            ),
            DataCell(Text(item['unit'] as String)),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(formatIstDateTime(item['updated_at'] as String?), style: const TextStyle(fontSize: 12.5)),
                  if (updatedBy != null && updatedBy.isNotEmpty)
                    Text('by $updatedBy', style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                ],
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _openAdjustDialog('BOTTLE', item),
                    icon: const Icon(Icons.tune, size: 15),
                    label: const Text('Update Stock'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Movement history',
                    icon: const Icon(Icons.history, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openHistoryDialog(
                      itemId: item['id'] as String,
                      itemName: item['name'] as String,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit bottle & mapping',
                    icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openCreateOrEditBottleDialog(existing: item),
                  ),
                  IconButton(
                    tooltip: 'Remove bottle stock',
                    icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                    onPressed: () => _deleteItem('BOTTLE', item),
                  ),
                ],
              ),
            ),
          ]);
        }).toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final showBranchPicker = session.role == 'ADMIN' && _branches.length > 1;

    final rawEmpty = _rawItems.where((i) => (((i as Map)['quantity'] as num?) ?? 0) <= 0).length;
    final cookedEmpty = _cookedItems.where((i) => (((i as Map)['quantity'] as num?) ?? 0) <= 0).length;
    final bottleEmpty = _bottleItems.where((i) => (((i as Map)['quantity'] as num?) ?? 0) <= 0).length;
    final totalEmpty = rawEmpty + cookedEmpty + bottleEmpty;
    final foodMenuCount = _menuDishes.where((d) => (d as Map)['item_type'] != 'BOTTLE').length;
    final bottleMenuCount = _menuDishes.where((d) => (d as Map)['item_type'] == 'BOTTLE').length;

    final unlinkedCooked = _cookedItems.where((i) => (i as Map)['dish_id'] == null).toList();
    final unlinkedBottles = _bottleItems.where((i) => (i as Map)['dish_id'] == null).toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Clean Top Header + Minimal Controls
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.goldSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.inventory_2_outlined, size: 20, color: AppColors.goldHover),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Stock',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Raw: ${_rawItems.length}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
                        const Text('·', style: TextStyle(color: AppColors.textSecondary)),
                        Text('Food: $foodMenuCount', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
                        const Text('·', style: TextStyle(color: AppColors.textSecondary)),
                        Text('Bottles: $bottleMenuCount', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
                        if (totalEmpty > 0) ...[
                          const SizedBox(width: 4),
                          StatusPill(
                            label: '$totalEmpty Empty',
                            fg: AppColors.danger,
                            bg: const Color(0xFFFEE2E2),
                            dot: false,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
                const Spacer(),
                if (showBranchPicker) ...[
                  DropdownButton<String>(
                    value: _branches.any((b) => b['id'] == _selectedBranchId) ? _selectedBranchId : null,
                    hint: const Text('Branch'),
                    items: _branches
                        .map(
                          (b) => DropdownMenuItem<String>(
                            value: b['id'] as String,
                            child: Text('${b['name']}'),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      setState(() => _selectedBranchId = v);
                      _loadStock();
                    },
                  ),
                  const SizedBox(width: 10),
                ],
                OutlinedButton.icon(
                  onPressed: () => _openHistoryDialog(),
                  icon: const Icon(Icons.history_rounded, size: 17),
                  label: const Text('History'),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Refresh stock',
                  onPressed: () => _loadStock(),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // 2. Clean 3-Tab Switcher
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: 'RAW',
                      icon: const Icon(Icons.egg_alt_outlined, size: 16),
                      label: Text('Raw Stock (${_rawItems.length})'),
                    ),
                    ButtonSegment(
                      value: 'COOKED',
                      icon: const Icon(Icons.rice_bowl_outlined, size: 16),
                      label: Text('Cooked Stock (${foodMenuCount + unlinkedCooked.length})'),
                    ),
                    ButtonSegment(
                      value: 'BOTTLE',
                      icon: const Icon(Icons.liquor_outlined, size: 16),
                      label: Text('Bottle Stock (${bottleMenuCount + unlinkedBottles.length})'),
                    ),
                  ],
                  selected: {_activeTab},
                  onSelectionChanged: (s) {
                    setState(() {
                      _activeTab = s.first;
                      _movementFilter = 'ALL';
                    });
                    _loadMovementsOnly();
                  },
                ),
                // Per-tab primary actions (clean, uncrowded)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_activeTab == 'RAW') ...[
                      OutlinedButton.icon(
                        onPressed: () async {
                          final ok = await showRawStockExcelImportDialog(
                            context,
                            api: ref.read(apiClientProvider),
                            existingRawItems: _rawItems,
                            branchId: _selectedBranchId,
                          );
                          if (ok && mounted) await _loadStock(silent: true);
                        },
                        icon: const Icon(Icons.upload_file_rounded, size: 16),
                        label: const Text('Import Excel'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _rawItems.isEmpty
                            ? null
                            : () async {
                                final ok = await showSalesBasedRawDeductionDialog(
                                  context,
                                  api: ref.read(apiClientProvider),
                                  rawItems: _rawItems,
                                  menuDishes: _menuDishes,
                                  branchId: _selectedBranchId,
                                );
                                if (ok && mounted) await _loadStock(silent: true);
                              },
                        icon: const Icon(Icons.trending_down_rounded, size: 16),
                        label: const Text('Deduct from Sales'),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => _openCreateOrEditRawDialog(),
                        icon: const Icon(Icons.add, size: 17),
                        label: const Text('Add Raw Item'),
                      ),
                    ] else if (_activeTab == 'COOKED') ...[
                      OutlinedButton.icon(
                        onPressed: () => _openCreateOrEditCookedDialog(),
                        icon: const Icon(Icons.add, size: 17),
                        label: const Text('Custom Cooked Item'),
                      ),
                    ] else ...[
                      OutlinedButton.icon(
                        onPressed: () async {
                          final ok = await showBottleStockExcelImportDialog(
                            context,
                            api: ref.read(apiClientProvider),
                            existingBottleItems: _bottleItems,
                            branchId: _selectedBranchId,
                          );
                          if (ok && mounted) await _loadStock(silent: true);
                        },
                        icon: const Icon(Icons.upload_file_rounded, size: 16),
                        label: const Text('Import Excel'),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => _openCreateOrEditBottleDialog(),
                        icon: const Icon(Icons.add, size: 17),
                        label: const Text('Add Bottle'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _activeTab == 'RAW'
                  ? 'Raw ingredients are updated manually — click any quantity to edit, import from Excel, or deduct using today\'s sales.'
                  : (_activeTab == 'COOKED'
                      ? 'All food dishes from your Menu are listed below — type counts to add or set stock. Sales auto-deduct automatically.'
                      : 'All bottles from your Menu are listed below — add stock in Bottles or ml, or import via Excel. Sales auto-deduct pegs & bottles.'),
              style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            const Divider(),
            const SizedBox(height: 14),

            // 3. Single Unified View per Tab (no duplicate stacked tables!)
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: LoadingStateView(message: 'Loading stock...'),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: ErrorStateView(message: _error!, onRetry: _loadStock),
              )
            else if (_activeTab == 'RAW') ...[
              _buildRawTable(),
            ] else if (_activeTab == 'COOKED') ...[
              MenuItemsStockPanel(
                api: ref.read(apiClientProvider),
                menuDishes: _menuDishes,
                cookedItems: _cookedItems,
                bottleItems: _bottleItems,
                branchId: _selectedBranchId,
                onChanged: () => _loadStock(silent: true),
              ),
              if (unlinkedCooked.isNotEmpty) ...[
                const SizedBox(height: 18),
                const Divider(),
                const SizedBox(height: 12),
                const Text(
                  'OTHER CUSTOM COOKED ITEMS',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary, letterSpacing: 0.6),
                ),
                const SizedBox(height: 8),
                _buildCookedTable(),
              ],
            ] else ...[
              MenuBottlesStockPanel(
                api: ref.read(apiClientProvider),
                menuDishes: _menuDishes,
                bottleItems: _bottleItems,
                branchId: _selectedBranchId,
                onChanged: () => _loadStock(silent: true),
              ),
              if (unlinkedBottles.isNotEmpty) ...[
                const SizedBox(height: 18),
                const Divider(),
                const SizedBox(height: 12),
                const Text(
                  'OTHER STANDALONE BOTTLE STOCK',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary, letterSpacing: 0.6),
                ),
                const SizedBox(height: 8),
                _buildBottleTable(),
              ],
            ],
            if (!_loading && _error == null) ...[
              const SizedBox(height: 18),
              const Divider(),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(Icons.trending_down_rounded, size: 17, color: AppColors.reservedFg),
                  const SizedBox(width: 6),
                  Text(
                    'RECENT DEDUCTIONS (${_activeTab == 'RAW' ? 'RAW' : (_activeTab == 'COOKED' ? 'FOOD' : 'BOTTLE')})',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textSecondary,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => _openHistoryDialog(),
                    icon: const Icon(Icons.history_rounded, size: 15),
                    label: const Text('Full History', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_recentDeductions.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    'No deductions recorded yet for this tab.',
                    style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                  ),
                )
              else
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
                      dataRowMinHeight: 46,
                      dataRowMaxHeight: 54,
                      columns: const [
                        DataColumn(label: Text('Item')),
                        DataColumn(label: Text('Type')),
                        DataColumn(label: Text('Deducted'), numeric: true),
                        DataColumn(label: Text('Left After'), numeric: true),
                        DataColumn(label: Text('Reason / Bill')),
                        DataColumn(label: Text('Time')),
                      ],
                      rows: _recentDeductions.map((raw) {
                        final m = raw as Map<String, dynamic>;
                        final type = (m['movement_type'] as String?) ?? '';
                        final delta = ((m['delta'] as num?) ?? 0).toDouble();
                        final newQty = ((m['new_quantity'] as num?) ?? 0).toDouble();
                        final unit = (m['unit'] as String?) ?? '';
                        final reason = (m['reason'] as String?) ?? '';
                        final colors = _movementColors(type, reason);
                        return DataRow(cells: [
                          DataCell(Text((m['item_name'] as String?) ?? '', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
                          DataCell(StatusPill(label: _movementLabel(type), fg: colors.$1, bg: colors.$2, dot: false)),
                          DataCell(Text(
                            '-${_formatQty(delta.abs())} $unit',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              color: AppColors.danger,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          )),
                          DataCell(Text('${_formatQty(newQty)} $unit', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                          DataCell(Text(
                            reason.isEmpty ? '—' : reason,
                            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                            overflow: TextOverflow.ellipsis,
                          )),
                          DataCell(Text(formatIstDateTime(m['created_at'] as String?), style: const TextStyle(fontSize: 12, color: AppColors.textSecondary))),
                        ]);
                      }).toList(),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
