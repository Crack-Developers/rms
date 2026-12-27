import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// Saved usage rule: how much of a raw stock item is consumed per 1 unit sold of a dish.
/// Stored locally in SharedPreferences (ready to move to a backend table later).
class RawUsageRule {
  const RawUsageRule({
    required this.rawItemId,
    required this.dishId,
    required this.dishName,
    required this.portionName,
    required this.usagePerUnit,
  });

  final String rawItemId;
  final String dishId;
  final String dishName;
  final String portionName;
  final double usagePerUnit;

  Map<String, dynamic> toJson() => {
        'rawItemId': rawItemId,
        'dishId': dishId,
        'dishName': dishName,
        'portionName': portionName,
        'usagePerUnit': usagePerUnit,
      };

  factory RawUsageRule.fromJson(Map<String, dynamic> json) => RawUsageRule(
        rawItemId: (json['rawItemId'] as String?) ?? '',
        dishId: (json['dishId'] as String?) ?? '',
        dishName: (json['dishName'] as String?) ?? '',
        portionName: (json['portionName'] as String?) ?? '',
        usagePerUnit: (json['usagePerUnit'] as num?)?.toDouble() ?? 0,
      );
}

const _kRawUsageRulesKey = 'raw_stock_usage_rules_v1';

Future<List<RawUsageRule>> _loadUsageRules() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_kRawUsageRulesKey);
  if (raw == null || raw.isEmpty) return [];
  try {
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => RawUsageRule.fromJson(e as Map<String, dynamic>)).toList();
  } catch (_) {
    return [];
  }
}

Future<void> _saveUsageRules(List<RawUsageRule> rules) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_kRawUsageRulesKey, jsonEncode(rules.map((r) => r.toJson()).toList()));
}

String _fmt(double value) {
  final rounded = (value * 1000).round() / 1000;
  if (rounded == rounded.roundToDouble()) return rounded.round().toString();
  return rounded.toString();
}

/// Dialog that detects settled dish sales for a period, estimates raw stock usage
/// from configurable per-dish usage rules, lets the user manually edit every deduction
/// number, and applies manual reductions to Raw Stock (never auto-deducted!).
Future<bool> showSalesBasedRawDeductionDialog(
  BuildContext context, {
  required ApiClient api,
  required List<dynamic> rawItems,
  required List<dynamic> menuDishes,
  String? branchId,
}) async {
  String preset = 'today'; // today | yesterday
  bool loading = true;
  bool applying = false;
  bool appliedAny = false;
  String? error;
  List<dynamic> soldDishes = [];
  List<RawUsageRule> rules = await _loadUsageRules();

  final deductCtrls = <String, TextEditingController>{};
  for (final item in rawItems) {
    final id = item['id'] as String;
    deductCtrls[id] = TextEditingController(text: '0');
  }

  /// Calculates suggested deduction per raw item ID from current `soldDishes` & `rules`.
  Map<String, ({double total, List<String> breakdown})> computeSuggested() {
    final result = <String, ({double total, List<String> breakdown})>{};
    for (final raw in rawItems) {
      final rawId = raw['id'] as String;
      double total = 0;
      final parts = <String>[];
      for (final d in soldDishes) {
        final dishId = d['dish_id'] as String? ?? '';
        final dishName = d['dish_name'] as String? ?? '';
        final portionName = d['portion_name'] as String? ?? '';
        final qtySold = ((d['qty_sold'] as num?) ?? 0).toDouble();
        if (qtySold <= 0) continue;

        for (final rule in rules) {
          final sameDish = rule.dishId == dishId;
          final samePortion = rule.portionName.isEmpty ||
              rule.portionName.toLowerCase() == portionName.toLowerCase();
          if (rule.rawItemId == rawId && sameDish && samePortion && rule.usagePerUnit > 0) {
            final used = qtySold * rule.usagePerUnit;
            total += used;
            parts.add('${_fmt(qtySold)}× $dishName = ${_fmt(used)}');
          }
        }
      }
      result[rawId] = (total: total, breakdown: parts);
    }
    return result;
  }

  void fillSuggestedNumbers() {
    final map = computeSuggested();
    for (final entry in map.entries) {
      final ctrl = deductCtrls[entry.key];
      if (ctrl != null) {
        ctrl.text = entry.value.total > 0 ? _fmt(entry.value.total) : '0';
      }
    }
  }

  Future<void> loadSales(StateSetter setS) async {
    setS(() {
      loading = true;
      error = null;
    });
    try {
      final res = await api.get('/reports/sales', query: {
        'preset': preset,
        if (branchId != null) 'branchId': branchId,
      });
      soldDishes = (res['dishes'] as List<dynamic>?) ?? [];
      fillSuggestedNumbers();
      setS(() => loading = false);
    } catch (e) {
      setS(() {
        loading = false;
        error = e.toString();
      });
    }
  }

  Future<void> openUsageRulesDialog(BuildContext ctx, StateSetter parentSetS) async {
    String? selectedRawId = rawItems.isNotEmpty ? rawItems.first['id'] as String : null;
    String? selectedDishId = menuDishes.isNotEmpty ? menuDishes.first['id'] as String : null;
    final perUnitCtrl = TextEditingController(text: '0.25');

    await showDialog<void>(
      context: ctx,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setD) {
          final rawById = {for (final r in rawItems) r['id'] as String: r as Map<String, dynamic>};
          return AlertDialog(
            title: const Text('Raw Stock Usage Rules (per dish sold)'),
            content: SizedBox(
              width: 640,
              height: 400,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Map how much raw stock is typically used when 1 dish is sold. These rules only suggest deduction amounts — raw stock is always deducted manually.',
                    style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedRawId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Raw Item'),
                          items: rawItems
                              .map((r) => DropdownMenuItem<String>(
                                    value: r['id'] as String,
                                    child: Text('${r['name']} (${r['unit']})'),
                                  ))
                              .toList(),
                          onChanged: (v) => setD(() => selectedRawId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedDishId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Menu Dish Sold'),
                          items: menuDishes
                              .map((d) => DropdownMenuItem<String>(
                                    value: d['id'] as String,
                                    child: Text(d['name'] as String),
                                  ))
                              .toList(),
                          onChanged: (v) => setD(() => selectedDishId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: perUnitCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Qty / dish'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: () async {
                          final q = double.tryParse(perUnitCtrl.text.trim()) ?? 0;
                          if (selectedRawId == null || selectedDishId == null || q <= 0) return;
                          final dish = menuDishes.firstWhere((d) => d['id'] == selectedDishId) as Map<String, dynamic>;
                          final next = List<RawUsageRule>.from(rules)
                            ..removeWhere((r) => r.rawItemId == selectedRawId && r.dishId == selectedDishId)
                            ..add(
                              RawUsageRule(
                                rawItemId: selectedRawId!,
                                dishId: selectedDishId!,
                                dishName: dish['name'] as String,
                                portionName: '',
                                usagePerUnit: q,
                              ),
                            );
                          await _saveUsageRules(next);
                          rules = next;
                          setD(() {});
                          parentSetS(() => fillSuggestedNumbers());
                        },
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(),
                  Expanded(
                    child: rules.isEmpty
                        ? const EmptyStateView(
                            icon: Icons.rule_outlined,
                            title: 'No usage rules added yet',
                            subtitle: 'Add a rule above (e.g. Chicken · 0.25 kg per Chicken Biryani) so sales automatically suggest how much raw stock to deduct.',
                          )
                        : ListView.separated(
                            itemCount: rules.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, idx) {
                              final r = rules[idx];
                              final raw = rawById[r.rawItemId];
                              final rawLabel = raw != null ? '${raw['name']} (${raw['unit']})' : 'Deleted item';
                              return ListTile(
                                dense: true,
                                title: Text('$rawLabel ← ${r.dishName}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text('${_fmt(r.usagePerUnit)} ${raw?['unit'] ?? ''} per 1 sold'),
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline, color: AppColors.danger, size: 18),
                                  onPressed: () async {
                                    final next = List<RawUsageRule>.from(rules)..removeAt(idx);
                                    await _saveUsageRules(next);
                                    rules = next;
                                    setD(() {});
                                    parentSetS(() => fillSuggestedNumbers());
                                  },
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Done')),
            ],
          );
        },
      ),
    );
    perUnitCtrl.dispose();
  }

  bool initialized = false;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        if (!initialized) {
          initialized = true;
          Future.microtask(() => loadSales(setS));
        }
        final suggested = computeSuggested();
        int itemsToDeductCount = 0;
        bool hasOverflow = false;
        for (final raw in rawItems) {
          final id = raw['id'] as String;
          final available = ((raw['quantity'] as num?) ?? 0).toDouble();
          final d = double.tryParse(deductCtrls[id]?.text.trim() ?? '') ?? 0;
          if (d > 0) itemsToDeductCount++;
          if (d > available + 1e-9) hasOverflow = true;
        }

        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.occupiedBg,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.trending_down_rounded, color: AppColors.occupiedFg, size: 20),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Sales-Based Manual Raw Stock Deduction', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(
                      'Detects sold dishes, suggests raw usage, and lets you manually edit & confirm every deduction.',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: applying ? null : () => openUsageRulesDialog(ctx, setS),
                icon: const Icon(Icons.rule_rounded, size: 16),
                label: Text('Usage Rules (${rules.length})'),
              ),
            ],
          ),
          content: SizedBox(
            width: 860,
            height: 520,
            child: loading
                ? const LoadingStateView(message: 'Detecting sales for raw stock usage...')
                : error != null
                    ? ErrorStateView(message: error!, onRetry: () => loadSales(setS))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Period switcher + Detected Sales strip
                          Row(
                            children: [
                              SegmentedButton<String>(
                                segments: const [
                                  ButtonSegment(value: 'today', label: Text('Today\'s Sales')),
                                  ButtonSegment(value: 'yesterday', label: Text('Yesterday\'s Sales')),
                                ],
                                selected: {preset},
                                onSelectionChanged: (s) {
                                  preset = s.first;
                                  loadSales(setS);
                                },
                              ),
                              const Spacer(),
                              TextButton.icon(
                                onPressed: () => setS(fillSuggestedNumbers),
                                icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                                label: const Text('Reset to Suggested'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppColors.goldSoft,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
                            ),
                            child: soldDishes.isEmpty
                                ? const Text(
                                    'No settled sales detected in this period yet — you can still deduct raw stock manually below.',
                                    style: TextStyle(fontSize: 12.5, color: AppColors.textAccent, fontWeight: FontWeight.w600),
                                  )
                                : Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      const Text(
                                        'DETECTED SALES:',
                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.textAccent),
                                      ),
                                      ...soldDishes.take(12).map((d) => Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: AppColors.surface,
                                              borderRadius: BorderRadius.circular(999),
                                              border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
                                            ),
                                            child: Text(
                                              '${d['dish_name']} × ${d['qty_sold']}',
                                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                                            ),
                                          )),
                                    ],
                                  ),
                          ),
                          const SizedBox(height: 12),

                          // Editable Deduction Table
                          Expanded(
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: Column(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                    decoration: const BoxDecoration(
                                      color: AppColors.background,
                                      borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
                                      border: Border(bottom: BorderSide(color: AppColors.border)),
                                    ),
                                    child: const Row(
                                      children: [
                                        Expanded(flex: 3, child: Text('Raw Stock Item', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                        SizedBox(width: 110, child: Text('Available', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                        Expanded(flex: 2, child: Text('Suggested from Sales', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                        SizedBox(width: 140, child: Text('Deduct Qty (Edit)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                        SizedBox(width: 130, child: Text('Remaining', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                      ],
                                    ),
                                  ),
                                  Expanded(
                                    child: ListView.separated(
                                      itemCount: rawItems.length,
                                      separatorBuilder: (_, __) => const Divider(height: 1),
                                      itemBuilder: (_, idx) {
                                        final item = rawItems[idx] as Map<String, dynamic>;
                                        final id = item['id'] as String;
                                        final name = item['name'] as String;
                                        final unit = item['unit'] as String;
                                        final available = ((item['quantity'] as num?) ?? 0).toDouble();
                                        final sug = suggested[id] ?? (total: 0, breakdown: <String>[]);
                                        final ctrl = deductCtrls[id]!;
                                        final deductQty = double.tryParse(ctrl.text.trim()) ?? 0;
                                        final remaining = available - deductQty;
                                        final isTooHigh = remaining < -1e-9;

                                        return Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                flex: 3,
                                                child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                              ),
                                              SizedBox(
                                                width: 110,
                                                child: Text(
                                                  '${_fmt(available)} $unit',
                                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                                ),
                                              ),
                                              Expanded(
                                                flex: 2,
                                                child: sug.total > 0
                                                    ? Tooltip(
                                                        message: sug.breakdown.join('\n'),
                                                        child: Text(
                                                          '${_fmt(sug.total)} $unit',
                                                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.reservedFg),
                                                        ),
                                                      )
                                                    : const Text('— (add rule)', style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
                                              ),
                                              SizedBox(
                                                width: 140,
                                                child: TextField(
                                                  controller: ctrl,
                                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                                  inputFormatters: [
                                                    FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}')),
                                                  ],
                                                  decoration: InputDecoration(
                                                    suffixText: unit,
                                                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                                  ),
                                                  onChanged: (_) => setS(() {}),
                                                ),
                                              ),
                                              SizedBox(
                                                width: 130,
                                                child: Text(
                                                  isTooHigh ? 'Exceeds stock!' : '${_fmt(remaining)} $unit',
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: isTooHigh
                                                        ? AppColors.danger
                                                        : (deductQty > 0 ? AppColors.billingFg : AppColors.textSecondary),
                                                  ),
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
                            ),
                          ),
                        ],
                      ),
          ),
          actions: [
            TextButton(onPressed: applying ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: hasOverflow ? Colors.grey : AppColors.gold,
                foregroundColor: AppColors.navyDark,
              ),
              onPressed: (applying || itemsToDeductCount == 0 || hasOverflow)
                  ? null
                  : () async {
                      setS(() => applying = true);
                      int deducted = 0;
                      try {
                        for (final raw in rawItems) {
                          final id = raw['id'] as String;
                          final d = double.tryParse(deductCtrls[id]?.text.trim() ?? '') ?? 0;
                          if (d <= 0) continue;
                          await api.post('/stock/raw/$id/adjust', data: {
                            if (branchId != null) 'branchId': branchId,
                            'action': 'REDUCE',
                            'quantity': d,
                            'reason': 'Manual sales-based deduction ($preset sales)',
                          });
                          deducted++;
                        }
                        appliedAny = deducted > 0;
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) {
                          showAppToast(context, 'Deducted raw stock for $deducted item(s) manually.');
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setS(() {
                            applying = false;
                            error = e.toString();
                          });
                        }
                      }
                    },
              icon: const Icon(Icons.check_rounded, size: 17),
              label: Text(applying ? 'Deducting...' : 'Apply Manual Deduction ($itemsToDeductCount)'),
            ),
          ],
        );
      },
    ),
  );

  for (final c in deductCtrls.values) {
    c.dispose();
  }
  return appliedAny;
}
