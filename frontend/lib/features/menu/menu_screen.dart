import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

class MenuScreen extends ConsumerStatefulWidget {
  const MenuScreen({super.key});

  @override
  ConsumerState<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends ConsumerState<MenuScreen> {
  bool _loading = true;
  String? _error;
  List<dynamic> _categories = [];
  List<dynamic> _dishes = [];
  List<dynamic> _printers = [];
  String? _selectedCategoryId;
  String _itemTypeFilter = 'FOOD'; // FOOD | BOTTLE (separate categories & dishes)
  String _search = '';
  StreamSubscription<dynamic>? _socketSub;

  List<dynamic> _categoriesForType(String type) {
    return _categories
        .where((c) => ((c['item_type'] as String?) ?? 'FOOD') == type)
        .toList();
  }

  String _formatQty(num? value) {
    final v = (value ?? 0).toDouble();
    final rounded = (v * 1000).round() / 1000;
    if (rounded == rounded.roundToDouble()) return rounded.round().toString();
    return rounded.toString();
  }

  @override
  void initState() {
    super.initState();
    _load();
    _socketSub = ref.read(socketServiceProvider).events.listen((evt) {
      if ((evt.name == 'inventory:changed' || evt.name == 'menu:changed') && mounted) {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _socketSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final results = await Future.wait([
        api.get('/categories'),
        api.get('/dishes'),
        api.get('/printers'),
      ]);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _categories = (results[0]['categories'] as List<dynamic>?) ?? [];
          _dishes = (results[1]['dishes'] as List<dynamic>?) ?? [];
          _printers = (results[2]['printers'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.toString(); });
    }
  }

  Future<void> _openCategoriesDialog({String? initialType}) async {
    final nameCtrl = TextEditingController();
    String manageType = initialType ?? _itemTypeFilter;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final typedCats = _categoriesForType(manageType);
          return AlertDialog(
            title: Text(manageType == 'BOTTLE' ? 'Bottle Categories' : 'Food Categories'),
            content: SizedBox(
              width: 480,
              height: 430,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'FOOD', icon: Icon(Icons.restaurant_menu, size: 15), label: Text('Food Categories')),
                      ButtonSegment(value: 'BOTTLE', icon: Icon(Icons.liquor, size: 15), label: Text('Bottle Categories')),
                    ],
                    selected: {manageType},
                    onSelectionChanged: (s) => setS(() => manageType = s.first),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: nameCtrl,
                          decoration: InputDecoration(
                            labelText: manageType == 'BOTTLE'
                                ? 'New bottle category (e.g. Whisky, Beer)'
                                : 'New food category (e.g. Starters, Biryani)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: () async {
                          if (nameCtrl.text.trim().isEmpty) return;
                          try {
                            await ref.read(apiClientProvider).post('/categories', data: {
                              'name': nameCtrl.text.trim(),
                              'itemType': manageType,
                            });
                            nameCtrl.clear();
                            await _load();
                            setS(() {});
                          } catch (e) {
                            if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                          }
                        },
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: typedCats.isEmpty
                        ? EmptyStateView(
                            icon: manageType == 'BOTTLE' ? Icons.liquor_outlined : Icons.category_outlined,
                            title: manageType == 'BOTTLE' ? 'No bottle categories yet' : 'No food categories yet',
                            subtitle: manageType == 'BOTTLE'
                                ? 'Add bottle categories like Whisky, Vodka, Beer, or Soft Drinks.'
                                : 'Add food categories like Starters, Main Course, or Desserts.',
                          )
                        : ListView.separated(
                            itemCount: typedCats.length,
                            separatorBuilder: (_, __) => const Divider(height: 8),
                            itemBuilder: (_, idx) {
                              final cat = typedCats[idx] as Map<String, dynamic>;
                              return ListTile(
                                dense: true,
                                title: Text(cat['name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text('${cat['dish_count'] ?? 0} ${manageType == 'BOTTLE' ? 'bottles' : 'dishes'}'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (idx > 0)
                                      IconButton(
                                        icon: const Icon(Icons.arrow_upward, size: 17),
                                        onPressed: () async {
                                          final ids = _categories.map((c) => c['id'] as String).toList();
                                          final currentPos = ids.indexOf(cat['id'] as String);
                                          final prevId = typedCats[idx - 1]['id'] as String;
                                          final prevPos = ids.indexOf(prevId);
                                          if (currentPos >= 0 && prevPos >= 0) {
                                            final moved = ids.removeAt(currentPos);
                                            ids.insert(prevPos, moved);
                                            await ref.read(apiClientProvider).patch('/menu/reorder', data: {'type': 'CATEGORY', 'ids': ids});
                                            await _load();
                                            setS(() {});
                                          }
                                        },
                                      ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
                                      onPressed: () async {
                                        try {
                                          await ref.read(apiClientProvider).delete('/categories/${cat['id']}');
                                          await _load();
                                          setS(() {});
                                        } catch (e) {
                                          if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                                        }
                                      },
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
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
          );
        },
      ),
    );
  }

  Future<void> _openDishDialog({Map<String, dynamic>? existing, bool duplicate = false}) async {
    final initialType = (existing?['item_type'] as String?) ?? _itemTypeFilter;
    final matchingInitialCats = _categoriesForType(initialType);
    if (matchingInitialCats.isEmpty) {
      showAppToast(
        context,
        initialType == 'BOTTLE'
            ? 'Create a Bottle category first (e.g. Whisky, Beer)'
            : 'Create a Food category first (e.g. Starters, Main Course)',
        isError: true,
      );
      await _openCategoriesDialog(initialType: initialType);
      return;
    }

    final isEdit = existing != null && !duplicate;
    final nameCtrl = TextEditingController(
      text: existing != null ? (duplicate ? '${existing['name']} (Copy)' : existing['name'] as String) : '',
    );
    final descCtrl = TextEditingController(text: (existing?['description'] as String?) ?? '');
    final taxCtrl = TextEditingController(text: '${existing?['tax_rate'] ?? 5.0}');
    final coreCtrl = TextEditingController(text: existing?['core'] != null ? '${existing!['core']}' : '');
    String itemType = initialType;
    String? kotPrinterId = existing?['kot_printer_id'] as String?;
    String catId = (existing?['category_id'] as String?) != null &&
            matchingInitialCats.any((c) => c['id'] == existing!['category_id'])
        ? existing!['category_id'] as String
        : (matchingInitialCats.first['id'] as String);
    final bottleSizeCtrl = TextEditingController(
      text: existing?['bottle_size_ml'] != null ? '${existing!['bottle_size_ml']}' : '',
    );

    final existingPortions = (existing?['portions'] as List<dynamic>?) ?? [];
    final portionDrafts = existingPortions.isNotEmpty
        ? existingPortions
            .map((p) => {
                  'id': duplicate ? null : p['id'],
                  'nameCtrl': TextEditingController(text: p['name'] as String),
                  'priceCtrl': TextEditingController(text: (((p['price'] as int?) ?? 0) / 100).toStringAsFixed(2)),
                  'serveMlCtrl': TextEditingController(text: p['serve_ml'] != null ? '${p['serve_ml']}' : ''),
                  'isDefault': p['is_default'] == 1,
                })
            .toList()
        : [
            {
              'id': null,
              'nameCtrl': TextEditingController(text: 'Regular'),
              'priceCtrl': TextEditingController(text: '100.00'),
              'serveMlCtrl': TextEditingController(),
              'isDefault': true,
            }
          ];

    final kotPrinters = _printers.where((p) => p['role'] == 'KOT_ONLY' || p['role'] == 'KOT_AND_BILL').toList();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? 'Edit ${itemType == 'BOTTLE' ? 'Bottle' : 'Dish'}' : (duplicate ? 'Duplicate Item' : 'Add Dish')),
          content: SizedBox(
            width: 580,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: nameCtrl,
                          decoration: InputDecoration(labelText: itemType == 'BOTTLE' ? 'Bottle / drink name *' : 'Dish name *'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          value: _categoriesForType(itemType).any((c) => c['id'] == catId)
                              ? catId
                              : (_categoriesForType(itemType).isNotEmpty
                                  ? _categoriesForType(itemType).first['id'] as String
                                  : null),
                          decoration: InputDecoration(
                            labelText: itemType == 'BOTTLE' ? 'Bottle Category *' : 'Food Category *',
                          ),
                          items: _categoriesForType(itemType)
                              .map((c) => DropdownMenuItem<String>(value: c['id'] as String, child: Text(c['name'] as String)))
                              .toList(),
                          onChanged: (v) => setS(() => catId = v ?? catId),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          value: itemType,
                          decoration: const InputDecoration(labelText: 'Item Type'),
                          items: const [
                            DropdownMenuItem<String>(value: 'FOOD', child: Text('Food / Dish')),
                            DropdownMenuItem<String>(value: 'BOTTLE', child: Text('Bottle / Beverage')),
                          ],
                          onChanged: (v) => setS(() {
                            final nextType = v ?? 'FOOD';
                            final nextCats = _categoriesForType(nextType);
                            if (nextCats.isEmpty) {
                              showAppToast(
                                ctx,
                                nextType == 'BOTTLE'
                                    ? 'Create a Bottle category first'
                                    : 'Create a Food category first',
                                isError: true,
                              );
                              return;
                            }
                            itemType = nextType;
                            catId = nextCats.first['id'] as String;
                          }),
                        ),
                      ),
                      if (itemType == 'BOTTLE') ...[
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: bottleSizeCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Bottle size (ml)', hintText: 'e.g. 750'),
                          ),
                        ),
                      ],
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: taxCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'GST %'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: coreCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Core qty (optional)'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String?>(
                          value: kotPrinterId,
                          decoration: const InputDecoration(labelText: 'KOT Printer'),
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('Default / Category route')),
                            ...kotPrinters.map((p) => DropdownMenuItem<String?>(
                                  value: p['id'] as String,
                                  child: Text(p['name'] as String),
                                )),
                          ],
                          onChanged: (v) => setS(() => kotPrinterId = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('PORTIONS & PRICES', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                      TextButton.icon(
                        onPressed: () => setS(() {
                          portionDrafts.add({
                            'id': null,
                            'nameCtrl': TextEditingController(),
                            'priceCtrl': TextEditingController(),
                            'serveMlCtrl': TextEditingController(),
                            'isDefault': false,
                          });
                        }),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add portion'),
                      ),
                    ],
                  ),
                  ...portionDrafts.asMap().entries.map((e) {
                    final idx = e.key;
                    final pd = e.value;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Radio<int>(
                            value: idx,
                            groupValue: portionDrafts.indexWhere((x) => x['isDefault'] == true),
                            onChanged: (v) => setS(() {
                              for (var i = 0; i < portionDrafts.length; i++) {
                                portionDrafts[i]['isDefault'] = i == v;
                              }
                            }),
                          ),
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: pd['nameCtrl'] as TextEditingController,
                              decoration: InputDecoration(
                                labelText: itemType == 'BOTTLE' ? 'Portion (e.g. 60ml Peg)' : 'Portion (e.g. 1 Person)',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: pd['priceCtrl'] as TextEditingController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Price (₹)'),
                            ),
                          ),
                          if (itemType == 'BOTTLE') ...[
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                controller: pd['serveMlCtrl'] as TextEditingController,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Serve ml', hintText: '60'),
                              ),
                            ),
                          ],
                          if (portionDrafts.length > 1)
                            IconButton(
                              icon: const Icon(Icons.delete_outline, color: AppColors.danger, size: 18),
                              onPressed: () => setS(() => portionDrafts.removeAt(idx)),
                            ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) {
                  showAppToast(ctx, 'Dish name is required', isError: true);
                  return;
                }
                final parsedPortions = <Map<String, dynamic>>[];
                for (var i = 0; i < portionDrafts.length; i++) {
                  final pd = portionDrafts[i];
                  final pname = (pd['nameCtrl'] as TextEditingController).text.trim();
                  final pprice = double.tryParse((pd['priceCtrl'] as TextEditingController).text.trim());
                  if (pname.isEmpty || pprice == null || pprice < 0) {
                    showAppToast(ctx, 'Every portion needs a valid name and price', isError: true);
                    return;
                  }
                  final serveMlText = (pd['serveMlCtrl'] as TextEditingController).text.trim();
                  final serveMl = serveMlText.isEmpty ? null : int.tryParse(serveMlText);
                  parsedPortions.add({
                    'id': pd['id'],
                    'name': pname,
                    'price': (pprice * 100).round(),
                    'isDefault': pd['isDefault'] == true,
                    'serveMl': itemType == 'BOTTLE' ? serveMl : null,
                  });
                }

                try {
                  final api = ref.read(apiClientProvider);
                  final coreVal = coreCtrl.text.trim().isEmpty ? null : double.tryParse(coreCtrl.text.trim());
                  final bottleSizeMl = bottleSizeCtrl.text.trim().isEmpty ? null : int.tryParse(bottleSizeCtrl.text.trim());
                  if (isEdit) {
                    await api.patch('/dishes/${existing['id']}', data: {
                      'categoryId': catId,
                      'name': nameCtrl.text.trim(),
                      'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
                      'taxRate': double.tryParse(taxCtrl.text.trim()) ?? 5.0,
                      'core': coreVal,
                      'kotPrinterId': kotPrinterId,
                      'itemType': itemType,
                      'bottleSizeMl': itemType == 'BOTTLE' ? bottleSizeMl : null,
                    });
                    for (final p in parsedPortions) {
                      if (p['id'] != null) {
                        await api.patch('/portions/${p['id']}', data: {
                          'name': p['name'],
                          'price': p['price'],
                          'isDefault': p['isDefault'],
                          'serveMl': p['serveMl'],
                        });
                      } else {
                        await api.post('/dishes/${existing['id']}/portions', data: p);
                      }
                    }
                  } else {
                    await api.post('/dishes', data: {
                      'categoryId': catId,
                      'name': nameCtrl.text.trim(),
                      'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
                      'taxRate': double.tryParse(taxCtrl.text.trim()) ?? 5.0,
                      'core': coreVal,
                      'kotPrinterId': kotPrinterId,
                      'itemType': itemType,
                      'bottleSizeMl': itemType == 'BOTTLE' ? bottleSizeMl : null,
                      'portions': parsedPortions,
                    });
                  }
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: Text(isEdit ? 'Save Changes' : 'Create Dish'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      await _load();
      if (mounted) showAppToast(context, isEdit ? 'Menu item updated' : 'Menu item added');
    }
  }

  Future<void> _openAddBottleDialog() async {
    final bottleCategories = _categoriesForType('BOTTLE');
    if (bottleCategories.isEmpty) {
      showAppToast(context, 'Create a Bottle category first (e.g. Whisky, Beer, Soft Drinks)', isError: true);
      await _openCategoriesDialog(initialType: 'BOTTLE');
      return;
    }

    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final taxCtrl = TextEditingController(text: '5.0');
    final bottleSizeCtrl = TextEditingController(text: '750');
    final openingBottlesCtrl = TextEditingController(text: '10');
    final lowStockCtrl = TextEditingController(text: '2');
    final stockUnitCtrl = TextEditingController(text: 'bottles');

    String catId = (_selectedCategoryId != null && bottleCategories.any((c) => c['id'] == _selectedCategoryId))
        ? _selectedCategoryId!
        : (bottleCategories.first['id'] as String);
    String? kotPrinterId;
    bool trackStock = true;
    String trackingMode = 'ML'; // ML | UNIT
    String? localError;
    bool saving = false;

    final portionDrafts = <Map<String, dynamic>>[
      {
        'nameCtrl': TextEditingController(text: '30ml Peg'),
        'priceCtrl': TextEditingController(text: '120.00'),
        'serveMlCtrl': TextEditingController(text: '30'),
        'isDefault': false,
      },
      {
        'nameCtrl': TextEditingController(text: '60ml Peg'),
        'priceCtrl': TextEditingController(text: '220.00'),
        'serveMlCtrl': TextEditingController(text: '60'),
        'isDefault': true,
      },
      {
        'nameCtrl': TextEditingController(text: 'Full Bottle (750ml)'),
        'priceCtrl': TextEditingController(text: '1800.00'),
        'serveMlCtrl': TextEditingController(text: '750'),
        'isDefault': false,
      },
    ];

    void applyPreset(String preset, void Function(void Function()) setS) {
      final sizeMl = int.tryParse(bottleSizeCtrl.text.trim()) ?? 750;
      setS(() {
        portionDrafts.clear();
        if (preset == 'SINGLE') {
          trackingMode = 'UNIT';
          stockUnitCtrl.text = 'bottles';
          portionDrafts.add({
            'nameCtrl': TextEditingController(text: 'Full Bottle (${sizeMl}ml)'),
            'priceCtrl': TextEditingController(text: '120.00'),
            'serveMlCtrl': TextEditingController(text: '$sizeMl'),
            'isDefault': true,
          });
        } else {
          trackingMode = 'ML';
          stockUnitCtrl.text = 'ml';
          portionDrafts.addAll([
            {
              'nameCtrl': TextEditingController(text: '30ml Peg'),
              'priceCtrl': TextEditingController(text: '120.00'),
              'serveMlCtrl': TextEditingController(text: '30'),
              'isDefault': false,
            },
            {
              'nameCtrl': TextEditingController(text: '60ml Peg'),
              'priceCtrl': TextEditingController(text: '220.00'),
              'serveMlCtrl': TextEditingController(text: '60'),
              'isDefault': true,
            },
            {
              'nameCtrl': TextEditingController(text: '180ml Quarter'),
              'priceCtrl': TextEditingController(text: '580.00'),
              'serveMlCtrl': TextEditingController(text: '180'),
              'isDefault': false,
            },
            {
              'nameCtrl': TextEditingController(text: 'Full Bottle (${sizeMl}ml)'),
              'priceCtrl': TextEditingController(text: '1800.00'),
              'serveMlCtrl': TextEditingController(text: '$sizeMl'),
              'isDefault': false,
            },
          ]);
        }
      });
    }

    final kotPrinters = _printers.where((p) => p['role'] == 'KOT_ONLY' || p['role'] == 'KOT_AND_BILL').toList();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final sizeMl = int.tryParse(bottleSizeCtrl.text.trim());
          final openingBottles = double.tryParse(openingBottlesCtrl.text.trim());
          final previewMl = (sizeMl != null && sizeMl > 0 && openingBottles != null && openingBottles >= 0)
              ? (openingBottles * sizeMl).round()
              : null;

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.liquor, color: AppColors.goldHover, size: 22),
                SizedBox(width: 8),
                Text('Add Bottle to Menu & Stock'),
              ],
            ),
            content: SizedBox(
              width: 620,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: nameCtrl,
                            autofocus: true,
                            decoration: const InputDecoration(
                              labelText: 'Bottle / Beverage Name *',
                              hintText: 'e.g. Old Monk Rum, Kingfisher Ultra, Water',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String>(
                            value: catId,
                            decoration: const InputDecoration(labelText: 'Bottle Category *'),
                            items: bottleCategories
                                .map((c) => DropdownMenuItem<String>(value: c['id'] as String, child: Text(c['name'] as String)))
                                .toList(),
                            onChanged: (v) => setS(() => catId = v ?? catId),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: bottleSizeCtrl,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setS(() {}),
                            decoration: const InputDecoration(labelText: 'Bottle Size (ml) *', hintText: '750'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: taxCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(labelText: 'GST %'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String?>(
                            value: kotPrinterId,
                            decoration: const InputDecoration(labelText: 'Bar / KOT Printer'),
                            items: [
                              const DropdownMenuItem<String?>(value: null, child: Text('Default / Category route')),
                              ...kotPrinters.map((p) => DropdownMenuItem<String?>(
                                    value: p['id'] as String,
                                    child: Text(p['name'] as String),
                                  )),
                            ],
                            onChanged: (v) => setS(() => kotPrinterId = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ['330', '500', '650', '750', '1000']
                          .map((sz) => ActionChip(
                                label: Text('${sz}ml', style: const TextStyle(fontSize: 11.5)),
                                onPressed: () => setS(() => bottleSizeCtrl.text = sz),
                              ))
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                    TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('SELLING PORTIONS & PRICES', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                        Wrap(
                          spacing: 6,
                          children: [
                            ActionChip(
                              label: const Text('Preset: Whole Bottle', style: TextStyle(fontSize: 11.5)),
                              onPressed: () => applyPreset('SINGLE', setS),
                            ),
                            ActionChip(
                              label: const Text('Preset: Peg & Bottle', style: TextStyle(fontSize: 11.5)),
                              onPressed: () => applyPreset('PEG', setS),
                            ),
                            TextButton.icon(
                              onPressed: () => setS(() {
                                portionDrafts.add({
                                  'nameCtrl': TextEditingController(),
                                  'priceCtrl': TextEditingController(),
                                  'serveMlCtrl': TextEditingController(),
                                  'isDefault': false,
                                });
                              }),
                              icon: const Icon(Icons.add, size: 15),
                              label: const Text('Add'),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...portionDrafts.asMap().entries.map((e) {
                      final idx = e.key;
                      final pd = e.value;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Radio<int>(
                              value: idx,
                              groupValue: portionDrafts.indexWhere((x) => x['isDefault'] == true),
                              onChanged: (v) => setS(() {
                                for (var i = 0; i < portionDrafts.length; i++) {
                                  portionDrafts[i]['isDefault'] = i == v;
                                }
                              }),
                            ),
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: pd['nameCtrl'] as TextEditingController,
                                decoration: const InputDecoration(labelText: 'Portion name'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: pd['priceCtrl'] as TextEditingController,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'Price (₹)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 92,
                              child: TextField(
                                controller: pd['serveMlCtrl'] as TextEditingController,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Serve ml', hintText: '60'),
                              ),
                            ),
                            if (portionDrafts.length > 1)
                              IconButton(
                                icon: const Icon(Icons.delete_outline, color: AppColors.danger, size: 18),
                                onPressed: () => setS(() => portionDrafts.removeAt(idx)),
                              ),
                          ],
                        ),
                      );
                    }),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.goldSoft.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.gold.withValues(alpha: 0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                              'Create & Track Bottle Stock Automatically',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                            ),
                            subtitle: const Text(
                              'Links this bottle in Stock → Bottle Stock and auto-deducts on settled bills.',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: trackStock,
                            onChanged: (v) => setS(() => trackStock = v),
                          ),
                          if (trackStock) ...[
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<String>(
                                segments: const [
                                  ButtonSegment(
                                    value: 'ML',
                                    icon: Icon(Icons.water_drop_outlined, size: 16),
                                    label: Text('Track by ML (pegs & bottles)'),
                                  ),
                                  ButtonSegment(
                                    value: 'UNIT',
                                    icon: Icon(Icons.local_bar_outlined, size: 16),
                                    label: Text('Track by Bottle / Unit'),
                                  ),
                                ],
                                selected: {trackingMode},
                                onSelectionChanged: (s) => setS(() {
                                  trackingMode = s.first;
                                  stockUnitCtrl.text = trackingMode == 'ML' ? 'ml' : 'bottles';
                                }),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: openingBottlesCtrl,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    onChanged: (_) => setS(() {}),
                                    decoration: InputDecoration(
                                      labelText: trackingMode == 'ML' ? 'Opening Stock (bottles) *' : 'Opening Stock (${stockUnitCtrl.text}) *',
                                      hintText: 'e.g. 10',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: lowStockCtrl,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: InputDecoration(
                                      labelText: trackingMode == 'ML' ? 'Low Stock Alert (bottles)' : 'Low Stock Alert (${stockUnitCtrl.text})',
                                      hintText: 'e.g. 2',
                                    ),
                                  ),
                                ),
                                if (trackingMode == 'UNIT') ...[
                                  const SizedBox(width: 10),
                                  SizedBox(
                                    width: 110,
                                    child: TextField(
                                      controller: stockUnitCtrl,
                                      decoration: const InputDecoration(labelText: 'Unit'),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (trackingMode == 'ML' && previewMl != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                'Opening balance stored as: $previewMl ml (${_formatQty(openingBottles)} × ${sizeMl}ml bottles)',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.goldHover),
                              ),
                            ],
                          ],
                        ],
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
              TextButton(onPressed: saving ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              ElevatedButton.icon(
                icon: const Icon(Icons.liquor, size: 17),
                onPressed: saving
                    ? null
                    : () async {
                        final name = nameCtrl.text.trim();
                        if (name.isEmpty) {
                          setS(() => localError = 'Bottle name is required.');
                          return;
                        }
                        final parsedPortions = <Map<String, dynamic>>[];
                        for (final pd in portionDrafts) {
                          final pname = (pd['nameCtrl'] as TextEditingController).text.trim();
                          final pprice = double.tryParse((pd['priceCtrl'] as TextEditingController).text.trim());
                          final smlText = (pd['serveMlCtrl'] as TextEditingController).text.trim();
                          final sml = smlText.isEmpty ? null : int.tryParse(smlText);
                          if (pname.isEmpty || pprice == null || pprice < 0) {
                            setS(() => localError = 'Every portion needs a valid name and price.');
                            return;
                          }
                          parsedPortions.add({
                            'name': pname,
                            'price': (pprice * 100).round(),
                            'isDefault': pd['isDefault'] == true,
                            'serveMl': sml,
                          });
                        }

                        final bSize = bottleSizeCtrl.text.trim().isEmpty ? null : int.tryParse(bottleSizeCtrl.text.trim());
                        final openQty = double.tryParse(openingBottlesCtrl.text.trim()) ?? 0;
                        final lowQtyRaw = lowStockCtrl.text.trim().isEmpty ? null : double.tryParse(lowStockCtrl.text.trim());
                        if (trackStock && trackingMode == 'ML' && (bSize == null || bSize <= 0)) {
                          setS(() => localError = 'Enter a valid bottle size (ml) for ML tracking.');
                          return;
                        }
                        if (trackStock && openQty < 0) {
                          setS(() => localError = 'Opening stock cannot be negative.');
                          return;
                        }

                        setS(() {
                          saving = true;
                          localError = null;
                        });
                        try {
                          final api = ref.read(apiClientProvider);
                          await api.post('/dishes', data: {
                            'categoryId': catId,
                            'name': name,
                            'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
                            'taxRate': double.tryParse(taxCtrl.text.trim()) ?? 5.0,
                            'kotPrinterId': kotPrinterId,
                            'itemType': 'BOTTLE',
                            'bottleSizeMl': bSize,
                            'portions': parsedPortions,
                            if (trackStock)
                              'bottleStock': {
                                'enabled': true,
                                'name': name,
                                'trackingMode': trackingMode,
                                'bottleSizeMl': bSize,
                                'unit': trackingMode == 'ML' ? 'ml' : (stockUnitCtrl.text.trim().isEmpty ? 'bottles' : stockUnitCtrl.text.trim()),
                                'initialQuantity': openQty,
                                'inputUnit': trackingMode == 'ML' ? 'BOTTLES' : 'DEFAULT',
                                'lowStockThreshold': lowQtyRaw != null
                                    ? (trackingMode == 'ML' && bSize != null ? lowQtyRaw * bSize : lowQtyRaw)
                                    : null,
                              },
                          });
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setS(() {
                            saving = false;
                            localError = e.toString();
                          });
                        }
                      },
                label: Text(saving ? 'Saving...' : 'Save Bottle'),
              ),
            ],
          );
        },
      ),
    );
    if (saved == true) {
      await _load();
      if (mounted) {
        showAppToast(
          context,
          trackStock ? 'Bottle added to Menu & Bottle Stock' : 'Bottle added to Menu',
        );
      }
    }
  }

  String _excelBytesToCsv(List<int> bytes) {
    final wb = Excel.decodeBytes(bytes);
    if (wb.tables.isEmpty) return '';
    final sheet = wb.tables.values.first;
    final lines = <String>[];
    for (final row in sheet.rows) {
      final cells = row.map((cell) {
        final v = cell?.value;
        String s = '';
        if (v is IntCellValue) {
          s = v.value.toString();
        } else if (v is DoubleCellValue) {
          s = v.value.toString();
        } else if (v is TextCellValue) {
          s = v.value.text ?? '';
        } else if (v != null) {
          s = v.toString();
        }
        if (s.contains(',') || s.contains('"') || s.contains('\n')) {
          s = '"${s.replaceAll('"', '""')}"';
        }
        return s.trim();
      }).toList();
      if (cells.any((c) => c.isNotEmpty)) lines.add(cells.join(','));
    }
    return lines.join('\n');
  }

  Future<void> _openImportDialog({String? initialType}) async {
    final csvCtrl = TextEditingController();
    String importType = initialType ?? _itemTypeFilter;
    Map<String, dynamic>? preview;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(importType == 'BOTTLE' ? 'Import Bottles from Excel / CSV' : 'Import Dishes from Excel / CSV'),
          content: SizedBox(
            width: 600,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'FOOD', icon: Icon(Icons.restaurant_menu, size: 15), label: Text('Food Dishes')),
                    ButtonSegment(value: 'BOTTLE', icon: Icon(Icons.liquor, size: 15), label: Text('Bottles / Beverages')),
                  ],
                  selected: {importType},
                  onSelectionChanged: (s) => setS(() {
                    importType = s.first;
                    preview = null;
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final res = await FilePicker.platform.pickFiles(
                          type: FileType.custom,
                          allowedExtensions: ['csv', 'xlsx'],
                          withData: true,
                        );
                        if (res == null || res.files.isEmpty) return;
                        final f = res.files.single;
                        final ext = (f.extension ?? '').toLowerCase();
                        String txt;
                        if (ext == 'xlsx') {
                          final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
                          if (bytes == null) return;
                          txt = _excelBytesToCsv(bytes);
                        } else {
                          txt = f.bytes != null
                              ? utf8.decode(f.bytes!, allowMalformed: true)
                              : (f.path != null ? await File(f.path!).readAsString(encoding: utf8) : '');
                        }
                        csvCtrl.text = txt;
                        final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {
                          'csvText': txt,
                          'itemType': importType,
                        });
                        setS(() => preview = pv);
                      },
                      icon: const Icon(Icons.upload_file, size: 17),
                      label: const Text('Choose Excel / CSV file'),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () async {
                        final tmpl = await ref
                            .read(apiClientProvider)
                            .getRawText('/menu/import/template?itemType=$importType');
                        csvCtrl.text = tmpl;
                        final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {
                          'csvText': tmpl,
                          'itemType': importType,
                        });
                        setS(() => preview = pv);
                      },
                      child: const Text('Load sample template'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: csvCtrl,
                  maxLines: 6,
                  decoration: InputDecoration(
                    labelText: importType == 'BOTTLE'
                        ? 'CSV / Excel rows (category,bottle,portion,price,bottle_size_ml,serve_ml,tax_rate,description,available)'
                        : 'CSV / Excel rows (category,dish,portion,price,tax_rate,core,description,available)',
                  ),
                ),
                if (preview != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Valid rows: ${preview!['validCount']} · Errors: ${preview!['errorCount']}',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: (preview!['errorCount'] as int) > 0 ? AppColors.danger : AppColors.availableFg,
                    ),
                  ),
                  if ((preview!['errors'] as List<dynamic>).isNotEmpty)
                    SizedBox(
                      height: 90,
                      child: ListView(
                        children: (preview!['errors'] as List<dynamic>)
                            .map((err) => Text(
                                  'Row ${err['rowNumber']}: ${err['message']}',
                                  style: const TextStyle(fontSize: 12, color: AppColors.danger),
                                ))
                            .toList(),
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            OutlinedButton(
              onPressed: () async {
                if (csvCtrl.text.trim().isEmpty) return;
                try {
                  final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {
                    'csvText': csvCtrl.text,
                    'itemType': importType,
                  });
                  setS(() => preview = pv);
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: const Text('Validate'),
            ),
            ElevatedButton(
              onPressed: () async {
                try {
                  final res = await ref.read(apiClientProvider).post('/menu/import', data: {
                    'csvText': csvCtrl.text,
                    'itemType': importType,
                  });
                  await _load();
                  if (ctx.mounted) {
                    Navigator.pop(ctx);
                    final label = importType == 'BOTTLE' ? 'bottles' : 'dishes';
                    showAppToast(ctx, 'Imported ${res['dishesCreated']} $label & ${res['portionsUpserted']} portions');
                  }
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: Text(importType == 'BOTTLE' ? 'Import Bottles' : 'Import Dishes'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleCategories = _categoriesForType(_itemTypeFilter);
    final filtered = _dishes.where((d) {
      final dType = (d['item_type'] as String?) ?? 'FOOD';
      if (dType != _itemTypeFilter) return false;
      if (_selectedCategoryId != null && d['category_id'] != _selectedCategoryId) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        return (d['name'] as String).toLowerCase().contains(q);
      }
      return true;
    }).toList();
    final foodCount = _dishes.where((d) => ((d['item_type'] as String?) ?? 'FOOD') == 'FOOD').length;
    final bottleCount = _dishes.where((d) => (d['item_type'] as String?) == 'BOTTLE').length;

    return Column(
      children: [
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
          child: Row(
            children: [
              SizedBox(
                width: 320,
                child: TextField(
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Search dishes',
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
              const SizedBox(width: 14),
              Text(
                '${filtered.length} items${bottleCount > 0 ? ' · $bottleCount bottles' : ''}',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: () => _openImportDialog(initialType: _itemTypeFilter),
                icon: const Icon(Icons.upload_file_outlined, size: 17),
                label: Text(_itemTypeFilter == 'BOTTLE' ? 'Import Bottles' : 'Import'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: () => _openCategoriesDialog(initialType: _itemTypeFilter),
                icon: const Icon(Icons.category_outlined, size: 17),
                label: Text(_itemTypeFilter == 'BOTTLE' ? 'Bottle Categories' : 'Food Categories'),
              ),
              const SizedBox(width: 8),
              if (_itemTypeFilter == 'BOTTLE')
                ElevatedButton.icon(
                  onPressed: _openAddBottleDialog,
                  icon: const Icon(Icons.liquor, size: 17),
                  label: const Text('Add Bottle'),
                )
              else
                ElevatedButton.icon(
                  onPressed: () => _openDishDialog(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Dish'),
                ),
            ],
          ),
        ),
        // Category Filter Chips
        Container(
          width: double.infinity,
          color: AppColors.surface,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'FOOD',
                        icon: const Icon(Icons.restaurant_menu, size: 14),
                        label: Text('Food ($foodCount)', style: const TextStyle(fontSize: 11.5)),
                      ),
                      ButtonSegment(
                        value: 'BOTTLE',
                        icon: const Icon(Icons.liquor, size: 14),
                        label: Text('Bottles ($bottleCount)', style: const TextStyle(fontSize: 11.5)),
                      ),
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
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(_itemTypeFilter == 'BOTTLE' ? 'ALL BOTTLE CATEGORIES' : 'ALL FOOD CATEGORIES'),
                    selected: _selectedCategoryId == null,
                    selectedColor: AppColors.gold,
                    labelStyle: TextStyle(
                      color: _selectedCategoryId == null ? AppColors.navyDark : AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                    onSelected: (_) => setState(() => _selectedCategoryId = null),
                  ),
                ),
                ...visibleCategories.map((c) {
                  final selected = _selectedCategoryId == c['id'];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text((c['name'] as String).toUpperCase()),
                      selected: selected,
                      selectedColor: AppColors.gold,
                      labelStyle: TextStyle(
                        color: selected ? AppColors.navyDark : AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                      onSelected: (_) => setState(() => _selectedCategoryId = c['id'] as String),
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        const Divider(),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading menu...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _load)
                  : filtered.isEmpty
                      ? EmptyStateView(
                          icon: _itemTypeFilter == 'BOTTLE' ? Icons.liquor_outlined : Icons.restaurant_menu_outlined,
                          title: _itemTypeFilter == 'BOTTLE' ? 'No bottles yet' : 'No food dishes yet',
                          subtitle: _itemTypeFilter == 'BOTTLE'
                              ? 'Create a Bottle category and add bottles or beverages independently from food.'
                              : 'Add food dishes manually or import your menu from a CSV file.',
                          action: ElevatedButton.icon(
                            onPressed: _itemTypeFilter == 'BOTTLE' ? _openAddBottleDialog : () => _openDishDialog(),
                            icon: const Icon(Icons.add),
                            label: Text(_itemTypeFilter == 'BOTTLE' ? 'Add Bottle' : 'Add Dish'),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(18),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (_, idx) {
                            final dish = filtered[idx] as Map<String, dynamic>;
                            final portions = (dish['portions'] as List<dynamic>?) ?? [];
                            final available = dish['is_available'] == 1;
                            final isBottle = (dish['item_type'] as String?) == 'BOTTLE';
                            final bottleSizeMl = dish['bottle_size_ml'] as int?;
                            final bottleStock = dish['bottle_stock'] as Map<String, dynamic>?;

                            String? stockLabel;
                            bool stockOut = false;
                            bool stockLow = false;
                            if (bottleStock != null) {
                              final qty = (bottleStock['quantity'] as num?) ?? 0;
                              final unit = (bottleStock['unit'] as String?) ?? 'bottles';
                              final eq = bottleStock['equivalent_bottles'] as num?;
                              stockOut = bottleStock['is_out_of_stock'] == true || qty <= 0;
                              stockLow = bottleStock['is_low_stock'] == true;
                              if ((bottleStock['tracking_mode'] as String?) == 'ML' && eq != null) {
                                stockLabel = '${_formatQty(qty)} $unit (${_formatQty(eq)} btl)';
                              } else {
                                stockLabel = '${_formatQty(qty)} $unit';
                              }
                            }

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: isBottle ? AppColors.goldSoft : AppColors.background,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Icon(
                                        isBottle ? Icons.liquor : Icons.restaurant,
                                        size: 22,
                                        color: isBottle ? AppColors.goldHover : AppColors.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    SizedBox(
                                      width: 290,
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  dish['name'] as String,
                                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              if (isBottle) ...[
                                                const SizedBox(width: 6),
                                                StatusPill(
                                                  label: bottleSizeMl != null ? 'BOTTLE · ${bottleSizeMl}ml' : 'BOTTLE',
                                                  fg: AppColors.goldHover,
                                                  bg: AppColors.goldSoft,
                                                  dot: false,
                                                ),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 4,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                '${dish['category_name']} · GST ${dish['tax_rate']}%',
                                                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                              ),
                                              if (stockLabel != null)
                                                StatusPill(
                                                  label: stockOut
                                                      ? 'Out of stock'
                                                      : (stockLow ? 'Low: $stockLabel' : 'Stock: $stockLabel'),
                                                  fg: stockOut
                                                      ? AppColors.danger
                                                      : (stockLow ? AppColors.occupiedFg : AppColors.availableFg),
                                                  bg: stockOut
                                                      ? const Color(0xFFFEE2E2)
                                                      : (stockLow ? AppColors.occupiedBg : AppColors.availableBg),
                                                  dot: false,
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: portions.map((p) {
                                          final isDef = p['is_default'] == 1;
                                          return Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                                            decoration: BoxDecoration(
                                              color: isDef ? AppColors.goldSoft : AppColors.surface,
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: isDef ? AppColors.gold : AppColors.border),
                                            ),
                                            child: Text(
                                              '${p['name']} ${formatPaise(p['price'])}',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: isDef ? AppColors.goldHover : AppColors.textPrimary,
                                                fontFeatures: const [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ),
                                    Switch(
                                      value: available,
                                      activeTrackColor: AppColors.availableFg,
                                      onChanged: (v) async {
                                        await ref.read(apiClientProvider).patch(
                                              '/dishes/${dish['id']}/availability',
                                              data: {'isAvailable': v},
                                            );
                                        await _load();
                                      },
                                    ),
                                    IconButton(
                                      tooltip: 'Duplicate dish',
                                      onPressed: () => _openDishDialog(existing: dish, duplicate: true),
                                      icon: const Icon(Icons.copy_outlined, size: 18, color: AppColors.textSecondary),
                                    ),
                                    IconButton(
                                      tooltip: 'Edit dish',
                                      onPressed: () => _openDishDialog(existing: dish),
                                      icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.textSecondary),
                                    ),
                                    IconButton(
                                      tooltip: 'Archive dish',
                                      onPressed: () async {
                                        final ok = await confirmDestructiveDialog(
                                          context,
                                          title: 'Archive ${dish['name']}?',
                                          message: 'This dish will be hidden from POS and menu.',
                                          confirmLabel: 'Archive',
                                        );
                                        if (ok) {
                                          await ref.read(apiClientProvider).delete('/dishes/${dish['id']}');
                                          await _load();
                                        }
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
      ],
    );
  }
}
