import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'glass.dart';
import 'liquid_background.dart';

/// The page underneath recedes: it blurs, shrinks slightly and fades.
/// Widget structure stays identical at rest so the page is never remounted.
Widget _recede(Animation<double> secondary, Widget child) => AnimatedBuilder(
      animation: secondary,
      child: child,
      builder: (context, child) {
        final o = Curves.easeOutCubic.transform(secondary.value);
        return Opacity(
          opacity: (1 - o).clamp(0.0, 1.0),
          child: ImageFiltered(
            enabled: o > 0.01,
            imageFilter: ImageFilter.blur(sigmaX: 10 * o, sigmaY: 10 * o),
            child: Transform.scale(scale: 1 - 0.05 * o, child: child),
          ),
        );
      },
    );

/// visionOS-style push: the new page sharpens into focus from a blur while
/// scaling up; the old one blurs and falls back.
class LiquidPageRoute<R> extends PageRouteBuilder<R> {
  LiquidPageRoute({required WidgetBuilder builder, super.settings})
      : super(
          transitionDuration: const Duration(milliseconds: 650),
          reverseTransitionDuration: const Duration(milliseconds: 460),
          pageBuilder: (context, _, _) => builder(context),
          transitionsBuilder: (context, animation, secondary, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            final incoming = AnimatedBuilder(
              animation: curved,
              child: child,
              builder: (context, child) {
                final v = curved.value;
                final blur = (1 - v) * 18;
                return Opacity(
                  opacity: v.clamp(0.0, 1.0),
                  child: ImageFiltered(
                    enabled: blur > 0.2,
                    imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                    child: Transform.scale(scale: 0.94 + 0.06 * v, child: child),
                  ),
                );
              },
            );
            return _recede(secondary, incoming);
          },
        );
}

/// A drop of glass lands where you tapped and spreads into the next page.
class DropRevealRoute<R> extends PageRouteBuilder<R> {
  DropRevealRoute({required WidgetBuilder builder, required Offset origin, super.settings})
      : super(
          transitionDuration: const Duration(milliseconds: 780),
          reverseTransitionDuration: const Duration(milliseconds: 520),
          pageBuilder: (context, _, _) => builder(context),
          transitionsBuilder: (context, animation, secondary, child) {
            final size = MediaQuery.sizeOf(context);
            final corners = [
              Offset.zero,
              Offset(size.width, 0),
              Offset(0, size.height),
              Offset(size.width, size.height),
            ];
            final maxR = corners.map((c) => (c - origin).distance).reduce(max) + 8;
            final reveal = AnimatedBuilder(
              animation: animation,
              child: child,
              builder: (context, child) {
                final raw = animation.value;
                final done = raw >= 1;
                final t = Curves.easeInOutCubic.transform(raw);
                final r = lerpDouble(0, maxR, t)!;
                final contentT = Curves.easeOut.transform(((raw - 0.15) / 0.85).clamp(0.0, 1.0));
                return Stack(
                  children: [
                    ClipPath(
                      clipper: _CircleClipper(origin, r),
                      clipBehavior: done ? Clip.none : Clip.antiAlias,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (done) const SizedBox.shrink() else const LiquidBackdrop(),
                          Opacity(
                            opacity: contentT,
                            child: Transform.scale(scale: 1.06 - 0.06 * contentT, child: child),
                          ),
                        ],
                      ),
                    ),
                    // Glowing meniscus at the edge of the drop.
                    IgnorePointer(
                      child: CustomPaint(
                        size: size,
                        painter: _MeniscusPainter(origin, r, (1 - t).clamp(0.0, 1.0)),
                      ),
                    ),
                  ],
                );
              },
            );
            return _recede(secondary, reveal);
          },
        );
}

class _CircleClipper extends CustomClipper<Path> {
  _CircleClipper(this.center, this.radius);
  final Offset center;
  final double radius;

  @override
  Path getClip(Size size) => Path()..addOval(Rect.fromCircle(center: center, radius: radius));

  @override
  bool shouldReclip(covariant _CircleClipper old) => old.radius != radius || old.center != center;
}

class _MeniscusPainter extends CustomPainter {
  _MeniscusPainter(this.center, this.radius, this.strength);
  final Offset center;
  final double radius, strength;

  @override
  void paint(Canvas canvas, Size size) {
    if (radius <= 0 || strength <= 0) return;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = Palette.mint.withValues(alpha: 0.25 * strength)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Palette.mint.withValues(alpha: 0.7 * strength),
    );
  }

  @override
  bool shouldRepaint(covariant _MeniscusPainter old) => old.radius != radius || old.strength != strength;
}

// -----------------------------------------------------------------------------
// Glass sheets

Future<R?> showGlassSheet<R>(BuildContext context, {required WidgetBuilder builder}) =>
    Navigator.of(context).push<R>(_GlassSheetRoute<R>(builder: builder));

class _GlassSheetRoute<R> extends PopupRoute<R> {
  _GlassSheetRoute({required this.builder});
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => 'Dismiss';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 560);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 360);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      _SheetFrame(child: Builder(builder: builder));

  @override
  Widget buildTransitions(
      BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final slide = CurvedAnimation(
      parent: animation,
      curve: const Cubic(0.18, 0.95, 0.3, 1.04),
      reverseCurve: Curves.easeInCubic,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: AnimatedBuilder(
              animation: animation,
              builder: (context, _) {
                final v = animation.value;
                // The one real blur while a sheet is open: the sheet itself is
                // translucent glass over this frosted page.
                return BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20 * v, sigmaY: 20 * v),
                  child: ColoredBox(color: Palette.ink.withValues(alpha: 0.42 * v)),
                );
              },
            ),
          ),
        ),
        AnimatedBuilder(
          animation: slide,
          child: child,
          builder: (context, child) => FractionalTranslation(
            translation: Offset(0, 1.05 * (1 - slide.value)),
            child: Opacity(opacity: animation.value.clamp(0.0, 1.0), child: child),
          ),
        ),
      ],
    );
  }
}

/// Positions the sheet, handles keyboard insets and drag-to-dismiss.
class _SheetFrame extends StatefulWidget {
  const _SheetFrame({required this.child});
  final Widget child;

  @override
  State<_SheetFrame> createState() => _SheetFrameState();
}

class _SheetFrameState extends State<_SheetFrame> with SingleTickerProviderStateMixin {
  double _drag = 0;
  double _from = 0;
  late final AnimationController _settle;

  @override
  void initState() {
    super.initState();
    // Created eagerly: a lazy controller would first be built inside dispose().
    _settle = AnimationController(vsync: this, duration: const Duration(milliseconds: 380))
      ..addListener(() => setState(() => _drag = _from * (1 - Curves.easeOutBack.transform(_settle.value))));
  }

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final bottom = mq.viewInsets.bottom > 0 ? mq.viewInsets.bottom + 10 : mq.padding.bottom + (wide ? 24 : 10);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(10, mq.padding.top + 20, 10, bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 560 : double.infinity),
          child: GestureDetector(
            onVerticalDragUpdate: (d) => setState(() => _drag = max(0, _drag + d.delta.dy)),
            onVerticalDragEnd: (d) {
              if (_drag > 110 || d.primaryVelocity! > 800) {
                Navigator.of(context).maybePop();
              } else {
                _from = _drag;
                _settle.forward(from: 0);
              }
            },
            child: Transform.translate(
              offset: Offset(0, _drag),
              child: Material(
                type: MaterialType.transparency,
                child: _SheetSurface(child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(38);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 40, offset: const Offset(0, 20))],
      ),
      // No backdrop blur of its own: the route's barrier already frosts and
      // dims the page, so this translucent fill shows it through for free. A
      // second blur would cost a full backdrop pass per frame. Glass inside
      // only tints, too.
      child: ClipRRect(
        borderRadius: br,
        child: NoGlassBlur(
          child: CustomPaint(
            foregroundPainter: const GlassRimPainter(radius: 38),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: br,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Palette.forest.withValues(alpha: 0.62),
                    Palette.deep.withValues(alpha: 0.70),
                    Palette.ink.withValues(alpha: 0.80),
                  ],
                ),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 5,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: Palette.mint.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    child,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
