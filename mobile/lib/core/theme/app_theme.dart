import 'package:flutter/material.dart';

class CampeePalette {
  CampeePalette._();

  static const Color navy = Color(0xFF101827);
  static const Color navySecondary = Color(0xFF172235);
  static const Color gold = Color(0xFFD49A00);
  static const Color goldHover = Color(0xFFB38100);
  static const Color goldSoft = Color(0xFFFEF7E6);

  static const Color background = Color(0xFFF4F5F9);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color textPrimary = Color(0xFF202B3C);
  static const Color textSecondary = Color(0xFF697586);
  static const Color border = Color(0xFFE3E7ED);

  // Table statuses matching desktop & waiter reference
  static const Color vacantFg = Color(0xFF475569);
  static const Color vacantBg = Color(0xFFF1F5F9);
  static const Color vacantBorder = Color(0xFFCBD5E1);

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

  static ({Color fg, Color bg, Color border, String label}) statusStyle(String status) {
    switch (status.toUpperCase()) {
      case 'OCCUPIED':
        return (fg: occupiedFg, bg: occupiedBg, border: occupiedBorder, label: 'Occupied');
      case 'BILLING':
      case 'BILLED':
        return (fg: billingFg, bg: billingBg, border: billingBorder, label: 'Billed');
      case 'RESERVED':
        return (fg: reservedFg, bg: reservedBg, border: reservedBorder, label: 'Reserved');
      case 'ON_HOLD':
        return (fg: onHoldFg, bg: onHoldBg, border: onHoldBorder, label: 'On hold');
      case 'AVAILABLE':
      case 'VACANT':
      default:
        return (fg: vacantFg, bg: vacantBg, border: vacantBorder, label: 'Vacant');
    }
  }
}

ThemeData buildCampeeTheme() {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: CampeePalette.gold,
      primary: CampeePalette.navy,
      secondary: CampeePalette.gold,
      surface: CampeePalette.surface,
      error: CampeePalette.danger,
    ),
    scaffoldBackgroundColor: CampeePalette.background,
  );

  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineSmall: const TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w800,
        color: CampeePalette.textPrimary,
      ),
      titleLarge: const TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        color: CampeePalette.textPrimary,
      ),
      titleMedium: const TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: CampeePalette.textPrimary,
      ),
      titleSmall: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: CampeePalette.textPrimary,
      ),
      bodyLarge: const TextStyle(
        fontSize: 17,
        color: CampeePalette.textPrimary,
      ),
      bodyMedium: const TextStyle(
        fontSize: 16,
        color: CampeePalette.textPrimary,
      ),
      bodySmall: const TextStyle(
        fontSize: 14.5,
        color: CampeePalette.textSecondary,
      ),
      labelLarge: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
      ),
      labelMedium: const TextStyle(
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
      ),
      labelSmall: const TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: CampeePalette.navy,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: false,
      toolbarHeight: 64,
      iconTheme: IconThemeData(color: Colors.white, size: 26),
      titleTextStyle: TextStyle(
        color: Colors.white,
        fontSize: 20,
        fontWeight: FontWeight.w700,
      ),
    ),
    cardTheme: CardThemeData(
      color: CampeePalette.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: CampeePalette.border),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: CampeePalette.gold,
        foregroundColor: CampeePalette.navy,
        minimumSize: const Size(0, 56),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: CampeePalette.textPrimary,
        minimumSize: const Size(0, 54),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
        side: const BorderSide(color: CampeePalette.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      labelStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w700,
        color: CampeePalette.textPrimary,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 76,
      backgroundColor: CampeePalette.surface,
      indicatorColor: CampeePalette.gold.withValues(alpha: 0.24),
      iconTheme: WidgetStateProperty.all(const IconThemeData(size: 27)),
      labelTextStyle: WidgetStateProperty.all(
        const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: CampeePalette.surface,
      indicatorColor: CampeePalette.gold.withValues(alpha: 0.24),
      selectedIconTheme: const IconThemeData(size: 28, color: CampeePalette.navy),
      unselectedIconTheme: const IconThemeData(size: 26, color: CampeePalette.textSecondary),
      selectedLabelTextStyle: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w800,
        color: CampeePalette.navy,
      ),
      unselectedLabelTextStyle: const TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        color: CampeePalette.textSecondary,
      ),
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: CampeePalette.textPrimary,
      ),
      subtitleTextStyle: TextStyle(
        fontSize: 14.5,
        color: CampeePalette.textSecondary,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        textStyle: WidgetStateProperty.all(
          const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
        ),
        padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      labelStyle: const TextStyle(fontSize: 16, color: CampeePalette.textSecondary),
      hintStyle: const TextStyle(fontSize: 16, color: CampeePalette.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: CampeePalette.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: CampeePalette.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: CampeePalette.gold, width: 1.8),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      contentTextStyle: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
    ),
  );
}
