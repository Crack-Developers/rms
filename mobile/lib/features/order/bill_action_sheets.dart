import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../service/data/service_models.dart';
import '../service/order_controller.dart';

enum BillChoice {
  takeOffBill,
  keepOnBill,
}

Future<BillChoice?> showTakeOffBillChoiceDialog(
  BuildContext context, {
  required OrderLine line,
}) {
  return showModalBottomSheet<BillChoice>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Take off ${line.dishName}?',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            const Text(
              'Keep it on the bill or take off this line before printing the receipt.',
              style: TextStyle(fontSize: 13, color: CampeePalette.textSecondary),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: CampeePalette.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, BillChoice.takeOffBill),
              child: const Text('TAKE OFF THE BILL'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, BillChoice.keepOnBill),
              child: const Text('Keep it on the bill'),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showPrintBillSheet(
  BuildContext context,
  WidgetRef ref,
  OrderRecord order,
  BillRecord? existingBill,
) async {
  await showModalBottomSheet<void>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _PrintBillSheet(order: order, existingBill: existingBill),
  );
}

class _PrintBillSheet extends ConsumerStatefulWidget {
  const _PrintBillSheet({required this.order, this.existingBill});

  final OrderRecord order;
  final BillRecord? existingBill;

  @override
  ConsumerState<_PrintBillSheet> createState() => _PrintBillSheetState();
}

class _PrintBillSheetState extends ConsumerState<_PrintBillSheet> {
  bool _busy = false;
  String? _statusMsg;
  bool _isError = false;

  Future<void> _saveDraft() async {
    setState(() {
      _busy = true;
      _statusMsg = null;
      _isError = false;
    });
    try {
      await ref.read(orderControllerProvider.notifier).generateBill(save: true);
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Bill saved. It takes no number until it is printed.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = true;
        _statusMsg = e.toString();
      });
    }
  }

  Future<void> _printNow({bool markWaiterPaid = false}) async {
    setState(() {
      _busy = true;
      _statusMsg = null;
      _isError = false;
    });
    try {
      final ctrl = ref.read(orderControllerProvider.notifier);
      final bill = widget.existingBill != null && !widget.existingBill!.isVoided
          ? widget.existingBill!
          : await ctrl.generateBill(
              waiterMarkedPaid: markWaiterPaid ? true : null,
            );

      final isReprint = bill.billNumber != null && bill.printStatus == 'PRINTED';
      final result = await ctrl.printBill(billId: bill.id, isReprint: isReprint);

      if (!mounted) return;
      Navigator.pop(context);

      final msg = result.printerId == null
          ? '${bill.billNumber ?? 'Bill'} raised. No bill printer is configured. Nothing was printed.'
          : (result.queued
              ? 'Sent to the bill printer (${bill.billNumber ?? 'Bill'})'
              : '${bill.billNumber ?? 'Bill'} recorded, but it did not print. Ask the desk for the paper copy.');

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: result.printerId == null
              ? CampeePalette.occupiedFg
              : CampeePalette.navy,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = true;
        _statusMsg = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bill = widget.existingBill;
    final hasBill = bill != null && !bill.isVoided;
    final canReprint = hasBill && bill.billNumber != null;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              canReprint ? 'Reprint receipt?' : 'Print the receipt?',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(
              'Order ${widget.order.orderNumber} • Total ${formatPaise(bill?.grandTotal ?? widget.order.grandTotal)}',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: CampeePalette.textSecondary,
              ),
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 10),
              Text(
                _statusMsg!,
                style: TextStyle(
                  color: _isError ? CampeePalette.danger : CampeePalette.billingFg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _busy ? null : () => _printNow(),
              icon: const Icon(Icons.print_rounded),
              label: Text(canReprint ? 'Reprint' : 'PRINT BILL'),
            ),
            if (!hasBill) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _saveDraft,
                icon: const Icon(Icons.bookmark_border_rounded),
                label: const Text('Saved bill (no number yet)'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _printNow(markWaiterPaid: true),
                icon: const Icon(Icons.payments_outlined),
                label: const Text('Print & Mark Cash Collected'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<void> showTakePaymentSheet(
  BuildContext context,
  WidgetRef ref,
  OrderRecord order,
  BillRecord? existingBill,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _TakePaymentSheet(order: order, existingBill: existingBill),
  );
}

class _TakePaymentSheet extends ConsumerStatefulWidget {
  const _TakePaymentSheet({required this.order, this.existingBill});

  final OrderRecord order;
  final BillRecord? existingBill;

  @override
  ConsumerState<_TakePaymentSheet> createState() => _TakePaymentSheetState();
}

class _TakePaymentSheetState extends ConsumerState<_TakePaymentSheet> {
  String _method = 'CASH';
  final _refCtrl = TextEditingController();
  bool _busy = false;
  String? _err;

  @override
  void dispose() {
    _refCtrl.dispose();
    super.dispose();
  }

  Future<void> _settleNow() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final ctrl = ref.read(orderControllerProvider.notifier);
      final bill = widget.existingBill != null && !widget.existingBill!.isVoided
          ? widget.existingBill!
          : await ctrl.generateBill();

      final refText = _refCtrl.text.trim();
      await ctrl.settleBill(
        billId: bill.id,
        tenders: [
          (
            method: _method,
            amount: bill.grandTotal,
            reference: refText.isEmpty ? null : refText,
          ),
        ],
      );
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Settled. The table is free.'),
          backgroundColor: CampeePalette.billingFg,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _err = e.toString();
      });
    }
  }

  Future<void> _markWaiterPaid() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await ref
          .read(orderControllerProvider.notifier)
          .generateBill(waiterMarkedPaid: true);
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Recorded. The desk sees this beside the money.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _err = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.existingBill?.grandTotal ?? widget.order.grandTotal;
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
            'HOW DID THEY PAY?',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            'Bill total: ${formatPaise(total)}',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          const Text(
            'This settles the bill. Nobody counts a drawer against it, so it is recorded against your name.',
            style: TextStyle(fontSize: 12.5, color: CampeePalette.textSecondary),
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'CASH', label: Text('Cash')),
              ButtonSegment(value: 'UPI', label: Text('UPI')),
              ButtonSegment(value: 'CARD', label: Text('Card')),
            ],
            selected: {_method},
            onSelectionChanged: (sel) => setState(() => _method = sel.first),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _refCtrl,
            decoration: const InputDecoration(
              labelText: 'Reference / Last 4 digits (optional)',
              isDense: true,
            ),
          ),
          if (_err != null) ...[
            const SizedBox(height: 8),
            Text(_err!, style: const TextStyle(color: CampeePalette.danger)),
          ],
          const SizedBox(height: 14),
          ElevatedButton(
            onPressed: _busy ? null : _settleNow,
            child: Text(_busy ? 'SETTLING...' : 'PAID IN FULL (${formatPaise(total)})'),
          ),
          if (widget.existingBill == null) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : _markWaiterPaid,
              child: const Text('Mark Collected (Desk Settles)'),
            ),
          ],
        ],
      ),
    );
  }
}

Future<void> showRefundBillSheet(
  BuildContext context,
  WidgetRef ref,
  BillRecord bill,
) async {
  final refundable = bill.payments.where((p) => p.remainingRefundable > 0).toList();
  if (refundable.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Nothing outstanding to refund.')),
    );
    return;
  }

  BillPayment selected = refundable.first;
  final amountCtrl = TextEditingController(
    text: (selected.remainingRefundable / 100).toStringAsFixed(2),
  );
  final reasonCtrl = TextEditingController();
  String? err;
  bool busy = false;

  await showModalBottomSheet<void>(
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
            Text(
              'REFUND ${bill.billNumber ?? ''}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            const Text(
              'The bill stays a valid sale. Only the money goes back.',
              style: TextStyle(fontSize: 12.5, color: CampeePalette.textSecondary),
            ),
            if (refundable.length > 1) ...[
              const SizedBox(height: 10),
              const Text(
                'WHICH PAYMENT?',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: CampeePalette.textSecondary,
                ),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<BillPayment>(
                value: selected,
                items: refundable
                    .map((p) => DropdownMenuItem(
                          value: p,
                          child: Text(
                            '${p.method} • ${formatPaise(p.remainingRefundable)}',
                          ),
                        ))
                    .toList(),
                onChanged: (p) {
                  if (p == null) return;
                  setSheetState(() {
                    selected = p;
                    amountCtrl.text =
                        (p.remainingRefundable / 100).toStringAsFixed(2);
                  });
                },
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: amountCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Refund amount (₹)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Reason * (The desk sees this beside the money lost.)',
                errorText: err,
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: CampeePalette.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: busy
                  ? null
                  : () async {
                      final r = reasonCtrl.text.trim();
                      final rupees = double.tryParse(amountCtrl.text.trim());
                      final paise = rupees != null ? (rupees * 100).round() : 0;
                      if (r.isEmpty || paise <= 0 || paise > selected.remainingRefundable) {
                        setSheetState(
                          () => err = 'Enter valid refund amount and reason.',
                        );
                        return;
                      }
                      setSheetState(() => busy = true);
                      try {
                        await ref.read(orderControllerProvider.notifier).refundBill(
                              billId: bill.id,
                              paymentId: selected.id,
                              amount: paise,
                              reason: r,
                            );
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(content: Text('Refund recorded.')),
                        );
                      } catch (e) {
                        setSheetState(() {
                          busy = false;
                          err = e.toString();
                        });
                      }
                    },
              child: Text(busy ? 'PROCESSING...' : 'REFUND'),
            ),
          ],
        ),
      ),
    ),
  );

  amountCtrl.dispose();
  reasonCtrl.dispose();
}
