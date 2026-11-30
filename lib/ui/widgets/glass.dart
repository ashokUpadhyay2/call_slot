import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../theme/app_theme.dart';
import 'liquid_background.dart';

/// Turns off the backdrop of every [Glass] below it.
///
/// Use it on surfaces that are already frosted or nearly opaque (sheets,
/// overlays): glass there only tints what's underneath. Every [Glass] applies
/// this to its own child, so nested glass never shows the backdrop twice.
class NoGlassBlur extends InheritedWidget {
  const NoGlassBlur({super.key, required super.child});

  static bool of(BuildContext context) => context.getInheritedWidgetOfExactType<NoGlassBlur>() != null;

  @override
  bool updateShouldNotify(NoGlassBlur oldWidget) => false;
}

/// Frosted "liquid glass" surface: what's behind it seen through frosted glass,
/// a faint mint tint, a rim catching light at the top-left, a soft glow just
/// inside the edge and a specular sheen.
///
/// Glass resting on the app background doesn't use a BackdropFilter. It paints
/// the background itself, softened and lined up with the screen: that looks the
/// same as blurring it, but costs a few gradient fills, while a backdrop blur
/// stalls the GPU (a render-pass break) and re-blurs every frame the background
/// moves. Only [floating] glass, over content that moves under it (a dock above
/// a scrolling list), does a real blur.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    this.child,
    this.radius = 28,
    this.blur = 24,
    this.padding,
    this.tint = 1.0,
    this.elevated = true,
    this.highlight = false,
    this.floating = false,
    this.width,
    this.height,
  });

  final Widget? child;
  final double radius;

  /// Frost strength (blur sigma).
  final double blur;
  final EdgeInsetsGeometry? padding;

  /// Multiplier for the glass tint strength.
  final double tint;
  final bool elevated;

  /// Adds a brighter, glowing rim (used for "it's you" highlights).
  final bool highlight;

  /// Sits over other content, not just the background: blur it for real.
  /// Inside a [BackdropGroup] the blur shares one backdrop capture with the
  /// group's other floating glass.
  final bool floating;
  final double? width;
  final double? height;

  /// iOS-style vibrancy for real blurs: colours behind come through richer.
  static final ColorFilter _vibrancy = ColorFilter.matrix(_saturation(1.35));

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    final inner = padding == null ? child : Padding(padding: padding!, child: child);
    final t = tint * (floating ? 0.85 : 1);
    Widget content = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Palette.mint.withValues(alpha: (highlight ? 0.17 : 0.10) * t),
            Palette.mint.withValues(alpha: 0.03 * t),
            Palette.pine.withValues(alpha: 0.13 * t),
          ],
          stops: const [0, 0.5, 1],
        ),
      ),
      child: inner == null ? null : NoGlassBlur(child: inner),
    );
    content = CustomPaint(
      foregroundPainter: GlassRimPainter(radius: radius, strength: highlight ? 1.8 : 1),
      child: content,
    );

    Widget surface = content;
    if (blur > 0 && !NoGlassBlur.of(context)) {
      if (floating) {
        final filter = ImageFilter.compose(
          outer: _vibrancy,
          inner: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        );
        surface = BackdropGroup.of(context) != null
            ? BackdropFilter.grouped(filter: filter, child: content)
            : BackdropFilter(filter: filter, child: content);
      } else {
        surface = Stack(
          fit: StackFit.passthrough,
          children: [Positioned.fill(child: _SeeThrough(frost: blur)), content],
        );
      }
    }
    Widget glass = ClipRRect(borderRadius: br, child: surface);
    if (elevated || highlight) {
      glass = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: br,
          boxShadow: [
            if (elevated)
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 34,
                spreadRadius: -8,
                offset: const Offset(0, 20),
              ),
            if (highlight)
              BoxShadow(color: Palette.sage.withValues(alpha: 0.28), blurRadius: 26, spreadRadius: -4),
          ],
        ),
        child: glass,
      );
    }
    if (width != null || height != null) glass = SizedBox(width: width, height: height, child: glass);
    return glass;
  }
}

/// Colour matrix that scales saturation by [s] (1 = unchanged).
List<double> _saturation(double s) {
  const r = 0.2126, g = 0.7152, b = 0.0722;
  final i = 1 - s;
  return [
    i * r + s, i * g, i * b, 0, 0, //
    i * r, i * g + s, i * b, 0, 0,
    i * r, i * g, i * b + s, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

class GlassRimPainter extends CustomPainter {
  const GlassRimPainter({required this.radius, this.strength = 1});
  final double radius;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final r = Radius.circular(radius.clamp(0, size.shortestSide / 2));
    final rrect = RRect.fromRectAndRadius(rect.deflate(0.6), r);

    canvas.save();
    canvas.clipRRect(rrect);

    // Specular sheen on the top half.
    final top = Rect.fromLTWH(0, 0, size.width, size.height * 0.55);
    canvas.drawRect(
      top,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Palette.mint.withValues(alpha: 0.11 * strength), Palette.mint.withValues(alpha: 0)],
        ).createShader(top),
    );

    // Light bending at the edge of the glass: a soft glow just inside the rim,
    // strongest where the light comes from (top-left). Stacked bands fade it
    // out smoothly without a (per-frame) blur.
    for (final (width, alpha) in const [(18.0, 0.010), (11.0, 0.014), (6.0, 0.018), (2.5, 0.026)]) {
      if (width >= size.shortestSide) continue;
      canvas.drawRRect(
        rrect.deflate(width / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Palette.mint.withValues(alpha: (alpha * 2 * strength).clamp(0, 1)),
              Palette.mint.withValues(alpha: alpha * 0.4),
            ],
          ).createShader(rect),
      );
    }
    canvas.restore();

    // Light-catching rim.
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Palette.mint.withValues(alpha: (0.6 * strength).clamp(0, 1)),
            Palette.mint.withValues(alpha: 0.10 * strength),
            Palette.mint.withValues(alpha: 0.03),
            Palette.sage.withValues(alpha: (0.34 * strength).clamp(0, 1)),
          ],
          stops: const [0, 0.35, 0.65, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant GlassRimPainter old) => old.radius != radius || old.strength != strength;
}

// -----------------------------------------------------------------------------
// See-through backdrop

/// Paints the part of the app background that lies behind this box, as seen
/// through frosted glass. Repaints on the ambient clock and while any
/// enclosing scrollable moves, in its own layer.
class _SeeThrough extends LeafRenderObjectWidget {
  const _SeeThrough({required this.frost});
  final double frost;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSeeThrough(
        frost: frost,
        screen: MediaQuery.sizeOf(context),
        scrolls: _scrollPositions(context),
      );

  @override
  void updateRenderObject(BuildContext context, _RenderSeeThrough renderObject) {
    renderObject
      ..frost = frost
      ..screen = MediaQuery.sizeOf(context)
      ..scrolls = _scrollPositions(context);
  }
}

/// Every scroll position this widget moves with, innermost first.
List<ScrollPosition> _scrollPositions(BuildContext context) => [
      for (var s = Scrollable.maybeOf(context); s != null; s = Scrollable.maybeOf(s.context)) s.position,
    ];

class _RenderSeeThrough extends RenderBox {
  _RenderSeeThrough({required double frost, required Size screen, required List<ScrollPosition> scrolls})
      : _frost = frost,
        _screen = screen,
        _scrolls = scrolls;

  double _frost;
  set frost(double value) {
    if (value == _frost) return;
    _frost = value;
    markNeedsPaint();
  }

  Size _screen;
  set screen(Size value) {
    if (value == _screen) return;
    _screen = value;
    markNeedsPaint();
  }

  List<ScrollPosition> _scrolls;
  set scrolls(List<ScrollPosition> value) {
    if (listEquals(value, _scrolls)) return;
    if (attached) _unlisten();
    _scrolls = value;
    if (attached) _listen();
    markNeedsPaint();
  }

  void _listen() {
    AmbientClock.instance.addListener(markNeedsPaint);
    for (final s in _scrolls) {
      s.addListener(markNeedsPaint);
    }
  }

  void _unlisten() {
    AmbientClock.instance.removeListener(markNeedsPaint);
    for (final s in _scrolls) {
      s.removeListener(markNeedsPaint);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    AmbientClock.instance.attach();
    _listen();
  }

  @override
  void detach() {
    _unlisten();
    AmbientClock.instance.detach();
    super.detach();
  }

  // Own layer: the 30 fps repaint re-records only this, not the card's content.
  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final toScreen = getTransformTo(null);
    final fromScreen = Matrix4.tryInvert(toScreen);
    if (fromScreen == null) return; // scaled to nothing
    final canvas = context.canvas
      ..save()
      ..clipRect(offset & size)
      ..translate(offset.dx, offset.dy)
      ..transform(fromScreen.storage);
    paintLiquidBackdrop(
      canvas,
      _screen,
      AmbientClock.instance.backdrop,
      frost: _frost,
      visible: MatrixUtils.transformRect(toScreen, Offset.zero & size),
    );
    canvas.restore();
  }
}
