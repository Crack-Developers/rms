import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import 'session_controller.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _usernameCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  bool _showPin = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final pairing = ref.read(sessionControllerProvider).pairing;
    if (pairing?.username != null && pairing!.username!.isNotEmpty) {
      _usernameCtrl.text = pairing.username!;
    }
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final user = _usernameCtrl.text.trim();
    final pin = _pinCtrl.text.trim();
    if (user.isEmpty || pin.length < 4) {
      setState(() => _error = 'Enter your username and 4–6 digit PIN.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref.read(sessionControllerProvider.notifier).loginWithPin(
            username: user,
            pin: pin,
          );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final pairing = session.pairing;
    final hasDevicePair = pairing?.hasDevicePairing ?? false;

    return Scaffold(
      backgroundColor: CampeePalette.navy,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(18),
                          child: Image.asset(
                            'assets/images/logo.png',
                            width: 80,
                            height: 80,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Sign in with your username and PIN.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: CampeePalette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: CampeePalette.background,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: CampeePalette.border),
                        ),
                        child: Column(
                          children: [
                            const Text(
                              'YOUR BRANCH',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: CampeePalette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              pairing?.branchName ?? 'Unnamed branch',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: CampeePalette.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!hasDevicePair) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Without a scanned code this phone is not paired, so you will enter your PIN each time the app starts.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14.5,
                            color: CampeePalette.textSecondary,
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: CampeePalette.danger.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: CampeePalette.danger.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              color: CampeePalette.danger,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      TextField(
                        controller: _usernameCtrl,
                        style: const TextStyle(fontSize: 17),
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: 'Username',
                          prefixIcon: Icon(Icons.person_outline, size: 24),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _pinCtrl,
                        style: const TextStyle(fontSize: 17),
                        obscureText: !_showPin,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        onSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: 'PIN (4–6 digits)',
                          counterText: '',
                          prefixIcon: const Icon(Icons.pin_outlined, size: 24),
                          suffixIcon: IconButton(
                            tooltip: _showPin ? 'Hide PIN' : 'Show PIN',
                            icon: Icon(
                              _showPin ? Icons.visibility_off : Icons.visibility,
                            ),
                            onPressed: () => setState(() => _showPin = !_showPin),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: _submitting ? null : _submit,
                        child: Text(_submitting ? 'SIGNING IN...' : 'SIGN IN'),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Forgotten your PIN? A receptionist can set a new one from the desktop. Nobody can read your existing PIN back to you.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          color: CampeePalette.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(sessionControllerProvider.notifier).unpair(),
                        icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                        label: const Text('SCAN A DIFFERENT CODE'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
