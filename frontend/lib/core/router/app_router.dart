import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/login_screen.dart';
import '../../features/kds/kds_screen.dart';
import '../../features/menu/menu_screen.dart';
import '../../features/pos/order_taking_screen.dart';
import '../../features/pos/pos_screen.dart';
import '../../features/printers/printers_screen.dart';
import '../../features/reports/reports_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/setup/setup_screen.dart';
import '../../features/waiters/waiters_screen.dart';
import '../state/app_state.dart';
import '../widgets/app_shell.dart';
import '../widgets/common_widgets.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final session = ref.watch(sessionProvider);

  return GoRouter(
    initialLocation: '/pos',
    redirect: (context, state) {
      if (session.loading || session.bootstrapError != null) {
        return '/boot';
      }
      final loc = state.matchedLocation;
      if (session.setupRequired) {
        return loc == '/setup' ? null : '/setup';
      }
      if (!session.isAuthenticated) {
        return loc == '/login' ? null : '/login';
      }
      if (loc == '/setup' || loc == '/login' || loc == '/boot') {
        return '/pos';
      }
      if (!session.isDeskOrAdmin &&
          const {'/menu', '/waiters', '/printers', '/settings', '/reports'}.contains(loc)) {
        return '/pos';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/boot',
        builder: (ctx, state) => _BootScreen(
          error: session.bootstrapError,
          serverUrl: session.serverUrl,
          onRetry: () => ref.read(sessionProvider.notifier).bootstrap(),
          onChangeUrl: (url) => ref.read(sessionProvider.notifier).updateServerUrl(url),
        ),
      ),
      GoRoute(path: '/setup', builder: (_, __) => const SetupScreen()),
      GoRoute(path: '/login', builder: (_, __) => const LoginScreen()),
      ShellRoute(
        builder: (context, state, child) => AppShell(
          currentRoute: state.matchedLocation,
          child: child,
        ),
        routes: [
          GoRoute(path: '/pos', builder: (_, __) => const PosScreen()),
          GoRoute(
            path: '/pos/order/:orderId',
            builder: (_, state) => OrderTakingScreen(orderId: state.pathParameters['orderId']!),
          ),
          GoRoute(path: '/kds', builder: (_, __) => const KdsScreen()),
          GoRoute(path: '/menu', builder: (_, __) => const MenuScreen()),
          GoRoute(path: '/waiters', builder: (_, __) => const WaitersScreen()),
          GoRoute(path: '/printers', builder: (_, __) => const PrintersScreen()),
          GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
          GoRoute(path: '/reports', builder: (_, __) => const ReportsScreen()),
        ],
      ),
    ],
  );
});

class _BootScreen extends StatelessWidget {
  const _BootScreen({
    required this.error,
    required this.serverUrl,
    required this.onRetry,
    required this.onChangeUrl,
  });

  final String? error;
  final String serverUrl;
  final VoidCallback onRetry;
  final ValueChanged<String> onChangeUrl;

  @override
  Widget build(BuildContext context) {
    if (error == null) {
      return const Scaffold(body: LoadingStateView(message: 'Connecting to CampBee RMS backend...'));
    }
    final ctrl = TextEditingController(text: serverUrl);
    return Scaffold(
      body: Center(
        child: SizedBox(
          width: 440,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off_rounded, size: 40, color: Color(0xFFDC2626)),
                  const SizedBox(height: 12),
                  const Text('Backend Unavailable', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text(error!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 16),
                  TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Server URL')),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton(
                        onPressed: () => onChangeUrl(ctrl.text.trim()),
                        child: const Text('Save URL & Connect'),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
