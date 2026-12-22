import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

class _SectionDraft {
  final TextEditingController nameCtrl;
  int tables;
  int seats;

  _SectionDraft({String name = '', this.tables = 10, this.seats = 4})
      : nameCtrl = TextEditingController(text: name);

  void dispose() {
    nameCtrl.dispose();
  }
}

class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  int _step = 1;
  bool _submitting = false;
  bool _showAdvanced = false;
  final _step1Key = GlobalKey<FormState>();

  final _restaurantCtrl = TextEditingController();
  final _branchCodeCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _opensAtCtrl = TextEditingController(text: '11:30');
  final _closesAtCtrl = TextEditingController(text: '23:30');
  final _deskUsernameCtrl = TextEditingController(text: 'desk');
  final _deskPasswordCtrl = TextEditingController(text: 'desk1234');

  bool _floorMode = true;
  int _floorNumber = 1;

  final List<_SectionDraft> _sections = [
    _SectionDraft(name: 'Main Hall', tables: 10, seats: 4),
  ];

  @override
  void dispose() {
    _restaurantCtrl.dispose();
    _branchCodeCtrl.dispose();
    _addressCtrl.dispose();
    _gstinCtrl.dispose();
    _phoneCtrl.dispose();
    _opensAtCtrl.dispose();
    _closesAtCtrl.dispose();
    _deskUsernameCtrl.dispose();
    _deskPasswordCtrl.dispose();
    for (final s in _sections) {
      s.dispose();
    }
    super.dispose();
  }

  Future<void> _submitSetup() async {
    for (final s in _sections) {
      if (s.nameCtrl.text.trim().isEmpty) {
        showAppToast(context, 'Every section must have a name', isError: true);
        return;
      }
      if (s.tables < 1 || s.tables > 100) {
        showAppToast(context, 'Table count must be between 1 and 100', isError: true);
        return;
      }
    }

    setState(() => _submitting = true);
    try {
      final api = ref.read(apiClientProvider);
      final res = await api.post('/setup', data: {
        'restaurantName': _restaurantCtrl.text.trim(),
        'branchCode': _branchCodeCtrl.text.trim().toUpperCase(),
        'address': _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
        'gstin': _gstinCtrl.text.trim().isEmpty ? null : _gstinCtrl.text.trim().toUpperCase(),
        'phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        'floorMode': _floorMode,
        'floorCode': _floorMode ? 'F$_floorNumber' : null,
        'opensAt': _opensAtCtrl.text.trim(),
        'closesAt': _closesAtCtrl.text.trim(),
        'receptionistUsername': _deskUsernameCtrl.text.trim(),
        'receptionistFullName': 'Front desk',
        'receptionistPassword': _deskPasswordCtrl.text,
        'sections': _sections
            .map((s) => {
                  'name': s.nameCtrl.text.trim(),
                  'tableCount': s.tables,
                  'seatsPerTable': s.seats,
                })
            .toList(),
      });

      await ref.read(sessionProvider.notifier).setAuthenticatedSession(
            token: res['token'] as String,
            user: res['user'] as Map<String, dynamic>,
            branch: res['branch'] as Map<String, dynamic>,
          );

      if (mounted) {
        showAppToast(context, 'Branch setup complete! Welcome to CampBee RMS.');
        context.go('/pos');
      }
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);

    return Scaffold(
      backgroundColor: const Color(0xFFF6F8FB),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 960;
          return Row(
            children: [
              if (isWide)
                Expanded(
                  flex: 40,
                  child: _buildHeroPanel(),
                ),
              Expanded(
                flex: 60,
                child: _buildRightWorkspace(session),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeroPanel() {
    return Stack(
      fit: StackFit.expand,
      children: [
        Container(
          color: AppColors.navyDark,
          child: Image.asset(
            'assets/images/setup_hero.jpg',
            fit: BoxFit.cover,
            alignment: Alignment.bottomCenter,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.45, 0.78, 1.0],
              colors: [
                AppColors.navyDark.withValues(alpha: 0.94),
                AppColors.navyDark.withValues(alpha: 0.72),
                AppColors.navyDark.withValues(alpha: 0.18),
                AppColors.navyDark.withValues(alpha: 0.25),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 120,
          child: CustomPaint(painter: _BottomRibbonPainter()),
        ),
        Positioned(
          top: 0,
          bottom: 0,
          right: -1,
          width: 48,
          child: CustomPaint(painter: _RightEdgeWavePainter()),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(40, 34, 52, 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: const [
                  CampbeeLogoMark(size: 42),
                  SizedBox(width: 13),
                  Text(
                    'CampBee RMS',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 44),
              Row(
                children: [
                  Container(width: 32, height: 1.2, color: AppColors.gold.withValues(alpha: 0.7)),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      'ONE DESK, EVERY BRANCH',
                      style: TextStyle(
                        color: AppColors.gold,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.5,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Container(height: 1.2, color: AppColors.gold.withValues(alpha: 0.35)),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Text(
                'Take the order,\nraise the bill,',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 33,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                  letterSpacing: -0.5,
                ),
              ),
              const Text(
                'keep the floor moving.',
                style: TextStyle(
                  color: AppColors.gold,
                  fontSize: 33,
                  fontWeight: FontWeight.w800,
                  height: 1.18,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 6),
              CustomPaint(
                size: const Size(275, 10),
                painter: _GoldSwipePainter(),
              ),
              const SizedBox(height: 16),
              Text(
                'Tables, kitchen and takings stay in step\non this computer, with or without the internet.',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.85),
                  fontSize: 16,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRightWorkspace(SessionState session) {
    return Container(
      color: const Color(0xFFF6F8FB),
      padding: const EdgeInsets.fromLTRB(38, 28, 44, 22),
      child: Column(
        children: [
          _buildTopStepper(),
          const SizedBox(height: 24),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 840),
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: AppColors.border.withValues(alpha: 0.9)),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.navyDark.withValues(alpha: 0.06),
                        blurRadius: 32,
                        offset: const Offset(0, 14),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: Stack(
                      children: [
                        Positioned(
                          top: -50,
                          right: -50,
                          child: Container(
                            width: 240,
                            height: 240,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.gold.withValues(alpha: 0.065),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(40, 34, 40, 30),
                          child: SingleChildScrollView(
                            child: _step == 1 ? _buildStep1Card() : _buildStep2Card(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              const Icon(Icons.verified_user_outlined, size: 17, color: AppColors.textSecondary),
              const SizedBox(width: 8),
              const Text(
                'Secure  ·  Reliable  ·  Built for Restaurants',
                style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
              ),
              const Spacer(),
              Text(
                'LAN ${session.lanHost}:${session.lanPort}  ·  CampBee RMS v${session.appVersion}',
                style: const TextStyle(fontSize: 13.5, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTopStepper() {
    final step1Done = _step > 1;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _StepperNode(
          number: '1',
          label: 'Branch Setup',
          active: _step == 1,
          completed: step1Done,
        ),
        Container(
          width: 96,
          height: 2.5,
          margin: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: step1Done ? AppColors.gold : const Color(0xFFD9DEE7),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        _StepperNode(
          number: '2',
          label: 'Sections & Tables',
          active: _step == 2,
          completed: false,
        ),
      ],
    );
  }

  Widget _buildStep1Card() {
    return Form(
      key: _step1Key,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: const Icon(Icons.storefront_rounded, color: Color(0xFF78350F), size: 30),
              ),
              const SizedBox(width: 16),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Branch Setup',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
                  ),
                  SizedBox(height: 3),
                  Text(
                    'Tell us about your restaurant branch',
                    style: TextStyle(fontSize: 15, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 28),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 6,
                child: _LabeledField(
                  label: 'Restaurant Name',
                  requiredField: true,
                  child: TextFormField(
                    controller: _restaurantCtrl,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                    decoration: _styledInputDecoration(
                      icon: Icons.restaurant,
                      hint: 'e.g. CampBee Restaurant',
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Restaurant name is required' : null,
                  ),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                flex: 4,
                child: _LabeledField(
                  label: 'Branch Code',
                  requiredField: true,
                  child: TextFormField(
                    controller: _branchCodeCtrl,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                    textCapitalization: TextCapitalization.characters,
                    decoration: _styledInputDecoration(
                      icon: Icons.tag_rounded,
                      hint: 'e.g. BR001',
                    ),
                    validator: (v) => (v == null || v.trim().length < 2) ? 'Min 2 characters' : null,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 6,
                child: _LabeledField(
                  label: 'GSTIN (Optional)',
                  child: TextFormField(
                    controller: _gstinCtrl,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                    textCapitalization: TextCapitalization.characters,
                    decoration: _styledInputDecoration(
                      icon: Icons.balance_outlined,
                      hint: 'Enter GSTIN number',
                    ),
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return null;
                      final rx = RegExp(r'^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$');
                      return rx.hasMatch(v.trim().toUpperCase()) ? null : 'Invalid 15-char GSTIN';
                    },
                  ),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                flex: 4,
                child: _LabeledField(
                  label: 'Phone Number (Optional)',
                  child: TextFormField(
                    controller: _phoneCtrl,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                    keyboardType: TextInputType.phone,
                    decoration: _styledInputDecoration(
                      icon: Icons.phone_outlined,
                      hint: '+91 98765 43210',
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          _LabeledField(
            label: 'Address (Optional)',
            child: TextFormField(
              controller: _addressCtrl,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
              decoration: _styledInputDecoration(
                icon: Icons.location_on_outlined,
                hint: 'e.g. 42 MG Road, Indiranagar, Bengaluru',
              ),
            ),
          ),
          const SizedBox(height: 22),

          const Text(
            'Floor Configuration',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F5F9),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border.withValues(alpha: 0.75)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.layers_rounded, color: AppColors.textSecondary, size: 22),
                    const SizedBox(width: 14),
                    const Expanded(
                      child: Text(
                        'This shop has a PC on each floor',
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                      ),
                    ),
                    Transform.scale(
                      scale: 1.08,
                      child: Switch(
                        value: _floorMode,
                        activeTrackColor: AppColors.gold,
                        activeThumbColor: Colors.white,
                        onChanged: (v) => setState(() => _floorMode = v),
                      ),
                    ),
                  ],
                ),
                if (_floorMode) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const SizedBox(width: 36),
                      const Text(
                        'Floor Number',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                      ),
                      const SizedBox(width: 16),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.apartment_rounded, size: 18, color: AppColors.textSecondary),
                            const SizedBox(width: 12),
                            Text(
                              '$_floorNumber',
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(width: 10),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                InkWell(
                                  onTap: () => setState(() => _floorNumber = (_floorNumber + 1).clamp(1, 20)),
                                  child: const Icon(Icons.keyboard_arrow_up, size: 17, color: AppColors.textSecondary),
                                ),
                                InkWell(
                                  onTap: () => setState(() => _floorNumber = (_floorNumber - 1).clamp(1, 20)),
                                  child: const Icon(Icons.keyboard_arrow_down, size: 17, color: AppColors.textSecondary),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Text(
                        '(Prefix: INV-F$_floorNumber)',
                        style: const TextStyle(fontSize: 13.5, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Icon(
                    _showAdvanced ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: AppColors.goldHover,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Trading hours & desk credentials (optional)',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.goldHover),
                  ),
                ],
              ),
            ),
          ),
          if (_showAdvanced) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _opensAtCtrl,
                    style: const TextStyle(fontSize: 15),
                    decoration: _styledInputDecoration(icon: Icons.schedule, hint: 'Opens (11:30)'),
                    validator: (v) => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(v?.trim() ?? '') ? null : 'HH:MM',
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: TextFormField(
                    controller: _closesAtCtrl,
                    style: const TextStyle(fontSize: 15),
                    decoration: _styledInputDecoration(icon: Icons.nights_stay_outlined, hint: 'Closes (23:30)'),
                    validator: (v) => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(v?.trim() ?? '') ? null : 'HH:MM',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _deskUsernameCtrl,
                    style: const TextStyle(fontSize: 15),
                    decoration: _styledInputDecoration(icon: Icons.person_outline, hint: 'Desk username'),
                    validator: (v) => (v == null || v.trim().length < 2) ? 'Min 2 chars' : null,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: TextFormField(
                    controller: _deskPasswordCtrl,
                    obscureText: true,
                    style: const TextStyle(fontSize: 15),
                    decoration: _styledInputDecoration(icon: Icons.lock_outline, hint: 'Desk password'),
                    validator: (v) => (v == null || v.length < 4) ? 'Min 4 chars' : null,
                  ),
                ),
              ],
            ),
          ],

          const SizedBox(height: 28),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                  textStyle: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _showServerConfigDialog,
                icon: const Icon(Icons.arrow_back, size: 19),
                label: const Text('Back'),
              ),
              _GoldGradientButton(
                label: 'Next: Sections & Tables',
                icon: Icons.arrow_forward,
                onPressed: () {
                  if (_step1Key.currentState?.validate() ?? false) {
                    if (_opensAtCtrl.text.trim() == _closesAtCtrl.text.trim()) {
                      showAppToast(context, 'Opening and closing time cannot be identical', isError: true);
                      return;
                    }
                    setState(() => _step = 2);
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep2Card() {
    final firstSec = _sections.first;
    final previewName = firstSec.nameCtrl.text.trim().isEmpty
        ? 'MAIN HALL'
        : firstSec.nameCtrl.text.trim().toUpperCase();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: const Color(0xFFFEF3C7),
                borderRadius: BorderRadius.circular(15),
              ),
              child: const Icon(Icons.table_restaurant_rounded, color: Color(0xFF78350F), size: 30),
            ),
            const SizedBox(width: 16),
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Sections & Tables',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
                ),
                SizedBox(height: 3),
                Text(
                  'Configure your dining areas and initial table capacity',
                  style: TextStyle(fontSize: 15, color: AppColors.textSecondary),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 26),

        ..._sections.asMap().entries.map((entry) {
          final idx = entry.key;
          final sec = entry.value;
          return Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F5F9),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border.withValues(alpha: 0.75)),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: TextField(
                    controller: sec.nameCtrl,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    decoration: _styledInputDecoration(icon: Icons.store_outlined, hint: 'Section Name'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 16),
                _StepperCount(
                  label: 'Tables',
                  value: sec.tables,
                  min: 1,
                  max: 100,
                  onChanged: (v) => setState(() => sec.tables = v),
                ),
                const SizedBox(width: 16),
                _StepperCount(
                  label: 'Seats',
                  value: sec.seats,
                  min: 1,
                  max: 24,
                  onChanged: (v) => setState(() => sec.seats = v),
                ),
                if (_sections.length > 1) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: AppColors.danger, size: 22),
                    onPressed: () {
                      setState(() {
                        final removed = _sections.removeAt(idx);
                        removed.dispose();
                      });
                    },
                  ),
                ],
              ],
            ),
          );
        }),

        TextButton.icon(
          onPressed: () => setState(() => _sections.add(_SectionDraft(name: 'Outdoor', tables: 6, seats: 4))),
          icon: const Icon(Icons.add_circle_outline, size: 20),
          label: const Text('Add another section', style: TextStyle(fontSize: 15)),
        ),
        const SizedBox(height: 10),
        Text(
          'Generates $previewName-1 ... $previewName-${firstSec.tables}. You can rename, reorder, or move tables anytime on the POS floor.',
          style: const TextStyle(fontSize: 14, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 30),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                textStyle: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _submitting ? null : () => setState(() => _step = 1),
              icon: const Icon(Icons.arrow_back, size: 19),
              label: const Text('Back'),
            ),
            _GoldGradientButton(
              label: _submitting ? 'Setting up...' : 'Finish Setup',
              icon: Icons.check_rounded,
              loading: _submitting,
              onPressed: _submitting ? null : _submitSetup,
            ),
          ],
        ),
      ],
    );
  }

  InputDecoration _styledInputDecoration({required IconData icon, required String hint}) {
    return InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(fontSize: 15.5, color: AppColors.textSecondary),
      filled: true,
      fillColor: Colors.white,
      prefixIcon: Container(
        margin: const EdgeInsets.only(right: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: const BoxDecoration(
          color: Color(0xFFF3F5F9),
          border: Border(right: BorderSide(color: AppColors.border)),
          borderRadius: BorderRadius.horizontal(left: Radius.circular(11)),
        ),
        child: Icon(icon, size: 21, color: AppColors.textSecondary),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 52, minHeight: 52),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.gold, width: 1.8),
      ),
    );
  }

  Future<void> _showServerConfigDialog() async {
    final ctrl = TextEditingController(text: ref.read(sessionProvider).serverUrl);
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Local Server Address'),
        content: SizedBox(
          width: 380,
          child: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Backend URL')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Connect')),
        ],
      ),
    );
    if (url != null && url.isNotEmpty) {
      await ref.read(sessionProvider.notifier).updateServerUrl(url);
    }
  }
}

class _LabeledField extends StatelessWidget {
  const _LabeledField({required this.label, required this.child, this.requiredField = false});
  final String label;
  final Widget child;
  final bool requiredField;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RichText(
          text: TextSpan(
            text: label,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
            children: requiredField
                ? const [TextSpan(text: ' *', style: TextStyle(color: AppColors.danger))]
                : const [],
          ),
        ),
        const SizedBox(height: 8),
        child,
      ],
    );
  }
}

class _StepperNode extends StatelessWidget {
  const _StepperNode({
    required this.number,
    required this.label,
    required this.active,
    required this.completed,
  });

  final String number;
  final String label;
  final bool active;
  final bool completed;

  @override
  Widget build(BuildContext context) {
    final bg = (active || completed) ? AppColors.gold : const Color(0xFFE5E7EB);
    final fg = (active || completed) ? Colors.white : AppColors.textSecondary;

    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: completed
              ? const Icon(Icons.check, size: 17, color: Colors.white)
              : Text(number, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 15)),
        ),
        const SizedBox(width: 10),
        Text(
          label,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w600,
            color: active ? AppColors.goldHover : AppColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _StepperCount extends StatelessWidget {
  const _StepperCount({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
        const SizedBox(height: 5),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: value > min ? () => onChanged(value - 1) : null,
                child: const Icon(Icons.remove, size: 18),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text('$value', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16.5)),
              ),
              InkWell(
                onTap: value < max ? () => onChanged(value + 1) : null,
                child: const Icon(Icons.add, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _GoldGradientButton extends StatelessWidget {
  const _GoldGradientButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.loading = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFD99A1E), Color(0xFFB57B0B)],
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.35),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                  )
                else ...[
                  Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                  const SizedBox(width: 10),
                  Icon(icon, color: Colors.white, size: 19),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RightEdgeWavePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width, 0)
      ..lineTo(size.width * 0.65, 0)
      ..quadraticBezierTo(-size.width * 0.15, size.height * 0.25, size.width * 0.35, size.height * 0.55)
      ..quadraticBezierTo(size.width * 0.65, size.height * 0.82, size.width * 0.2, size.height)
      ..lineTo(size.width, size.height)
      ..close();

    final goldStroke = Paint()
      ..color = AppColors.gold.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5;

    final fill = Paint()..color = const Color(0xFFF6F8FB);
    canvas.drawPath(path, fill);
    canvas.drawPath(path, goldStroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _BottomRibbonPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final goldPath = Path()
      ..moveTo(0, size.height * 0.15)
      ..quadraticBezierTo(size.width * 0.35, size.height * 0.72, size.width * 0.75, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(goldPath, Paint()..color = AppColors.gold.withValues(alpha: 0.85));

    final creamPath = Path()
      ..moveTo(0, size.height * 0.45)
      ..quadraticBezierTo(size.width * 0.28, size.height * 0.85, size.width * 0.58, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(creamPath, Paint()..color = const Color(0xFFFFFBEB));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GoldSwipePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.gold
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8
      ..strokeCap = StrokeCap.round;
    final path = Path()
      ..moveTo(4, size.height * 0.8)
      ..quadraticBezierTo(size.width * 0.5, 0, size.width - 4, size.height * 0.5);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
