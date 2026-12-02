import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';

/// One app-wide clock for slow, decorative motion: the drifting background,
/// the glass that shows it through, breathing dots and ripples.
///
/// It ticks at about 30 fps, aligned to vsync. That motion is too slow and soft
/// to look any smoother at 60/120 Hz, and while nothing else moves the GPU
/// renders half as many frames (a quarter on ProMotion screens). Scrolling,
/// taps and transitions still run at the display's full rate.
class AmbientClock extends ChangeNotifier {
  AmbientClock._();
  static final AmbientClock instance = AmbientClock._();

  /// Waiting this long and then for the next vsync gives one frame in two at
  /// 60 Hz and one in four at 120 Hz: ~30 fps either way.
  static const Duration _gap = Duration(milliseconds: 26);
  static const Duration _backdropPeriod = Duration(seconds: 60);

  final Stopwatch _watch = Stopwatch();
  Timer? _timer;
  int _users = 0;
  bool _paused = false;
  int _gen = 0;

  /// Position in a loop of [period], from 0 to 1.
  double phase(Duration period) =>
      (_watch.elapsedMicroseconds % period.inMicroseconds) / period.inMicroseconds;

  /// Position in the background's 60 s loop.
  double get backdrop => phase(_backdropPeriod);

  bool get _running => _users > 0 && !_paused;

  /// Runs only while at least one user is on screen.
  void attach() {
    _users++;
    _start();
  }

  void detach() {
    _users--;
    if (!_running) _stop();
  }

  /// Freeze while the app is in the background.
  void setPaused(bool paused) {
    _paused = paused;
    paused ? _stop() : _start();
  }

  void _start() {
    if (!_running || _watch.isRunning) return;
    _watch.start();
    _schedule();
  }

  void _stop() {
    _gen++;
    _watch.stop();
    _timer?.cancel();
    _timer = null;
  }

  /// Repaints everything on the clock now (a new background image is ready).
  void _poke() {
    if (_running) notifyListeners();
  }

  void _schedule() {
    final gen = _gen;
    _timer = Timer(_gap, () {
      if (gen != _gen) return;
      SchedulerBinding.instance.scheduleFrameCallback((_) {
        if (gen != _gen) return;
        LiquidBackdropImage._tick(backdrop);
        notifyListeners();
        _schedule();
      });
    });
  }
}

/// Pause the background animation (e.g. when the app is backgrounded).
void setBackdropPaused(bool paused) => AmbientClock.instance.setPaused(paused);

/// Repaints [painter] on the [AmbientClock] while mounted, in its own layer so
/// nothing around it has to repaint. The painter should pass
/// `repaint: AmbientClock.instance` to its super constructor.
class AmbientPaint extends StatefulWidget {
  const AmbientPaint({super.key, required this.painter, this.size = Size.zero, this.child});
  final CustomPainter painter;
  final Size size;
  final Widget? child;

  @override
  State<AmbientPaint> createState() => _AmbientPaintState();
}

class _AmbientPaintState extends State<AmbientPaint> {
  @override
  void initState() {
    super.initState();
    AmbientClock.instance.attach();
  }

  @override
  void dispose() {
    AmbientClock.instance.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(painter: widget.painter, size: widget.size, child: widget.child),
      );
}

/// Slowly drifting colour orbs and rising glass droplets — gives the frosted
/// glass panels something beautiful to show through.
class LiquidBackdrop extends StatelessWidget {
  const LiquidBackdrop({super.key});

  @override
  Widget build(BuildContext context) => AmbientPaint(painter: _BackdropPainter(), size: Size.infinite);
}

class LiquidBackground extends StatelessWidget {
  const LiquidBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [const LiquidBackdrop(), child],
      );
}

class _Orb {
  const _Orb(this.color, this.alpha, this.radius, this.fx, this.fy, this.px, this.py, this.ax, this.ay);
  final Color color;
  final double alpha, radius;
  final int fx, fy;
  final double px, py, ax, ay;
}

class _Drop {
  _Drop(int seed) {
    final r = Random(seed * 7919 + 13);
    x = r.nextDouble();
    cycles = 1 + r.nextInt(3);
    size = 1.5 + r.nextDouble() * 6.5;
    phase = r.nextDouble();
    sway = 6 + r.nextDouble() * 22;
  }
  late final double x, size, phase, sway;
  late final int cycles;
}

const _darkOrbs = [
  _Orb(DarkPalette.pine, 0.70, 0.62, 1, 2, 0.0, 1.3, 0.42, 0.30),
  _Orb(DarkPalette.sage, 0.22, 0.48, 2, 1, 2.1, 0.4, 0.38, 0.36),
  _Orb(DarkPalette.forest, 0.85, 0.70, 1, 1, 4.0, 2.6, 0.30, 0.40),
  _Orb(DarkPalette.pine, 0.55, 0.40, 3, 2, 1.2, 5.1, 0.46, 0.28),
  _Orb(DarkPalette.mint, 0.07, 0.36, 2, 3, 3.3, 0.9, 0.35, 0.42),
];

// Same motion in light mode: soft greens and a white glow on pale paper.
const _lightOrbs = [
  _Orb(Color(0xFFB4DBC0), 0.70, 0.62, 1, 2, 0.0, 1.3, 0.42, 0.30),
  _Orb(Color(0xFF8EB69B), 0.26, 0.48, 2, 1, 2.1, 0.4, 0.38, 0.36),
  _Orb(Color(0xFFD2ECD8), 0.90, 0.70, 1, 1, 4.0, 2.6, 0.30, 0.40),
  _Orb(Color(0xFFA2D1B0), 0.45, 0.40, 3, 2, 1.2, 5.1, 0.46, 0.28),
  _Orb(Color(0xFFFFFFFF), 0.65, 0.36, 2, 3, 3.3, 0.9, 0.35, 0.42),
];
final _drops = List.generate(16, _Drop.new);

/// Paints the app background at loop position [v] (0–1) for a [screen]-sized
/// canvas, in screen coordinates.
///
/// With [frost] > 0 it paints what you'd see through frosted glass with that
/// blur: droplets become soft glows and colours are a touch richer, as on iOS
/// glass. [visible] (screen coordinates) skips anything outside that area.
/// Without [drops] it paints only the soft layers.
void paintLiquidBackdrop(Canvas canvas, Size screen, double v, {double frost = 0, Rect? visible, bool drops = true}) {
  final rect = Offset.zero & screen;
  final area = visible == null ? rect : rect.intersect(visible);
  if (area.isEmpty) return;
  final t = v * 2 * pi;

  canvas.drawRect(
    area,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Palette.ink, Palette.deep, Palette.ink],
        stops: [0, 0.55, 1],
      ).createShader(rect),
  );

  final s = screen.longestSide;
  final vivid = frost > 0 ? 1.18 : 1.0;
  final light = Palette.isLight;
  for (final o in light ? _lightOrbs : _darkOrbs) {
    final c = Offset(
      screen.width * (0.5 + o.ax * sin(t * o.fx + o.px)),
      screen.height * (0.5 + o.ay * cos(t * o.fy + o.py)),
    );
    final bounds = Rect.fromCircle(center: c, radius: s * o.radius);
    if (!bounds.overlaps(area)) continue;
    final a = min(1.0, o.alpha * vivid);
    canvas.drawCircle(
      c,
      bounds.width / 2,
      Paint()
        ..shader = RadialGradient(colors: [
          o.color.withValues(alpha: a),
          o.color.withValues(alpha: a * 0.35),
          o.color.withValues(alpha: 0),
        ], stops: const [0, 0.45, 1])
            .createShader(bounds),
    );
  }

  if (drops) _paintDrops(canvas, screen, v, area, frost: frost);

  // Soft vignette.
  canvas.drawRect(
    area,
    Paint()
      ..shader = RadialGradient(
        radius: 1.1,
        colors: [const Color(0x00000000), (light ? Palette.deep : Palette.ink).withValues(alpha: _vignetteAlpha)],
        stops: const [0.55, 1],
      ).createShader(rect),
  );
}

double get _vignetteAlpha => Palette.isLight ? 0.55 : 0.65;

/// How much the vignette covers [p]: none in the middle, rising from 55% of
/// the way out.
double _vignetteAt(Offset p, Size screen) {
  final r = (p - screen.center(Offset.zero)).distance / (1.1 * screen.shortestSide);
  return ((r - 0.55) / 0.45).clamp(0.0, 1.0) * _vignetteAlpha;
}

/// The rising glass droplets at loop position [v]: centre and radius on
/// [screen], and how visible each is (0–1). Drawn over the vignette
/// ([aboveVignette]), each is dimmed as the vignette would have dimmed it.
Iterable<({Offset c, double r, double fade})> liquidDrops(Size screen, double v, {bool aboveVignette = false}) sync* {
  final t = v * 2 * pi;
  for (final d in _drops) {
    final p = (v * d.cycles + d.phase) % 1.0;
    final c = Offset(
      screen.width * d.x + sin(t * 3 + d.phase * 6) * d.sway,
      screen.height * (1.08 - p * 1.16),
    );
    var fade = sin(p * pi);
    if (aboveVignette) fade *= 1 - _vignetteAt(c, screen);
    yield (c: c, r: d.size, fade: fade);
  }
}

/// How a droplet looks: its body's colour, brightest up and to the left
/// ([bright]) and faintest on the far side ([dim]), and its rim's colour
/// (drawn at 22% of the droplet's strength).
({Color glint, Color rim, double bright, double dim}) get liquidDropStyle => Palette.isLight
    ? (glint: Colors.white, rim: Palette.sage, bright: 0.75, dim: 0.15)
    : (glint: Palette.mint, rim: Palette.mint, bright: 0.38, dim: 0.04);

/// Mint glints on dark, white beads on light (see [liquidDrops]).
void _paintDrops(Canvas canvas, Size screen, double v, Rect area, {double frost = 0, bool aboveVignette = false}) {
  final style = liquidDropStyle;
  for (final (:c, :r, :fade) in liquidDrops(screen, v, aboveVignette: aboveVignette)) {
    if (frost > 0) {
      // Through frosted glass a droplet smears into a faint glow.
      final glow = Rect.fromCircle(center: c, radius: r + frost * 0.6);
      if (!glow.overlaps(area)) continue;
      final k = r / (glow.width / 2);
      canvas.drawCircle(
        c,
        glow.width / 2,
        Paint()
          ..shader = RadialGradient(colors: [
            style.glint.withValues(alpha: 0.55 * fade * k),
            style.glint.withValues(alpha: 0),
          ]).createShader(glow),
      );
      continue;
    }
    final rr = Rect.fromCircle(center: c, radius: r);
    if (!rr.overlaps(area)) continue;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.45, -0.45),
          colors: [
            style.glint.withValues(alpha: style.bright * fade),
            style.glint.withValues(alpha: style.dim * fade),
          ],
        ).createShader(rr),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..color = style.rim.withValues(alpha: 0.22 * fade),
    );
  }
}

/// The background's soft layers (gradient, five orbs, vignette) as an image
/// at half the screen's resolution, redrawn on each [AmbientClock] tick.
///
/// Drawn directly, those layers cover the whole screen seven times over,
/// every frame: most of the GPU's time on a phone. They have no detail finer
/// than a few dozen pixels, so a half-resolution image (a quarter of the
/// pixels) scaled up looks the same; any coarser and the gradients' fine
/// dithering would show as a grid. The page shows it (with full-resolution droplets on top), and
/// glass resting on the page bends it, rather than reading the screen back.
///
/// Each tick's image is fully rendered before it's used (a shader can't
/// sample an image that is still to be drawn), so what's on screen trails
/// the clock by a tick: 33 ms, invisible at this pace.
abstract final class LiquidBackdropImage {
  /// Device pixels per image pixel, each way.
  static const double _scaleDown = 2;

  static ui.Image? _image;
  static _Key? _key; // what [_image] shows
  static _Key? _wanted; // what the screen needs now
  static bool _rendering = false;

  /// The current image, or null until the first one is ready.
  static ui.Image? get image => _image;

  /// The screen (logical pixels, top-left at 0,0) the image covers.
  static Size get screen => _key?.screen ?? Size.zero;

  /// The image if it suits [screen] at this ratio and theme, asking for one
  /// at loop position [v] either way.
  static ui.Image? lookup(Size screen, double devicePixelRatio, double v) {
    if (screen.isEmpty) return null;
    final wanted = _Key(screen, devicePixelRatio, Palette.isLight, v);
    _wanted = wanted;
    _render();
    final key = _key;
    return key != null && key.sameView(wanted) ? _image : null;
  }

  static void _tick(double v) {
    final w = _wanted;
    if (w == null) return;
    _wanted = _Key(w.screen, w.dpr, Palette.isLight, v);
    _render();
  }

  static Future<void> _render() async {
    if (_rendering) return;
    final want = _wanted;
    if (want == null || want == _key) return;
    _rendering = true;
    try {
      final image = await _draw(want);
      final hadNone = _key == null || !_key!.sameView(want);
      _image?.dispose(); // frames already drawn keep their own reference
      _image = image;
      _key = want;
      // The first image (or one for a new size or theme): show it now.
      if (hadNone) AmbientClock.instance._poke();
    } finally {
      _rendering = false;
    }
    // The clock moved on while this one was drawn.
    if (_wanted != _key) unawaited(_render());
  }

  static Future<ui.Image> _draw(_Key k) {
    final w = max(1, (k.screen.width * k.dpr / _scaleDown).ceil());
    final h = max(1, (k.screen.height * k.dpr / _scaleDown).ceil());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(w / k.screen.width, h / k.screen.height);
    paintLiquidBackdrop(canvas, k.screen, k.v, drops: false);
    final picture = recorder.endRecording();
    return picture.toImage(w, h).whenComplete(picture.dispose);
  }

  /// Renders the image for [v] and waits for it.
  @visibleForTesting
  static Future<void> debugPrepare(
    Size screen,
    double devicePixelRatio,
    double v,
  ) async {
    lookup(screen, devicePixelRatio, v);
    while (_rendering || _key != _wanted) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

@immutable
class _Key {
  const _Key(this.screen, this.dpr, this.light, this.v);
  final Size screen;
  final double dpr;
  final bool light;
  final double v;

  bool sameView(_Key o) =>
      screen == o.screen && dpr == o.dpr && light == o.light;

  @override
  bool operator ==(Object o) => o is _Key && sameView(o) && v == o.v;

  @override
  int get hashCode => Object.hash(screen, dpr, light, v);
}

/// Paints what [paintLiquidBackdrop] paints, for a fraction of the GPU work
/// (see [LiquidBackdropImage]). Until the first image is ready (or after the
/// screen or theme changes) it paints the full version.
void paintLiquidBackdropFast(
  Canvas canvas,
  Size screen,
  double v, {
  required double devicePixelRatio,
}) {
  final image = LiquidBackdropImage.lookup(screen, devicePixelRatio, v);
  if (image == null) {
    paintLiquidBackdrop(canvas, screen, v);
    return;
  }
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Offset.zero & screen,
    Paint()..filterQuality = FilterQuality.low,
  );
  _paintDrops(canvas, screen, v, Offset.zero & screen, aboveVignette: true);
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter() : super(repaint: AmbientClock.instance);

  @override
  void paint(Canvas canvas, Size size) => paintLiquidBackdropFast(
        canvas,
        size,
        AmbientClock.instance.backdrop,
        devicePixelRatio: ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 3,
      );

  @override
  bool shouldRepaint(covariant _BackdropPainter oldDelegate) => false;
}
