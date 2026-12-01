import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The six-step green ramp for dark mode, darkest first.
abstract final class DarkPalette {
  static const ink = Color(0xFF051F20);
  static const deep = Color(0xFF0B2B26);
  static const forest = Color(0xFF163832);
  static const pine = Color(0xFF235347);
  static const sage = Color(0xFF8EB69B);
  static const mint = Color(0xFFDAF1DE);
  static const spent = Color(0xFFE8B86B);
}

/// The same ramp turned around for light mode: [ink] is the paper and [mint]
/// the text, so every "mint on ink" pairing keeps its contrast.
abstract final class LightPalette {
  static const ink = Color(0xFFF3F9F4);
  static const deep = Color(0xFFE3F0E6);
  static const forest = Color(0xFFCBE3D2);
  static const pine = Color(0xFFA9CDB4);
  static const sage = Color(0xFF3D7356);
  static const mint = Color(0xFF0D2E27);
  static const spent = Color(0xFFCF8A2A);
}

/// Light or dark: follow the phone (the default), or always one of them.
enum Appearance {
  system('System'),
  light('Light'),
  dark('Dark');

  const Appearance(this.label);
  final String label;

  Brightness resolve(Brightness platform) => switch (this) {
        Appearance.system => platform,
        Appearance.light => Brightness.light,
        Appearance.dark => Brightness.dark,
      };
}

/// The palette everything is built from. It follows the chosen [Appearance]:
/// the app sets [brightness] and rebuilds when it changes.
///
/// Names are roles, not hues: [ink] is the background end of the ramp and
/// [mint] the foreground end, in either mode.
abstract final class Palette {
  static bool _light = false;

  static bool get isLight => _light;
  static Brightness get brightness => _light ? Brightness.light : Brightness.dark;
  static set brightness(Brightness b) => _light = b == Brightness.light;

  static Color get ink => _light ? LightPalette.ink : DarkPalette.ink;
  static Color get deep => _light ? LightPalette.deep : DarkPalette.deep;
  static Color get forest => _light ? LightPalette.forest : DarkPalette.forest;
  static Color get pine => _light ? LightPalette.pine : DarkPalette.pine;
  static Color get sage => _light ? LightPalette.sage : DarkPalette.sage;
  static Color get mint => _light ? LightPalette.mint : DarkPalette.mint;

  /// Time already gone by (the availability bar, meeting length bars). Warm,
  /// so it stands apart from the greens of booked and open time.
  static Color get spent => _light ? LightPalette.spent : DarkPalette.spent;

  /// Drop shadows: always dark, lighter on light backgrounds.
  static Color shadow(double alpha) =>
      _light ? const Color(0xFF0D2E27).withValues(alpha: alpha * 0.35) : DarkPalette.ink.withValues(alpha: alpha);

  /// Dims the page behind sheets and overlays.
  static Color scrim(double alpha) =>
      _light ? const Color(0xFF0D2E27).withValues(alpha: alpha * 0.45) : DarkPalette.ink.withValues(alpha: alpha);

  /// (background, initials) pairs for people's monograms.
  static List<(Color, Color)> get monograms => [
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

  static TextStyle get largeTitle => TextStyle(
      fontSize: 34, height: 1.12, fontWeight: FontWeight.w700, letterSpacing: -1.0, color: Palette.mint);
  static TextStyle get title => TextStyle(
      fontSize: 22, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: Palette.mint);
  static TextStyle get headline =>
      TextStyle(fontSize: 17, height: 1.25, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: Palette.mint);
  static TextStyle get body =>
      TextStyle(fontSize: 15, height: 1.4, fontWeight: FontWeight.w400, color: Palette.mint.withValues(alpha: 0.85));
  static TextStyle get callout => TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w500, color: Palette.mint);
  static TextStyle get caption => TextStyle(fontSize: 13, height: 1.3, fontWeight: FontWeight.w500, color: Palette.sage);
  static TextStyle get overline =>
      TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: 1.6, color: Palette.sage);
  static TextStyle get timer => TextStyle(
      fontSize: 52, height: 1.0, fontWeight: FontWeight.w300, letterSpacing: -1.5, fontFeatures: _tab, color: Palette.mint);
  static TextStyle get number =>
      TextStyle(fontSize: 22, height: 1.1, fontWeight: FontWeight.w600, fontFeatures: _tab, color: Palette.mint);
  static const tabular = _tab;
}

ThemeData buildTheme() {
  final light = Palette.isLight;
  final base = ThemeData(brightness: Palette.brightness, useMaterial3: true);
  final scheme = (light ? const ColorScheme.light() : const ColorScheme.dark()).copyWith(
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
    iconTheme: IconThemeData(color: Palette.mint),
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
    cupertinoOverrideTheme: CupertinoThemeData(
      brightness: Palette.brightness,
      primaryColor: Palette.sage,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: CupertinoPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    }),
  );
}

/// Status and navigation bar icons that read against the current background.
SystemUiOverlayStyle systemBarsStyle() {
  final light = Palette.isLight;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: light ? Brightness.dark : Brightness.light,
    statusBarBrightness: light ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: light ? Brightness.dark : Brightness.light,
  );
}

/// Rebuilds and repaints everything under [context] after [Palette] changes.
///
/// Colours are read from [Palette] while building and painting, so widgets
/// that are `const` or painters that see no other change would otherwise keep
/// the old ones. This keeps every route, scroll position and open sheet.
void refreshForPalette(BuildContext context) {
  void visit(Element e) {
    e.markNeedsBuild();
    if (e is RenderObjectElement) e.renderObject.markNeedsPaint();
    e.visitChildren(visit);
  }

  (context as Element).visitChildren(visit);
}
