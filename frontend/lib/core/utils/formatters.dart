import 'package:intl/intl.dart';

final _inrFormatter = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 2,
);

String formatPaise(num? paise) {
  final value = (paise ?? 0) / 100.0;
  return _inrFormatter.format(value);
}

String formatIstDateTime(String? iso) {
  if (iso == null || iso.isEmpty) return '—';
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  final ist = parsed.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateFormat('dd/MM/yyyy HH:mm').format(ist);
}

String formatIstTime(String? iso) {
  if (iso == null || iso.isEmpty) return '—';
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  final ist = parsed.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateFormat('HH:mm').format(ist);
}
