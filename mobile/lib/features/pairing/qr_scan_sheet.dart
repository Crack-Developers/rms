import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../../core/theme/app_theme.dart';
import '../auth/data/auth_models.dart';

class QrScanSheet extends StatefulWidget {
  const QrScanSheet({super.key});

  @override
  State<QrScanSheet> createState() => _QrScanSheetState();
}

class _QrScanSheetState extends State<QrScanSheet> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _handled = false;
  bool _torchOn = false;
  String? _parseError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onRawBarcode(String raw) {
    if (_handled) return;
    try {
      final payload = PairingPayload.parse(raw);
      _handled = true;
      Navigator.of(context).pop(payload);
    } catch (e) {
      setState(() => _parseError = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CampeePalette.navy,
      appBar: AppBar(
        title: const Text('Scan pairing code'),
        actions: [
          IconButton(
            tooltip: 'Torch',
            icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
            onPressed: () async {
              await _controller.toggleTorch();
              setState(() => _torchOn = !_torchOn);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: CampeePalette.navySecondary,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
            child: const Text(
              "Scan the QR on the desktop's Waiters & QR panel.",
              style: TextStyle(color: Colors.white70, fontSize: 15.5),
            ),
          ),
          if (_parseError != null)
            Container(
              width: double.infinity,
              color: CampeePalette.danger,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: Colors.white, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _parseError!,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                MobileScanner(
                  controller: _controller,
                  errorBuilder: (context, error, child) {
                    final msg = switch (error.errorCode) {
                      MobileScannerErrorCode.permissionDenied =>
                        'Camera permission denied. Allow camera permission and try again.',
                      MobileScannerErrorCode.unsupported =>
                        'Scanning is not supported on this device.',
                      _ =>
                        error.errorDetails?.message ?? 'The camera is unavailable.',
                    };
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          msg,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                        ),
                      ),
                    );
                  },
                  onDetect: (capture) {
                    for (final b in capture.barcodes) {
                      final raw = b.rawValue;
                      if (raw != null && raw.isNotEmpty) {
                        _onRawBarcode(raw);
                        break;
                      }
                    }
                  },
                ),
                Container(
                  width: 248,
                  height: 248,
                  decoration: BoxDecoration(
                    border: Border.all(color: CampeePalette.gold, width: 3),
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white30),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('GO BACK'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
