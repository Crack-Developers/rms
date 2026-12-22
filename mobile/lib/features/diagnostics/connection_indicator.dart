import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../auth/session_controller.dart';

class ConnectionIndicator extends ConsumerWidget {
  const ConnectionIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControllerProvider);
    final Color dotColor;
    if (!session.wifiStatus.isWifiAllowed) {
      dotColor = CampeePalette.danger;
    } else if (session.status == SessionStatus.authenticated && session.socketConnected) {
      dotColor = const Color(0xFF22C55E);
    } else if (session.status == SessionStatus.connecting ||
        session.status == SessionStatus.discovering ||
        session.isReconnecting) {
      dotColor = CampeePalette.gold;
    } else {
      dotColor = CampeePalette.danger;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: CampeePalette.navySecondary,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(
            session.connectionLabel,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class LiveBannerHost extends ConsumerWidget {
  const LiveBannerHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControllerProvider);
    final items = <Widget>[];

    if (!session.wifiStatus.isWifiAllowed) {
      items.add(
        Material(
          color: CampeePalette.danger,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_rounded, color: Colors.white, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      session.wifiStatus.bannerText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        ref.read(sessionControllerProvider.notifier).maybeReconnectOnOpen(),
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    child: const Text('TRY NOW'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final alert = session.printAlert;
    if (alert != null) {
      items.add(
        Material(
          color: CampeePalette.occupiedFg,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.print_disabled, color: Colors.white, size: 21),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    alert.message,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white, size: 18),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () =>
                      ref.read(sessionControllerProvider.notifier).clearPrintAlert(),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (items.isEmpty) return const SizedBox.shrink();
    return Column(mainAxisSize: MainAxisSize.min, children: items);
  }
}
