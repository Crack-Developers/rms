import 'package:flutter/material.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';

/// Modal for seating guests at a vacant table or starting a takeaway/delivery order.
Future<Map<String, dynamic>?> showSeatGuestsModal(
  BuildContext context, {
  required ApiClient api,
  Map<String, dynamic>? table,
  List<dynamic> waiters = const [],
  required bool isDeskOrAdmin,
  String serviceType = 'DINE_IN',
}) async {
  final int capacity = (table?['capacity'] as int?) ?? 4;
  int guests = table != null ? (capacity >= 2 ? 2 : 1) : 2;
  int adults = guests;
  int children = 0;
  String? selectedWaiterId;
  bool allowOverride = false;
  final customerNameCtrl = TextEditingController();
  final customerPhoneCtrl = TextEditingController();
  final notesCtrl = TextEditingController();
  String currentServiceType =
      table == null ? (serviceType == 'DINE_IN' ? 'TAKEAWAY' : serviceType) : 'DINE_IN';
  bool submitting = false;

  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final exceedsCapacity = table != null && guests > capacity;
        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.goldSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.event_seat_rounded, color: AppColors.goldHover, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      table != null ? 'Seat Guests · ${table['table_number']}' : 'New $currentServiceType Order',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                    if (table != null)
                      Text(
                        '${table['section_name'] ?? 'Floor'} · Capacity: $capacity seats',
                        style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                      ),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (table == null) ...[
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'TAKEAWAY', label: Text('Takeaway')),
                        ButtonSegment(value: 'DELIVERY', label: Text('Delivery')),
                      ],
                      selected: {currentServiceType},
                      onSelectionChanged: (s) => setState(() => currentServiceType = s.first),
                    ),
                    const SizedBox(height: 14),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: exceedsCapacity ? AppColors.warning : AppColors.border),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Text('Total Guests *', style: TextStyle(fontWeight: FontWeight.w700)),
                            const Spacer(),
                            IconButton(
                              onPressed: guests > 1
                                  ? () => setState(() {
                                        guests--;
                                        adults = (guests - children).clamp(0, guests);
                                      })
                                  : null,
                              icon: const Icon(Icons.remove_circle_outline),
                            ),
                            Text('$guests', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                            IconButton(
                              onPressed: () => setState(() {
                                guests++;
                                adults = (guests - children).clamp(0, guests);
                              }),
                              icon: const Icon(Icons.add_circle_outline),
                            ),
                          ],
                        ),
                        const Divider(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  const Text('Adults:', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
                                  IconButton(
                                    iconSize: 18,
                                    onPressed: adults > 0
                                        ? () => setState(() {
                                              adults--;
                                              guests = (adults + children).clamp(1, 100);
                                            })
                                        : null,
                                    icon: const Icon(Icons.remove_circle_outline),
                                  ),
                                  Text('$adults', style: const TextStyle(fontWeight: FontWeight.w700)),
                                  IconButton(
                                    iconSize: 18,
                                    onPressed: () => setState(() {
                                      adults++;
                                      guests = adults + children;
                                    }),
                                    icon: const Icon(Icons.add_circle_outline),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Row(
                                children: [
                                  const Text('Children:', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
                                  IconButton(
                                    iconSize: 18,
                                    onPressed: children > 0
                                        ? () => setState(() {
                                              children--;
                                              guests = (adults + children).clamp(1, 100);
                                            })
                                        : null,
                                    icon: const Icon(Icons.remove_circle_outline),
                                  ),
                                  Text('$children', style: const TextStyle(fontWeight: FontWeight.w700)),
                                  IconButton(
                                    iconSize: 18,
                                    onPressed: () => setState(() {
                                      children++;
                                      guests = adults + children;
                                    }),
                                    icon: const Icon(Icons.add_circle_outline),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (exceedsCapacity) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.occupiedBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.occupiedBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Guest count ($guests) exceeds table capacity ($capacity).',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.occupiedFg),
                          ),
                          if (isDeskOrAdmin)
                            CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Authorized capacity override (extra chair)', style: TextStyle(fontSize: 12.5)),
                              value: allowOverride,
                              onChanged: (v) => setState(() => allowOverride = v ?? false),
                            )
                          else
                            const Text(
                              'Receptionist or Admin authorization is required to exceed table capacity.',
                              style: TextStyle(fontSize: 12, color: AppColors.occupiedFg),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (waiters.isNotEmpty)
                    DropdownButtonFormField<String?>(
                      initialValue: selectedWaiterId,
                      decoration: const InputDecoration(labelText: 'Assign Waiter'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Current user / Desk')),
                        ...waiters.map((w) => DropdownMenuItem<String?>(
                              value: w['id'] as String,
                              child: Text('${w['full_name']} (${w['username']})'),
                            )),
                      ],
                      onChanged: (v) => setState(() => selectedWaiterId = v),
                    ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: customerNameCtrl,
                          decoration: const InputDecoration(labelText: 'Customer name (optional)'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: customerPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: const InputDecoration(labelText: 'Phone (optional)'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesCtrl,
                    decoration: const InputDecoration(labelText: 'Order notes (optional)'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              onPressed: (submitting || (exceedsCapacity && !allowOverride))
                  ? null
                  : () async {
                      setState(() => submitting = true);
                      try {
                        final res = await api.post('/orders', data: {
                          'tableId': table?['id'],
                          'serviceType': currentServiceType,
                          'guestCount': guests,
                          'adultsCount': adults,
                          'childrenCount': children,
                          'allowCapacityOverride': allowOverride,
                          'waiterId': selectedWaiterId,
                          'customerName': customerNameCtrl.text.trim().isEmpty ? null : customerNameCtrl.text.trim(),
                          'customerPhone': customerPhoneCtrl.text.trim().isEmpty ? null : customerPhoneCtrl.text.trim(),
                          'notes': notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                        });
                        if (ctx.mounted) Navigator.pop(ctx, res['order'] as Map<String, dynamic>);
                      } catch (e) {
                        if (ctx.mounted) {
                          setState(() => submitting = false);
                          showAppToast(ctx, e.toString(), isError: true);
                        }
                      }
                    },
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(submitting ? 'Starting...' : 'Confirm & Start Order'),
            ),
          ],
        );
      },
    ),
  );
}

/// Complete Billing & Payment modal with Cash/UPI/Card, split payments, received amount + change due,
/// Void, Reprint, and Close Order enforcement.
Future<bool> showBillSettlementDialog(
  BuildContext context, {
  required ApiClient api,
  required Map<String, dynamic> orderDetail,
  required bool isDeskOrAdmin,
  required VoidCallback onChanged,
}) async {
  final order = orderDetail['order'] as Map<String, dynamic>;
  Map<String, dynamic>? bill = orderDetail['bill'] as Map<String, dynamic>?;
  List<dynamic> taxLines = [];
  List<dynamic> payments = [];
  List<dynamic> items = (orderDetail['lines'] as List<dynamic>?)
          ?.where((l) => l['status'] != 'CANCELLED' && (l['billable_quantity'] as int? ?? 0) > 0)
          .toList() ??
      [];
  bool loading = false;
  bool orderClosed = false;

  String discountType = (order['discount_type'] as String?) ?? 'NONE';
  final discountValCtrl = TextEditingController(
    text: discountType == 'AMOUNT'
        ? (((order['discount_value'] as int?) ?? 0) / 100).toStringAsFixed(0)
        : ((order['discount_value'] as int?) ?? 0).toString(),
  );

  String payMethod = 'CASH';
  final payAmountCtrl = TextEditingController();
  final payRefCtrl = TextEditingController();
  final receivedCashCtrl = TextEditingController();

  Future<void> refreshBill(StateSetter setState) async {
    if (bill == null) return;
    final detail = await api.get('/bills/${bill!['id']}');
    setState(() {
      bill = detail['bill'] as Map<String, dynamic>;
      taxLines = (detail['taxLines'] as List<dynamic>?) ?? [];
      payments = (detail['payments'] as List<dynamic>?) ?? [];
      if (detail['items'] != null) items = detail['items'] as List<dynamic>;
      final gt = (bill!['grand_total'] as int?) ?? 0;
      final paid = payments.fold<int>(
        0,
        (s, p) => s + ((p['is_reversal'] == 1 ? -(p['amount'] as int) : (p['amount'] as int))),
      );
      final due = (gt - paid).clamp(0, gt);
      payAmountCtrl.text = (due / 100).toStringAsFixed(2);
      if (receivedCashCtrl.text.isEmpty && due > 0) {
        receivedCashCtrl.text = (due / 100).toStringAsFixed(2);
      }
    });
  }

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        if (bill != null && taxLines.isEmpty && !loading) {
          loading = true;
          api.get('/bills/${bill!['id']}').then((detail) {
            if (ctx.mounted) {
              setState(() {
                loading = false;
                bill = detail['bill'] as Map<String, dynamic>;
                taxLines = (detail['taxLines'] as List<dynamic>?) ?? [];
                payments = (detail['payments'] as List<dynamic>?) ?? [];
                if (detail['items'] != null) items = detail['items'] as List<dynamic>;
                final gt = (bill!['grand_total'] as int?) ?? 0;
                final paid = payments.fold<int>(
                  0,
                  (s, p) => s + ((p['is_reversal'] == 1 ? -(p['amount'] as int) : (p['amount'] as int))),
                );
                final due = (gt - paid).clamp(0, gt);
                payAmountCtrl.text = (due / 100).toStringAsFixed(2);
                receivedCashCtrl.text = (due / 100).toStringAsFixed(2);
              });
            }
          }).catchError((_) {
            if (ctx.mounted) setState(() => loading = false);
          });
        }

        final isIssued = bill != null && bill!['is_saved'] == 0;
        final isPaid = bill != null && (bill!['status'] == 'PAID' || bill!['status'] == 'PARTIALLY_REFUNDED');
        final grandTotal = (bill?['grand_total'] as int?) ?? (order['grand_total'] as int?) ?? 0;
        final paidSoFar = payments.fold<int>(
          0,
          (s, p) => s + ((p['is_reversal'] == 1 ? -(p['amount'] as int) : (p['amount'] as int))),
        );
        final balanceDue = (grandTotal - paidSoFar).clamp(0, grandTotal);

        if (payAmountCtrl.text.isEmpty && balanceDue > 0) {
          payAmountCtrl.text = (balanceDue / 100).toStringAsFixed(2);
          receivedCashCtrl.text = (balanceDue / 100).toStringAsFixed(2);
        }

        final payPaise = ((double.tryParse(payAmountCtrl.text.trim()) ?? 0) * 100).round();
        final recvPaise = ((double.tryParse(receivedCashCtrl.text.trim()) ?? 0) * 100).round();
        final changeDue = payMethod == 'CASH' && recvPaise > payPaise ? recvPaise - payPaise : 0;

        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.receipt_long_rounded, color: AppColors.gold),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bill == null
                          ? 'Generate Bill · ${order['order_number']}'
                          : '${bill!['bill_number'] ?? 'Saved Draft'} · ${order['order_number']}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${order['table_number'] ?? order['service_type']} · Guests: ${order['guest_count'] ?? '-'} · Waiter: ${order['waiter_name'] ?? 'Desk'}',
                      style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
              if (bill != null)
                StatusPill(
                  label: bill!['is_saved'] == 1 ? 'SAVED DRAFT' : (bill!['status'] as String),
                  fg: isPaid ? AppColors.billingFg : AppColors.occupiedFg,
                  bg: isPaid ? AppColors.billingBg : AppColors.occupiedBg,
                ),
            ],
          ),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Ordered Items Preview
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('BILL ITEMS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                        const SizedBox(height: 6),
                        ...items.map((i) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${i['billable_quantity']} × ${i['dish_name']} (${i['portion_name']})',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                                  Text(
                                    '${formatPaise(i['unit_price'])} × ${i['billable_quantity']} = ',
                                    style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                  ),
                                  Text(
                                    formatPaise(i['billable_total']),
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            )),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  if ((bill == null || bill!['is_saved'] == 1) && isDeskOrAdmin) ...[
                    const Text('ORDER DISCOUNT', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        DropdownButton<String>(
                          value: discountType,
                          items: const [
                            DropdownMenuItem(value: 'NONE', child: Text('No Discount')),
                            DropdownMenuItem(value: 'PERCENT', child: Text('Percent (%)')),
                            DropdownMenuItem(value: 'AMOUNT', child: Text('Flat Amount (₹)')),
                          ],
                          onChanged: (v) => setState(() => discountType = v ?? 'NONE'),
                        ),
                        const SizedBox(width: 12),
                        if (discountType != 'NONE')
                          SizedBox(
                            width: 140,
                            child: TextField(
                              controller: discountValCtrl,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(labelText: discountType == 'PERCENT' ? '%' : '₹'),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Summary Totals Box
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      children: [
                        _BillLine('Subtotal', formatPaise(bill?['subtotal'] ?? order['subtotal'])),
                        if (((bill?['discount_amount'] ?? order['discount_amount']) as int? ?? 0) > 0)
                          _BillLine('Discount', '-${formatPaise(bill?['discount_amount'] ?? order['discount_amount'])}'),
                        _BillLine('CGST', formatPaise(bill?['cgst_amount'] ?? order['cgst_amount'])),
                        _BillLine('SGST', formatPaise(bill?['sgst_amount'] ?? order['sgst_amount'])),
                        if ((bill?['rounding_adjustment'] as int? ?? 0) != 0)
                          _BillLine('Rounding', formatPaise(bill!['rounding_adjustment'])),
                        const Divider(height: 16),
                        _BillLine('GRAND TOTAL', formatPaise(grandTotal), bold: true),
                        if (paidSoFar > 0) _BillLine('Paid so far', formatPaise(paidSoFar)),
                        if (bill != null && !isPaid && balanceDue > 0)
                          _BillLine('Balance due', formatPaise(balanceDue), bold: true),
                      ],
                    ),
                  ),

                  if (bill != null && bill!['waiter_marked_paid'] == 1 && !isPaid) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.occupiedBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.occupiedBorder),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.info_outline, size: 18, color: AppColors.occupiedFg),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Waiter marked cash collected. Receptionist settlement is required to close the table.',
                              style: TextStyle(fontSize: 12.5, color: AppColors.occupiedFg, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (bill != null && !isPaid && bill!['status'] != 'VOIDED') ...[
                    const SizedBox(height: 16),
                    const Text('PAYMENT COLLECTION', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'CASH', label: Text('Cash'), icon: Icon(Icons.payments_outlined, size: 16)),
                        ButtonSegment(value: 'UPI', label: Text('UPI'), icon: Icon(Icons.qr_code_scanner, size: 16)),
                        ButtonSegment(value: 'CARD', label: Text('Card'), icon: Icon(Icons.credit_card, size: 16)),
                        ButtonSegment(value: 'OTHER', label: Text('Other'), icon: Icon(Icons.more_horiz, size: 16)),
                      ],
                      selected: {payMethod},
                      onSelectionChanged: (s) => setState(() => payMethod = s.first),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: payAmountCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Pay Amount (₹)'),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        if (payMethod == 'CASH')
                          Expanded(
                            child: TextField(
                              controller: receivedCashCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Cash Received (₹)'),
                              onChanged: (_) => setState(() {}),
                            ),
                          )
                        else
                          Expanded(
                            child: TextField(
                              controller: payRefCtrl,
                              decoration: const InputDecoration(labelText: 'Txn Reference (optional)'),
                            ),
                          ),
                      ],
                    ),
                    if (changeDue > 0) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Change Due: ${formatPaise(changeDue)}',
                        style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.billingFg, fontSize: 14),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close Window')),
            if (bill == null || bill!['is_saved'] == 1) ...[
              OutlinedButton(
                onPressed: () async {
                  try {
                    final dVal = discountType == 'AMOUNT'
                        ? ((double.tryParse(discountValCtrl.text) ?? 0) * 100).round()
                        : (int.tryParse(discountValCtrl.text) ?? 0);
                    final res = await api.post('/bills', data: {
                      'orderId': order['id'],
                      'saveOnly': true,
                      'discountType': discountType,
                      'discountValue': dVal,
                    });
                    bill = res['bill'] as Map<String, dynamic>;
                    await refreshBill(setState);
                    onChanged();
                    if (ctx.mounted) showAppToast(ctx, 'Saved as draft (no bill number consumed)');
                  } catch (e) {
                    if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                  }
                },
                child: const Text('Save Draft'),
              ),
              ElevatedButton(
                onPressed: () async {
                  try {
                    final dVal = discountType == 'AMOUNT'
                        ? ((double.tryParse(discountValCtrl.text) ?? 0) * 100).round()
                        : (int.tryParse(discountValCtrl.text) ?? 0);
                    final res = await api.post('/bills', data: {
                      'orderId': order['id'],
                      'saveOnly': false,
                      'discountType': discountType,
                      'discountValue': dVal,
                      'autoPrint': true,
                    });
                    bill = res['bill'] as Map<String, dynamic>;
                    await refreshBill(setState);
                    onChanged();
                    if (ctx.mounted) showAppToast(ctx, 'Issued bill ${bill!['bill_number']}');
                  } catch (e) {
                    if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                  }
                },
                child: const Text('Generate Bill & Print'),
              ),
            ],
            if (bill != null && isIssued && !isPaid && bill!['status'] != 'VOIDED' && isDeskOrAdmin)
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                onPressed: () async {
                  final reasonCtrl = TextEditingController();
                  final ok = await showDialog<bool>(
                    context: ctx,
                    builder: (dCtx) => AlertDialog(
                      title: const Text('Void Bill'),
                      content: TextField(
                        controller: reasonCtrl,
                        decoration: const InputDecoration(labelText: 'Reason for voiding *'),
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
                          onPressed: () => Navigator.pop(dCtx, true),
                          child: const Text('Void Bill'),
                        ),
                      ],
                    ),
                  );
                  if (ok == true && reasonCtrl.text.trim().isNotEmpty) {
                    try {
                      await api.post('/bills/${bill!['id']}/void', data: {'reason': reasonCtrl.text.trim()});
                      onChanged();
                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                        showAppToast(ctx, 'Bill voided; order returned to floor');
                      }
                    } catch (e) {
                      if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                    }
                  }
                },
                child: const Text('Void'),
              ),
            if (bill != null && bill!['status'] != 'VOIDED')
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    await api.post('/bills/${bill!['id']}/print');
                    if (ctx.mounted) showAppToast(ctx, 'Reprint job queued');
                  } catch (e) {
                    if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                  }
                },
                icon: const Icon(Icons.print_outlined, size: 17),
                label: const Text('Reprint'),
              ),
            if (bill != null && !isPaid && bill!['status'] != 'VOIDED')
              ElevatedButton(
                onPressed: () async {
                  try {
                    final amtPaise = ((double.tryParse(payAmountCtrl.text.trim()) ?? 0) * 100).round();
                    if (amtPaise <= 0) {
                      showAppToast(ctx, 'Enter a valid payment amount', isError: true);
                      return;
                    }
                    final res = await api.post('/bills/${bill!['id']}/settle', data: {
                      'payments': [
                        {
                          'method': payMethod,
                          'amount': amtPaise,
                          'reference': payRefCtrl.text.trim().isEmpty ? null : payRefCtrl.text.trim(),
                        }
                      ],
                    });
                    onChanged();
                    if (res['settled'] == true && ctx.mounted) {
                      orderClosed = true;
                      final warnings = (res['stockWarnings'] as List<dynamic>?) ?? const [];
                      Navigator.pop(ctx);
                      if (context.mounted) {
                        if (warnings.isNotEmpty) {
                          final msg = warnings
                              .map((w) => (w as Map<String, dynamic>)['message'] as String? ?? '')
                              .where((s) => s.isNotEmpty)
                              .join(' ');
                          showAppToast(
                            context,
                            'Order settled. Warning: $msg',
                            isError: true,
                          );
                        } else {
                          showAppToast(context, 'Payment confirmed! Order settled & table is now Vacant.');
                        }
                      }
                    } else {
                      await refreshBill(setState);
                      if (ctx.mounted) {
                        showAppToast(
                          ctx,
                          res['waiterMarkedPaid'] == true
                              ? 'Marked paid (awaiting receptionist settlement)'
                              : 'Partial payment recorded',
                        );
                      }
                    }
                  } catch (e) {
                    if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                  }
                },
                child: Text(isDeskOrAdmin ? 'Confirm Payment & Close' : 'Mark Paid'),
              ),
          ],
        );
      },
    ),
  );
  return orderClosed;
}

class _BillLine extends StatelessWidget {
  const _BillLine(this.label, this.value, {this.bold = false});
  final String label;
  final String value;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
      fontSize: bold ? 15 : 13.5,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [Text(label, style: style), Text(value, style: style)],
      ),
    );
  }
}

Future<void> showOrderHistoryDialog(
  BuildContext context, {
  required ApiClient api,
  String? singleOrderId,
}) async {
  bool loading = true;
  List<dynamic> orders = [];
  Map<String, dynamic>? selectedDetail;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        if (loading) {
          if (singleOrderId != null) {
            api.get('/orders/$singleOrderId').then((res) {
              if (ctx.mounted) {
                setState(() {
                  loading = false;
                  selectedDetail = res;
                });
              }
            }).catchError((_) {
              if (ctx.mounted) setState(() => loading = false);
            });
          } else {
            api.get('/orders').then((res) {
              if (ctx.mounted) {
                setState(() {
                  loading = false;
                  orders = (res['orders'] as List<dynamic>?) ?? [];
                });
              }
            }).catchError((_) {
              if (ctx.mounted) setState(() => loading = false);
            });
          }
        }

        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.history_rounded, color: AppColors.gold),
              const SizedBox(width: 8),
              Text(
                selectedDetail != null
                    ? 'Order Audit · ${selectedDetail!['order']?['order_number']}'
                    : 'Order History & Audit Log',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (selectedDetail != null && singleOrderId == null)
                TextButton.icon(
                  onPressed: () => setState(() => selectedDetail = null),
                  icon: const Icon(Icons.arrow_back, size: 16),
                  label: const Text('All Orders'),
                ),
            ],
          ),
          content: SizedBox(
            width: 720,
            height: 460,
            child: loading
                ? const LoadingStateView()
                : selectedDetail != null
                    ? _OrderAuditDetailView(detail: selectedDetail!)
                    : orders.isEmpty
                        ? const EmptyStateView(
                            icon: Icons.receipt_outlined,
                            title: 'No orders yet',
                            subtitle: 'Completed and active orders will appear here with full KOT and audit history.',
                          )
                        : ListView.separated(
                            itemCount: orders.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 8),
                            itemBuilder: (_, idx) {
                              final o = orders[idx] as Map<String, dynamic>;
                              return Card(
                                child: ListTile(
                                  title: Text(
                                    '${o['order_number']} · ${o['table_number'] ?? o['service_type']}',
                                    style: const TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                  subtitle: Text(
                                    'Waiter: ${o['waiter_name'] ?? 'Desk'} · Opened: ${formatIstDateTime(o['opened_at'] as String?)} · Status: ${o['status']}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(formatPaise(o['grand_total']), style: const TextStyle(fontWeight: FontWeight.w700)),
                                      const SizedBox(width: 8),
                                      const Icon(Icons.chevron_right),
                                    ],
                                  ),
                                  onTap: () async {
                                    setState(() => loading = true);
                                    final detail = await api.get('/orders/${o['id']}');
                                    if (ctx.mounted) {
                                      setState(() {
                                        loading = false;
                                        selectedDetail = detail;
                                      });
                                    }
                                  },
                                ),
                              );
                            },
                          ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        );
      },
    ),
  );
}

class _OrderAuditDetailView extends StatelessWidget {
  const _OrderAuditDetailView({required this.detail});
  final Map<String, dynamic> detail;

  @override
  Widget build(BuildContext context) {
    final order = detail['order'] as Map<String, dynamic>;
    final lines = (detail['lines'] as List<dynamic>?) ?? [];
    final kots = (detail['kots'] as List<dynamic>?) ?? [];
    final payments = (detail['payments'] as List<dynamic>?) ?? [];
    final audits = (detail['auditHistory'] as List<dynamic>?) ?? [];

    return ListView(
      children: [
        Text(
          'Table: ${order['table_number'] ?? order['service_type']} · Guests: ${order['guest_count'] ?? '-'} · Total: ${formatPaise(order['grand_total'])} · Status: ${order['status']}',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
        ),
        const SizedBox(height: 12),
        const Text('ORDERED ITEMS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
        ...lines.map((l) => ListTile(
              dense: true,
              title: Text('${l['quantity']} × ${l['dish_name']} (${l['portion_name']})'),
              subtitle: Text('Status: ${l['status']}${l['kot_number'] != null ? ' · ${l['kot_number']}' : ''}'),
              trailing: Text(formatPaise(l['billable_total'])),
            )),
        if (kots.isNotEmpty) ...[
          const Divider(),
          const Text('KOT TICKETS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
          ...kots.map((k) => ListTile(
                dense: true,
                title: Text('${k['kot_number']} (Round ${k['round_number']})'),
                subtitle: Text('Fired: ${formatIstDateTime(k['fired_at'] as String?)} · Print: ${k['print_status']}'),
              )),
        ],
        if (payments.isNotEmpty) ...[
          const Divider(),
          const Text('PAYMENTS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
          ...payments.map((p) => ListTile(
                dense: true,
                title: Text('${p['method']} · ${formatPaise(p['amount'])}${p['is_reversal'] == 1 ? ' (REFUND)' : ''}'),
                subtitle: Text('${formatIstDateTime(p['received_at'] as String?)} ${p['reference'] ?? ''}'),
              )),
        ],
        if (audits.isNotEmpty) ...[
          const Divider(),
          const Text('AUDIT LOG', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
          ...audits.map((a) => ListTile(
                dense: true,
                title: Text('${a['action']} · ${a['actor_name'] ?? 'System'}'),
                subtitle: Text('${formatIstDateTime(a['created_at'] as String?)}${a['reason'] != null ? ' · ${a['reason']}' : ''}'),
              )),
        ],
      ],
    );
  }
}

Future<void> showReservationsDialog(
  BuildContext context, {
  required ApiClient api,
  required List<dynamic> tables,
  required VoidCallback onSeated,
}) async {
  List<dynamic> reservations = [];
  bool loading = true;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        if (loading) {
          api.get('/reservations').then((res) {
            if (ctx.mounted) {
              setState(() {
                loading = false;
                reservations = (res['reservations'] as List<dynamic>?) ?? [];
              });
            }
          }).catchError((_) {
            if (ctx.mounted) setState(() => loading = false);
          });
        }

        return AlertDialog(
          title: Row(
            children: [
              const Text('Reservations', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: () async {
                  final created = await _showCreateReservationDialog(ctx, api: api, tables: tables);
                  if (created == true) {
                    setState(() => loading = true);
                    onSeated();
                  }
                },
                icon: const Icon(Icons.add, size: 16),
                label: const Text('New Reservation'),
              ),
            ],
          ),
          content: SizedBox(
            width: 640,
            height: 420,
            child: loading
                ? const LoadingStateView()
                : reservations.isEmpty
                    ? const EmptyStateView(
                        icon: Icons.event_available_outlined,
                        title: 'No reservations',
                        subtitle: 'Create a reservation to hold tables for upcoming guests.',
                      )
                    : ListView.separated(
                        itemCount: reservations.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final r = reservations[idx] as Map<String, dynamic>;
                          final status = r['status'] as String;
                          final isPending = status == 'PENDING';
                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              '${r['guest_name']} (${r['guest_count']} guests)',
                                              style: const TextStyle(fontWeight: FontWeight.w700),
                                            ),
                                            const SizedBox(width: 8),
                                            StatusPill(
                                              label: status,
                                              fg: isPending ? AppColors.reservedFg : AppColors.textSecondary,
                                              bg: isPending ? AppColors.reservedBg : AppColors.background,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Table: ${r['primary_table_number'] ?? '-'} · Time: ${formatIstDateTime(r['reserved_for'] as String?)} · Ph: ${r['guest_phone'] ?? '-'}',
                                          style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (isPending) ...[
                                    OutlinedButton(
                                      onPressed: () async {
                                        try {
                                          await api.post('/reservations/${r['id']}/no-show');
                                          setState(() => loading = true);
                                          onSeated();
                                        } catch (e) {
                                          if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                                        }
                                      },
                                      child: const Text('No-show'),
                                    ),
                                    const SizedBox(width: 6),
                                    OutlinedButton(
                                      onPressed: () async {
                                        try {
                                          await api.post('/reservations/${r['id']}/cancel');
                                          setState(() => loading = true);
                                          onSeated();
                                        } catch (e) {
                                          if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                                        }
                                      },
                                      child: const Text('Cancel'),
                                    ),
                                    const SizedBox(width: 6),
                                    ElevatedButton(
                                      onPressed: () async {
                                        try {
                                          await api.post('/reservations/${r['id']}/seat');
                                          onSeated();
                                          if (ctx.mounted) {
                                            Navigator.pop(ctx);
                                            showAppToast(ctx, 'Guest seated & order created');
                                          }
                                        } catch (e) {
                                          if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
                                        }
                                      },
                                      child: const Text('Seat'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        );
      },
    ),
  );
}

Future<bool?> _showCreateReservationDialog(
  BuildContext context, {
  required ApiClient api,
  required List<dynamic> tables,
}) async {
  final nameCtrl = TextEditingController();
  final phoneCtrl = TextEditingController();
  final guestsCtrl = TextEditingController(text: '4');
  final graceCtrl = TextEditingController(text: '15');
  final notesCtrl = TextEditingController();
  String? selectedTableId = tables.isNotEmpty ? tables.first['id'] as String : null;
  int inMinutes = 30;

  return showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('New Reservation'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Guest name *')),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: phoneCtrl, decoration: const InputDecoration(labelText: 'Phone'))),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: guestsCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Guests'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: selectedTableId,
                decoration: const InputDecoration(labelText: 'Table *'),
                items: tables
                    .map((t) => DropdownMenuItem<String>(
                          value: t['id'] as String,
                          child: Text('${t['table_number']} (${t['capacity']} seats · ${t['status']})'),
                        ))
                    .toList(),
                onChanged: (v) => setState(() => selectedTableId = v),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: inMinutes,
                      decoration: const InputDecoration(labelText: 'Arriving in'),
                      items: const [
                        DropdownMenuItem(value: 15, child: Text('15 minutes')),
                        DropdownMenuItem(value: 30, child: Text('30 minutes')),
                        DropdownMenuItem(value: 60, child: Text('1 hour')),
                        DropdownMenuItem(value: 120, child: Text('2 hours')),
                      ],
                      onChanged: (v) => setState(() => inMinutes = v ?? 30),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: graceCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Grace (mins)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Notes')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty || selectedTableId == null) {
                showAppToast(ctx, 'Guest name and table are required', isError: true);
                return;
              }
              try {
                await api.post('/reservations', data: {
                  'guestName': nameCtrl.text.trim(),
                  'guestPhone': phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                  'guestCount': int.tryParse(guestsCtrl.text) ?? 2,
                  'reservedFor': DateTime.now().add(Duration(minutes: inMinutes)).toUtc().toIso8601String(),
                  'graceMinutes': int.tryParse(graceCtrl.text) ?? 15,
                  'tableIds': [selectedTableId],
                  'notes': notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                });
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showAppToast(ctx, e.toString(), isError: true);
              }
            },
            child: const Text('Save Reservation'),
          ),
        ],
      ),
    ),
  );
}
