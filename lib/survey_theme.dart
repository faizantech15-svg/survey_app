import 'package:flutter/material.dart';

/// Shared outdoor-readable dark survey design tokens (Flutter 3.24.5 safe).
class SurveyTheme {
  SurveyTheme._();

  // Core palette (high contrast for direct sunlight readability)
  static const Color bg = Color(0xFF090E16);
  static const Color bgElevated = Color(0xFF0E1521);
  static const Color surface = Color(0xFF131C2B);
  static const Color surfaceCard = Color(0xFF172233);
  static const Color surfaceGlass = Color(0xDC0B111C);
  static const Color border = Color(0x4D94A3B8);
  static const Color borderStrong = Color(0x80CBD5E1);

  // Survey accents
  static const Color cyan = Color(0xFF00E5FF);
  static const Color cyanSoft = Color(0x2400E5FF);
  static const Color fixedGreen = Color(0xFF00E676);
  static const Color floatAmber = Color(0xFFFFD600);
  static const Color warnOrange = Color(0xFFFF9100);
  static const Color alertRed = Color(0xFFFF5252);
  static const Color blueAccent = Color(0xFF38BDF8);
  static const Color purpleAccent = Color(0xFFA78BFA);

  // High-contrast sunlight-readable text
  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFFCBD5E1);
  static const Color textMuted = Color(0xFF94A3B8);

  // Rubber-band line palette (up to 5 simultaneous high-contrast lines)
  static const List<Color> rubberPalette = <Color>[
    Color(0xFF00E5FF), // L1: Cyan
    Color(0xFFFFD600), // L2: Yellow
    Color(0xFF00E676), // L3: Lime-Green
    Color(0xFFFF4081), // L4: Magenta
    Color(0xFFFF9100), // L5: Orange
  ];

  static BoxDecoration glassPanel({
    Color? borderColor,
    double radius = 14,
    Color color = surfaceGlass,
    double borderWidth = 1.0,
  }) =>
      BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ?? border,
          width: borderWidth,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      );

  static ThemeData darkTheme() {
    const scheme = ColorScheme.dark(
      primary: cyan,
      onPrimary: Color(0xFF061019),
      secondary: fixedGreen,
      onSecondary: Color(0xFF05130B),
      surface: surface,
      onSurface: textPrimary,
      error: alertRed,
      onError: Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      canvasColor: bgElevated,
      dividerColor: border,
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF0E1521),
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
      ),
      cardTheme: CardTheme(
        color: surfaceCard,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: border),
        ),
      ),
      dialogTheme: DialogTheme(
        constraints: const BoxConstraints(maxWidth: 560),
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: borderStrong),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF0E1521),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: cyan, width: 1.5),
        ),
        labelStyle: const TextStyle(color: textSecondary, fontSize: 13),
        hintStyle: const TextStyle(color: textMuted, fontSize: 13),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: cyan,
          foregroundColor: const Color(0xFF061019),
          elevation: 0,
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: cyan,
          foregroundColor: const Color(0xFF061019),
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textPrimary,
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
          side: const BorderSide(color: borderStrong),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF1A2638),
        contentTextStyle: const TextStyle(color: textPrimary, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: borderStrong),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: borderStrong),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: cyan,
        inactiveTrackColor: Colors.white24,
        thumbColor: cyan,
        overlayColor: cyan.withOpacity(0.18),
        trackHeight: 3.0,
      ),
    );
  }
}
