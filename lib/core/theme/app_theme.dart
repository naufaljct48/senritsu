import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Semantic color tokens for Senritsu's Komorebi (Light) and Yoru Lo-fi (Dark) themes.
class SenritsuColors extends ThemeExtension<SenritsuColors> {
  final Color baseBg;
  final Color cardGlass;
  final Color cardBorder;
  final Color accentPrimary;
  final Color accentSecondary;
  final Color accentSky;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color pillBg;
  final Color spotifyGreen;
  final Color ytCoral;

  const SenritsuColors({
    required this.baseBg,
    required this.cardGlass,
    required this.cardBorder,
    required this.accentPrimary,
    required this.accentSecondary,
    required this.accentSky,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.pillBg,
    required this.spotifyGreen,
    required this.ytCoral,
  });

  /// Komorebi (木漏れ日) — Warm Ghibli afternoon sunlight through forest leaves.
  static const komorebiLight = SenritsuColors(
    baseBg: Color(0xFFF6F1E7),
    cardGlass: Color(0xC4FFFDF8),
    cardBorder: Color(0x1E3A332B),
    accentPrimary: Color(0xFF5D8067), // Totoro sage
    accentSecondary: Color(0xFFC9735B), // Sunset terracotta
    accentSky: Color(0xFF6B92A8), // Ghibli sky
    inkPrimary: Color(0xFF262320),
    inkSecondary: Color(0xFF5D5750),
    inkMuted: Color(0xFF8C857B),
    pillBg: Color(0xEBFAF6EE),
    spotifyGreen: Color(0xFF478B63),
    ytCoral: Color(0xFFC86458),
  );

  /// Yoru Lo-fi (夜) — Cozy rainy midnight study desk lit by a warm amber lamp.
  static const yoruDark = SenritsuColors(
    baseBg: Color(0xFF141620),
    cardGlass: Color(0xA61E2231),
    cardBorder: Color(0x1CF5EFE4),
    accentPrimary: Color(0xFFE5A97C), // Warm lantern amber
    accentSecondary: Color(0xFF85AD94), // Soft matcha
    accentSky: Color(0xFF939ED6), // Twilight lavender
    inkPrimary: Color(0xFFF2ECE1),
    inkSecondary: Color(0xFFB7B0A4),
    inkMuted: Color(0xFF7D7972),
    pillBg: Color(0xE8181B27),
    spotifyGreen: Color(0xFF76B68D),
    ytCoral: Color(0xFFDE7C73),
  );

  @override
  SenritsuColors copyWith({
    Color? baseBg,
    Color? cardGlass,
    Color? cardBorder,
    Color? accentPrimary,
    Color? accentSecondary,
    Color? accentSky,
    Color? inkPrimary,
    Color? inkSecondary,
    Color? inkMuted,
    Color? pillBg,
    Color? spotifyGreen,
    Color? ytCoral,
  }) {
    return SenritsuColors(
      baseBg: baseBg ?? this.baseBg,
      cardGlass: cardGlass ?? this.cardGlass,
      cardBorder: cardBorder ?? this.cardBorder,
      accentPrimary: accentPrimary ?? this.accentPrimary,
      accentSecondary: accentSecondary ?? this.accentSecondary,
      accentSky: accentSky ?? this.accentSky,
      inkPrimary: inkPrimary ?? this.inkPrimary,
      inkSecondary: inkSecondary ?? this.inkSecondary,
      inkMuted: inkMuted ?? this.inkMuted,
      pillBg: pillBg ?? this.pillBg,
      spotifyGreen: spotifyGreen ?? this.spotifyGreen,
      ytCoral: ytCoral ?? this.ytCoral,
    );
  }

  @override
  SenritsuColors lerp(ThemeExtension<SenritsuColors>? other, double t) {
    if (other is! SenritsuColors) return this;
    return SenritsuColors(
      baseBg: Color.lerp(baseBg, other.baseBg, t)!,
      cardGlass: Color.lerp(cardGlass, other.cardGlass, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      accentPrimary: Color.lerp(accentPrimary, other.accentPrimary, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      accentSky: Color.lerp(accentSky, other.accentSky, t)!,
      inkPrimary: Color.lerp(inkPrimary, other.inkPrimary, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      pillBg: Color.lerp(pillBg, other.pillBg, t)!,
      spotifyGreen: Color.lerp(spotifyGreen, other.spotifyGreen, t)!,
      ytCoral: Color.lerp(ytCoral, other.ytCoral, t)!,
    );
  }
}

extension SenritsuThemeContext on BuildContext {
  SenritsuColors get senritsu =>
      Theme.of(this).extension<SenritsuColors>() ?? SenritsuColors.yoruDark;

  bool get isDarkTheme => Theme.of(this).brightness == Brightness.dark;
}

class AppTheme {
  /// Soft, modern rounded Japanese display font (`Zen Maru Gothic`).
  static TextStyle displayFont({
    double fontSize = 26,
    FontWeight fontWeight = FontWeight.w700,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return GoogleFonts.zenMaruGothic(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing ?? -0.3,
      height: height,
    );
  }

  static TextStyle bodyFont({
    double fontSize = 14,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
    double? height,
  }) {
    return GoogleFonts.plusJakartaSans(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
    );
  }

  static TextStyle monoFont({
    double fontSize = 11.5,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
  }) {
    return GoogleFonts.jetBrainsMono(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static ThemeData get light => _build(
        brightness: Brightness.light,
        palette: SenritsuColors.komorebiLight,
      );

  static ThemeData get dark => _build(
        brightness: Brightness.dark,
        palette: SenritsuColors.yoruDark,
      );

  static ThemeData _build({
    required Brightness brightness,
    required SenritsuColors palette,
  }) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: palette.baseBg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: palette.accentPrimary,
        brightness: brightness,
        primary: palette.accentPrimary,
        secondary: palette.accentSecondary,
        surface: palette.baseBg,
      ),
      extensions: [palette],
    );

    final textTheme = GoogleFonts.plusJakartaSansTextTheme(base.textTheme).apply(
      bodyColor: palette.inkPrimary,
      displayColor: palette.inkPrimary,
    );

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: palette.inkPrimary,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: palette.accentPrimary,
        inactiveTrackColor: palette.inkMuted.withValues(alpha: 0.25),
        thumbColor: palette.inkPrimary,
        overlayColor: palette.accentPrimary.withValues(alpha: 0.16),
        trackHeight: 3.5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: palette.pillBg,
        contentTextStyle: bodyFont(color: palette.inkPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.cardBorder),
        ),
      ),
    );
  }
}
