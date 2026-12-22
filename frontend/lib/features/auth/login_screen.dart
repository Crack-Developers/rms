import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  bool _isWaiterMode = false;
  bool _loading = false;
  final _userCtrl = TextEditingController(text: 'desk');
  final _passCtrl = TextEditingController();
  final _waiterIdCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _waiterIdCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final Map<String, dynamic> res;
      if (_isWaiterMode) {
        res = await api.post('/auth/login/pin', data: {
          'identifier': _waiterIdCtrl.text.trim(),
          'pin': _pinCtrl.text.trim(),
        });
      } else {
        res = await api.post('/auth/login', data: {
          'username': _userCtrl.text.trim(),
          'password': _passCtrl.text,
        });
      }
      final token = res['token'];
      final user = res['user'];
      if (token is! String || token.isEmpty || user is! Map) {
        throw Exception('Unexpected response from backend server. Make sure CampBee RMS backend is running on port 3001.');
      }
      await ref.read(sessionProvider.notifier).setAuthenticatedSession(
            token: token,
            user: Map<String, dynamic>.from(user),
          );
      if (mounted) context.go('/pos');
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _quickDeskSignIn() async {
    setState(() => _loading = true);
    try {
      final api = ref.read(apiClientProvider);
      final res = await api.post('/auth/desk', data: {});
      final token = res['token'];
      final user = res['user'];
      if (token is! String || token.isEmpty || user is! Map) {
        throw Exception('Unexpected response from backend server. Make sure CampBee RMS backend is running on port 3001.');
      }
      await ref.read(sessionProvider.notifier).setAuthenticatedSession(
            token: token,
            user: Map<String, dynamic>.from(user),
          );
      if (mounted) context.go('/pos');
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showServerDialog() async {
    final ctrl = TextEditingController(text: ref.read(sessionProvider).serverUrl);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Backend Server Address'),
        content: SizedBox(
          width: 380,
          child: TextField(
            controller: ctrl,
            decoration: const InputDecoration(
              labelText: 'Server URL',
              hintText: 'http://192.168.1.10:3001',
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Connect')),
        ],
      ),
    );
    if (saved != null && saved.isNotEmpty) {
      await ref.read(sessionProvider.notifier).updateServerUrl(saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);

    return Scaffold(
      backgroundColor: AppColors.navyDark,
      body: Center(
        child: Container(
          width: 440,
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const CampbeeLogoMark(size: 40),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('CampBee RMS', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                      Text(
                        '${session.lanHost}:${session.lanPort}',
                        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                      ),
                    ],
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Change Backend URL',
                    onPressed: _showServerDialog,
                    icon: const Icon(Icons.settings_ethernet, color: AppColors.textSecondary),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Desk / Admin'), icon: Icon(Icons.desktop_windows_outlined, size: 16)),
                  ButtonSegment(value: true, label: Text('Waiter PIN'), icon: Icon(Icons.pin_outlined, size: 16)),
                ],
                selected: {_isWaiterMode},
                onSelectionChanged: (s) => setState(() => _isWaiterMode = s.first),
              ),
              const SizedBox(height: 20),
              if (!_isWaiterMode) ...[
                TextField(
                  controller: _userCtrl,
                  decoration: const InputDecoration(labelText: 'Username'),
                  onSubmitted: (_) => _login(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password'),
                  onSubmitted: (_) => _login(),
                ),
              ] else ...[
                TextField(
                  controller: _waiterIdCtrl,
                  decoration: const InputDecoration(labelText: 'Waiter username or employee code'),
                  onSubmitted: (_) => _login(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'PIN'),
                  onSubmitted: (_) => _login(),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton(
                  onPressed: _loading ? null : _login,
                  child: _loading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white),
                        )
                      : Text(_isWaiterMode ? 'Sign in with PIN' : 'Sign in'),
                ),
              ),
              if (!_isWaiterMode) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 42,
                  child: OutlinedButton.icon(
                    onPressed: _loading ? null : _quickDeskSignIn,
                    icon: const Icon(Icons.bolt_rounded, size: 18, color: AppColors.goldHover),
                    label: const Text('Quick Desk Unlock (Localhost)'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
