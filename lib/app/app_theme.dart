import 'package:flutter/material.dart';

abstract final class AppTheme {
  static const canvas = Color(0xFFF3F4F5);
  static const surface = Color(0xFFFFFFFF);
  static const raisedSurface = Color(0xFFE9ECEF);
  static const accent = Color(0xFF3C6489);
  static const text = Color(0xFF252A30);
  static const mutedText = Color(0xFF66717E);
  static const line = Color(0xFFD4D9DE);

  static const darkCanvas = Color(0xFF0D1115);
  static const darkSurface = Color(0xFF161B21);
  static const darkRaisedSurface = Color(0xFF202730);
  static const darkAccent = Color(0xFF8FB9DB);
  static const darkText = Color(0xFFE7ECEF);
  static const darkMutedText = Color(0xFF9AA5B1);
  static const darkLine = Color(0xFF303843);

  static const photoCanvas = Color(0xFF000000);

  static TextTheme _textTheme(Color textColor, Color mutedColor) => TextTheme(
    displaySmall: TextStyle(
      color: textColor,
      fontSize: 48,
      height: 1.02,
      fontWeight: FontWeight.w600,
      letterSpacing: -1.8,
    ),
    headlineMedium: TextStyle(
      color: textColor,
      fontSize: 34,
      height: 1.08,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.8,
    ),
    headlineSmall: TextStyle(
      color: textColor,
      fontSize: 24,
      height: 1.16,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.4,
    ),
    titleLarge: TextStyle(
      color: textColor,
      fontSize: 20,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
    ),
    titleMedium: TextStyle(
      color: textColor,
      fontSize: 16,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: TextStyle(color: mutedColor, fontSize: 16, height: 1.55),
    bodyMedium: TextStyle(color: mutedColor, fontSize: 14, height: 1.45),
    bodySmall: TextStyle(color: mutedColor, fontSize: 12, height: 1.35),
    labelLarge: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    ),
    labelSmall: TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 1.2,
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
      scaffoldBackgroundColor: canvas,
      dividerColor: line,
      textTheme: _textTheme(text, mutedText),
      appBarTheme: const AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: text,
        centerTitle: false,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: line),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(160, 52),
          backgroundColor: const Color(0xFF303841),
          foregroundColor: const Color(0xFFFFFFFF),
          disabledBackgroundColor: const Color(0xFFE0E4E8),
          disabledForegroundColor: const Color(0xFF66717E),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 15,
            letterSpacing: 0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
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
      scaffoldBackgroundColor: darkCanvas,
      dividerColor: darkLine,
      textTheme: _textTheme(darkText, darkMutedText),
      appBarTheme: const AppBarTheme(
        backgroundColor: darkCanvas,
        foregroundColor: darkText,
        centerTitle: false,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        color: darkSurface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: darkLine),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(160, 52),
          backgroundColor: const Color(0xFF3F6E95),
          foregroundColor: const Color(0xFFFFFFFF),
          disabledBackgroundColor: const Color(0xFF2A323A),
          disabledForegroundColor: const Color(0xFF76818D),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 15,
            letterSpacing: 0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Color(0xFF28313A),
        contentTextStyle: TextStyle(color: darkText),
      ),
      visualDensity: VisualDensity.standard,
    );
  }
}
