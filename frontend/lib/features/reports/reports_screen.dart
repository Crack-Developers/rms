import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import 'stock_management_section.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String _view = 'sales'; // sales | waste | bills
  String _preset = 'today'; // today | yesterday | custom
  String _serviceType = 'ALL';
  String _search = '';
  String? _fromDate;
  String? _toDate;

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _salesData;
  List<dynamic> _wasteEvents = [];
  List<dynamic> _bills = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Map<String, dynamic> get _queryParams {
    final q = <String, dynamic>{
      'preset': _preset,
      'serviceType': _serviceType,
    };
    if (_preset == 'custom' && _fromDate != null && _toDate != null) {
      q['fromDate'] = _fromDate;
      q['toDate'] = _toDate;
    }
    if (_search.trim().isNotEmpty) q['search'] = _search.trim();
    return q;
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final results = await Future.wait([
        api.get('/reports/sales', query: _queryParams),
        api.get('/reports/waste/events', query: _queryParams),
        api.get('/reports/bills', query: _queryParams),
      ]);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _salesData = results[0];
          _wasteEvents = (results[1]['events'] as List<dynamic>?) ?? [];
          _bills = (results[2]['bills'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.toString(); });
    }
  }

  Future<void> _pickCustomRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (range != null) {
      setState(() {
        _preset = 'custom';
        _fromDate = DateFormat('yyyy-MM-dd').format(range.start);
        _toDate = DateFormat('yyyy-MM-dd').format(range.end);
      });
      await _load();
    }
  }

  Future<void> _exportCsv() async {
    final buf = StringBuffer();
    if (_view == 'waste') {
      buf.writeln('Dish,Portion,Quantity,Waste Value (INR),Reason,Cancelled By,Date');
      for (final w in _wasteEvents) {
        buf.writeln(
          '"${w['dish_name']}","${w['portion_name']}",${w['quantity']},${((w['waste_value'] as int) / 100).toStringAsFixed(2)},"${w['reason'] ?? ''}","${w['cancelled_by_name'] ?? ''}","${w['business_date']}"',
        );
      }
    } else if (_view == 'bills') {
      buf.writeln('Bill Number,Date,Table,Order,Subtotal,Tax,Grand Total,Status');
      for (final b in _bills) {
        buf.writeln(
          '"${b['bill_number'] ?? 'DRAFT'}","${b['business_date']}","${b['table_number'] ?? '-'}","${b['order_number']}",${((b['subtotal'] as int) / 100).toStringAsFixed(2)},${(((b['cgst_amount'] as int) + (b['sgst_amount'] as int)) / 100).toStringAsFixed(2)},${((b['grand_total'] as int) / 100).toStringAsFixed(2)},"${b['status']}"',
        );
      }
    } else {
      buf.writeln('Dish,Portion,Qty Sold,Revenue (INR),Avg Price (INR)');
      final dishes = (_salesData?['dishes'] as List<dynamic>?) ?? [];
      for (final d in dishes) {
        buf.writeln(
          '"${d['dish_name']}","${d['portion_name']}",${d['qty_sold']},${((d['revenue'] as int) / 100).toStringAsFixed(2)},${(((d['avg_price'] as num?) ?? 0) / 100).toStringAsFixed(2)}',
        );
      }
    }

    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Export $_view report as CSV',
      fileName: 'campbee-$_view-${_salesData?['fromDate'] ?? 'report'}.csv',
    );
    if (path != null) {
      await File(path).writeAsString(buf.toString());
      if (mounted) showAppToast(context, 'CSV exported to $path');
    }
  }

  Future<void> _openArchiveDialog() async {
    final from = (_salesData?['fromDate'] as String?) ?? DateFormat('yyyy-MM-dd').format(DateTime.now());
    final to = (_salesData?['toDate'] as String?) ?? from;
    final preview = await ref.read(apiClientProvider).get('/reports/archive/preview', query: {
      'fromDate': from,
      'toDate': to,
    });
    if (!mounted) return;
    final history = (preview['history'] as List<dynamic>?) ?? [];

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Archive Reporting Period'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Period: $from to $to\nSettled bills: ${preview['bill_count']} · Total: ${formatPaise(preview['grand_total'])}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 14),
              const Text('ARCHIVE HISTORY', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
              const SizedBox(height: 6),
              SizedBox(
                height: 160,
                child: history.isEmpty
                    ? const Center(child: Text('No archived periods yet', style: TextStyle(color: AppColors.textSecondary)))
                    : ListView.builder(
                        itemCount: history.length,
                        itemBuilder: (_, i) {
                          final h = history[i];
                          return ListTile(
                            dense: true,
                            title: Text('${h['from_date']} → ${h['to_date']}'),
                            subtitle: Text('${h['bill_count']} bills · ${formatPaise(h['grand_total'])} · by ${h['archived_by_name']}'),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ElevatedButton(
            onPressed: () async {
              await ref.read(apiClientProvider).post('/reports/archive', data: {
                'fromDate': from,
                'toDate': to,
              });
              await _load();
              if (ctx.mounted) {
                Navigator.pop(ctx);
                showAppToast(ctx, 'Period archived');
              }
            },
            child: const Text('Archive Period'),
          ),
        ],
      ),
    );
  }

  Future<void> _refundBillDialog(Map<String, dynamic> bill) async {
    final amtCtrl = TextEditingController(text: (((bill['grand_total'] as int?) ?? 0) / 100).toStringAsFixed(2));
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Refund ${bill['bill_number']}'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: amtCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Refund amount (₹) *')),
              const SizedBox(height: 10),
              TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'Refund reason *')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Issue Refund'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        final paise = ((double.tryParse(amtCtrl.text.trim()) ?? 0) * 100).round();
        await ref.read(apiClientProvider).post('/bills/${bill['id']}/refund', data: {
          'amount': paise,
          'reason': reasonCtrl.text.trim(),
          'issueCreditNote': true,
        });
        await _load();
        if (mounted) showAppToast(context, 'Refund & credit note recorded');
      } catch (e) {
        if (mounted) showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = (_salesData?['summary'] as Map<String, dynamic>?) ?? {};
    final paymentBreakdown = (_salesData?['paymentBreakdown'] as List<dynamic>?) ?? [];
    final dishes = (_salesData?['dishes'] as List<dynamic>?) ?? [];

    return Column(
      children: [
        // Filter Toolbar
        Container(
          color: AppColors.surface,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Row(
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'sales', label: Text('Sales')),
                  ButtonSegment(value: 'waste', label: Text('Waste')),
                  ButtonSegment(value: 'bills', label: Text('Bills')),
                ],
                selected: {_view},
                onSelectionChanged: (s) => setState(() => _view = s.first),
              ),
              const SizedBox(width: 12),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'custom') {
                    await _pickCustomRange();
                  } else {
                    setState(() => _preset = v);
                    await _load();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'today', child: Text('Today')),
                  PopupMenuItem(value: 'yesterday', child: Text('Yesterday')),
                  PopupMenuItem(value: 'custom', child: Text('Custom range...')),
                ],
                child: OutlinedButton.icon(
                  onPressed: null,
                  icon: const Icon(Icons.calendar_today_outlined, size: 15),
                  label: Text(
                    _preset == 'custom' && _fromDate != null
                        ? '$_fromDate → $_toDate'
                        : (_preset == 'yesterday' ? 'Yesterday' : 'Today'),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              DropdownButton<String>(
                value: _serviceType,
                items: const [
                  DropdownMenuItem(value: 'ALL', child: Text('All Service Types')),
                  DropdownMenuItem(value: 'DINE_IN', child: Text('Dine-in')),
                  DropdownMenuItem(value: 'TAKEAWAY', child: Text('Takeaway')),
                  DropdownMenuItem(value: 'DELIVERY', child: Text('Delivery')),
                ],
                onChanged: (v) {
                  setState(() => _serviceType = v ?? 'ALL');
                  _load();
                },
              ),
              const Spacer(),
              SizedBox(
                width: 270,
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Search dishes or bills...',
                    prefixIcon: Icon(Icons.search, size: 17),
                  ),
                  onChanged: (v) {
                    _search = v;
                    _load();
                  },
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _openArchiveDialog,
                icon: const Icon(Icons.inventory_2_outlined, size: 17, color: AppColors.goldHover),
                label: const Text('Export & archive'),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: _exportCsv,
                icon: const Icon(Icons.download_outlined, size: 17),
                label: const Text('Export CSV'),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading analytics...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _load)
                  : _view == 'sales'
                      ? _buildSalesView(summary, paymentBreakdown, dishes)
                      : _view == 'waste'
                          ? _buildWasteView()
                          : _buildBillsView(),
        ),
      ],
    );
  }

  Widget _buildSalesView(Map<String, dynamic> summary, List<dynamic> paymentBreakdown, List<dynamic> dishes) {
    final billCount = (summary['settled_bill_count'] as int?) ?? 0;
    if (billCount == 0 && dishes.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(18),
        children: const [
          Card(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: EmptyStateView(
                icon: Icons.restaurant,
                title: 'NOTHING SOLD IN THIS PERIOD',
                subtitle: 'Revenue counts settled orders only, so a table still sitting or merely billed has not landed here yet.',
              ),
            ),
          ),
          SizedBox(height: 20),
          StockManagementSection(),
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _KpiCard('Net Revenue', formatPaise(summary['net_revenue']), Icons.currency_rupee),
            _KpiCard('Settled Bills', '$billCount', Icons.receipt_long_outlined),
            _KpiCard('Orders', '${summary['order_count'] ?? 0}', Icons.table_bar_outlined),
            _KpiCard('Avg Order Value', formatPaise(summary['average_order_value']), Icons.trending_up),
            _KpiCard('Discounts', formatPaise(summary['discount_total']), Icons.discount_outlined),
            _KpiCard('Taxes (GST)', formatPaise(summary['tax_total']), Icons.account_balance_outlined),
          ],
        ),
        const SizedBox(height: 18),
        if (paymentBreakdown.isNotEmpty) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('PAYMENT BREAKDOWN', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 24,
                    runSpacing: 8,
                    children: paymentBreakdown.map((p) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p['method'] as String, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                            Text(
                              '${formatPaise(p['net_amount'])} (${p['transaction_count']} tx)',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                            ),
                          ],
                        )).toList(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('DISH PERFORMANCE', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                const SizedBox(height: 10),
                DataTable(
                  columns: const [
                    DataColumn(label: Text('Dish')),
                    DataColumn(label: Text('Portion')),
                    DataColumn(label: Text('Qty Sold'), numeric: true),
                    DataColumn(label: Text('Avg Price'), numeric: true),
                    DataColumn(label: Text('Revenue'), numeric: true),
                  ],
                  rows: dishes.map((d) => DataRow(cells: [
                        DataCell(Text(d['dish_name'] as String, style: const TextStyle(fontWeight: FontWeight.w600))),
                        DataCell(Text(d['portion_name'] as String)),
                        DataCell(Text('${d['qty_sold']}')),
                        DataCell(Text(formatPaise(d['avg_price']))),
                        DataCell(Text(formatPaise(d['revenue']), style: const TextStyle(fontWeight: FontWeight.w700))),
                      ])).toList(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        const StockManagementSection(),
      ],
    );
  }

  Widget _buildWasteView() {
    if (_wasteEvents.isEmpty) {
      return const EmptyStateView(
        icon: Icons.delete_sweep_outlined,
        title: 'No waste events in this period',
        subtitle: 'Cancelled fired KOT items appear here with reason and staff attribution.',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          child: DataTable(
            columns: const [
              DataColumn(label: Text('Dish')),
              DataColumn(label: Text('Portion')),
              DataColumn(label: Text('Qty'), numeric: true),
              DataColumn(label: Text('Waste Value'), numeric: true),
              DataColumn(label: Text('Reason')),
              DataColumn(label: Text('Cancelled By')),
              DataColumn(label: Text('Date')),
            ],
            rows: _wasteEvents.map((w) => DataRow(cells: [
                  DataCell(Text(w['dish_name'] as String, style: const TextStyle(fontWeight: FontWeight.w600))),
                  DataCell(Text(w['portion_name'] as String)),
                  DataCell(Text('${w['quantity']}')),
                  DataCell(Text(formatPaise(w['waste_value']))),
                  DataCell(Text((w['reason'] as String?) ?? '-')),
                  DataCell(Text((w['cancelled_by_name'] as String?) ?? '-')),
                  DataCell(Text(w['business_date'] as String)),
                ])).toList(),
          ),
        ),
        const SizedBox(height: 20),
        const StockManagementSection(),
      ],
    );
  }

  Widget _buildBillsView() {
    if (_bills.isEmpty) {
      return const EmptyStateView(
        icon: Icons.receipt_long_outlined,
        title: 'No bills in this period',
        subtitle: 'Drafts, issued invoices, settled bills, and credit notes appear here.',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          child: DataTable(
            columns: const [
              DataColumn(label: Text('Bill No')),
              DataColumn(label: Text('Date')),
              DataColumn(label: Text('Table')),
              DataColumn(label: Text('Subtotal'), numeric: true),
              DataColumn(label: Text('Tax'), numeric: true),
              DataColumn(label: Text('Grand Total'), numeric: true),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Actions')),
            ],
            rows: _bills.map((b) {
              final st = b['status'] as String;
              final canRefund = (st == 'PAID' || st == 'PARTIALLY_REFUNDED') && b['is_credit_note'] == 0;
              return DataRow(cells: [
                DataCell(Text((b['bill_number'] as String?) ?? 'DRAFT', style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Text(b['business_date'] as String)),
                DataCell(Text((b['table_number'] as String?) ?? (b['service_type'] as String))),
                DataCell(Text(formatPaise(b['subtotal']))),
                DataCell(Text(formatPaise((b['cgst_amount'] as int) + (b['sgst_amount'] as int)))),
                DataCell(Text(formatPaise(b['grand_total']), style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(StatusPill(
                  label: st,
                  fg: st == 'PAID' ? AppColors.availableFg : (st == 'VOIDED' || st == 'REFUNDED' ? AppColors.onHoldFg : AppColors.billingFg),
                  bg: st == 'PAID' ? AppColors.availableBg : (st == 'VOIDED' || st == 'REFUNDED' ? AppColors.onHoldBg : AppColors.billingBg),
                )),
                DataCell(
                  canRefund
                      ? TextButton(
                          onPressed: () => _refundBillDialog(b as Map<String, dynamic>),
                          child: const Text('Refund'),
                        )
                      : const Text('—'),
                ),
              ]);
            }).toList(),
          ),
        ),
        const SizedBox(height: 20),
        const StockManagementSection(),
      ],
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard(this.label, this.value, this.icon);
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 255,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.goldSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 19, color: AppColors.goldHover),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
