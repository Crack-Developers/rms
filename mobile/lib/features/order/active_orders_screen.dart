import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../service/active_orders_controller.dart';
import '../service/order_controller.dart';
import 'order_screen.dart';

class ActiveOrdersScreen extends ConsumerWidget {
  const ActiveOrdersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(activeOrdersControllerProvider);
    final ctrl = ref.read(activeOrdersControllerProvider.notifier);

    if (state.isLoading && state.orders.isEmpty && state.kots.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: () => ctrl.load(),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const Text(
                'ACTIVE ORDERS',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: CampeePalette.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '(${state.orders.length})',
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: CampeePalette.textSecondary,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 24),
                onPressed: () => ctrl.load(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (state.orders.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'Nothing open. Orders you take appear here.',
                    style: TextStyle(fontSize: 15.5, color: CampeePalette.textSecondary),
                  ),
                ),
              ),
            )
          else
            ...state.orders.map((order) {
              final pending = order.pendingLines.length;
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: CampeePalette.navy,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      order.tableNumber ?? order.serviceType,
                      style: const TextStyle(
                        fontSize: 15,
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  title: Text(
                    order.partyLabel != null && order.partyLabel!.isNotEmpty
                        ? '${order.orderNumber} • ${order.partyLabel}'
                        : order.orderNumber,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    '${order.status} • ${order.firedLines.length} sent${pending > 0 ? ' • $pending pending' : ''}',
                    style: const TextStyle(fontSize: 14.5),
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatPaise(order.grandTotal),
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 17,
                        ),
                      ),
                      if (order.openedAt != null)
                        Text(
                          formatElapsed(order.openedAt),
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: CampeePalette.textSecondary,
                          ),
                        ),
                    ],
                  ),
                  onTap: () async {
                    await ref
                        .read(orderControllerProvider.notifier)
                        .openExistingOrder(order.id);
                    if (!context.mounted) return;
                    await Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const OrderScreen()),
                    );
                    await ctrl.load(silent: true);
                  },
                ),
              );
            }),
          const SizedBox(height: 20),
          Row(
            children: [
              const Text(
                'ACTIVE KOTS',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: CampeePalette.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '(${state.kots.length})',
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: CampeePalette.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (state.kots.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'Orders you take and rounds you send will appear here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15.5, color: CampeePalette.textSecondary),
                  ),
                ),
              ),
            )
          else
            ...state.kots.map((kot) {
              final failed = kot.printStatus.toUpperCase() == 'FAILED' ||
                  kot.printStatus.toUpperCase() == 'REPRINT_NEEDED';
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: CircleAvatar(
                    radius: 22,
                    backgroundColor: failed
                        ? CampeePalette.danger.withValues(alpha: 0.14)
                        : CampeePalette.navy,
                    foregroundColor: failed
                        ? CampeePalette.danger
                        : CampeePalette.gold,
                    child: Text(
                      'R${kot.roundNumber}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                    ),
                  ),
                  title: Text(
                    '${kot.kotNumber} • Table ${kot.tableNumber ?? '-'}',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    '${formatTimeIst(kot.firedAt)} • Print: ${kot.printStatus}',
                    style: TextStyle(
                      fontSize: 14.5,
                      color: failed ? CampeePalette.danger : CampeePalette.textSecondary,
                    ),
                  ),
                  onTap: () async {
                    await ref
                        .read(orderControllerProvider.notifier)
                        .openExistingOrder(kot.orderId);
                    if (!context.mounted) return;
                    await Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const OrderScreen()),
                    );
                    await ctrl.load(silent: true);
                  },
                ),
              );
            }),
        ],
      ),
    );
  }
}
