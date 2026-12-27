import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

class _BottleImportRow {
  _BottleImportRow({
    required this.selected,
    required String name,
    required this.trackingMode,
    required int? bottleSizeMl,
    required double quantity,
    required this.inputUnit,
    double? lowStockThreshold,
    String notes = '',
  })  : nameCtrl = TextEditingController(text: name),
        sizeCtrl = TextEditingController(text: bottleSizeMl != null && bottleSizeMl > 0 ? '$bottleSizeMl' : ''),
        qtyCtrl = TextEditingController(
          text: quantity == quantity.roundToDouble()
              ? quantity.round().toString()
              : quantity.toString(),
        ),
        lowCtrl = TextEditingController(
          text: lowStockThreshold != null && lowStockThreshold > 0
              ? (lowStockThreshold == lowStockThreshold.roundToDouble()
                  ? lowStockThreshold.round().toString()
                  : lowStockThreshold.toString())
              : '',
        ),
        notesCtrl = TextEditingController(text: notes);

  bool selected;
  String trackingMode; // ML | UNIT
  String inputUnit; // DEFAULT | BOTTLES
  final TextEditingController nameCtrl;
  final TextEditingController sizeCtrl;
  final TextEditingController qtyCtrl;
  final TextEditingController lowCtrl;
  final TextEditingController notesCtrl;

  int? get parsedSizeMl {
    final s = int.tryParse(sizeCtrl.text.trim());
    return (s != null && s > 0) ? s : null;
  }

  double get parsedQty => double.tryParse(qtyCtrl.text.trim()) ?? -1;

  double? get parsedLow {
    final t = lowCtrl.text.trim();
    if (t.isEmpty) return null;
    final v = double.tryParse(t);
    return (v != null && v >= 0) ? v : null;
  }

  /// Effective preview quantity in ml (when ML mode) or bottles/units (when UNIT mode).
  String get computedTotalLabel {
    final q = parsedQty;
    if (q < 0) return 'Invalid';
    if (trackingMode == 'ML') {
      if (inputUnit == 'BOTTLES') {
        final sz = parsedSizeMl;
        if (sz == null) return 'Need ml size';
        final total = q * sz;
        return '${total == total.roundToDouble() ? total.round() : total} ml';
      }
      return '${q == q.roundToDouble() ? q.round() : q} ml';
    }
    return '${q == q.roundToDouble() ? q.round() : q} btl';
  }

  void dispose() {
    nameCtrl.dispose();
    sizeCtrl.dispose();
    qtyCtrl.dispose();
    lowCtrl.dispose();
    notesCtrl.dispose();
  }
}

List<List<String>> _readSpreadsheetRows(Uint8List bytes, String ext) {
  if (ext == 'csv') {
    final content = utf8.decode(bytes, allowMalformed: true);
    final rows = <List<String>>[];
    for (final line in content.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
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
      if (cells.any((c) => c.isNotEmpty)) rows.add(cells);
    }
    return rows;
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
      if (cells.any((c) => c.trim().isNotEmpty)) rows.add(cells);
    }
    return rows;
  }
  throw Exception('Unsupported file format ".$ext". Please select an .xlsx or .csv file.');
}

int _detectCol(List<String> headers, List<String> keywords) {
  for (int i = 0; i < headers.length; i++) {
    final h = headers[i].trim().toLowerCase();
    if (h.isEmpty) continue;
    if (keywords.any((k) => h == k)) return i;
  }
  for (int i = 0; i < headers.length; i++) {
    final h = headers[i].trim().toLowerCase();
    if (h.isEmpty) continue;
    if (keywords.any((k) => h.contains(k))) return i;
  }
  return -1;
}

double _parseNumber(String raw) {
  final cleaned = raw.trim().replaceAll(',', '');
  final direct = double.tryParse(cleaned);
  if (direct != null) return direct;
  final m = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(cleaned);
  return m != null ? (double.tryParse(m.group(1) ?? '') ?? 0) : 0;
}

/// Independent Bottle Stock Excel / CSV Import dialog supporting both `ML` and `UNIT`
/// tracking modes, bottle size (ml), quantity in bottles or ml, and low-stock thresholds.
Future<bool> showBottleStockExcelImportDialog(
  BuildContext context, {
  required ApiClient api,
  required List<dynamic> existingBottleItems,
  String? branchId,
}) async {
  final existingByLowerName = <String, Map<String, dynamic>>{};
  for (final raw in existingBottleItems) {
    if (raw is Map<String, dynamic>) {
      final name = (raw['name'] as String?)?.trim().toLowerCase();
      if (name != null && name.isNotEmpty) existingByLowerName[name] = raw;
    }
  }

  String? fileName;
  List<List<String>> rawRows = [];
  List<String> headers = [];
  int nameCol = -1;
  int modeCol = -1;
  int sizeCol = -1;
  int qtyCol = -1;
  int lowCol = -1;
  int notesCol = -1;
  bool hasHeaderRow = true;
  String defaultInputUnit = 'DEFAULT'; // DEFAULT (ml/units) | BOTTLES
  String duplicateMode = 'ADD'; // ADD | SET
  String? errorMsg;
  bool importing = false;
  bool importedAny = false;
  final rows = <_BottleImportRow>[];

  void clearRows() {
    for (final r in rows) {
      r.dispose();
    }
    rows.clear();
  }

  void rebuildRows() {
    clearRows();
    if (rawRows.isEmpty) return;
    final startIdx = hasHeaderRow ? 1 : 0;
    for (int i = startIdx; i < rawRows.length; i++) {
      final cells = rawRows[i];
      String getCell(int idx) => (idx >= 0 && idx < cells.length) ? cells[idx].trim() : '';
      final name = getCell(nameCol);
      if (name.isEmpty) continue;

      final rawMode = getCell(modeCol).toUpperCase();
      final sizeRaw = getCell(sizeCol);
      final parsedSize = sizeRaw.isNotEmpty ? _parseNumber(sizeRaw).round() : null;
      final mode = rawMode.contains('UNIT') || rawMode.contains('CAN') || rawMode.contains('BTL')
          ? 'UNIT'
          : (rawMode.contains('ML') || (parsedSize != null && parsedSize > 0) ? 'ML' : 'UNIT');

      final rawQty = getCell(qtyCol);
      final parsedQty = _parseNumber(rawQty);
      final rawLow = getCell(lowCol);
      final parsedLow = rawLow.isNotEmpty ? _parseNumber(rawLow) : null;

      // Auto-detect if row cell explicitly wrote "bottles" vs "ml"
      final rowInputUnit = rawQty.toLowerCase().contains('ml')
          ? 'DEFAULT'
          : (rawQty.toLowerCase().contains('btl') || rawQty.toLowerCase().contains('bottle')
              ? 'BOTTLES'
              : defaultInputUnit);

      rows.add(
        _BottleImportRow(
          selected: true,
          name: name,
          trackingMode: mode,
          bottleSizeMl: (parsedSize != null && parsedSize > 0) ? parsedSize : (mode == 'ML' ? 750 : null),
          quantity: parsedQty < 0 ? 0 : parsedQty,
          inputUnit: mode == 'ML' ? rowInputUnit : 'DEFAULT',
          lowStockThreshold: parsedLow,
          notes: getCell(notesCol),
        ),
      );
    }
  }

  void autoDetect() {
    if (rawRows.isEmpty) return;
    final first = rawRows.first.map((c) => c.trim()).toList();
    final nIdx = _detectCol(first, ['bottle name', 'brand', 'liquor', 'drink', 'item name', 'product', 'name', 'item']);
    final mIdx = _detectCol(first, ['tracking mode', 'mode', 'track', 'type']);
    final sIdx = _detectCol(first, ['bottle size (ml)', 'bottle size', 'size ml', 'size (ml)', 'volume', 'ml size', 'capacity', 'size']);
    final qIdx = _detectCol(first, ['total ml', 'available ml', 'quantity', 'qty', 'bottles', 'stock', 'count', 'balance', 'ml']);
    final lIdx = _detectCol(first, ['low stock', 'low alert', 'threshold', 'min stock', 'reorder']);
    final noteIdx = _detectCol(first, ['notes', 'note', 'supplier', 'remark', 'remarks', 'category']);

    hasHeaderRow = nIdx >= 0 || sIdx >= 0 || qIdx >= 0;
    if (hasHeaderRow) {
      headers = [for (int i = 0; i < first.length; i++) first[i].isNotEmpty ? first[i] : 'Col ${i + 1}'];
      nameCol = nIdx >= 0 ? nIdx : 0;
      modeCol = mIdx;
      sizeCol = sIdx;
      qtyCol = (qIdx >= 0 && qIdx != sIdx) ? qIdx : -1;
      lowCol = lIdx;
      notesCol = noteIdx;
      // Auto-select BOTTLES input if the quantity header mentions "bottle"
      if (qtyCol >= 0 && first[qtyCol].toLowerCase().contains('bottle')) {
        defaultInputUnit = 'BOTTLES';
      } else {
        defaultInputUnit = 'DEFAULT';
      }
    } else {
      headers = [for (int i = 0; i < first.length; i++) 'Col ${i + 1}'];
      nameCol = 0;
      modeCol = -1;
      sizeCol = first.length > 2 ? 1 : -1;
      qtyCol = first.length > 2 ? 2 : (first.length > 1 ? 1 : -1);
      lowCol = -1;
      notesCol = first.length > 3 ? 3 : -1;
    }
    rebuildRows();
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
        setS(() => errorMsg = 'The selected file has no data rows.');
        return;
      }
      setS(() {
        fileName = file.name;
        rawRows = parsed;
        errorMsg = null;
        autoDetect();
      });
    } catch (e) {
      setS(() => errorMsg = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> saveTemplate() async {
    const csv = 'Bottle Name,Tracking Mode,Bottle Size (ml),Quantity,Low Stock,Notes\n'
        'Black Label,ML,750,3750,750,5 full bottles\n'
        'Absolut Vodka,ML,1000,2000,500,Bar stock\n'
        'Kingfisher Beer,UNIT,650,24,6,Chiller\n'
        'Bacardi White,ML,750,1500,300,2 full bottles\n';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Bottle Stock Template CSV',
      fileName: 'bottle_stock_template.csv',
      type: FileType.custom,
      allowedExtensions: const ['csv'],
    );
    if (path != null) {
      await File(path).writeAsString(csv);
      if (context.mounted) showAppToast(context, 'Bottle template saved to $path');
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
                  color: AppColors.reservedBg,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.liquor_rounded, color: AppColors.reservedFg, size: 20),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Import Bottle Stock from Excel / CSV', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(
                      'Independent bottle inventory with ML / UNIT mode, bottle size (ml), and editable quantities.',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: importing ? null : saveTemplate,
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('Sample Template'),
              ),
            ],
          ),
          content: SizedBox(
            width: 980,
            height: 540,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                        label: '$fileName (${rows.length} bottles)',
                        fg: AppColors.billingFg,
                        bg: AppColors.billingBg,
                        dot: false,
                      ),
                    if (rows.isNotEmpty) ...[
                      const Text('ML qty is in:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'DEFAULT', label: Text('ml')),
                          ButtonSegment(value: 'BOTTLES', label: Text('Bottles')),
                        ],
                        selected: {defaultInputUnit},
                        onSelectionChanged: (s) => setS(() {
                          defaultInputUnit = s.first;
                          for (final r in rows) {
                            if (r.trackingMode == 'ML') r.inputUnit = defaultInputUnit;
                          }
                        }),
                      ),
                      const Text('If exists:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'ADD', label: Text('Add')),
                          ButtonSegment(value: 'SET', label: Text('Replace')),
                        ],
                        selected: {duplicateMode},
                        onSelectionChanged: (s) => setS(() => duplicateMode = s.first),
                      ),
                      OutlinedButton.icon(
                        onPressed: importing
                            ? null
                            : () => setS(() {
                                  rows.add(
                                    _BottleImportRow(
                                      selected: true,
                                      name: '',
                                      trackingMode: 'ML',
                                      bottleSizeMl: 750,
                                      quantity: 0,
                                      inputUnit: defaultInputUnit,
                                    ),
                                  );
                                }),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('Add Row'),
                      ),
                    ],
                  ],
                ),

                if (headers.isNotEmpty) ...[
                  const SizedBox(height: 10),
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
                          'COLUMNS:',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary),
                        ),
                        _bColDrop('Name *', headers, nameCol, (v) => setS(() { nameCol = v; rebuildRows(); })),
                        _bColDrop('Mode', headers, modeCol, (v) => setS(() { modeCol = v; rebuildRows(); })),
                        _bColDrop('Size (ml)', headers, sizeCol, (v) => setS(() { sizeCol = v; rebuildRows(); })),
                        _bColDrop('Qty *', headers, qtyCol, (v) => setS(() { qtyCol = v; rebuildRows(); })),
                        _bColDrop('Low Stock', headers, lowCol, (v) => setS(() { lowCol = v; rebuildRows(); })),
                        _bColDrop('Notes', headers, notesCol, (v) => setS(() { notesCol = v; rebuildRows(); })),
                      ],
                    ),
                  ),
                ],

                if (errorMsg != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: const Color(0xFFFEE2E2), borderRadius: BorderRadius.circular(8)),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline, color: AppColors.danger, size: 17),
                        const SizedBox(width: 8),
                        Expanded(child: Text(errorMsg!, style: const TextStyle(color: AppColors.danger, fontSize: 12.5, fontWeight: FontWeight.w600))),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 10),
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
                            icon: Icons.liquor_outlined,
                            title: 'Upload a Bottle Stock Excel (.xlsx) or CSV file',
                            subtitle: 'Automatically detects bottle name, tracking mode (ML / UNIT), bottle size (ml), quantity, and low-stock alert. You can edit every field before saving.',
                          ),
                        )
                      : Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Column(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: const BoxDecoration(
                                  color: AppColors.background,
                                  borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
                                  border: Border(bottom: BorderSide(color: AppColors.border)),
                                ),
                                child: const Row(
                                  children: [
                                    SizedBox(width: 34),
                                    Expanded(flex: 3, child: Text('Bottle Name', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 86, child: Text('Mode', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 84, child: Text('Size (ml)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 96, child: Text('Qty', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 90, child: Text('Total Stock', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 78, child: Text('Low Alert', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 6),
                                    SizedBox(width: 78, child: Text('Status', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                                    SizedBox(width: 30),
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
                                            width: 34,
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
                                                hintText: 'Brand / Bottle',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                              ),
                                              onChanged: (_) => setS(() {}),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 86,
                                            child: DropdownButtonFormField<String>(
                                              initialValue: r.trackingMode,
                                              isExpanded: true,
                                              decoration: const InputDecoration(
                                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                              ),
                                              items: const [
                                                DropdownMenuItem(value: 'ML', child: Text('ML', style: TextStyle(fontSize: 12))),
                                                DropdownMenuItem(value: 'UNIT', child: Text('UNIT', style: TextStyle(fontSize: 12))),
                                              ],
                                              onChanged: (v) => setS(() {
                                                r.trackingMode = v ?? 'ML';
                                                r.inputUnit = r.trackingMode == 'ML' ? defaultInputUnit : 'DEFAULT';
                                              }),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 84,
                                            child: TextField(
                                              controller: r.sizeCtrl,
                                              keyboardType: TextInputType.number,
                                              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                              decoration: const InputDecoration(
                                                hintText: '750',
                                                suffixText: 'ml',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                              ),
                                              onChanged: (_) => setS(() {}),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 96,
                                            child: TextField(
                                              controller: r.qtyCtrl,
                                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                              inputFormatters: [
                                                FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}')),
                                              ],
                                              decoration: InputDecoration(
                                                hintText: '0',
                                                suffixText: r.trackingMode == 'ML'
                                                    ? (r.inputUnit == 'BOTTLES' ? 'btl' : 'ml')
                                                    : 'btl',
                                                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                              ),
                                              onChanged: (_) => setS(() {}),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 90,
                                            child: Text(
                                              r.computedTotalLabel,
                                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.navyDark),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 78,
                                            child: TextField(
                                              controller: r.lowCtrl,
                                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                              decoration: const InputDecoration(
                                                hintText: 'opt',
                                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SizedBox(
                                            width: 78,
                                            child: StatusPill(
                                              label: existing != null
                                                  ? (duplicateMode == 'ADD' ? 'Add' : 'Set')
                                                  : 'New',
                                              fg: existing != null ? AppColors.reservedFg : AppColors.billingFg,
                                              bg: existing != null ? AppColors.reservedBg : AppColors.billingBg,
                                              dot: false,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 30,
                                            child: IconButton(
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
            TextButton(onPressed: importing ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: (importing || selectedRows.isEmpty)
                  ? null
                  : () async {
                      for (final r in selectedRows) {
                        if (r.nameCtrl.text.trim().isEmpty) {
                          setS(() => errorMsg = 'Every selected row needs a Bottle Name.');
                          return;
                        }
                        if (r.parsedQty < 0) {
                          setS(() => errorMsg = 'Invalid quantity for "${r.nameCtrl.text.trim()}".');
                          return;
                        }
                        if (r.trackingMode == 'ML' && r.inputUnit == 'BOTTLES' && r.parsedSizeMl == null) {
                          setS(() => errorMsg = 'Bottle size (ml) is required for "${r.nameCtrl.text.trim()}" when entering quantity in bottles.');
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
                        final qty = r.parsedQty;
                        final existing = existingByLowerName[name.toLowerCase()];
                        try {
                          if (existing == null) {
                            await api.post('/stock/bottle', data: {
                              if (branchId != null) 'branchId': branchId,
                              'name': name,
                              'trackingMode': r.trackingMode,
                              if (r.parsedSizeMl != null) 'bottleSizeMl': r.parsedSizeMl,
                              'quantity': qty,
                              'inputUnit': r.trackingMode == 'ML' ? r.inputUnit : 'DEFAULT',
                              if (r.parsedLow != null) 'lowStockThreshold': r.parsedLow,
                              'notes': r.notesCtrl.text.trim().isEmpty
                                  ? 'Imported from ${fileName ?? 'Excel'}'
                                  : r.notesCtrl.text.trim(),
                            });
                            created++;
                          } else {
                            if (duplicateMode == 'ADD' && qty == 0) continue;
                            await api.post('/stock/bottle/${existing['id']}/adjust', data: {
                              if (branchId != null) 'branchId': branchId,
                              'action': duplicateMode,
                              'quantity': qty,
                              'inputUnit': (existing['tracking_mode'] == 'ML') ? r.inputUnit : 'DEFAULT',
                              'reason': r.notesCtrl.text.trim().isEmpty
                                  ? 'Bottle Excel import (${fileName ?? 'file'})'
                                  : r.notesCtrl.text.trim(),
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
                          errorMsg = 'Some bottles failed:\n${failures.take(3).join('\n')}';
                        });
                        return;
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        showAppToast(context, 'Imported bottle stock: $created new, $updated updated.');
                      }
                    },
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(importing ? 'Importing...' : 'Add to Bottle Stock'),
            ),
          ],
        );
      },
    ),
  );

  clearRows();
  return importedAny;
}

Widget _bColDrop(String label, List<String> headers, int selected, ValueChanged<int> onChanged) {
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
                (e) => DropdownMenuItem(value: e.key, child: Text(e.value, style: const TextStyle(fontSize: 12))),
              ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    ],
  );
}
