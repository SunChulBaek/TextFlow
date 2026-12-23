import 'package:flutter/material.dart';

import 'package:text_flow/features/sms/presentation/sms_listener_page.dart';

const Color _brandPrimaryLight = Color(0xFF2563EB);
const Color _brandSecondaryLight = Color(0xFF06B6D4);
const Color _lightScaffoldBg = Color(0xFFF4F7FB);
const Color _lightSurfaceCard = Color(0xFFFFFFFF);
const Color _lightOutline = Color(0xFFE2E8F0);

const Color _brandPrimaryDark = Color(0xFF60A5FA);
const Color _brandSecondaryDark = Color(0xFF22D3EE);
const Color _darkScaffoldBg = Color(0xFF0B1120);
const Color _darkSurfaceCard = Color(0xFF131C2E);
const Color _darkOutline = Color(0xFF24324B);

class TextFlowApp extends StatelessWidget {
  const TextFlowApp({super.key});

  ThemeData _buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: isDark ? _brandPrimaryDark : _brandPrimaryLight,
      brightness: brightness,
    );

    final scheme = baseScheme.copyWith(
      primary: isDark ? _brandPrimaryDark : _brandPrimaryLight,
      secondary: isDark ? _brandSecondaryDark : _brandSecondaryLight,
      surface: isDark ? _darkScaffoldBg : _lightScaffoldBg,
      surfaceContainerLowest: isDark ? const Color(0xFF080D19) : Colors.white,
      surfaceContainerLow: isDark ? const Color(0xFF101828) : const Color(0xFFF8FAFC),
      surfaceContainer: isDark ? _darkSurfaceCard : _lightSurfaceCard,
      surfaceContainerHigh: isDark ? const Color(0xFF18243A) : _lightSurfaceCard,
      surfaceContainerHighest: isDark ? const Color(0xFF1E2D47) : const Color(0xFFEEF2F7),
      outlineVariant: isDark ? _darkOutline : _lightOutline,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 21,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
        ),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerHigh,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.primary, width: 1.8),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          side: WidgetStatePropertyAll(BorderSide(color: scheme.outlineVariant)),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TextFlow',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      home: const SmsListenerPage(),
    );
  }
}
