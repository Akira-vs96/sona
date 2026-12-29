import 'package:flutter/material.dart';

/// Strict studio-minimalist design system for Sona.
/// NO neon glows, NO gradients, NO blurred glassmorphism, NO drop shadows.
class SonaPalette {
  const SonaPalette({
    required this.bg,
    required this.shell,
    required this.surface,
    required this.surfaceHover,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.accent,
    required this.statusGreen,
    required this.danger,
  });

  final Color bg;
  final Color shell;
  final Color surface;
  final Color surfaceHover;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color accent;
  final Color statusGreen;
  final Color danger;

  static const SonaPalette dark = SonaPalette(
    bg: Color(0xFF0F0F12),
    shell: Color(0xFF141418),
    surface: Color(0xFF1A1A20),
    surfaceHover: Color(0xFF212128),
    border: Color(0xFF25252B),
    textPrimary: Color(0xFFF4F4F6),
    textSecondary: Color(0xFF8E8E98),
    accent: Color(0xFFF25444),
    statusGreen: Color(0xFF2EC27E),
    danger: Color(0xFFE5484D),
  );

  static const SonaPalette light = SonaPalette(
    bg: Color(0xFFF5F5F7),
    shell: Color(0xFFFFFFFF),
    surface: Color(0xFFFAFAFC),
    surfaceHover: Color(0xFFEFEFF4),
    border: Color(0xFFE2E2E8),
    textPrimary: Color(0xFF141418),
    textSecondary: Color(0xFF63636E),
    accent: Color(0xFFF25444),
    statusGreen: Color(0xFF1E9E63),
    danger: Color(0xFFD9383D),
  );
}

extension SonaThemeContext on BuildContext {
  SonaPalette get palette =>
      Theme.of(this).brightness == Brightness.dark ? SonaPalette.dark : SonaPalette.light;
}

class SonaTheme {
  static const String fontFamily = 'Inter';

  static ThemeData build(Brightness brightness) {
    final p = brightness == Brightness.dark ? SonaPalette.dark : SonaPalette.light;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: p.accent,
      onPrimary: Colors.white,
      secondary: p.surface,
      onSecondary: p.textPrimary,
      error: p.danger,
      onError: Colors.white,
      surface: p.surface,
      onSurface: p.textPrimary,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.shell,
      fontFamily: fontFamily,
      splashFactory: NoSplash.splashFactory,
      highlightColor: p.surfaceHover.withAlpha(120),
      dividerColor: p.border,
      dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
          letterSpacing: -0.4,
        ),
        headlineSmall: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
          letterSpacing: -0.2,
        ),
        titleMedium: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
        ),
        titleSmall: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
        ),
        bodyMedium: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w400,
          color: p.textPrimary,
        ),
        bodySmall: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w400,
          color: p.textSecondary,
        ),
        labelSmall: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: p.textSecondary,
          letterSpacing: 0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: p.border, width: 1),
          foregroundColor: p.textPrimary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        hintStyle: TextStyle(color: p.textSecondary, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.accent, width: 1),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.white;
          return p.textSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accent;
          return p.surfaceHover;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accent;
          return p.border;
        }),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 2.5,
        activeTrackColor: p.accent,
        inactiveTrackColor: p.border,
        thumbColor: p.accent,
        overlayColor: p.accent.withAlpha(32),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border, width: 1),
        ),
        textStyle: TextStyle(color: p.textPrimary, fontSize: 13),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.shell,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.border, width: 1),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        side: BorderSide(color: p.border, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accent;
          return Colors.transparent;
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    );
  }
}
