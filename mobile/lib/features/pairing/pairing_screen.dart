import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../auth/data/auth_models.dart';
import '../auth/session_controller.dart';
import 'qr_scan_sheet.dart';

class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  bool _pairingBusy = false;

  Future<void> _scanQr() async {
    final payload = await Navigator.of(context).push<PairingPayload>(
      MaterialPageRoute(builder: (_) => const QrScanSheet()),
    );
    if (payload == null || !mounted) return;

    setState(() => _pairingBusy = true);
    try {
      await ref.read(sessionControllerProvider.notifier).completeQrPairing(payload);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    } finally {
      if (mounted) setState(() => _pairingBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final wifiOk = session.wifiStatus.isWifiAllowed;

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
                          borderRadius: BorderRadius.circular(20),
                          child: Image.asset(
                            'assets/images/logo.png',
                            width: 96,
                            height: 96,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        'Connect this phone',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: CampeePalette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Scan the QR code on the Desktop POS (Waiters & QR → Show QR). The app connects automatically over your restaurant WiFi.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15.5,
                          color: CampeePalette.textSecondary,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: wifiOk
                              ? CampeePalette.billingBg
                              : CampeePalette.occupiedBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: wifiOk
                                ? CampeePalette.billingBorder
                                : CampeePalette.occupiedBorder,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              wifiOk ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                              size: 23,
                              color: wifiOk
                                  ? CampeePalette.billingFg
                                  : CampeePalette.occupiedFg,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                session.wifiStatus.bannerText,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: wifiOk
                                      ? CampeePalette.billingFg
                                      : CampeePalette.occupiedFg,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (session.errorMessage != null &&
                          session.errorMessage!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: CampeePalette.danger.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: CampeePalette.danger.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            session.errorMessage!,
                            style: const TextStyle(
                              color: CampeePalette.danger,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(0, 60),
                        ),
                        onPressed: _pairingBusy || !wifiOk ? null : _scanQr,
                        icon: _pairingBusy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: CampeePalette.navy,
                                ),
                              )
                            : const Icon(Icons.qr_code_scanner_rounded, size: 26),
                        label: Text(
                          _pairingBusy ? 'CONNECTING...' : 'SCAN QR CODE',
                        ),
                      ),
                      if (!wifiOk) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => ref
                              .read(sessionControllerProvider.notifier)
                              .bootstrap(),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('CHECK WIFI AGAIN'),
                        ),
                      ],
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
