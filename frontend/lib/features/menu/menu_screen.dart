import 'dart:convert';
import 'dart:io';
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
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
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

  Future<void> _openCategoriesDialog() async {
    final nameCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Manage Categories'),
          content: SizedBox(
            width: 460,
            height: 400,
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: nameCtrl,
                        decoration: const InputDecoration(labelText: 'New category name'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () async {
                        if (nameCtrl.text.trim().isEmpty) return;
                        try {
                          await ref.read(apiClientProvider).post('/categories', data: {'name': nameCtrl.text.trim()});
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
                  child: ListView.separated(
                    itemCount: _categories.length,
                    separatorBuilder: (_, __) => const Divider(height: 8),
                    itemBuilder: (_, idx) {
                      final cat = _categories[idx] as Map<String, dynamic>;
                      return ListTile(
                        dense: true,
                        title: Text(cat['name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('${cat['dish_count'] ?? 0} dishes'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (idx > 0)
                              IconButton(
                                icon: const Icon(Icons.arrow_upward, size: 17),
                                onPressed: () async {
                                  final ids = _categories.map((c) => c['id'] as String).toList();
                                  final item = ids.removeAt(idx);
                                  ids.insert(idx - 1, item);
                                  await ref.read(apiClientProvider).patch('/menu/reorder', data: {'type': 'CATEGORY', 'ids': ids});
                                  await _load();
                                  setS(() {});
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
        ),
      ),
    );
  }

  Future<void> _openDishDialog({Map<String, dynamic>? existing, bool duplicate = false}) async {
    if (_categories.isEmpty) {
      showAppToast(context, 'Create at least one category first', isError: true);
      return;
    }

    final isEdit = existing != null && !duplicate;
    final nameCtrl = TextEditingController(
      text: existing != null ? (duplicate ? '${existing['name']} (Copy)' : existing['name'] as String) : '',
    );
    final descCtrl = TextEditingController(text: (existing?['description'] as String?) ?? '');
    final taxCtrl = TextEditingController(text: '${existing?['tax_rate'] ?? 5.0}');
    final coreCtrl = TextEditingController(text: existing?['core'] != null ? '${existing!['core']}' : '');
    String catId = (existing?['category_id'] as String?) ?? (_categories.first['id'] as String);
    String? kotPrinterId = existing?['kot_printer_id'] as String?;

    final existingPortions = (existing?['portions'] as List<dynamic>?) ?? [];
    final portionDrafts = existingPortions.isNotEmpty
        ? existingPortions
            .map((p) => {
                  'id': duplicate ? null : p['id'],
                  'nameCtrl': TextEditingController(text: p['name'] as String),
                  'priceCtrl': TextEditingController(text: (((p['price'] as int?) ?? 0) / 100).toStringAsFixed(2)),
                  'isDefault': p['is_default'] == 1,
                })
            .toList()
        : [
            {
              'id': null,
              'nameCtrl': TextEditingController(text: 'Regular'),
              'priceCtrl': TextEditingController(text: '100.00'),
              'isDefault': true,
            }
          ];

    final kotPrinters = _printers.where((p) => p['role'] == 'KOT_ONLY' || p['role'] == 'KOT_AND_BILL').toList();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? 'Edit Dish' : (duplicate ? 'Duplicate Dish' : 'Add Dish')),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Dish name *')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          value: catId,
                          decoration: const InputDecoration(labelText: 'Category *'),
                          items: _categories
                              .map((c) => DropdownMenuItem<String>(value: c['id'] as String, child: Text(c['name'] as String)))
                              .toList(),
                          onChanged: (v) => setS(() => catId = v ?? catId),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description (optional)')),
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
                              decoration: const InputDecoration(labelText: 'Portion (e.g. 1 Person)'),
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
                  parsedPortions.add({
                    'id': pd['id'],
                    'name': pname,
                    'price': (pprice * 100).round(),
                    'isDefault': pd['isDefault'] == true,
                  });
                }

                try {
                  final api = ref.read(apiClientProvider);
                  final coreVal = coreCtrl.text.trim().isEmpty ? null : double.tryParse(coreCtrl.text.trim());
                  if (isEdit) {
                    await api.patch('/dishes/${existing['id']}', data: {
                      'categoryId': catId,
                      'name': nameCtrl.text.trim(),
                      'description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
                      'taxRate': double.tryParse(taxCtrl.text.trim()) ?? 5.0,
                      'core': coreVal,
                      'kotPrinterId': kotPrinterId,
                    });
                    for (final p in parsedPortions) {
                      if (p['id'] != null) {
                        await api.patch('/portions/${p['id']}', data: {
                          'name': p['name'],
                          'price': p['price'],
                          'isDefault': p['isDefault'],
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
      if (mounted) showAppToast(context, isEdit ? 'Dish updated' : 'Dish added');
    }
  }

  Future<void> _openImportDialog() async {
    final csvCtrl = TextEditingController();
    Map<String, dynamic>? preview;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Import Menu from CSV'),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final res = await FilePicker.platform.pickFiles(
                          type: FileType.custom,
                          allowedExtensions: ['csv'],
                        );
                        if (res != null && res.files.single.path != null) {
                          final txt = await File(res.files.single.path!).readAsString(encoding: utf8);
                          csvCtrl.text = txt;
                          final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {'csvText': txt});
                          setS(() => preview = pv);
                        }
                      },
                      icon: const Icon(Icons.upload_file, size: 17),
                      label: const Text('Choose CSV file'),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () async {
                        final tmpl = await ref.read(apiClientProvider).getRawText('/menu/import/template');
                        csvCtrl.text = tmpl;
                        final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {'csvText': tmpl});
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
                  decoration: const InputDecoration(
                    labelText: 'CSV contents (category,dish,portion,price,tax_rate,core,description,available)',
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
                  final pv = await ref.read(apiClientProvider).post('/menu/import/preview', data: {'csvText': csvCtrl.text});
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
                  final res = await ref.read(apiClientProvider).post('/menu/import', data: {'csvText': csvCtrl.text});
                  await _load();
                  if (ctx.mounted) {
                    Navigator.pop(ctx);
                    showAppToast(ctx, 'Imported ${res['dishesCreated']} dishes & ${res['portionsUpserted']} portions');
                  }
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: const Text('Import'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _dishes.where((d) {
      if (_selectedCategoryId != null && d['category_id'] != _selectedCategoryId) return false;
      if (_search.trim().isNotEmpty) {
        final q = _search.trim().toLowerCase();
        return (d['name'] as String).toLowerCase().contains(q);
      }
      return true;
    }).toList();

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
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 13.5),
                    prefixIcon: Icon(Icons.search, color: Colors.white.withValues(alpha: 0.65), size: 20),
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
                '${filtered.length} dishes',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                ),
                onPressed: _openImportDialog,
                icon: const Icon(Icons.upload_file_outlined, size: 17),
                label: const Text('Import'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                ),
                onPressed: _openCategoriesDialog,
                icon: const Icon(Icons.category_outlined, size: 17),
                label: const Text('Categories'),
              ),
              const SizedBox(width: 8),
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
                  child: ChoiceChip(
                    label: const Text('ALL'),
                    selected: _selectedCategoryId == null,
                    selectedColor: AppColors.gold,
                    labelStyle: TextStyle(
                      color: _selectedCategoryId == null ? Colors.white : AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                    onSelected: (_) => setState(() => _selectedCategoryId = null),
                  ),
                ),
                ..._categories.map((c) {
                  final selected = _selectedCategoryId == c['id'];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text((c['name'] as String).toUpperCase()),
                      selected: selected,
                      selectedColor: AppColors.gold,
                      labelStyle: TextStyle(
                        color: selected ? Colors.white : AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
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
                          icon: Icons.restaurant_menu_outlined,
                          title: 'No dishes yet',
                          subtitle: 'Add dishes manually or import your menu from a CSV file.',
                          action: ElevatedButton.icon(
                            onPressed: () => _openDishDialog(),
                            icon: const Icon(Icons.add),
                            label: const Text('Add Dish'),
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

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: AppColors.background,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: const Icon(Icons.restaurant, size: 22, color: AppColors.textSecondary),
                                    ),
                                    const SizedBox(width: 16),
                                    SizedBox(
                                      width: 280,
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            dish['name'] as String,
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                                          ),
                                          Text(
                                            '${dish['category_name']} · GST ${dish['tax_rate']}%',
                                            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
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
