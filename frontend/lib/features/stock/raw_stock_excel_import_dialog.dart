import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// Parsed & editable row ready to be imported into Raw Stock.
class _ImportRow {
  _ImportRow({
    required this.selected,
    required String name,
    required double quantity,
    required String unit,
    String notes = '',
  })  : nameCtrl = TextEditingController(text: name),
        qtyCtrl = TextEditingController(
          text: quantity == quantity.roundToDouble()
              ? quantity.round().toString()
              : quantity.toString(),
        ),
        unitCtrl = TextEditingController(text: unit),
        notesCtrl = TextEditingController(text: notes);

  bool selected;
  final TextEditingController nameCtrl;
  final TextEditingController qtyCtrl;
  final TextEditingController unitCtrl;
  final TextEditingController notesCtrl;

  double get parsedQty {
    final raw = qtyCtrl.text.trim();
    return double.tryParse(raw) ?? -1;
  }

  void dispose() {
    nameCtrl.dispose();
    qtyCtrl.dispose();
    unitCtrl.dispose();
    notesCtrl.dispose();
  }
}

/// Parses raw spreadsheet rows from an `.xlsx` Excel file or `.csv` file.
List<List<String>> _readSpreadsheetRows(Uint8List bytes, String ext) {
  if (ext == 'csv') {
    final content = utf8.decode(bytes, allowMalformed: true);
    return _parseCsv(content);
  }
  if (ext == 'xlsx') {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return [];
    final sheet = workbook.tables.values.first;
    final rows = <List<String>>[];
    for (final row in sheet.rows) {
      final cells = row.map((cell) {
        final v = cell?.value;
        if (v == null) return '';
        if (v is IntCellValue) return v.value.toString();
        if (v is DoubleCellValue) return v.value.toString();
        if (v is TextCellValue) return v.value.text ?? '';
        return v.toString();
      }).toList();
      if (cells.any((c) => c.trim().isNotEmpty)) {
        rows.add(cells);
      }
    }
    return rows;
  }
  throw Exception('Unsupported file format ".$ext". Please select an .xlsx or .csv file.');
}

/// Minimal RFC-4180 CSV parser supporting quoted fields & commas.
List<List<String>> _parseCsv(String input) {
  final rows = <List<String>>[];
  final lines = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final cells = <String>[];
    final buf = StringBuffer();
    bool inQuotes = false;
    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        cells.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    cells.add(buf.toString().trim());
    if (cells.any((c) => c.isNotEmpty)) {
      rows.add(cells);
    }
  }
  return rows;
}

/// Splits strings like `"12.5 kg"` into `(12.5, "kg")` when quantity & unit share one column.
(double qty, String? unit) _extractQtyAndUnit(String raw) {
  final cleaned = raw.trim().replaceAll(',', '');
  final direct = double.tryParse(cleaned);
  if (direct != null) return (direct, null);
  final match = RegExp(r'^(\d+(?:\.\d+)?)\s*([a-zA-Z]+)$').firstMatch(cleaned);
  if (match != null) {
    final q = double.tryParse(match.group(1) ?? '') ?? 0;
    return (q, match.group(2));
  }
  return (0, null);
}

int _detectColumn(List<String> headers, List<String> keywords) {
  for (int i = 0; i < headers.length; i++) {
    final h = headers[i].trim().toLowerCase();
    if (h.isEmpty) continue;
    for (final k in keywords) {
      if (h == k) return i;
    }
  }
  for (int i = 0; i < headers.length; i++) {
    final h = headers[i].trim().toLowerCase();
    if (h.isEmpty) continue;
    for (final k in keywords) {
      if (h.contains(k)) return i;
    }
  }
  return -1;
}

/// Dialog that imports Raw Stock from an Excel (`.xlsx`) or `.csv` file, auto-detects
/// columns, shows an editable preview table where the user can change quantities/units,
/// and saves items into Raw Stock via existing RMS APIs.
Future<bool> showRawStockExcelImportDialog(
  BuildContext context, {
  required ApiClient api,
  required List<dynamic> existingRawItems,
  String? branchId,
}) async {
  final existingByLowerName = <String, Map<String, dynamic>>{};
  for (final raw in existingRawItems) {
    if (raw is Map<String, dynamic>) {
      final name = (raw['name'] as String?)?.trim().toLowerCase();
      if (name != null && name.isNotEmpty) existingByLowerName[name] = raw;
    }
  }

  String? fileName;
  List<List<String>> rawRows = [];
  List<String> headers = [];
  int nameCol = -1;
  int qtyCol = -1;
  int unitCol = -1;
  int notesCol = -1;
  bool hasHeaderRow = true;
  String duplicateMode = 'ADD'; // ADD | SET
  String? errorMsg;
  bool importing = false;
  bool importedAny = false;
  final rows = <_ImportRow>[];

  void clearImportRows() {
    for (final r in rows) {
      r.dispose();
    }
    rows.clear();
  }

  void rebuildPreviewRows() {
    clearImportRows();
    if (rawRows.isEmpty) return;
    final startIdx = hasHeaderRow ? 1 : 0;
    for (int i = startIdx; i < rawRows.length; i++) {
      final cells = rawRows[i];
      String getCell(int idx) => (idx >= 0 && idx < cells.length) ? cells[idx].trim() : '';
      final name = getCell(nameCol);
      if (name.isEmpty) continue;
      final qtyResult = _extractQtyAndUnit(getCell(qtyCol));
      final rawUnit = getCell(unitCol);
      final unit = rawUnit.isNotEmpty ? rawUnit : (qtyResult.$2 ?? 'kg');
      final notes = getCell(notesCol);
      rows.add(
        _ImportRow(
          selected: true,
          name: name,
          quantity: qtyResult.$1 < 0 ? 0 : qtyResult.$1,
          unit: unit,
          notes: notes,
        ),
      );
    }
  }

  void autoDetectHeadersAndCols() {
    if (rawRows.isEmpty) return;
    final first = rawRows.first.map((c) => c.trim()).toList();
    final nIdx = _detectColumn(first, ['item name', 'raw item', 'ingredient', 'material', 'product', 'name', 'item']);
    final qIdx = _detectColumn(first, ['quantity', 'available qty', 'opening stock', 'qty', 'stock', 'count', 'balance', 'weight', 'amount']);
    final uIdx = _detectColumn(first, ['unit', 'uom', 'measure', 'units']);
    final noteIdx = _detectColumn(first, ['notes', 'note', 'remark', 'remarks', 'supplier', 'category', 'description']);

    // Decide if row 0 is really a header row
    hasHeaderRow = nIdx >= 0 || qIdx >= 0 || uIdx >= 0;
    if (hasHeaderRow) {
      headers = [
        for (int i = 0; i < first.length; i++)
          first[i].isNotEmpty ? first[i] : 'Column ${i + 1}',
      ];
      nameCol = nIdx >= 0 ? nIdx : 0;
      qtyCol = qIdx >= 0 ? qIdx : (first.length > 1 ? 1 : -1);
      unitCol = uIdx;
      notesCol = noteIdx;
    } else {
      headers = [for (int i = 0; i < first.length; i++) 'Column ${i + 1}'];
      nameCol = 0;
      qtyCol = first.length > 1 ? 1 : -1;
      unitCol = first.length > 2 ? 2 : -1;
      notesCol = first.length > 3 ? 3 : -1;
    }
    rebuildPreviewRows();
  }

  Future<void> pickFile(StateSetter setS) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'csv'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final ext = (file.extension ?? '').toLowerCase();
      final bytes = file.bytes ?? (file.path != null ? await File(file.path!).readAsBytes() : null);
      if (bytes == null) {
        setS(() => errorMsg = 'Could not read the selected file.');
        return;
      }
      final parsed = _readSpreadsheetRows(bytes, ext);
      if (parsed.isEmpty) {
        setS(() => errorMsg = 'The selected file contains no rows.');
        return;
      }
      setS(() {
        fileName = file.name;
        rawRows = parsed;
        errorMsg = null;
        autoDetectHeadersAndCols();
      });
    } catch (e) {
      setS(() => errorMsg = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> downloadTemplate() async {
    const csv = 'Item Name,Quantity,Unit,Notes\n'
        'Chicken,25,kg,Fresh morning delivery\n'
        'Basmati Rice,40,kg,Aged grain\n'
        'Cooking Oil,15,litres,Refined sunflower\n'
        'Onion,20,kg,Red onion\n';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Raw Stock Template CSV',
      fileName: 'raw_stock_template.csv',
      type: FileType.custom,
      allowedExtensions: const ['csv'],
    );
    if (path != null) {
      await File(path).writeAsString(csv);
      if (context.mounted) {
        showAppToast(context, 'Template saved to $path');
      }
    }
  }

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final selectedRows = rows.where((r) => r.selected).toList();
        final newCount = selectedRows
            .where((r) => !existingByLowerName.containsKey(r.nameCtrl.text.trim().toLowerCase()))
            .length;
        final existingCount = selectedRows.length - newCount;

        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.goldSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.upload_file_rounded, color: AppColors.goldHover, size: 20),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Import Raw Stock from Excel / CSV', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(
                      'Upload .xlsx or .csv — columns are auto-detected and you can edit any quantity before saving.',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: importing ? null : downloadTemplate,
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('Sample Template'),
              ),
            ],
          ),
          content: SizedBox(
            width: 860,
            height: 520,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // File upload + options bar
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      onPressed: importing ? null : () => pickFile(setS),
                      icon: const Icon(Icons.folder_open_rounded, size: 17),
                      label: Text(fileName == null ? 'Choose Excel / CSV File' : 'Change File'),
                    ),
                    if (fileName != null)
                      StatusPill(
                        label: '$fileName (${rows.length} rows)',
                        fg: AppColors.billingFg,
                        bg: AppColors.billingBg,
                        dot: false,
                      ),
                    if (rows.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      const Text('If item exists:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'ADD', label: Text('Add Qty')),
                          ButtonSegment(value: 'SET', label: Text('Replace Qty')),
                        ],
                        selected: {duplicateMode},
                        onSelectionChanged: (s) => setS(() => duplicateMode = s.first),
                      ),
                      OutlinedButton.icon(
                        onPressed: importing
                            ? null
                            : () => setS(() {
                                  rows.add(_ImportRow(selected: true, name: '', quantity: 0, unit: 'kg'));
                                }),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('Add Row'),
                      ),
                    ],
                  ],
                ),

                // Column Mapping Strip (auto-detected, manually adjustable)
                if (headers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          'DETECTED COLUMNS:',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary, letterSpacing: 0.6),
                        ),
                        _colDropdown('Name *', headers, nameCol, (v) => setS(() {
                              nameCol = v;
                              rebuildPreviewRows();
                            })),
                        _colDropdown('Quantity *', headers, qtyCol, (v) => setS(() {
                              qtyCol = v;
                              rebuildPreviewRows();
                            })),
                        _colDropdown('Unit', headers, unitCol, (v) => setS(() {
                              unitCol = v;
                              rebuildPreviewRows();
                            })),
                        _colDropdown('Notes', headers, notesCol, (v) => setS(() {
                              notesCol = v;
                              rebuildPreviewRows();
                            })),
                        FilterChip(
                          label: const Text('First row is header', style: TextStyle(fontSize: 11.5)),
                          selected: hasHeaderRow,
                          onSelected: (v) => setS(() {
                            hasHeaderRow = v;
                            rebuildPreviewRows();
                          }),
                        ),
                      ],
                    ),
                  ),
                ],

                if (errorMsg != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEE2E2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline, color: AppColors.danger, size: 17),
                        const SizedBox(width: 8),
                        Expanded(child: Text(errorMsg!, style: const TextStyle(color: AppColors.danger, fontSize: 12.5, fontWeight: FontWeight.w600))),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                // Editable Preview Table
                Expanded(
                  child: rows.isEmpty
                      ? Container(
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: const EmptyStateView(
                            icon: Icons.table_chart_outlined,
                            title: 'Upload an Excel (.xlsx) or CSV file',
                            subtitle: 'Detected items will appear here in an editable table so you can change any quantity, unit, or name before adding to Raw Stock.',
                          ),
                        )
                      : Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Column(
                            children: [
                              // Header Row
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: const BoxDecoration(
                                  color: AppColors.background,
                                  borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
                                  border: Border(bottom: BorderSide(color: AppColors.border)),
                                ),
                                child: const Row(
                                  children: [
                                    SizedBox(width: 36),
                                    Expanded(flex: 3, child: Text('Item Name', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 8),
                                    SizedBox(width: 115, child: Text('Quantity', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 8),
                                    SizedBox(width: 90, child: Text('Unit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 8),
                                    Expanded(flex: 2, child: Text('Notes', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 8),
                                    SizedBox(width: 100, child: Text('Status', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 34),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: ListView.separated(
                                  itemCount: rows.length,
                                  separatorBuilder: (_, __) => const Divider(height: 1),
                                  itemBuilder: (_, idx) {
                                    final r = rows[idx];
                                    final existing = existingByLowerName[r.nameCtrl.text.trim().toLowerCase()];
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      child: Row(
                                        children: [
                                          SizedBox(
                                            width: 36,
                                            child: Checkbox(
                                              value: r.selected,
                                              onChanged: (v) => setS(() => r.selected = v ?? false),
                                            ),
                                          ),
                                          Expanded(
                                            flex: 3,
                                            child: TextField(
                                              controller: r.nameCtrl,
                                              decoration: const InputDecoration(
                                                hintText: 'Item name',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              ),
                                              onChanged: (_) => setS(() {}),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          SizedBox(
                                            width: 115,
                                            child: TextField(
                                              controller: r.qtyCtrl,
                                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                              inputFormatters: [
                                                FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}')),
                                              ],
                                              decoration: const InputDecoration(
                                                hintText: '0',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              ),
                                              onChanged: (_) => setS(() {}),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          SizedBox(
                                            width: 90,
                                            child: TextField(
                                              controller: r.unitCtrl,
                                              decoration: const InputDecoration(
                                                hintText: 'kg',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            flex: 2,
                                            child: TextField(
                                              controller: r.notesCtrl,
                                              decoration: const InputDecoration(
                                                hintText: 'Optional',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          SizedBox(
                                            width: 100,
                                            child: StatusPill(
                                              label: existing != null
                                                  ? (duplicateMode == 'ADD' ? 'Exists (+)' : 'Exists (=)')
                                                  : 'New',
                                              fg: existing != null ? AppColors.reservedFg : AppColors.billingFg,
                                              bg: existing != null ? AppColors.reservedBg : AppColors.billingBg,
                                              dot: false,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 34,
                                            child: IconButton(
                                              tooltip: 'Remove row',
                                              padding: EdgeInsets.zero,
                                              onPressed: () => setS(() {
                                                final removed = rows.removeAt(idx);
                                                removed.dispose();
                                              }),
                                              icon: const Icon(Icons.close, size: 17, color: AppColors.textSecondary),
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
            if (rows.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text(
                  '${selectedRows.length} selected ($newCount new, $existingCount existing)',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                ),
              ),
            TextButton(
              onPressed: importing ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              onPressed: (importing || selectedRows.isEmpty)
                  ? null
                  : () async {
                      // Validate selected rows
                      for (final r in selectedRows) {
                        if (r.nameCtrl.text.trim().isEmpty || r.unitCtrl.text.trim().isEmpty) {
                          setS(() => errorMsg = 'Every selected row must have an Item Name and Unit.');
                          return;
                        }
                        if (r.parsedQty < 0) {
                          setS(() => errorMsg = 'Enter a valid non-negative quantity for "${r.nameCtrl.text.trim()}".');
                          return;
                        }
                      }

                      setS(() {
                        importing = true;
                        errorMsg = null;
                      });
                      int created = 0;
                      int updated = 0;
                      final failures = <String>[];

                      for (final r in selectedRows) {
                        final name = r.nameCtrl.text.trim();
                        final unit = r.unitCtrl.text.trim();
                        final qty = r.parsedQty;
                        final notes = r.notesCtrl.text.trim();
                        final existing = existingByLowerName[name.toLowerCase()];

                        try {
                          if (existing == null) {
                            await api.post('/stock/raw', data: {
                              if (branchId != null) 'branchId': branchId,
                              'name': name,
                              'unit': unit,
                              'quantity': qty,
                              'notes': notes.isEmpty ? 'Imported from ${fileName ?? 'Excel'}' : notes,
                            });
                            created++;
                          } else {
                            if (duplicateMode == 'ADD' && qty == 0) {
                              continue; // nothing to add
                            }
                            await api.post('/stock/raw/${existing['id']}/adjust', data: {
                              if (branchId != null) 'branchId': branchId,
                              'action': duplicateMode,
                              'quantity': qty,
                              'reason': notes.isEmpty
                                  ? 'Excel import (${fileName ?? 'file'})'
                                  : notes,
                            });
                            updated++;
                          }
                        } catch (e) {
                          failures.add('$name: $e');
                        }
                      }

                      importedAny = created > 0 || updated > 0;
                      if (failures.isNotEmpty && ctx.mounted) {
                        setS(() {
                          importing = false;
                          errorMsg = 'Some rows failed:\n${failures.take(3).join('\n')}';
                        });
                        return;
                      }
                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                      }
                      if (context.mounted) {
                        showAppToast(
                          context,
                          'Imported raw stock: $created new item(s), $updated updated.',
                        );
                      }
                    },
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(importing ? 'Importing...' : 'Add to Raw Stock'),
            ),
          ],
        );
      },
    ),
  );

  clearImportRows();
  return importedAny;
}

Widget _colDropdown(
  String label,
  List<String> headers,
  int selected,
  ValueChanged<int> onChanged,
) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('$label: ', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
      DropdownButton<int>(
        value: selected,
        isDense: true,
        items: [
          const DropdownMenuItem(value: -1, child: Text('None', style: TextStyle(fontSize: 12))),
          ...headers.asMap().entries.map(
                (e) => DropdownMenuItem(
                  value: e.key,
                  child: Text(e.value, style: const TextStyle(fontSize: 12)),
                ),
              ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    ],
  );
}
