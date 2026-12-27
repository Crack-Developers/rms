import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  static const Color navyDark = Color(0xFF101827);
  static const Color navySecondary = Color(0xFF172235);
  static const Color gold = Color(0xFFD49A00);
  static const Color goldHover = Color(0xFFB38100);
  static const Color goldSoft = Color(0xFFFEF7E6);

  static const Color background = Color(0xFFF4F5F9);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color textPrimary = Color(0xFF0F172A);
  static const Color textSecondary = Color(0xFF475569);
  static const Color border = Color(0xFFD5DCE6);
  static const Color borderStrong = Color(0xFFB3C0D1);
  static const Color textAccent = Color(0xFF7A5200);

  // Table & Semantic Status Colors matching POS specification:
  // Vacant: Grey | Occupied: Yellow | Billed: Green | Reserved: Blue | On Hold: Purple | Danger: Red
  static const Color availableFg = Color(0xFF475569);
  static const Color availableBg = Color(0xFFF1F5F9);
  static const Color availableBorder = Color(0xFFCBD5E1);

  static const Color occupiedFg = Color(0xFFB45309);
  static const Color occupiedBg = Color(0xFFFEF3C7);
  static const Color occupiedBorder = Color(0xFFFDE68A);

  static const Color billingFg = Color(0xFF15803D);
  static const Color billingBg = Color(0xFFDCFCE7);
  static const Color billingBorder = Color(0xFFBBF7D0);

  static const Color reservedFg = Color(0xFF1D4ED8);
  static const Color reservedBg = Color(0xFFDBEAFE);
  static const Color reservedBorder = Color(0xFFBFDBFE);

  static const Color onHoldFg = Color(0xFF6D28D9);
  static const Color onHoldBg = Color(0xFFEDE9FE);
  static const Color onHoldBorder = Color(0xFFDDD6FE);

  static const Color danger = Color(0xFFDC2626);
  static const Color success = Color(0xFF16A34A);
  static const Color warning = Color(0xFFD97706);
  static const Color info = Color(0xFF2563EB);
}

class TableStatusStyle {
  final Color fg;
  final Color bg;
  final Color border;
  final String label;

  const TableStatusStyle({
    required this.fg,
    required this.bg,
    required this.border,
    required this.label,
  });

  static TableStatusStyle fromStatus(String status) {
    switch (status.toUpperCase()) {
      case 'OCCUPIED':
        return const TableStatusStyle(
          fg: AppColors.occupiedFg,
          bg: AppColors.occupiedBg,
          border: AppColors.occupiedBorder,
          label: 'Occupied',
        );
      case 'BILLING':
        return const TableStatusStyle(
          fg: AppColors.billingFg,
          bg: AppColors.billingBg,
          border: AppColors.billingBorder,
          label: 'Billed',
        );
      case 'RESERVED':
        return const TableStatusStyle(
          fg: AppColors.reservedFg,
          bg: AppColors.reservedBg,
          border: AppColors.reservedBorder,
          label: 'Reserved',
        );
      case 'ON_HOLD':
        return const TableStatusStyle(
          fg: AppColors.onHoldFg,
          bg: AppColors.onHoldBg,
          border: AppColors.onHoldBorder,
          label: 'On Hold',
        );
      case 'AVAILABLE':
      default:
        return const TableStatusStyle(
          fg: AppColors.availableFg,
          bg: AppColors.availableBg,
          border: AppColors.availableBorder,
          label: 'Vacant',
        );
    }
  }
}

class AppTheme {
  AppTheme._();

  static ThemeData get light {
    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: AppColors.background,
      colorScheme: const ColorScheme.light(
        primary: AppColors.gold,
        onPrimary: AppColors.navyDark,
        secondary: AppColors.navySecondary,
        onSecondary: Colors.white,
        surface: AppColors.surface,
        onSurface: AppColors.textPrimary,
        error: AppColors.danger,
        outline: AppColors.borderStrong,
      ),
    );

    return base.copyWith(
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.border),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AppColors.border,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        hintStyle: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
        labelStyle: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(color: AppColors.gold, width: 1.8),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(color: AppColors.danger),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.gold,
          foregroundColor: AppColors.navyDark,
          disabledBackgroundColor: const Color(0xFFE2E8F0),
          disabledForegroundColor: const Color(0xFF64748B),
          elevation: 0,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          backgroundColor: AppColors.surface,
          foregroundColor: AppColors.navyDark,
          disabledForegroundColor: const Color(0xFF64748B),
          side: const BorderSide(color: AppColors.borderStrong, width: 1.2),
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.textAccent,
          disabledForegroundColor: const Color(0xFF64748B),
          overlayColor: AppColors.goldSoft,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return AppColors.navyDark;
            return AppColors.surface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return Colors.white;
            return AppColors.navyDark;
          }),
          iconColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return Colors.white;
            return AppColors.navyDark;
          }),
          side: const WidgetStatePropertyAll(BorderSide(color: AppColors.borderStrong, width: 1.1)),
          textStyle: const WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        ),
      ),
      tabBarTheme: const TabBarThemeData(
        labelColor: AppColors.navyDark,
        unselectedLabelColor: AppColors.textSecondary,
        indicatorColor: AppColors.gold,
        labelStyle: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
        unselectedLabelStyle: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: AppColors.surface,
        selectedColor: AppColors.gold,
        labelStyle: const TextStyle(color: AppColors.navyDark, fontWeight: FontWeight.w600, fontSize: 12.5),
        secondaryLabelStyle: const TextStyle(color: AppColors.navyDark, fontWeight: FontWeight.w700, fontSize: 12.5),
        side: const BorderSide(color: AppColors.borderStrong),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        elevation: 6,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      textTheme: base.textTheme.apply(
        bodyColor: AppColors.textPrimary,
        displayColor: AppColors.textPrimary,
      ),
    );
  }
}
