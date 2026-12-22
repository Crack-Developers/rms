import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/backend_config.dart';
import '../../core/theme/app_theme.dart';
import '../auth/session_controller.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  Future<void> _editAddressDialog(String current) async {
    final ctrl = TextEditingController(text: current);
    String? errText;
    final nextAddr = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('BACKEND IP AND PORT'),
          content: TextField(
            controller: ctrl,
            decoration: InputDecoration(
              hintText: '10.0.1.7:3001',
              errorText: errText,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('GO BACK'),
            ),
            ElevatedButton(
              onPressed: () {
                try {
                  BackendConfig.parseHostPort(ctrl.text);
                  Navigator.pop(ctx, ctrl.text);
                } catch (e) {
                  setDialogState(() => errText = e.toString());
                }
              },
              child: const Text('TRY NOW'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (nextAddr != null) {
      await ref
          .read(sessionControllerProvider.notifier)
          .updateBackendAddress(nextAddr);
    }
  }

  Future<void> _confirmSignOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'This phone stays paired to the branch. The next waiter signs in with their own PIN.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('GO BACK'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('SIGN OUT'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(sessionControllerProvider.notifier).signOut();
    }
  }

  Future<void> _confirmUnpair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unpair this phone?'),
        content: const Text(
          'Unpairing forgets the branch and the device token. You will need a new QR from the desktop to use this phone again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('GO BACK'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: CampeePalette.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('UNPAIR THIS PHONE'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(sessionControllerProvider.notifier).unpair();
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final pairing = session.pairing;
    final user = session.user;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'SIGNED IN AS',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: CampeePalette.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                _Row('Name', user?.fullName ?? pairing?.waiterName ?? '-'),
                _Row('Username', user?.username ?? pairing?.username ?? '-'),
                _Row('Employee Code', user?.employeeCode ?? '-'),
                _Row('Role', user?.role ?? 'WAITER'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'YOUR BRANCH',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: CampeePalette.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                _Row(
                  'Branch',
                  session.branch?.name ?? pairing?.branchName ?? 'Unnamed branch',
                ),
                _Row(
                  'Pairing',
                  (pairing?.hasDevicePairing ?? false) ? 'Paired QR Device' : 'Not paired (PIN)',
                ),
                _Row('Device ID', pairing?.deviceId ?? '-'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      'BACKEND IP AND PORT',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: CampeePalette.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    if (pairing != null)
                      TextButton(
                        onPressed: () =>
                            _editAddressDialog('${pairing.host}:${pairing.port}'),
                        child: const Text('Edit'),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                _Row(
                  'Address',
                  pairing != null ? '${pairing.host}:${pairing.port}' : '-',
                ),
                _Row('WiFi', session.wifiStatus.bannerText),
                _Row('Phone IP', session.wifiStatus.wifiIp ?? '-'),
                _Row(
                  'Realtime',
                  session.socketConnected ? 'Connected (/branch)' : 'Disconnected',
                ),
                _Row('Version', BackendConfig.appVersion),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ElevatedButton.icon(
          onPressed: () =>
              ref.read(sessionControllerProvider.notifier).bootstrap(),
          icon: const Icon(Icons.radar_rounded),
          label: const Text('TRY NOW'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _confirmSignOut,
          icon: const Icon(Icons.logout_rounded),
          label: const Text('SIGN OUT'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: CampeePalette.danger,
            side: const BorderSide(color: CampeePalette.danger),
          ),
          onPressed: _confirmUnpair,
          icon: const Icon(Icons.link_off_rounded),
          label: const Text('UNPAIR THIS PHONE'),
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              color: CampeePalette.textSecondary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: CampeePalette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
