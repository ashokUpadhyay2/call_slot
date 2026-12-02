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

/// Loads the glass shaders once at startup. Without them (e.g. in some
/// tests) glass is simply clear, without bending.
abstract final class LiquidGlassShader {
  /// Bends the page background's image, for glass resting on the page.
  static ui.FragmentProgram? _bend;

  /// The light gathering in the rim, for [Glass.floating] glass.
  static ui.FragmentProgram? _glow;

  static bool get ready => _bend != null && _glow != null;

  static Future<void> load() async {
    try {
      final programs = await Future.wait([
        ui.FragmentProgram.fromAsset('shaders/liquid_glass_paint.frag'),
        ui.FragmentProgram.fromAsset('shaders/liquid_glass_glow.frag'),
      ]);
      _bend = programs[0];
      _glow = programs[1];
    } catch (e) {
      debugPrint('CallSlot: glass shader unavailable ($e)');
    }
  }
}

/// iOS-style clear "liquid glass": what's behind shows through sharp and
/// unblurred, bending like thick glass toward the rim, under a crisp specular
/// edge that catches the light at the top-left.
///
/// Glass resting on the page has only the app background behind it, so it
/// bends the background's current image ([LiquidBackdropImage]) in its rim:
/// ordinary painting, cheap on a phone. Reading the screen back to bend it
/// (a backdrop filter) costs a phone's GPU several milliseconds a pane.
/// [floating] glass (a dock over a scrolling list) has to read it back once,
/// to frost what passes under it; bending frosted content shows nothing, so
/// it adds just the light gathering in its rim.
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

  /// Zero turns the see-through backdrop off (the glass only tints). For
  /// [floating] glass it also sets how strongly what's behind is frosted.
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
      if (floating) {
        // Over text and cards, fully clear glass is unreadable (iOS frosts
        // its bars too): a light blur, under the rim's light.
        final backdrop = _Refraction(
          radius: radius,
          floating: true,
          blur: blur * (LiquidGlassShader.ready ? 0.3 : 0.5),
        );
        surface = Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(child: backdrop),
            content,
          ],
        );
      } else if (LiquidGlassShader.ready) {
        // Beneath the pane's shadow, which falls under the pane too: it then
        // dims the bent rim just as it dims the rest of the pane.
        return _frame(
          content,
          br,
          under: _Refraction(radius: radius, floating: false),
        );
      } else {
        surface = Stack(
          fit: StackFit.passthrough,
          children: [
            const Positioned.fill(child: _SeeThrough(frost: 0)),
            content,
          ],
        );
      }
    }
    return _frame(surface, br);
  }

  /// Clips the pane to its shape and adds its shadow and size, with [under]
  /// (the bent rim) beneath it all.
  Widget _frame(Widget surface, BorderRadius br, {Widget? under}) {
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
    if (under != null) glass = Stack(fit: StackFit.passthrough, children: [Positioned.fill(child: under), glass]);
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

/// The glass behind a [Glass] pane's content: on the page, the background
/// bent in the rim; floating, a frosting blur with the rim's light on top.
///
/// The bend depends on where the pane is on screen, so this paints in its
/// own layer and refreshes while scrolled (at the scroll's rate) and on the
/// ambient clock (with the moving background and entrance animations).
class _Refraction extends LeafRenderObjectWidget {
  const _Refraction({
    required this.radius,
    required this.floating,
    this.blur = 0,
  });
  final double radius;
  final bool floating;

  /// [floating]: the frosting blur's sigma.
  final double blur;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRefraction(
    radius: radius,
    floating: floating,
    blur: blur,
    scrolls: _scrollPositions(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRefraction renderObject,
  ) {
    renderObject
      ..radius = radius
      ..floating = floating
      ..blur = blur
      ..scrolls = _scrollPositions(context);
  }
}

class _RenderRefraction extends RenderBox {
  _RenderRefraction({
    required double radius,
    required bool floating,
    required double blur,
    required List<ScrollPosition> scrolls,
  }) : _radius = radius,
       _floating = floating,
       _blur = blur,
       _scrolls = scrolls;

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  bool _floating;
  set floating(bool v) {
    if (v == _floating) return;
    _floating = v;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  double _blur;
  set blur(double v) {
    if (v == _blur) return;
    _blur = v;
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
  /// the blur goes in a layer of its own inside it.
  final LayerHandle<BackdropFilterLayer> _filter =
      LayerHandle<BackdropFilterLayer>();

  @override
  bool get isRepaintBoundary => true;

  /// Only the blur needs a layer of its own.
  @override
  bool get alwaysNeedsCompositing => _floating;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    if (_floating) {
      final layer = _filter.layer ??= BackdropFilterLayer();
      layer.filter = ui.ImageFilter.blur(sigmaX: _blur, sigmaY: _blur);
      context.pushLayer(layer, (_, _) {}, offset);
      _paintGlow(context.canvas, offset);
      return;
    }
    _paintRim(context.canvas, offset);
  }

  /// Where the pane is on screen, and how far in from its edge it curves.
  ({Rect global, double radius, double bevel})? _geometry() {
    final global = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & size,
    );
    if (global.isEmpty || !global.isFinite) return null;
    final radius = _radius.clamp(0.0, size.shortestSide / 2);
    final scale = global.width / size.width;
    return (
      global: global,
      radius: radius,
      bevel: min(
        min(radius * 0.95 + 6 / scale, size.shortestSide * 0.42),
        28.0,
      ),
    );
  }

  /// The whole pane as one rounded rectangle, which the renderer draws
  /// directly; the shaders leave the middle clear after one quick check. (A
  /// ring-shaped path would be re-triangulated every frame.)
  void _drawPane(Canvas canvas, Offset offset, double radius, Paint paint) =>
      canvas
        ..save()
        ..translate(offset.dx, offset.dy)
        ..drawRRect(
          RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
          paint,
        )
        ..restore();

  /// Glass on the page: bends the page background's current image in the
  /// bevel ring, the only part of the pane where anything bends. The middle
  /// is left clear, so the real background (droplets and all) shows there.
  void _paintRim(Canvas canvas, Offset offset) {
    final program = LiquidGlassShader._bend;
    final image = LiquidBackdropImage.image;
    final g = _geometry();
    if (program == null || image == null || g == null) return;
    final screen = LiquidBackdropImage.screen;
    final shader = program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, g.radius)
      ..setFloat(3, g.bevel)
      ..setFloat(4, g.bevel * 0.5) // how hard light bends at the very edge
      ..setFloat(5, 0.05) // colour dispersion
      ..setFloat(6, g.global.width / size.width)
      ..setFloat(7, g.global.height / size.height)
      ..setFloat(8, g.global.left)
      ..setFloat(9, g.global.top)
      ..setFloat(10, screen.width)
      ..setFloat(11, screen.height)
      ..setFloat(12, image.width.toDouble())
      ..setFloat(13, image.height.toDouble())
      ..setFloat(14, 1 / ui.PlatformDispatcher.instance.implicitView!.devicePixelRatio)
      ..setImageSampler(0, image);
    // The droplets passing behind, where the page draws them this frame.
    var i = 15;
    for (final (:c, :r, :fade) in liquidDrops(screen, AmbientClock.instance.backdrop, aboveVignette: true)) {
      shader
        ..setFloat(i++, c.dx)
        ..setFloat(i++, c.dy)
        ..setFloat(i++, r)
        ..setFloat(i++, fade);
    }
    final style = liquidDropStyle;
    for (final color in [style.glint, style.rim]) {
      shader
        ..setFloat(i++, color.r)
        ..setFloat(i++, color.g)
        ..setFloat(i++, color.b)
        ..setFloat(i++, 0);
    }
    shader
      ..setFloat(i++, style.bright)
      ..setFloat(i++, style.dim);
    _drawPane(canvas, offset, g.radius, Paint()..shader = shader);
    shader.dispose();
  }

  /// Floating glass: the light gathering in the rim, added over the frosting.
  void _paintGlow(Canvas canvas, Offset offset) {
    final program = LiquidGlassShader._glow;
    final g = _geometry();
    if (program == null || g == null) return;
    final shader = program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, g.radius)
      ..setFloat(3, g.bevel);
    _drawPane(
      canvas,
      offset,
      g.radius,
      Paint()
        ..shader = shader
        ..blendMode = BlendMode.plus,
    );
    shader.dispose();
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
