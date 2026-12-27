import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

class PrintersScreen extends ConsumerStatefulWidget {
  const PrintersScreen({super.key});

  @override
  ConsumerState<PrintersScreen> createState() => _PrintersScreenState();
}

class _PrintersScreenState extends ConsumerState<PrintersScreen> with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  bool _loading = true;
  bool _scanning = false;
  List<dynamic> _printers = [];
  List<dynamic> _discoveredUsb = [];
  List<dynamic> _jobs = [];
  List<dynamic> _categories = [];
  List<dynamic> _sections = [];
  Timer? _queueTimer;
  StreamSubscription<RealtimeEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    _loadAll();
    _queueTimer = Timer.periodic(const Duration(seconds: 4), (_) => _refreshJobs());
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (evt.name == 'kot:print_result' || evt.name == 'printer:changed') {
        _loadAll(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _queueTimer?.cancel();
    _sub?.cancel();
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final results = await Future.wait([
        api.get('/printers'),
        api.get('/print-jobs', query: {'limit': '60'}),
        api.get('/categories'),
        api.get('/sections'),
      ]);
      if (mounted) {
        setState(() {
          _loading = false;
          _printers = (results[0]['printers'] as List<dynamic>?) ?? [];
          _jobs = (results[1]['jobs'] as List<dynamic>?) ?? [];
          _categories = (results[2]['categories'] as List<dynamic>?) ?? [];
          _sections = (results[3]['sections'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _refreshJobs() async {
    try {
      final res = await ref.read(apiClientProvider).get('/print-jobs', query: {'limit': '60'});
      if (mounted) setState(() => _jobs = (res['jobs'] as List<dynamic>?) ?? []);
    } catch (_) {}
  }

  Future<void> _scanUsb() async {
    setState(() => _scanning = true);
    try {
      final res = await ref.read(apiClientProvider).get('/printers/discover');
      if (mounted) {
        setState(() => _discoveredUsb = (res['usbPrinters'] as List<dynamic>?) ?? []);
        showAppToast(context, 'Found ${_discoveredUsb.length} USB/OS printer(s)');
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _openAddPrinterDialog({
    required String connectionType,
    Map<String, dynamic>? existing,
    String? prefillName,
    String? prefillUsb,
  }) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: (existing?['name'] as String?) ?? prefillName ?? '');
    final usbCtrl = TextEditingController(text: (existing?['usb_identifier'] as String?) ?? prefillUsb ?? '');
    final ipCtrl = TextEditingController(text: (existing?['ip_address'] as String?) ?? '');
    final portCtrl = TextEditingController(text: existing?['port'] != null ? '${existing!['port']}' : '9100');
    String role = (existing?['role'] as String?) ?? 'KOT_AND_BILL';
    int paperWidth = (existing?['paper_width_mm'] as int?) ?? 80;
    bool defKot = existing?['is_default_kot'] == 1;
    bool defBill = existing?['is_default_bill'] == 1;
    final selectedCats = <String>{
      ...((existing?['categoryIds'] as List<dynamic>?)?.map((e) => e.toString()) ?? const <String>[]),
    };
    final selectedSecs = <String>{
      ...((existing?['sectionIds'] as List<dynamic>?)?.map((e) => e.toString()) ?? const <String>[]),
    };

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? 'Edit $connectionType Printer' : 'Add $connectionType Printer'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Printer Name *')),
                  const SizedBox(height: 10),
                  if (connectionType == 'USB')
                    TextField(controller: usbCtrl, decoration: const InputDecoration(labelText: 'OS Printer / Device Path *'))
                  else
                    Row(
                      children: [
                        Expanded(flex: 3, child: TextField(controller: ipCtrl, decoration: const InputDecoration(labelText: 'IP Address *'))),
                        const SizedBox(width: 10),
                        Expanded(child: TextField(controller: portCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Port'))),
                      ],
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: role,
                          decoration: const InputDecoration(labelText: 'Printer Role'),
                          items: const [
                            DropdownMenuItem(value: 'KOT_AND_BILL', child: Text('KOT & Bill')),
                            DropdownMenuItem(value: 'KOT_ONLY', child: Text('KOT Only')),
                            DropdownMenuItem(value: 'RECEIPT_ONLY', child: Text('Receipt Only')),
                          ],
                          onChanged: (v) => setS(() => role = v ?? 'KOT_AND_BILL'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: [58, 76, 80].contains(paperWidth) ? paperWidth : 80,
                          decoration: const InputDecoration(labelText: 'Paper Width'),
                          items: const [
                            DropdownMenuItem(value: 58, child: Text('58 mm (26 cols)')),
                            DropdownMenuItem(value: 76, child: Text('76 mm (30 cols)')),
                            DropdownMenuItem(value: 80, child: Text('80 mm (32 cols)')),
                          ],
                          onChanged: (v) => setS(() => paperWidth = v ?? 80),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (role != 'RECEIPT_ONLY')
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Set as default KOT printer'),
                      value: defKot,
                      onChanged: (v) => setS(() => defKot = v ?? false),
                    ),
                  if (role != 'KOT_ONLY')
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Set as default Bill printer'),
                      value: defBill,
                      onChanged: (v) => setS(() => defBill = v ?? false),
                    ),
                  if (_categories.isNotEmpty && role != 'RECEIPT_ONLY') ...[
                    const SizedBox(height: 8),
                    const Text('Route Categories:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    Wrap(
                      spacing: 6,
                      children: _categories.map((c) {
                        final cid = c['id'] as String;
                        return FilterChip(
                          label: Text(c['name'] as String),
                          selected: selectedCats.contains(cid),
                          onSelected: (sel) => setS(() => sel ? selectedCats.add(cid) : selectedCats.remove(cid)),
                        );
                      }).toList(),
                    ),
                  ],
                  if (_sections.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    const Text('Route Sections:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    Wrap(
                      spacing: 6,
                      children: _sections.map((s) {
                        final sid = s['id'] as String;
                        return FilterChip(
                          label: Text(s['name'] as String),
                          selected: selectedSecs.contains(sid),
                          onSelected: (sel) => setS(() => sel ? selectedSecs.add(sid) : selectedSecs.remove(sid)),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                try {
                  final payload = {
                    'name': nameCtrl.text.trim(),
                    'connectionType': connectionType,
                    'usbIdentifier': connectionType == 'USB' ? usbCtrl.text.trim() : null,
                    'ipAddress': connectionType == 'LAN' ? ipCtrl.text.trim() : null,
                    'port': int.tryParse(portCtrl.text) ?? 9100,
                    'role': role,
                    'paperWidthMm': paperWidth,
                    'isDefaultKot': defKot,
                    'isDefaultBill': defBill,
                    'categoryIds': selectedCats.toList(),
                    'sectionIds': selectedSecs.toList(),
                  };
                  if (isEdit) {
                    await ref.read(apiClientProvider).patch('/printers/${existing['id']}', data: payload);
                  } else {
                    await ref.read(apiClientProvider).post('/printers', data: payload);
                  }
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                }
              },
              child: Text(isEdit ? 'Save Changes' : 'Save Printer'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await _loadAll();
  }

  @override
  Widget build(BuildContext context) {
    final usbSaved = _printers.where((p) => p['connection_type'] == 'USB').toList();
    final lanSaved = _printers.where((p) => p['connection_type'] == 'LAN').toList();

    return Column(
      children: [
        Container(
          color: AppColors.navyDark,
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
          child: Column(
            children: [
              Row(
                children: [
                  const Icon(Icons.print_outlined, color: AppColors.gold),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Printers', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
                      Text(
                        'Connect over USB, or by address on the branch network',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12.5),
                      ),
                    ],
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    onPressed: _scanning ? null : _scanUsb,
                    icon: const Icon(Icons.refresh, size: 17),
                    label: Text(_scanning ? 'Scanning...' : 'Scan USB'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: TabBar(
                  controller: _tabCtrl,
                  isScrollable: true,
                  indicatorColor: AppColors.gold,
                  labelColor: AppColors.gold,
                  unselectedLabelColor: Colors.white70,
                  tabs: const [
                    Tab(icon: Icon(Icons.usb, size: 17), text: 'USB / Auto-detect'),
                    Tab(icon: Icon(Icons.lan_outlined, size: 17), text: 'Network'),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading printers...')
              : Row(
                  children: [
                    // Left Printers Panel
                    Expanded(
                      flex: 6,
                      child: TabBarView(
                        controller: _tabCtrl,
                        children: [
                          _buildUsbTab(usbSaved),
                          _buildNetworkTab(lanSaved),
                        ],
                      ),
                    ),
                    // Right Print Queue Panel
                    Expanded(
                      flex: 4,
                      child: Container(
                        decoration: const BoxDecoration(
                          color: AppColors.surface,
                          border: Border(left: BorderSide(color: AppColors.border)),
                        ),
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              child: Row(
                                children: [
                                  const Text(
                                    'PRINT QUEUE',
                                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.0, color: AppColors.textSecondary),
                                  ),
                                  const Spacer(),
                                  IconButton(
                                    onPressed: _refreshJobs,
                                    icon: const Icon(Icons.refresh, size: 18),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(),
                            Expanded(
                              child: _jobs.isEmpty
                                  ? const EmptyStateView(
                                      icon: Icons.print_disabled_outlined,
                                      title: 'Nothing has been printed yet.',
                                      subtitle: 'KOTs, bills, and test tickets will appear here.',
                                    )
                                  : ListView.separated(
                                      padding: const EdgeInsets.all(12),
                                      itemCount: _jobs.length,
                                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                                      itemBuilder: (_, idx) {
                                        final job = _jobs[idx] as Map<String, dynamic>;
                                        final st = job['status'] as String;
                                        final isFailed = st == 'FAILED';
                                        final isPrinted = st == 'PRINTED';

                                        return Card(
                                          child: Padding(
                                            padding: const EdgeInsets.all(10),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Row(
                                                        children: [
                                                          Text('${job['job_type']} Job', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                                          const SizedBox(width: 8),
                                                          StatusPill(
                                                            label: st,
                                                            fg: isPrinted ? AppColors.availableFg : (isFailed ? AppColors.onHoldFg : AppColors.occupiedFg),
                                                            bg: isPrinted ? AppColors.availableBg : (isFailed ? AppColors.onHoldBg : AppColors.occupiedBg),
                                                          ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 3),
                                                      Text(
                                                        'Printer: ${job['printer_name'] ?? 'Unassigned'} · Attempts: ${job['attempts']} · ${formatIstTime(job['created_at'] as String?)}',
                                                        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                                      ),
                                                      if ((job['last_error'] as String?)?.isNotEmpty == true)
                                                        Text(
                                                          job['last_error'] as String,
                                                          style: const TextStyle(fontSize: 11.5, color: AppColors.danger),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                if (isFailed || st == 'REPRINT_NEEDED')
                                                  OutlinedButton(
                                                    onPressed: () async {
                                                      await ref.read(apiClientProvider).post('/print-jobs/${job['id']}/retry');
                                                      await _refreshJobs();
                                                    },
                                                    child: const Text('Retry'),
                                                  ),
                                              ],
                                            ),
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
      ],
    );
  }

  Widget _buildUsbTab(List<dynamic> usbSaved) {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        if (_printers.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: const Row(
              children: [
                Icon(Icons.print_disabled_outlined, color: AppColors.textSecondary),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('NO PRINTERS YET', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                      Text(
                        'Kitchen tickets need somewhere to go. Until a printer is set up, everything fired will wait here unprinted.',
                        style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('AVAILABLE USB DEVICES', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _scanUsb,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Look again'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => _openAddPrinterDialog(connectionType: 'USB'),
                  child: const Text('Enter it manually'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_discoveredUsb.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No USB/CUPS printer detected right now. Plug in and switch on your printer or add it manually.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          )
        else
          ..._discoveredUsb.map((d) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const Icon(Icons.usb),
                  title: Text(d['name'] as String),
                  subtitle: Text('${d['source']} · ${d['status']}'),
                  trailing: ElevatedButton(
                    onPressed: () => _openAddPrinterDialog(
                      connectionType: 'USB',
                      prefillName: d['name'] as String,
                      prefillUsb: d['identifier'] as String,
                    ),
                    child: const Text('Configure'),
                  ),
                ),
              )),
        const SizedBox(height: 20),
        const Text('SAVED USB DEVICES', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
        const SizedBox(height: 10),
        if (usbSaved.isEmpty)
          const Text('No USB printer is set up yet.', style: TextStyle(color: AppColors.textSecondary, fontSize: 13))
        else
          ...usbSaved.map((p) => _buildPrinterCard(p as Map<String, dynamic>)),
      ],
    );
  }

  Widget _buildNetworkTab(List<dynamic> lanSaved) {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('NETWORK ESC/POS PRINTERS', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
            ElevatedButton.icon(
              onPressed: () => _openAddPrinterDialog(connectionType: 'LAN'),
              icon: const Icon(Icons.add, size: 17),
              label: const Text('Add Network Printer'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (lanSaved.isEmpty)
          EmptyStateView(
            icon: Icons.lan_outlined,
            title: 'No network printers configured',
            subtitle: 'Add a thermal printer by its static LAN IP address and port (default 9100).',
            action: ElevatedButton.icon(
              onPressed: () => _openAddPrinterDialog(connectionType: 'LAN'),
              icon: const Icon(Icons.add),
              label: const Text('Add Network Printer'),
            ),
          )
        else
          ...lanSaved.map((p) => _buildPrinterCard(p as Map<String, dynamic>)),
      ],
    );
  }

  Widget _buildPrinterCard(Map<String, dynamic> p) {
    final status = p['status'] as String;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(p['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
                      const SizedBox(width: 8),
                      StatusPill(
                        label: status,
                        fg: status == 'ONLINE' ? AppColors.availableFg : AppColors.onHoldFg,
                        bg: status == 'ONLINE' ? AppColors.availableBg : AppColors.onHoldBg,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${p['connection_type'] == 'LAN' ? '${p['ip_address']}:${p['port']}' : p['usb_identifier']} · ${p['role']} · ${p['paper_width_mm']}mm'
                    '${p['is_default_kot'] == 1 ? ' · Default KOT' : ''}'
                    '${p['is_default_bill'] == 1 ? ' · Default Bill' : ''}',
                    style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            OutlinedButton(
              onPressed: () async {
                final res = await ref.read(apiClientProvider).post('/printers/${p['id']}/test');
                await _loadAll(silent: true);
                if (mounted) {
                  showAppToast(
                    context,
                    res['ok'] == true ? 'Test print queued' : 'Printer test failed: ${res['error']}',
                    isError: res['ok'] != true,
                  );
                }
              },
              child: const Text('Test Print'),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Edit printer & paper width',
              icon: const Icon(Icons.edit_outlined, color: AppColors.textSecondary),
              onPressed: () => _openAddPrinterDialog(
                connectionType: (p['connection_type'] as String?) ?? 'USB',
                existing: p,
              ),
            ),
            IconButton(
              tooltip: 'Remove printer',
              icon: const Icon(Icons.delete_outline, color: AppColors.danger),
              onPressed: () async {
                final ok = await confirmDestructiveDialog(
                  context,
                  title: 'Remove ${p['name']}?',
                  message: 'Future KOTs will route to the fallback printer if available.',
                  confirmLabel: 'Remove',
                );
                if (ok) {
                  await ref.read(apiClientProvider).delete('/printers/${p['id']}');
                  await _loadAll();
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}
