import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';

class WaitersScreen extends ConsumerStatefulWidget {
  const WaitersScreen({super.key});

  @override
  ConsumerState<WaitersScreen> createState() => _WaitersScreenState();
}

class _WaitersScreenState extends ConsumerState<WaitersScreen> {
  bool _loading = true;
  String? _error;
  List<dynamic> _waiters = [];
  String _search = '';
  StreamSubscription<RealtimeEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (evt.name == 'staff:changed') _load(silent: true);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final res = await ref.read(apiClientProvider).get('/waiters');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _waiters = (res['waiters'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.toString(); });
    }
  }

  Future<void> _openWaiterForm({Map<String, dynamic>? existing}) async {
    final nameCtrl = TextEditingController(text: (existing?['full_name'] as String?) ?? '');
    final userCtrl = TextEditingController(text: (existing?['username'] as String?) ?? '');
    final codeCtrl = TextEditingController(text: (existing?['employee_code'] as String?) ?? '');
    final pinCtrl = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add Waiter' : 'Edit Waiter'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full name *')),
              const SizedBox(height: 10),
              TextField(controller: userCtrl, decoration: const InputDecoration(labelText: 'Username *')),
              const SizedBox(height: 10),
              TextField(controller: codeCtrl, decoration: const InputDecoration(labelText: 'Employee code (optional)')),
              if (existing == null) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '4-8 digit PIN *'),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              try {
                final api = ref.read(apiClientProvider);
                if (existing == null) {
                  await api.post('/waiters', data: {
                    'fullName': nameCtrl.text.trim(),
                    'username': userCtrl.text.trim(),
                    'employeeCode': codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                    'pin': pinCtrl.text.trim(),
                  });
                } else {
                  await api.patch('/waiters/${existing['id']}', data: {
                    'fullName': nameCtrl.text.trim(),
                    'username': userCtrl.text.trim(),
                    'employeeCode': codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                  });
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
              }
            },
            child: Text(existing == null ? 'Add Waiter' : 'Save'),
          ),
        ],
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _showResetPinDialog(Map<String, dynamic> waiter) async {
    final pinCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reset PIN for ${waiter['full_name']}'),
        content: TextField(
          controller: pinCtrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'New 4-8 digit PIN *'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              try {
                await ref.read(apiClientProvider).post('/waiters/${waiter['id']}/reset-pin', data: {'pin': pinCtrl.text.trim()});
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
              }
            },
            child: const Text('Reset PIN'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) showAppToast(context, 'PIN reset successfully');
  }

  Future<void> _showQrDialog(Map<String, dynamic> waiter) async {
    try {
      final res = await ref.read(apiClientProvider).post('/waiters/${waiter['id']}/pair-token');
      if (!mounted) return;
      final qrPayload = res['qrPayload'] as String;
      final token = res['token'] as String;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Pair Device · ${waiter['full_name']}'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Scan this QR code from the waiter handheld device within 10 minutes. Single-use only.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: QrImageView(data: qrPayload, size: 210),
                ),
                const SizedBox(height: 12),
                SelectableText(
                  'Token: $token',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: qrPayload));
                showAppToast(ctx, 'Pairing payload copied');
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copy Payload'),
            ),
            ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showAppToast(context, e.toString(), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _waiters.where((w) {
      if (_search.trim().isEmpty) return true;
      final q = _search.trim().toLowerCase();
      return (w['full_name'] as String).toLowerCase().contains(q) ||
          (w['username'] as String).toLowerCase().contains(q) ||
          ((w['employee_code'] as String?) ?? '').toLowerCase().contains(q);
    }).toList();

    return Column(
      children: [
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 280,
                child: TextField(
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search by name, username, or code',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 13),
                    prefixIcon: Icon(Icons.search, color: Colors.white.withValues(alpha: 0.65), size: 18),
                    filled: true,
                    fillColor: AppColors.navyDark,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
              ),
              const SizedBox(width: 14),
              Text(
                '${filtered.length} waiter${filtered.length == 1 ? '' : 's'}',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: () => _openWaiterForm(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add waiter'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading waiters...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _load)
                  : filtered.isEmpty
                      ? EmptyStateView(
                          icon: Icons.people_outline,
                          title: 'No waiters yet',
                          subtitle: 'Add waiters and pair their handheld phones with single-use QR tokens.',
                          action: ElevatedButton.icon(
                            onPressed: () => _openWaiterForm(),
                            icon: const Icon(Icons.add),
                            label: const Text('Add waiter'),
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(18),
                          child: Wrap(
                            spacing: 16,
                            runSpacing: 16,
                            children: filtered.map((w) {
                              final waiter = w as Map<String, dynamic>;
                              final active = waiter['is_active'] == 1;
                              final devices = (waiter['devices'] as List<dynamic>?) ?? [];
                              final initials = (waiter['full_name'] as String).isNotEmpty
                                  ? (waiter['full_name'] as String)[0].toUpperCase()
                                  : 'W';

                              return SizedBox(
                                width: 370,
                                child: Card(
                                  child: Padding(
                                    padding: const EdgeInsets.all(20),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Stack(
                                              children: [
                                                CircleAvatar(
                                                  backgroundColor: AppColors.goldHover,
                                                  foregroundColor: Colors.white,
                                                  child: Text(initials, style: const TextStyle(fontWeight: FontWeight.w700)),
                                                ),
                                                Positioned(
                                                  right: 0,
                                                  bottom: 0,
                                                  child: Container(
                                                    width: 11,
                                                    height: 11,
                                                    decoration: BoxDecoration(
                                                      color: active ? AppColors.availableFg : AppColors.textSecondary,
                                                      shape: BoxShape.circle,
                                                      border: Border.all(color: Colors.white, width: 2),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(waiter['full_name'] as String, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                                                  Text(
                                                    '${(waiter['username'] as String).toUpperCase()}${waiter['employee_code'] != null ? ' · ${waiter['employee_code']}' : ''} · ${devices.length} phone${devices.length == 1 ? '' : 's'}',
                                                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 12),
                                        if (devices.isEmpty)
                                          const Text('No paired devices', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary))
                                        else
                                          ...devices.map((d) => Padding(
                                                padding: const EdgeInsets.only(bottom: 6),
                                                child: Row(
                                                  children: [
                                                    const Icon(Icons.smartphone, size: 15, color: AppColors.textSecondary),
                                                    const SizedBox(width: 6),
                                                    Expanded(
                                                      child: Text(
                                                        (d['device_name'] as String?) ?? 'Handheld',
                                                        style: const TextStyle(fontSize: 12.5),
                                                      ),
                                                    ),
                                                    TextButton(
                                                      style: TextButton.styleFrom(
                                                        foregroundColor: AppColors.danger,
                                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                        minimumSize: Size.zero,
                                                      ),
                                                      onPressed: () async {
                                                        await ref.read(apiClientProvider).delete('/devices/${d['id']}');
                                                        await _load();
                                                      },
                                                      child: const Text('Revoke', style: TextStyle(fontSize: 12.5)),
                                                    ),
                                                  ],
                                                ),
                                              )),
                                        const SizedBox(height: 14),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: OutlinedButton.icon(
                                                onPressed: active ? () => _showQrDialog(waiter) : null,
                                                icon: const Icon(Icons.qr_code_2, size: 16, color: AppColors.goldHover),
                                                label: const Text('Show QR'),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: OutlinedButton.icon(
                                                onPressed: () => _openWaiterForm(existing: waiter),
                                                icon: const Icon(Icons.edit_outlined, size: 16, color: AppColors.goldHover),
                                                label: const Text('Edit'),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                                          children: [
                                            TextButton.icon(
                                              onPressed: () => _showResetPinDialog(waiter),
                                              icon: const Icon(Icons.password, size: 15),
                                              label: const Text('Reset PIN', style: TextStyle(fontSize: 12.5)),
                                            ),
                                            TextButton.icon(
                                              onPressed: () async {
                                                await ref.read(apiClientProvider).patch('/waiters/${waiter['id']}', data: {
                                                  'isActive': !active,
                                                });
                                                await _load();
                                              },
                                              icon: Icon(active ? Icons.pause_circle_outline : Icons.play_circle_outline, size: 15),
                                              label: Text(active ? 'Deactivate' : 'Activate', style: const TextStyle(fontSize: 12.5)),
                                            ),
                                          ],
                                        ),
                                        Center(
                                          child: TextButton.icon(
                                            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                                            onPressed: () async {
                                              final ok = await confirmDestructiveDialog(
                                                context,
                                                title: 'Delete ${waiter['full_name']}?',
                                                message: 'Waiter access and paired devices will be permanently removed.',
                                                confirmLabel: 'Delete waiter',
                                              );
                                              if (ok) {
                                                try {
                                                  await ref.read(apiClientProvider).delete('/waiters/${waiter['id']}');
                                                  await _load();
                                                } catch (e) {
                                                  if (mounted) showAppToast(context, e.toString(), isError: true);
                                                }
                                              }
                                            },
                                            icon: const Icon(Icons.delete_outline, size: 15),
                                            label: const Text('Delete waiter', style: TextStyle(fontSize: 12.5)),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
        ),
      ],
    );
  }
}
