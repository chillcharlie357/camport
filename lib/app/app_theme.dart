import 'package:flutter/material.dart';

abstract final class AppTypography {
  static const family = 'Inter';
  static const fallback = <String>['NotoSansSC'];
  static const regular = <FontVariation>[FontVariation('wght', 400)];
  static const medium = <FontVariation>[FontVariation('wght', 500)];
  static const semibold = <FontVariation>[FontVariation('wght', 550)];
  static const bold = <FontVariation>[FontVariation('wght', 700)];

  static List<FontVariation> variations(double weight) => [
    FontVariation('wght', weight),
  ];

  static TextStyle style({
    double? fontSize,
    double fontWeight = 400,
    Color? color,
    double? height,
    double? letterSpacing,
  }) => TextStyle(
    inherit: false,
    textBaseline: TextBaseline.alphabetic,
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontWeight: FontWeight.w400,
    fontVariations: variations(fontWeight),
    fontSize: fontSize,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );
}

abstract final class AppTheme {
  static const canvas = Color(0xFFF3F5F7);
  static const surface = Color(0xFFFFFFFF);
  static const raisedSurface = Color(0xFFE7EFF6);
  static const accent = Color(0xFF32658E);
  static const text = Color(0xFF1B2630);
  static const mutedText = Color(0xFF606D7C);
  static const line = Color(0xFFDDE2E8);

  static const darkCanvas = Color(0xFF10151B);
  static const darkSurface = Color(0xFF1D242C);
  static const darkRaisedSurface = Color(0xFF213549);
  static const darkAccent = Color(0xFFA5D4FF);
  static const darkText = Color(0xFFF3F5F7);
  static const darkMutedText = Color(0xFFA2A7AF);
  static const darkLine = Color(0x21FFFFFF);

  static const photoCanvas = Color(0xFF000000);

  static TextTheme _textTheme(Color textColor, Color mutedColor) => TextTheme(
    displaySmall: AppTypography.style(
      color: textColor,
      fontSize: 48,
      height: 1.02,
      fontWeight: 550,
      letterSpacing: -1.8,
    ),
    headlineMedium: AppTypography.style(
      color: textColor,
      fontSize: 34,
      height: 1.08,
      fontWeight: 550,
      letterSpacing: -0.8,
    ),
    headlineSmall: AppTypography.style(
      color: textColor,
      fontSize: 24,
      fontWeight: 700,
      letterSpacing: -0.4,
    ),
    titleLarge: AppTypography.style(
      color: textColor,
      fontSize: 18,
      fontWeight: 550,
      letterSpacing: 0,
    ),
    titleMedium: AppTypography.style(
      color: textColor,
      fontSize: 15,
      fontWeight: 550,
      letterSpacing: 0,
    ),
    bodyLarge: AppTypography.style(
      color: textColor,
      fontSize: 15,
      height: 1.4,
      letterSpacing: 0,
    ),
    bodyMedium: AppTypography.style(
      color: textColor,
      fontSize: 14,
      height: 1.4,
      letterSpacing: 0,
    ),
    bodySmall: AppTypography.style(
      color: mutedColor,
      fontSize: 12,
      height: 1.55,
      letterSpacing: 0,
    ),
    labelLarge: AppTypography.style(
      fontSize: 14,
      fontWeight: 550,
      letterSpacing: 0,
    ),
    labelSmall: AppTypography.style(
      fontSize: 11,
      fontWeight: 550,
      letterSpacing: 0,
    ),
  );

  static ThemeData get light {
    const scheme = ColorScheme.light(
      primary: accent,
      onPrimary: Color(0xFFFFFFFF),
      secondary: Color(0xFF526170),
      onSecondary: Color(0xFFFFFFFF),
      tertiary: Color(0xFF7A5A00),
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFFFFF4D6),
      onTertiaryContainer: Color(0xFF6B4E00),
      surface: surface,
      onSurface: text,
      onSurfaceVariant: mutedText,
      outline: line,
      outlineVariant: Color(0xFFE0E4E8),
      surfaceContainerLowest: canvas,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: raisedSurface,
      surfaceContainerHighest: raisedSurface,
      error: Color(0xFFB3261E),
      onError: Color(0xFFFFFFFF),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      fontFamily: AppTypography.family,
      fontFamilyFallback: AppTypography.fallback,
      scaffoldBackgroundColor: canvas,
      dividerColor: line,
      iconTheme: const IconThemeData(color: text),
      textTheme: _textTheme(text, mutedText),
      appBarTheme: AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: text,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        titleTextStyle: AppTypography.style(
          fontSize: 18,
          fontWeight: 550,
          color: text,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(44, 46),
          backgroundColor: const Color(0xFF345F84),
          foregroundColor: const Color(0xFFFFFFFF),
          disabledBackgroundColor: const Color(0xFFE0E4E8),
          disabledForegroundColor: const Color(0xFF66717E),
          textStyle: AppTypography.style(
            fontWeight: 550,
            fontSize: 15,
            letterSpacing: 0,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF202935),
        contentTextStyle: AppTypography.style(
          color: const Color(0xFFFFFFFF),
          fontSize: 14,
        ),
      ),
      visualDensity: VisualDensity.standard,
    );
  }

  static ThemeData get dark {
    const scheme = ColorScheme.dark(
      primary: darkAccent,
      onPrimary: Color(0xFF0B1D2C),
      secondary: Color(0xFFA6B4C2),
      onSecondary: Color(0xFF101B24),
      tertiary: Color(0xFFFFD36A),
      onTertiary: Color(0xFF3F2E00),
      tertiaryContainer: Color(0xFF4F3E00),
      onTertiaryContainer: Color(0xFFFFEDC2),
      surface: darkSurface,
      onSurface: darkText,
      onSurfaceVariant: darkMutedText,
      outline: darkLine,
      outlineVariant: Color(0xFF262E37),
      surfaceContainerLowest: darkCanvas,
      surfaceContainerLow: darkSurface,
      surfaceContainer: darkSurface,
      surfaceContainerHigh: darkRaisedSurface,
      surfaceContainerHighest: darkRaisedSurface,
      error: Color(0xFFF2B8B5),
      onError: Color(0xFF601410),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      fontFamily: AppTypography.family,
      fontFamilyFallback: AppTypography.fallback,
      scaffoldBackgroundColor: darkCanvas,
      dividerColor: darkLine,
      iconTheme: const IconThemeData(color: darkText),
      textTheme: _textTheme(darkText, darkMutedText),
      appBarTheme: AppBarTheme(
        backgroundColor: darkCanvas,
        foregroundColor: darkText,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        titleTextStyle: AppTypography.style(
          fontSize: 18,
          fontWeight: 550,
          color: darkText,
        ),
      ),
      cardTheme: CardThemeData(
        color: darkSurface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(44, 46),
          backgroundColor: const Color(0xFF345F84),
          foregroundColor: const Color(0xFFFFFFFF),
          disabledBackgroundColor: const Color(0xFF2A323A),
          disabledForegroundColor: const Color(0xFF76818D),
          textStyle: AppTypography.style(
            fontWeight: 550,
            fontSize: 15,
            letterSpacing: 0,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Color(0xFF28313A),
        contentTextStyle: AppTypography.style(color: darkText, fontSize: 14),
      ),
      visualDensity: VisualDensity.standard,
    );
  }
}
