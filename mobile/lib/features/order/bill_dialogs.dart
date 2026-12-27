import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../service/data/service_models.dart';
import '../service/order_controller.dart';

Future<({int quantity, String? reason})?> showLineReasonSheet(
  BuildContext context, {
  required OrderLine line,
}) {
  return showModalBottomSheet<({int quantity, String? reason})>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _ReasonSheet(
      title: 'Take off ${line.dishName}',
      subtitle: line.isFired
          ? '${line.dishName} already went to the kitchen. Cancelling bins the food and records it as waste.'
          : '${line.dishName} will be cancelled. Nothing has gone to the kitchen yet.',
      requireReason: line.isFired,
      maxQty: line.isFired ? line.billableQuantity : line.quantity,
      confirmLabel: 'CANCEL',
    ),
  );
}

class _ReasonSheet extends StatefulWidget {
  const _ReasonSheet({
    required this.title,
    required this.subtitle,
    required this.requireReason,
    required this.maxQty,
    required this.confirmLabel,
  });

  final String title;
  final String subtitle;
  final bool requireReason;
  final int maxQty;
  final String confirmLabel;

  @override
  State<_ReasonSheet> createState() => _ReasonSheetState();
}

class _ReasonSheetState extends State<_ReasonSheet> {
  final _reasonCtrl = TextEditingController();
  late int _qty;
  String? _err;

  @override
  void initState() {
    super.initState();
    _qty = widget.maxQty;
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        18,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            widget.subtitle,
            style: const TextStyle(fontSize: 13, color: CampeePalette.textSecondary),
          ),
          if (widget.maxQty > 1) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('Quantity', style: TextStyle(fontWeight: FontWeight.w700)),
                const Spacer(),
                IconButton.outlined(
                  onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                  icon: const Icon(Icons.remove),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    '$_qty / ${widget.maxQty}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton.outlined(
                  onPressed:
                      _qty < widget.maxQty ? () => setState(() => _qty++) : null,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
          if (widget.requireReason) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              autofocus: true,
              onChanged: (_) {
                if (_err != null) setState(() => _err = null);
              },
              decoration: InputDecoration(
                labelText: 'Reason (required)',
                hintText: 'Guest changed mind, spilled, wrong dish...',
                errorText: _err,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('GO BACK'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: CampeePalette.danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    final r = _reasonCtrl.text.trim();
                    if (widget.requireReason && r.length < 2) {
                      setState(
                        () => _err = 'Enter a reason (at least 2 characters).',
                      );
                      return;
                    }
                    Navigator.pop(
                      context,
                      (quantity: _qty, reason: r.isEmpty ? null : r),
                    );
                  },
                  child: Text(widget.confirmLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<bool> showCancelOrderSheet(
  BuildContext context,
  WidgetRef ref,
  OrderRecord order,
) async {
  if (order.isCancelled) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('This order was already cancelled.')),
    );
    return false;
  }
  if (!order.canCancel || order.isBilled) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('A billed order is voided or refunded at the desk, not cancelled.'),
        backgroundColor: CampeePalette.danger,
      ),
    );
    return false;
  }

  final cancelled = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _CancelOrderSheet(order: order),
  );
  return cancelled == true;
}

class _CancelOrderSheet extends ConsumerStatefulWidget {
  const _CancelOrderSheet({required this.order});

  final OrderRecord order;

  @override
  ConsumerState<_CancelOrderSheet> createState() => _CancelOrderSheetState();
}

class _CancelOrderSheetState extends ConsumerState<_CancelOrderSheet> {
  final _reasonCtrl = TextEditingController();
  late OrderRecord _order;
  bool _busy = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _order = widget.order;
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final needsReason = _order.cancelNeedsReason;
    final reason = _reasonCtrl.text.trim();
    if (needsReason && reason.length < 2) {
      setState(
        () => _err = 'Enter a cancellation reason (at least 2 characters) because items went to the kitchen.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await ref.read(orderControllerProvider.notifier).cancelOrder(
            reason: needsReason ? reason : null,
          );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      final lower = msg.toLowerCase();
      if (lower.contains('kot') || lower.contains('reason') || lower.contains('fired')) {
        await ref.read(orderControllerProvider.notifier).refreshOrder();
        if (!mounted) return;
        final latest = ref.read(orderControllerProvider).order;
        if (latest != null && latest.id == _order.id) {
          _order = latest;
        }
      }
      setState(() {
        _busy = false;
        _err = msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = _order;
    final isEmpty = o.lines.isEmpty;
    final needsReason = o.cancelNeedsReason;

    final description = isEmpty
        ? 'This order has nothing on it. Cancelling frees the table.'
        : (needsReason
            ? 'Items on this order already went to the kitchen. Cancelling bins the food and records it as waste.'
            : 'This order will be cancelled. Nothing has gone to the kitchen yet.');

    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        18,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'CANCEL THE ORDER',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            description,
            style: const TextStyle(fontSize: 13, color: CampeePalette.textSecondary),
          ),
          if (needsReason) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              autofocus: true,
              onChanged: (_) {
                if (_err != null) setState(() => _err = null);
              },
              decoration: InputDecoration(
                labelText: 'Cancellation reason *',
                hintText: 'Walkout, wrong table, guest left...',
                errorText: _err,
              ),
            ),
          ] else if (_err != null) ...[
            const SizedBox(height: 10),
            Text(_err!, style: const TextStyle(color: CampeePalette.danger)),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.pop(context, false),
                  child: const Text('KEEP IT'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: CampeePalette.danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _busy ? null : _submit,
                  child: Text(_busy ? 'CANCELLING...' : 'CANCEL ORDER'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<bool> showVoidBillSheet(
  BuildContext context,
  WidgetRef ref,
  BillRecord bill,
) async {
  final reasonCtrl = TextEditingController();
  String? err;
  bool busy = false;

  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) => Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          18,
          18,
          18 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'CANCEL THIS BILL',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            const Text(
              'The bill is reversed and the order is closed. Nothing will be owed on it. To take a dish off instead, close this and use the bill panel.',
              style: TextStyle(fontSize: 13, color: CampeePalette.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Reason *',
                errorText: err,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : () => Navigator.pop(ctx, false),
                    child: const Text('KEEP IT'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: CampeePalette.danger,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: busy
                        ? null
                        : () async {
                            final r = reasonCtrl.text.trim();
                            if (r.isEmpty) {
                              setSheetState(() => err = 'Voiding a bill needs a reason.');
                              return;
                            }
                            setSheetState(() => busy = true);
                            try {
                              await ref
                                  .read(orderControllerProvider.notifier)
                                  .voidBill(billId: bill.id, reason: r);
                              if (!ctx.mounted) return;
                              Navigator.pop(ctx, true);
                            } catch (e) {
                              setSheetState(() {
                                busy = false;
                                err = e.toString();
                              });
                            }
                          },
                    child: Text(busy ? 'VOIDING...' : 'CANCEL THIS BILL'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );

  reasonCtrl.dispose();
  return ok == true;
}
