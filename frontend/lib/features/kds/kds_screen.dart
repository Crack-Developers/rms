import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/network/socket_service.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

class KdsScreen extends ConsumerStatefulWidget {
  const KdsScreen({super.key});

  @override
  ConsumerState<KdsScreen> createState() => _KdsScreenState();
}

class _KdsScreenState extends ConsumerState<KdsScreen> {
  bool _loading = true;
  String? _error;
  List<dynamic> _kots = [];
  StreamSubscription<RealtimeEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = ref.read(socketServiceProvider).events.listen((evt) {
      if (evt.name == 'kot:fired' || evt.name == 'kot:print_result' || evt.name == 'order:updated') {
        _load(silent: true);
      }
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
      final res = await ref.read(apiClientProvider).get('/kots/active');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _kots = (res['kots'] as List<dynamic>?) ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.toString(); });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          color: AppColors.navySecondary,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Row(
            children: [
              const Icon(Icons.soup_kitchen_rounded, color: AppColors.gold),
              const SizedBox(width: 10),
              const Text(
                'Kitchen Display & Active KOTs',
                style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45), width: 1.2),
                ),
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('Refresh'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const LoadingStateView(message: 'Loading active kitchen tickets...')
              : _error != null
                  ? ErrorStateView(message: _error!, onRetry: _load)
                  : _kots.isEmpty
                      ? const EmptyStateView(
                          icon: Icons.soup_kitchen_outlined,
                          title: 'No active kitchen tickets',
                          subtitle: 'Fired KOTs for open and running tables appear here in real time.',
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(22),
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 390,
                            mainAxisSpacing: 16,
                            crossAxisSpacing: 16,
                            childAspectRatio: 0.86,
                          ),
                          itemCount: _kots.length,
                          itemBuilder: (_, idx) {
                            final kot = _kots[idx] as Map<String, dynamic>;
                            final items = (kot['items'] as List<dynamic>?) ?? [];
                            final printStatus = (kot['print_status'] as String?) ?? 'PENDING';
                            final isFailed = printStatus == 'FAILED';

                            return Card(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: isFailed ? AppColors.onHoldBg : AppColors.navyDark,
                                      borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '${kot['kot_number']} · R${kot['round_number']}',
                                            style: TextStyle(
                                              color: isFailed ? AppColors.onHoldFg : AppColors.gold,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          (kot['table_number'] as String?) ?? (kot['service_type'] as String),
                                          style: TextStyle(
                                            color: isFailed ? AppColors.onHoldFg : Colors.white,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          'Waiter: ${kot['waiter_name'] ?? 'Desk'}',
                                          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                        ),
                                        Text(
                                          formatIstTime(kot['fired_at'] as String?),
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Divider(),
                                  Expanded(
                                    child: ListView.builder(
                                      padding: const EdgeInsets.all(12),
                                      itemCount: items.length,
                                      itemBuilder: (_, i) {
                                        final item = items[i] as Map<String, dynamic>;
                                        final cancelled = item['status'] == 'CANCELLED';
                                        return Padding(
                                          padding: const EdgeInsets.only(bottom: 8),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${item['billable_quantity']} × ${item['dish_name']} (${item['portion_name']})',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 13.5,
                                                  decoration: cancelled ? TextDecoration.lineThrough : null,
                                                ),
                                              ),
                                              if ((item['note'] as String?)?.isNotEmpty == true)
                                                Text(
                                                  'Note: ${item['note']}',
                                                  style: const TextStyle(fontSize: 12, color: AppColors.occupiedFg),
                                                ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  const Divider(),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    child: Row(
                                      children: [
                                        StatusPill(
                                          label: printStatus,
                                          fg: printStatus == 'PRINTED'
                                              ? AppColors.availableFg
                                              : (isFailed ? AppColors.onHoldFg : AppColors.occupiedFg),
                                          bg: printStatus == 'PRINTED'
                                              ? AppColors.availableBg
                                              : (isFailed ? AppColors.onHoldBg : AppColors.occupiedBg),
                                        ),
                                        const Spacer(),
                                        TextButton.icon(
                                          onPressed: () async {
                                            try {
                                              await ref.read(apiClientProvider).post('/kots/${kot['id']}/reprint');
                                              if (mounted) showAppToast(context, 'KOT reprint queued');
                                            } catch (e) {
                                              if (mounted) showAppToast(context, e.toString(), isError: true);
                                            }
                                          },
                                          icon: const Icon(Icons.print_outlined, size: 16),
                                          label: const Text('Reprint'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}
