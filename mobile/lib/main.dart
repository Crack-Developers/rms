import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/login_screen.dart';
import 'features/auth/offline_screen.dart';
import 'features/auth/session_controller.dart';
import 'features/diagnostics/connection_indicator.dart';
import 'features/pairing/pairing_screen.dart';
import 'features/service/order_controller.dart';
import 'features/shell/waiter_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: CampeeWaiterApp()));
}

class CampeeWaiterApp extends ConsumerStatefulWidget {
  const CampeeWaiterApp({super.key});

  @override
  ConsumerState<CampeeWaiterApp> createState() => _CampeeWaiterAppState();
}

class _CampeeWaiterAppState extends ConsumerState<CampeeWaiterApp>
    with WidgetsBindingObserver {
  final _navKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() => ref.read(sessionControllerProvider.notifier).bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(sessionControllerProvider.notifier).maybeReconnectOnOpen());
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SessionState>(sessionControllerProvider, (prev, next) {
      if ((next.status == SessionStatus.unpaired ||
              next.status == SessionStatus.pairedSignedOut) &&
          prev?.status == SessionStatus.authenticated) {
        ref.read(orderControllerProvider.notifier).clear();
        _navKey.currentState?.popUntil((r) => r.isFirst);
      }
    });

    return MaterialApp(
      title: 'Campee Waiter',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navKey,
      theme: buildCampeeTheme(),
      builder: (context, child) => Column(
        children: [
          const LiveBannerHost(),
          Expanded(child: child ?? const SizedBox.shrink()),
        ],
      ),
      home: const _SessionGate(),
    );
  }
}

class _SessionGate extends ConsumerWidget {
  const _SessionGate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControllerProvider);

    switch (session.status) {
      case SessionStatus.loading:
      case SessionStatus.connecting:
      case SessionStatus.discovering:
        final progress = session.discoveryTotal > 0
            ? (session.discoveryProbed / session.discoveryTotal).clamp(0.0, 1.0)
            : null;
        return Scaffold(
          backgroundColor: CampeePalette.navy,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      'assets/images/logo.png',
                      width: 96,
                      height: 96,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Campee Waiter',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const CircularProgressIndicator(color: CampeePalette.gold),
                  if (session.status == SessionStatus.discovering &&
                      progress != null) ...[
                    const SizedBox(height: 18),
                    SizedBox(
                      width: 240,
                      child: LinearProgressIndicator(
                        value: progress,
                        color: CampeePalette.gold,
                        backgroundColor: Colors.white24,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    session.statusMessage,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                ],
              ),
            ),
          ),
        );
      case SessionStatus.waitingWifi:
      case SessionStatus.offline:
        return const OfflineScreen();
      case SessionStatus.unpaired:
        return const PairingScreen();
      case SessionStatus.pairedSignedOut:
        return const LoginScreen();
      case SessionStatus.authenticated:
        return const WaiterShell();
    }
  }
}
