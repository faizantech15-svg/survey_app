import 'package:flutter/material.dart';

/// Shared outdoor-readable dual-mode survey design tokens (Dark + Sunlight Day).
class SurveyTheme {
  SurveyTheme._();

  /// 1-Tap global switcher: false = Tactical Dark, true = Direct Sunlight Day
  static final ValueNotifier<bool> sunlightMode = ValueNotifier<bool>(false);

  // Core dark palette
  static const Color bg = Color(0xFF0B0F14);
  static const Color bgElevated = Color(0xFF11161D);
  static const Color surface = Color(0xFF171D26);
  static const Color surfaceCard = Color(0xFF222A35);
  static const Color surfaceGlass = Color(0xDC0B111C);
  static const Color border = Color(0x4D94A3B8);
  static const Color borderStrong = Color(0x80CBD5E1);

  // Sunlight Day palette (high contrast under direct noon sun)
  static const Color dayBg = Color(0xFFF1F5F9);
  static const Color daySurface = Color(0xFFFFFFFF);
  static const Color dayCard = Color(0xFFFFFFFF);
  static const Color dayGlass = Color(0xF5FFFFFF);
  static const Color dayBorder = Color(0xFFCBD5E1);
  static const Color dayBorderStrong = Color(0xFF475569);
  static const Color dayTextPrimary = Color(0xFF0F172A);
  static const Color dayTextSecondary = Color(0xFF334155);

  // Survey accents
  static const Color cyan = Color(0xFF4CC9F0);
  static const Color cyanDay = Color(0xFF0077B6);
  static const Color cyanSoft = Color(0x244CC9F0);
  static const Color fixedGreen = Color(0xFF00E676);
  static const Color fixedGreenDay = Color(0xFF00A844);
  static const Color floatAmber = Color(0xFFFFB300);
  static const Color alertRed = Color(0xFFFF5252);
  static const Color blueAccent = Color(0xFF38BDF8);
  static const Color purpleAccent = Color(0xFFA78BFA);

  // High-contrast text
  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFFCBD5E1);
  static const Color textMuted = Color(0xFF94A3B8);

  // Rubber-band line palette (up to 5 simultaneous high-contrast lines)
  static const List<Color> rubberPalette = <Color>[
    Color(0xFF00E5FF), // L1: Cyan
    Color(0xFFFFFFFF), // L2: White
    Color(0xFF00E676), // L3: Lime-Green
    Color(0xFFFF4081), // L4: Magenta
    Color(0xFF0D9488), // L5: Teal
  ];

  static bool isDay(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light;

  static Color accentOf(BuildContext context) =>
      isDay(context) ? cyanDay : cyan;

  static Color textOf(BuildContext context) =>
      isDay(context) ? dayTextPrimary : textPrimary;

  static Color subTextOf(BuildContext context) =>
      isDay(context) ? dayTextSecondary : textSecondary;

  static BoxDecoration glassPanel({
    Color? borderColor,
    double radius = 14,
    Color? color,
    double borderWidth = 1.0,
    bool? day,
  }) {
    final useDay = day ?? sunlightMode.value;
    return BoxDecoration(
      color: color ?? (useDay ? dayGlass : surfaceGlass),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: borderColor ?? (useDay ? dayBorderStrong : border),
        width: borderWidth,
      ),
      boxShadow: [
        BoxShadow(
          color: useDay ? const Color(0x28000000) : const Color(0x55000000),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    );
  }

  static ThemeData darkTheme() => _buildTheme(Brightness.dark);
  static ThemeData sunlightTheme() => _buildTheme(Brightness.light);

  static ThemeData _buildTheme(Brightness brightness) {
    final day = brightness == Brightness.light;
    final primary = day ? cyanDay : cyan;
    final secondary = day ? fixedGreenDay : fixedGreen;
    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: day ? Colors.white : const Color(0xFF061019),
      secondary: secondary,
      onSecondary: day ? Colors.white : const Color(0xFF05130B),
      surface: day ? daySurface : surface,
      onSurface: day ? dayTextPrimary : textPrimary,
      error: alertRed,
      onError: Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: day ? dayBg : bg,
      canvasColor: day ? daySurface : bgElevated,
      dividerColor: day ? dayBorder : border,
      appBarTheme: AppBarTheme(
        backgroundColor: day ? daySurface : bgElevated,
        foregroundColor: day ? dayTextPrimary : textPrimary,
        elevation: day ? 1 : 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardTheme(
        color: day ? dayCard : surfaceCard,
        elevation: day ? 2 : 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: day ? dayBorder : border),
        ),
      ),
      dialogTheme: DialogTheme(
        backgroundColor: day ? daySurface : surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: day ? dayBorderStrong : borderStrong),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: day ? daySurface : surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: day ? dayBg : bgElevated,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: day ? dayBorder : border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: day ? dayBorder : border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primary, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: day ? Colors.white : const Color(0xFF061019),
          minimumSize: const Size(48, 46),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: day ? Colors.white : const Color(0xFF061019),
          minimumSize: const Size(48, 46),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: day ? dayTextPrimary : textPrimary,
          minimumSize: const Size(48, 46),
          side: BorderSide(color: day ? dayBorderStrong : borderStrong),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      textTheme: ThemeData(brightness: brightness).textTheme.copyWith(
            bodyMedium: TextStyle(
              color: day ? dayTextPrimary : textPrimary,
              fontSize: 14,
            ),
            bodySmall: TextStyle(
              color: day ? dayTextSecondary : textSecondary,
              fontSize: 12,
            ),
            titleMedium: TextStyle(
              color: day ? dayTextPrimary : textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
            titleSmall: TextStyle(
              color: day ? dayTextPrimary : textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
            labelLarge: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.15,
            ),
          ),
      iconTheme: IconThemeData(
        color: day ? dayTextSecondary : textSecondary,
        size: 22,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: day ? dayTextSecondary : textSecondary,
        textColor: day ? dayTextPrimary : textPrimary,
        minLeadingWidth: 34,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: day ? dayBorder : border,
        thickness: 1,
        space: 1,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: day ? dayBg : bgElevated,
        selectedColor: primary.withOpacity(0.16),
        side: BorderSide(color: day ? dayBorder : border),
        shape: const StadiumBorder(),
        labelStyle: TextStyle(
          color: day ? dayTextPrimary : textPrimary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.all(12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: day ? Colors.white : const Color(0xFF061019),
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: day ? dayTextPrimary : const Color(0xFF1A2638),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}
