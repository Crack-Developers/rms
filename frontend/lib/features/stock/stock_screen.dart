import 'package:flutter/material.dart';
import '../reports/stock_management_section.dart';

class StockScreen extends StatelessWidget {
  const StockScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: const [
        StockManagementSection(),
      ],
    );
  }
}
