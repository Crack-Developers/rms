import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;

  Map<String, dynamic>? _sampleBill;
  String _billNumberPreview = '';
  Uint8List? _logoBytes;

  final _tradingNameCtrl = TextEditingController();
  final _taglineCtrl = TextEditingController();
  final _footerCtrl = TextEditingController();
  final _branchNameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  final _opensAtCtrl = TextEditingController();
  final _closesAtCtrl = TextEditingController();
  final _dayStartCtrl = TextEditingController();
  final _taxRateCtrl = TextEditingController();
  final _prefixCtrl = TextEditingController();
  final _formatCtrl = TextEditingController();
  final _floorCodeCtrl = TextEditingController();

  int _paperWidthMm = 80;
  bool _gstEnabled = true;
  bool _taxInclusive = false;
  bool _roundGrandTotal = true;
  String _billPeriod = 'DAILY';

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _tradingNameCtrl.dispose();
    _taglineCtrl.dispose();
    _footerCtrl.dispose();
    _branchNameCtrl.dispose();
    _addressCtrl.dispose();
    _phoneCtrl.dispose();
    _gstinCtrl.dispose();
    _opensAtCtrl.dispose();
    _closesAtCtrl.dispose();
    _dayStartCtrl.dispose();
    _taxRateCtrl.dispose();
    _prefixCtrl.dispose();
    _formatCtrl.dispose();
    _floorCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final data = await api.get('/branch-settings');
      final branch = data['branch'] as Map<String, dynamic>;
      final s = data['settings'] as Map<String, dynamic>;

      _branchNameCtrl.text = (branch['name'] as String?) ?? '';
      _addressCtrl.text = (branch['address'] as String?) ?? '';
      _phoneCtrl.text = (branch['phone'] as String?) ?? '';
      _gstinCtrl.text = (branch['gstin'] as String?) ?? '';
      _opensAtCtrl.text = (branch['opens_at'] as String?) ?? '11:30';
      _closesAtCtrl.text = (branch['closes_at'] as String?) ?? '23:30';

      _tradingNameCtrl.text = (s['restaurant_name'] as String?) ?? '';
      _taglineCtrl.text = (s['header_line'] as String?) ?? '';
      _footerCtrl.text = (s['footer_message'] as String?) ?? 'Thank you. Please visit again.';
      _dayStartCtrl.text = (s['business_day_start'] as String?) ?? '03:00';
      _taxRateCtrl.text = '${s['default_tax_rate'] ?? 5.0}';
      _prefixCtrl.text = (s['bill_number_prefix'] as String?) ?? 'INV';
      _formatCtrl.text = (s['bill_number_format'] as String?) ?? '';
      _floorCodeCtrl.text = (s['floor_code'] as String?) ?? '';

      _paperWidthMm = (s['paper_width_mm'] as int?) ?? 80;
      _gstEnabled = (s['gst_enabled'] ?? 1) == 1;
      _taxInclusive = s['tax_inclusive'] == 1;
      _roundGrandTotal = s['round_grand_total'] == 1;
      _billPeriod = (s['bill_number_period'] as String?) ?? 'DAILY';

      if (s['hasLogo'] == true) {
        final logoRes = await api.get('/branch-settings/logo/preview');
        final b64 = logoRes['imageBase64'] as String?;
        _logoBytes = b64 != null ? base64Decode(b64) : null;
      } else {
        _logoBytes = null;
      }

      _dirty = false;
      await _refreshSampleAndPreview();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showAppToast(context, e.toString(), isError: true);
      }
    }
  }

  Future<void> _refreshSampleAndPreview() async {
    try {
      final api = ref.read(apiClientProvider);
      final results = await Future.wait([
        api.post('/branch-settings/sample-bill', data: {
          'tradingName': _tradingNameCtrl.text.trim().isEmpty ? _branchNameCtrl.text.trim() : _tradingNameCtrl.text.trim(),
          'tagline': _taglineCtrl.text.trim().isEmpty ? null : _taglineCtrl.text.trim(),
          'footerMessage': _footerCtrl.text.trim(),
          'gstin': _gstinCtrl.text.trim().isEmpty ? null : _gstinCtrl.text.trim().toUpperCase(),
          'paperWidthMm': _paperWidthMm,
          'defaultTaxRate': double.tryParse(_taxRateCtrl.text.trim()) ?? 5.0,
          'gstEnabled': _gstEnabled,
          'taxInclusive': _taxInclusive,
          'roundGrandTotal': _roundGrandTotal,
        }),
        api.post('/branch-settings/bill-number/preview', data: {
          'billNumberPrefix': _prefixCtrl.text.trim().isEmpty ? 'INV' : _prefixCtrl.text.trim(),
          'billNumberFormat': _formatCtrl.text.trim().isEmpty ? null : _formatCtrl.text.trim(),
          'billNumberPeriod': _billPeriod,
          'floorCode': _floorCodeCtrl.text.trim().isEmpty ? null : _floorCodeCtrl.text.trim().toUpperCase(),
          'sequence': 1,
        }),
      ]);
      if (mounted) {
        setState(() {
          _sampleBill = results[0];
          _billNumberPreview = (results[1]['preview'] as String?) ?? '';
        });
      }
    } catch (_) {}
  }

  void _markDirty() {
    if (!_dirty) setState(() => _dirty = true);
    _refreshSampleAndPreview();
  }

  Future<void> _saveChanges() async {
    setState(() => _saving = true);
    try {
      await ref.read(apiClientProvider).patch('/branch-settings', data: {
        'branchName': _branchNameCtrl.text.trim(),
        'address': _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        'gstin': _gstinCtrl.text.trim().isEmpty ? null : _gstinCtrl.text.trim().toUpperCase(),
        'opensAt': _opensAtCtrl.text.trim(),
        'closesAt': _closesAtCtrl.text.trim(),
        'restaurantName': _tradingNameCtrl.text.trim().isEmpty ? null : _tradingNameCtrl.text.trim(),
        'headerLine': _taglineCtrl.text.trim().isEmpty ? null : _taglineCtrl.text.trim(),
        'footerMessage': _footerCtrl.text.trim().isEmpty ? null : _footerCtrl.text.trim(),
        'defaultTaxRate': double.tryParse(_taxRateCtrl.text.trim()) ?? 5.0,
        'gstEnabled': _gstEnabled,
        'taxInclusive': _taxInclusive,
        'roundGrandTotal': _roundGrandTotal,
        'businessDayStart': _dayStartCtrl.text.trim(),
        'billNumberPeriod': _billPeriod,
        'billNumberFormat': _formatCtrl.text.trim().isEmpty ? null : _formatCtrl.text.trim(),
        'billNumberPrefix': _prefixCtrl.text.trim().isEmpty ? 'INV' : _prefixCtrl.text.trim(),
        'floorCode': _floorCodeCtrl.text.trim().isEmpty ? null : _floorCodeCtrl.text.trim().toUpperCase(),
        'paperWidthMm': _paperWidthMm,
      });
      await ref.read(sessionProvider.notifier).refreshMe();
      setState(() => _dirty = false);
      if (mounted) showAppToast(context, 'Settings saved');
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickLogo() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    if (res != null && res.files.single.path != null) {
      final bytes = await File(res.files.single.path!).readAsBytes();
      await ref.read(apiClientProvider).put('/branch-settings/logo', data: {
        'imageBase64': base64Encode(bytes),
      });
      setState(() => _logoBytes = bytes);
      if (mounted) showAppToast(context, 'Logo updated');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          color: AppColors.navyDark,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TabBar(
              controller: _tabCtrl,
              isScrollable: true,
              indicatorColor: AppColors.gold,
              labelColor: AppColors.gold,
              unselectedLabelColor: Colors.white70,
              tabs: const [
                Tab(text: 'Branch settings'),
                Tab(text: 'Bill numbering'),
              ],
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading settings...')
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 7,
                      child: TabBarView(
                        controller: _tabCtrl,
                        children: [
                          _buildBranchSettingsTab(),
                          _buildBillNumberingTab(),
                        ],
                      ),
                    ),
                    // Right Sticky Sample Bill Preview
                    SizedBox(
                      width: 400,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'SAMPLE BILL',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.0, color: AppColors.textSecondary),
                            ),
                            const SizedBox(height: 10),
                            _buildSampleBillCard(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        if (_dirty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: const BoxDecoration(
              color: Color(0xFFCBD5E1),
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                const Icon(Icons.edit_outlined, size: 17, color: AppColors.textPrimary),
                const SizedBox(width: 8),
                const Text('Unsaved changes', style: TextStyle(fontWeight: FontWeight.w700)),
                const Spacer(),
                TextButton(
                  onPressed: _saving ? null : _load,
                  child: const Text('Discard', style: TextStyle(color: AppColors.textPrimary)),
                ),
                const SizedBox(width: 10),
                ElevatedButton(
                  onPressed: _saving ? null : _saveChanges,
                  child: Text(_saving ? 'Saving...' : 'Save changes'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBranchSettingsTab() {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('ON THE BILL', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary, letterSpacing: 1.0)),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Column(
                      children: [
                        Container(
                          width: 150,
                          height: 105,
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: _logoBytes != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(9),
                                  child: Image.memory(_logoBytes!, fit: BoxFit.contain),
                                )
                              : const Icon(Icons.image_outlined, size: 30, color: AppColors.textSecondary),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _pickLogo,
                          icon: const Icon(Icons.upload, size: 15, color: AppColors.goldHover),
                          label: const Text('Choose an image'),
                        ),
                      ],
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _tradingNameCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'Trading name',
                                    hintText: "Blank prints the branch's own name.",
                                  ),
                                  onChanged: (_) => _markDirty(),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: TextField(
                                  controller: _taglineCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'Tagline',
                                    hintText: 'A tagline, or the branch area',
                                  ),
                                  onChanged: (_) => _markDirty(),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _footerCtrl,
                            decoration: const InputDecoration(labelText: 'Footer message'),
                            onChanged: (_) => _markDirty(),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('PRINTING & ACCOUNTING DAY', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary, letterSpacing: 1.0)),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Paper width', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                          const SizedBox(height: 8),
                          SegmentedButton<int>(
                            segments: const [
                              ButtonSegment(value: 58, label: Text('58 mm')),
                              ButtonSegment(value: 76, label: Text('76 mm')),
                              ButtonSegment(value: 80, label: Text('80 mm')),
                            ],
                            selected: {_paperWidthMm},
                            onSelectionChanged: (s) {
                              setState(() => _paperWidthMm = s.first);
                              _markDirty();
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _dayStartCtrl,
                            decoration: const InputDecoration(labelText: 'Business-day rollover (HH:MM)'),
                            onChanged: (_) => _markDirty(),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'A bill settled before this time counts toward the previous day.',
                            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Enable GST (CGST / SGST)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          _gstEnabled ? 'GST calculated on bills' : 'No GST charged or printed on bills',
                          style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                        ),
                        value: _gstEnabled,
                        activeTrackColor: AppColors.gold,
                        onChanged: (v) {
                          setState(() => _gstEnabled = v);
                          _markDirty();
                        },
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Round grand total', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                          'Round final bill to nearest ₹1',
                          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                        ),
                        value: _roundGrandTotal,
                        activeTrackColor: AppColors.gold,
                        onChanged: (v) {
                          setState(() => _roundGrandTotal = v);
                          _markDirty();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _taxRateCtrl,
                        enabled: _gstEnabled,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Default GST rate (%)'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Tax-inclusive pricing', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        value: _taxInclusive,
                        activeTrackColor: AppColors.gold,
                        onChanged: _gstEnabled
                            ? (v) {
                                setState(() => _taxInclusive = v);
                                _markDirty();
                              }
                            : null,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('BRANCH DETAILS', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary, letterSpacing: 1.0)),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _branchNameCtrl,
                        decoration: const InputDecoration(labelText: 'Branch name'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _addressCtrl,
                        decoration: const InputDecoration(labelText: 'Address'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _phoneCtrl,
                        decoration: const InputDecoration(labelText: 'Phone'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _gstinCtrl,
                        decoration: const InputDecoration(labelText: 'GSTIN'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _opensAtCtrl,
                        decoration: const InputDecoration(labelText: 'Opening time (HH:MM)'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _closesAtCtrl,
                        decoration: const InputDecoration(labelText: 'Closing time (HH:MM)'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBillNumberingTab() {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('BILL NUMBERING SEQUENCE', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary, letterSpacing: 1.0)),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: _billPeriod,
                  decoration: const InputDecoration(labelText: 'Reset period'),
                  items: const [
                    DropdownMenuItem(value: 'DAILY', child: Text('Daily (resets every business day)')),
                    DropdownMenuItem(value: 'MONTHLY', child: Text('Monthly')),
                    DropdownMenuItem(value: 'FINANCIAL_YEAR', child: Text('Financial Year (Apr–Mar)')),
                    DropdownMenuItem(value: 'CALENDAR_YEAR', child: Text('Calendar Year')),
                    DropdownMenuItem(value: 'NONE', child: Text('Continuous (never resets)')),
                  ],
                  onChanged: (v) {
                    setState(() => _billPeriod = v ?? 'DAILY');
                    _markDirty();
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _prefixCtrl,
                        decoration: const InputDecoration(labelText: 'Bill prefix (e.g. INV)'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _floorCodeCtrl,
                        decoration: const InputDecoration(labelText: 'Floor code (optional, e.g. F1)'),
                        onChanged: (_) => _markDirty(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _formatCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Custom format template (optional)',
                    hintText: '{PREFIX}-{YYYY}{MM}{DD}-{NNNN}',
                  ),
                  onChanged: (_) => _markDirty(),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Supported tokens: {PREFIX}, {FLOOR}, {BRANCH}, {YYYY}, {YY}, {MM}, {DD}, {FY}, {NNNN}',
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Next invoice preview:', style: TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        _billNumberPreview.isEmpty ? 'INV-...' : _billNumberPreview,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: AppColors.navyDark),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSampleBillCard() {
    final sb = _sampleBill;
    if (sb == null) {
      return const Card(child: Padding(padding: EdgeInsets.all(24), child: LoadingStateView()));
    }
    final items = (sb['items'] as List<dynamic>?) ?? [];
    final gstinWarning = sb['gstinWarning'] as String?;

    return Card(
      color: const Color(0xFFFAF8F5),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: DefaultTextStyle(
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppColors.textPrimary),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                (sb['tradingName'] as String?) ?? 'CampBee',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              if ((sb['tagline'] as String?)?.isNotEmpty == true)
                Text(sb['tagline'] as String, textAlign: TextAlign.center),
              if (gstinWarning != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    gstinWarning,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.danger, fontWeight: FontWeight.w700, fontSize: 11.5),
                  ),
                )
              else if ((sb['gstin'] as String?) != null)
                Text('GSTIN: ${sb['gstin']}', textAlign: TextAlign.center),
              const SizedBox(height: 6),
              const Text('================================', textAlign: TextAlign.center),
              _monoRow('Bill No:', '${sb['billNo']}'),
              _monoRow('Table:', '${sb['table']}'),
              _monoRow('Order:', '${sb['order']}'),
              const Text('--------------------------------', textAlign: TextAlign.center),
              _monoRow('ITEM', 'TOTAL'),
              const Text('--------------------------------', textAlign: TextAlign.center),
              ...items.map((i) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _monoRow('${i['qty']} × ${i['name']}', formatPaise(i['billableTotal'])),
                        Text('  @ ${formatPaise(i['unitPrice'])}', style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                      ],
                    ),
                  )),
              const Text('--------------------------------', textAlign: TextAlign.center),
              _monoRow('Subtotal', formatPaise(sb['subtotal'])),
              if (sb['gstEnabled'] != false && (((sb['cgstAmount'] as int?) ?? 0) > 0 || ((sb['sgstAmount'] as int?) ?? 0) > 0)) ...[
                _monoRow('CGST', formatPaise(sb['cgstAmount'])),
                _monoRow('SGST', formatPaise(sb['sgstAmount'])),
              ],
              if ((sb['roundingAdjustment'] as int? ?? 0) != 0)
                _monoRow('Rounding', formatPaise(sb['roundingAdjustment'])),
              const Text('--------------------------------', textAlign: TextAlign.center),
              _monoRow('GRAND TOTAL', formatPaise(sb['grandTotal']), bold: true),
              const Text('--------------------------------', textAlign: TextAlign.center),
              if ((sb['footerMessage'] as String?)?.isNotEmpty == true)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(sb['footerMessage'] as String, textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _monoRow(String l, String r, {bool bold = false}) {
    final s = TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w500);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [Expanded(child: Text(l, style: s)), Text(r, style: s)],
    );
  }
}
