import 'dart:math';
import 'dart:ui' as ui;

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

/// Loads the refraction shader once at startup. Without it (no Impeller, e.g.
/// older Android devices or tests) glass is simply clear, without bending.
abstract final class LiquidGlassShader {
  static ui.FragmentProgram? _program;

  static bool get ready => _program != null;

  static Future<void> load() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
    } catch (e) {
      debugPrint('CallSlot: glass shader unavailable ($e)');
    }
  }
}

/// iOS-style clear "liquid glass": what's behind shows through sharp and
/// unblurred, bending like thick glass toward the rim, under a crisp specular
/// edge that catches the light at the top-left.
///
/// The bending is a fragment shader run on the real backdrop (Impeller). Glass
/// resting on the page shares one backdrop capture per [BackdropGroup];
/// [floating] glass (a dock over a scrolling list) takes its own, so it bends
/// the content passing under it.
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

  /// Zero turns the see-through backdrop off (the glass only tints). Other
  /// values only matter where refraction isn't available and [floating] glass
  /// falls back to a blur of this sigma.
  final double blur;
  final EdgeInsetsGeometry? padding;

  /// Multiplier for the glass tint strength.
  final double tint;
  final bool elevated;

  /// Adds a brighter, glowing rim (used for "it's you" highlights).
  final bool highlight;

  /// Sits over other content, not just the page background.
  final bool floating;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    final inner = padding == null ? child : Padding(padding: padding!, child: child);
    // Clear glass: barely tinted. Floating glass a touch more, for legibility
    // over busy content.
    final t = tint * (floating ? 1.6 : 1);
    Widget content = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          // Light mode: glass is whiter than the page, not darker.
          colors: Palette.isLight
              ? [
                  Colors.white.withValues(alpha: (highlight ? 0.62 : 0.46) * t),
                  Colors.white.withValues(alpha: 0.26 * t),
                  Palette.pine.withValues(alpha: 0.16 * t),
                ]
              : [
                  Palette.mint.withValues(alpha: (highlight ? 0.12 : 0.055) * t),
                  Palette.mint.withValues(alpha: 0.012 * t),
                  Palette.pine.withValues(alpha: 0.07 * t),
                ],
          stops: const [0, 0.5, 1],
        ),
      ),
      child: inner == null ? null : NoGlassBlur(child: inner),
    );
    content = CustomPaint(
      foregroundPainter: GlassRimPainter(radius: radius, strength: highlight ? 1.5 : 1),
      child: content,
    );

    Widget surface = content;
    if (blur > 0 && !NoGlassBlur.of(context)) {
      final Widget? backdrop;
      if (LiquidGlassShader.ready) {
        backdrop = _Refraction(
          radius: radius,
          dpr: MediaQuery.devicePixelRatioOf(context),
          groupKey: floating ? null : BackdropGroup.of(context)?.backdropKey,
        );
        if (floating) {
          // Over text and cards, fully clear glass is unreadable (iOS frosts
          // its bars too): a light blur first, then the bend reads that.
          surface = BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: blur * 0.3, sigmaY: blur * 0.3),
            child: Stack(fit: StackFit.passthrough, children: [Positioned.fill(child: backdrop), content]),
          );
          return _frame(surface, br);
        }
      } else if (floating) {
        backdrop = null;
        surface = BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: blur * 0.5, sigmaY: blur * 0.5), child: content);
      } else {
        backdrop = const _SeeThrough(frost: 0);
      }
      if (backdrop != null) {
        surface = Stack(
          fit: StackFit.passthrough,
          children: [Positioned.fill(child: backdrop), content],
        );
      }
    }
    return _frame(surface, br);
  }

  /// Clips the pane to its shape and adds its shadow and size.
  Widget _frame(Widget surface, BorderRadius br) {
    Widget glass = ClipRRect(borderRadius: br, child: surface);
    if (elevated || highlight) {
      glass = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: br,
          boxShadow: [
            if (elevated)
              BoxShadow(
                color: Colors.black.withValues(alpha: Palette.isLight ? 0.08 : 0.22),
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

/// A crisp glass edge: a thin specular line, bright where the light hits
/// (top-left) with a softer catch-light opposite, a hairline reflection just
/// inside it, and a faint shade along the bottom that gives the pane depth.
class GlassRimPainter extends CustomPainter {
  const GlassRimPainter({required this.radius, this.strength = 1});
  final double radius;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final r = Radius.circular(radius.clamp(0, size.shortestSide / 2));
    final rrect = RRect.fromRectAndRadius(rect.deflate(0.5), r);
    double a(double v) => (v * strength).clamp(0.0, 1.0);
    // On light glass the dark (foreground) part of the rim reads as an
    // outline, so it is kept fainter.
    final edge = Palette.isLight ? 0.45 : 1.0;

    canvas.save();
    canvas.clipRRect(rrect);
    // The faintest reflection across the top: glass, not milk.
    final top = Rect.fromLTWH(0, 0, size.width, size.height * 0.45);
    canvas.drawRect(
      top,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: a(0.05)), Colors.white.withValues(alpha: 0)],
        ).createShader(top),
    );
    // Depth: light passing through the thick bottom edge dims a little.
    if (size.height > 24) {
      canvas.drawRRect(
        rrect.deflate(1.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black.withValues(alpha: 0), Colors.black.withValues(alpha: Palette.isLight ? 0.05 : 0.16)],
            stops: const [0.6, 1],
          ).createShader(rect),
      );
    }
    // Hairline reflection just inside the top-left edge.
    canvas.drawRRect(
      rrect.deflate(1.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.white.withValues(alpha: a(0.28)), Colors.white.withValues(alpha: 0)],
          stops: const [0, 0.32],
        ).createShader(rect),
    );
    canvas.restore();

    // The specular edge itself.
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: a(0.85)),
            Palette.mint.withValues(alpha: a(0.22) * edge),
            Palette.mint.withValues(alpha: 0.06 * edge),
            Palette.mint.withValues(alpha: 0.06 * edge),
            Palette.mint.withValues(alpha: a(0.42) * edge),
          ],
          stops: const [0, 0.2, 0.45, 0.78, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant GlassRimPainter old) => old.radius != radius || old.strength != strength;
}

// -----------------------------------------------------------------------------
// Refraction

/// Bends the backdrop behind this box with [LiquidGlassShader].
///
/// The shader works in screen pixels, so this paints in its own layer and
/// refreshes where it is while scrolled (at the scroll's rate) and on the
/// ambient clock (to follow entrance animations).
class _Refraction extends LeafRenderObjectWidget {
  const _Refraction({required this.radius, required this.dpr, this.groupKey});
  final double radius;
  final double dpr;
  final BackdropKey? groupKey;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRefraction(
        radius: radius,
        dpr: dpr,
        groupKey: groupKey,
        scrolls: _scrollPositions(context),
      );

  @override
  void updateRenderObject(BuildContext context, _RenderRefraction renderObject) {
    renderObject
      ..radius = radius
      ..dpr = dpr
      ..groupKey = groupKey
      ..scrolls = _scrollPositions(context);
  }
}

class _RenderRefraction extends RenderBox {
  _RenderRefraction({
    required double radius,
    required double dpr,
    required BackdropKey? groupKey,
    required List<ScrollPosition> scrolls,
  })  : _radius = radius,
        _dpr = dpr,
        _groupKey = groupKey,
        _scrolls = scrolls;

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  double _dpr;
  set dpr(double v) {
    if (v == _dpr) return;
    _dpr = v;
    markNeedsPaint();
  }

  BackdropKey? _groupKey;
  set groupKey(BackdropKey? v) {
    if (v == _groupKey) return;
    _groupKey = v;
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

  @override
  void dispose() {
    _filter.layer = null;
    super.dispose();
  }

  /// This box's own layer belongs to the framework (it's a repaint boundary);
  /// the filter goes in a layer of its own inside it.
  final LayerHandle<BackdropFilterLayer> _filter = LayerHandle<BackdropFilterLayer>();

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  /// Inside something fading (an entrance, a page transition) the glass is
  /// drawn offscreen, where the shader's screen coordinates don't line up and
  /// it would bend the wrong part of the screen. Clear glass then just shows
  /// what's behind it until the fade is done.
  bool get _fading {
    for (var node = parent; node != null; node = node.parent) {
      if (node is RenderOpacity && node.opacity < 1) return true;
      if (node is RenderAnimatedOpacity && node.opacity.value < 1) return true;
    }
    return false;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final program = LiquidGlassShader._program;
    if (program == null || size.isEmpty || _fading) return;
    final global = MatrixUtils.transformRect(getTransformTo(null), offset & size);
    if (global.isEmpty || !global.isFinite) return;
    final scale = global.width / size.width;
    final d = _dpr;
    final radius = _radius.clamp(0.0, size.shortestSide / 2) * scale;
    // How far in from the edge the pane curves, and how hard light bends there.
    final bevel = min(min(radius * 0.95 + 6, size.shortestSide * 0.42 * scale), 28.0 * scale);
    final shader = program.fragmentShader()
      ..setFloat(2, global.left * d)
      ..setFloat(3, global.top * d)
      ..setFloat(4, global.width * d)
      ..setFloat(5, global.height * d)
      ..setFloat(6, radius * d)
      ..setFloat(7, bevel * d)
      ..setFloat(8, bevel * 0.5 * d)
      ..setFloat(9, 0.05);
    final layer = _filter.layer ??= BackdropFilterLayer();
    layer
      ..filter = ui.ImageFilter.shader(shader)
      ..backdropKey = _groupKey;
    context.pushLayer(layer, (_, _) {}, offset);
  }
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
