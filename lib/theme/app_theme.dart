import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// The six-step green palette everything is built from.
abstract final class Palette {
  static const ink = Color(0xFF051F20);
  static const deep = Color(0xFF0B2B26);
  static const forest = Color(0xFF163832);
  static const pine = Color(0xFF235347);
  static const sage = Color(0xFF8EB69B);
  static const mint = Color(0xFFDAF1DE);

  /// (background, initials) pairs for people's monograms.
  static const monograms = <(Color, Color)>[
    (pine, mint),
    (forest, sage),
    (sage, ink),
    (deep, mint),
  ];
}

/// Type ramp, loosely following Apple's HIG sizes. Font family is left to the
/// platform so iOS gets SF Pro.
abstract final class T {
  static const _tab = [FontFeature.tabularFigures()];

  static const largeTitle = TextStyle(
      fontSize: 34, height: 1.12, fontWeight: FontWeight.w700, letterSpacing: -1.0, color: Palette.mint);
  static const title = TextStyle(
      fontSize: 22, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: Palette.mint);
  static const headline =
      TextStyle(fontSize: 17, height: 1.25, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: Palette.mint);
  static const body = TextStyle(fontSize: 15, height: 1.4, fontWeight: FontWeight.w400, color: Color(0xD9DAF1DE));
  static const callout = TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w500, color: Palette.mint);
  static const caption = TextStyle(fontSize: 13, height: 1.3, fontWeight: FontWeight.w500, color: Palette.sage);
  static const overline =
      TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: 1.6, color: Palette.sage);
  static const timer = TextStyle(
      fontSize: 52, height: 1.0, fontWeight: FontWeight.w300, letterSpacing: -1.5, fontFeatures: _tab, color: Palette.mint);
  static const number =
      TextStyle(fontSize: 22, height: 1.1, fontWeight: FontWeight.w600, fontFeatures: _tab, color: Palette.mint);
  static const tabular = _tab;
}

ThemeData buildTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  const scheme = ColorScheme.dark(
    primary: Palette.sage,
    onPrimary: Palette.ink,
    secondary: Palette.mint,
    onSecondary: Palette.ink,
    surface: Palette.deep,
    onSurface: Palette.mint,
    error: Palette.mint,
    onError: Palette.ink,
  );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Colors.transparent,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    textTheme: base.textTheme.apply(bodyColor: Palette.mint, displayColor: Palette.mint),
    iconTheme: const IconThemeData(color: Palette.mint),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: Palette.mint,
      selectionColor: Palette.sage.withValues(alpha: 0.4),
      selectionHandleColor: Palette.sage,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: Palette.sage,
      inactiveTrackColor: Palette.mint.withValues(alpha: 0.12),
      thumbColor: Palette.mint,
      overlayColor: Palette.sage.withValues(alpha: 0.15),
      trackHeight: 6,
    ),
    cupertinoOverrideTheme: const CupertinoThemeData(
      brightness: Brightness.dark,
      primaryColor: Palette.sage,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: CupertinoPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    }),
  );
}
