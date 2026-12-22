import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import 'session_controller.dart';

class OfflineScreen extends ConsumerWidget {
  const OfflineScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControllerProvider);
    final notifier = ref.read(sessionControllerProvider.notifier);
    final waitingWifi = session.status == SessionStatus.waitingWifi;

    return Scaffold(
      backgroundColor: CampeePalette.navy,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 78,
                        height: 78,
                        decoration: BoxDecoration(
                          color: (waitingWifi
                                  ? CampeePalette.danger
                                  : CampeePalette.warning)
                              .withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          waitingWifi
                              ? Icons.wifi_off_rounded
                              : Icons.cloud_off_rounded,
                          size: 42,
                          color: waitingWifi
                              ? CampeePalette.danger
                              : CampeePalette.warning,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        waitingWifi
                            ? 'Waiting for restaurant WiFi'
                            : 'Connection failed',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: CampeePalette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        waitingWifi
                            ? session.wifiStatus.bannerText
                            : (session.errorMessage ??
                                'Cannot reach the branch backend. Check you are on the restaurant WiFi.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15.5,
                          color: CampeePalette.textSecondary,
                          height: 1.45,
                        ),
                      ),
                      if (session.pairing != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          '${session.pairing!.branchName} • ${session.pairing!.host}:${session.pairing!.port}',
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: CampeePalette.textPrimary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 22),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => notifier.bootstrap(),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('TRY AGAIN'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: () => notifier.unpair(),
                          child: const Text('SCAN A DIFFERENT CODE'),
                        ),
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
