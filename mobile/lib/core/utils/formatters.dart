import 'package:intl/intl.dart';

final _inr = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 2,
);

String formatPaise(num? paise) {
  return _inr.format((paise ?? 0) / 100.0);
}

String formatTimeIst(String? iso) {
  if (iso == null || iso.isEmpty) return '--:--';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return iso;
  final ist = dt.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateFormat('hh:mm a').format(ist);
}

String formatElapsed(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return '';
  final diff = DateTime.now().toUtc().difference(dt.toUtc());
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inHours < 1) return '${diff.inMinutes}m';
  return '${diff.inHours}h ${diff.inMinutes % 60}m';
}

