import 'package:flutter/material.dart';

class AppColors {
  const AppColors._();

  // Deep Cosmic Obsidian (Dark Primary)
  static const darkBg = Color(0xFF070B14);
  static const darkSurface = Color(0xFF101726);
  static const darkSurfaceAlt = Color(0xFF182236);
  static const darkGlass = Color(0xCC11192B);
  static const darkBorder = Color(0xFF23314B);
  static const darkText = Color(0xFFF3F6FC);
  static const darkMuted = Color(0xFF8FA3C2);

  // Frosted Pearl (Light Parity)
  static const lightBg = Color(0xFFF2F6FC);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurfaceAlt = Color(0xFFEAF0FA);
  static const lightGlass = Color(0xD9FFFFFF);
  static const lightBorder = Color(0xFFD5E0F0);
  static const lightText = Color(0xFF0D1526);
  static const lightMuted = Color(0xFF5D708E);

  // Prism Vibrant Semantic Accents
  static const primary = Color(0xFF3B82F6); // Electric Cobalt
  static const primaryLight = Color(0xFF2563EB);
  static const cyan = Color(0xFF06B6D4); // Prism Cyan
  static const violet = Color(0xFF8B5CF6); // Prism Violet
  static const emerald = Color(0xFF10B981); // Live Emerald
  static const rose = Color(0xFFF43F5E); // Media Rose
  static const amber = Color(0xFFF59E0B); // Folder / Warning Amber
  static const danger = Color(0xFFEF4444);
}

class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.glass,
    required this.border,
    required this.text,
    required this.muted,
    required this.primary,
    required this.cyan,
    required this.violet,
    required this.emerald,
    required this.rose,
    required this.danger,
    required this.amber,
    required this.isDark,
  });

  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color glass;
  final Color border;
  final Color text;
  final Color muted;
  final Color primary;
  final Color cyan;
  final Color violet;
  final Color emerald;
  final Color rose;
  final Color danger;
  final Color amber;
  final bool isDark;

  LinearGradient get prismGradient => LinearGradient(
        colors: [primary, cyan],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  LinearGradient get heroAccentGradient => LinearGradient(
        colors: [violet, primary, cyan],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  static const dark = AppPalette(
    bg: AppColors.darkBg,
    surface: AppColors.darkSurface,
    surfaceAlt: AppColors.darkSurfaceAlt,
    glass: AppColors.darkGlass,
    border: AppColors.darkBorder,
    text: AppColors.darkText,
    muted: AppColors.darkMuted,
    primary: AppColors.primary,
    cyan: AppColors.cyan,
    violet: AppColors.violet,
    emerald: AppColors.emerald,
    rose: AppColors.rose,
    danger: AppColors.danger,
    amber: AppColors.amber,
    isDark: true,
  );

  static const light = AppPalette(
    bg: AppColors.lightBg,
    surface: AppColors.lightSurface,
    surfaceAlt: AppColors.lightSurfaceAlt,
    glass: AppColors.lightGlass,
    border: AppColors.lightBorder,
    text: AppColors.lightText,
    muted: AppColors.lightMuted,
    primary: AppColors.primaryLight,
    cyan: Color(0xFF0891B2),
    violet: Color(0xFF7C3AED),
    emerald: Color(0xFF059669),
    rose: Color(0xFFE11D48),
    danger: Color(0xFFDC2626),
    amber: Color(0xFFD97706),
    isDark: false,
  );

  @override
  AppPalette copyWith({
    Color? bg,
    Color? surface,
    Color? surfaceAlt,
    Color? glass,
    Color? border,
    Color? text,
    Color? muted,
    Color? primary,
    Color? cyan,
    Color? violet,
    Color? emerald,
    Color? rose,
    Color? danger,
    Color? amber,
    bool? isDark,
  }) {
    return AppPalette(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceAlt: surfaceAlt ?? this.surfaceAlt,
      glass: glass ?? this.glass,
      border: border ?? this.border,
      text: text ?? this.text,
      muted: muted ?? this.muted,
      primary: primary ?? this.primary,
      cyan: cyan ?? this.cyan,
      violet: violet ?? this.violet,
      emerald: emerald ?? this.emerald,
      rose: rose ?? this.rose,
      danger: danger ?? this.danger,
      amber: amber ?? this.amber,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      glass: Color.lerp(glass, other.glass, t)!,
      border: Color.lerp(border, other.border, t)!,
      text: Color.lerp(text, other.text, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      cyan: Color.lerp(cyan, other.cyan, t)!,
      violet: Color.lerp(violet, other.violet, t)!,
      emerald: Color.lerp(emerald, other.emerald, t)!,
      rose: Color.lerp(rose, other.rose, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension PaletteX on BuildContext {
  AppPalette get palette => Theme.of(this).extension<AppPalette>() ?? AppPalette.dark;
}

class AppTheme {
  const AppTheme._();

  static TextStyle mono({
    double size = 13,
    FontWeight weight = FontWeight.w500,
    Color? color,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: 'Consolas',
      fontFamilyFallback: const ['SF Mono', 'Menlo', 'Roboto Mono', 'monospace'],
      fontSize: size,
      fontWeight: weight,
      color: color,
      letterSpacing: letterSpacing,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static ThemeData dark() => _build(AppPalette.dark, Brightness.dark);
  static ThemeData light() => _build(AppPalette.light, Brightness.light);

  static ThemeData _build(AppPalette p, Brightness brightness) {
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: p.primary,
      onPrimary: Colors.white,
      secondary: p.cyan,
      onSecondary: Colors.white,
      tertiary: p.violet,
      onTertiary: Colors.white,
      error: p.danger,
      onError: Colors.white,
      surface: p.surface,
      onSurface: p.text,
      outline: p.border,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: p.bg,
      extensions: [p],
      dividerColor: p.border.withValues(alpha: 0.7),
      splashFactory: InkSparkle.splashFactory,
      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.border),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: p.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: p.text,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceAlt.withValues(alpha: p.isDark ? 0.72 : 0.9),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        hintStyle: TextStyle(color: p.muted.withValues(alpha: 0.8), fontSize: 13.5),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.text,
          side: BorderSide(color: p.border),
          backgroundColor: p.surfaceAlt.withValues(alpha: p.isDark ? 0.55 : 0.8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.isDark ? const Color(0xFF1A253D) : const Color(0xFF0F172A),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        behavior: SnackBarBehavior.floating,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? Colors.white : p.muted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? p.primary : p.surfaceAlt,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? Colors.transparent : p.border,
        ),
      ),
    );
  }
}
