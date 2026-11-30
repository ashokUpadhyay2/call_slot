import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';
import 'droplets.dart';
import 'glass.dart';

/// Press-and-hold to confirm. Liquid pours across the pill while you hold;
/// let go early and it drains back. Completing bursts into droplets.
class HoldToConfirm extends StatefulWidget {
  const HoldToConfirm({
    super.key,
    required this.label,
    required this.onConfirmed,
    this.icon = CupertinoIcons.checkmark_alt,
    this.holdDuration = const Duration(milliseconds: 1100),
    this.height = 64,
  });

  final String label;
  final VoidCallback onConfirmed;
  final IconData icon;
  final Duration holdDuration;
  final double height;

  @override
  State<HoldToConfirm> createState() => _HoldToConfirmState();
}

class _HoldToConfirmState extends State<HoldToConfirm> with TickerProviderStateMixin {
  late final AnimationController _fill = AnimationController(vsync: this, duration: widget.holdDuration)
    ..addListener(_onTick)
    ..addStatusListener(_onStatus);
  // Only runs while there's liquid to show: idle, it would rebuild the button
  // (and re-clip its label) on every frame for nothing.
  late final AnimationController _wave =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  late final AnimationController _burst =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 950));
  int _quarter = 0;
  bool _done = false;
  bool _holding = false;

  void _onTick() {
    if (_fill.value > 0 && !_wave.isAnimating) {
      _wave.repeat();
    } else if (_fill.value == 0 && _wave.isAnimating) {
      _wave.stop();
    }
    final q = (_fill.value * 4).floor();
    if (q > _quarter && _fill.status == AnimationStatus.forward) HapticFeedback.selectionClick();
    _quarter = q;
  }

  void _onStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed && !_done) {
      _done = true;
      HapticFeedback.heavyImpact();
      _burst.forward(from: 0);
      widget.onConfirmed();
      Future.delayed(const Duration(milliseconds: 1100), () {
        if (!mounted) return;
        setState(() => _done = false);
        _fill.animateBack(0, duration: const Duration(milliseconds: 400), curve: Curves.easeOutCubic);
      });
    }
  }

  void _down() {
    if (_done) return;
    _holding = true;
    HapticFeedback.lightImpact();
    _fill.forward();
  }

  void _up() {
    _holding = false;
    if (_done || _fill.value >= 1) return;
    _fill.animateBack(0, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
  }

  @override
  void dispose() {
    _fill.dispose();
    _wave.dispose();
    _burst.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.height;
    return Listener(
      onPointerDown: (_) => _down(),
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: AnimatedBuilder(
        animation: Listenable.merge([_fill, _wave, _burst]),
        builder: (context, _) {
          final p = _fill.value;
          final label = _done
              ? 'Done!'
              : p > 0.02 && _holding
                  ? 'Keep holding…'
                  : widget.label;
          final textStyle = T.headline.copyWith(fontWeight: FontWeight.w700);
          Widget labelRow(Color color) => Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(_done ? CupertinoIcons.checkmark_seal_fill : widget.icon, color: color, size: 20),
                  const SizedBox(width: 10),
                  Text(label, style: textStyle.copyWith(color: color)),
                ],
              );
          return Transform.scale(
            scale: 1 - 0.035 * sin(min(p, 1) * pi / 2) * (_holding ? 1 : 0.4),
            child: SizedBox(
              height: h,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(child: Glass(radius: h / 2, blur: 16, highlight: _holding || _done)),
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(h / 2),
                      child: CustomPaint(painter: _LiquidFillPainter(p, _wave.value)),
                    ),
                  ),
                  Positioned.fill(child: labelRow(Palette.mint)),
                  Positioned.fill(
                    child: ClipPath(
                      clipper: _LiquidClipper(p, _wave.value),
                      child: labelRow(Palette.ink),
                    ),
                  ),
                  if (_burst.isAnimating)
                    Positioned(
                      left: -40,
                      right: -40,
                      top: -60,
                      bottom: -60,
                      child: IgnorePointer(
                        child: CustomPaint(painter: DropletBurstPainter(_burst.value, count: 26, spread: 1.6)),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

Path _liquidPath(Size s, double p, double phase) {
  final path = Path();
  if (p <= 0) return path;
  final x0 = -s.width * 0.06 + s.width * 1.12 * p;
  final amp = 7.0 * (0.35 + 0.65 * sin(p.clamp(0, 1) * pi));
  path.moveTo(0, 0);
  for (double y = 0; y <= s.height + 0.1; y += 2) {
    final x = x0 + amp * sin((y / s.height) * 2 * pi + phase * 2 * pi);
    path.lineTo(x, y);
  }
  path
    ..lineTo(0, s.height)
    ..close();
  return path;
}

class _LiquidFillPainter extends CustomPainter {
  _LiquidFillPainter(this.p, this.phase);
  final double p, phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (p <= 0) return;
    final rect = Offset.zero & size;
    final path = _liquidPath(size, p, phase);
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(colors: [Palette.sage, Palette.mint]).createShader(rect),
    );
    // Glossy highlight on the liquid.
    canvas.save();
    canvas.clipPath(path);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.45),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: 0.35), Colors.white.withValues(alpha: 0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.45)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LiquidFillPainter old) => old.p != p || old.phase != phase;
}

class _LiquidClipper extends CustomClipper<Path> {
  _LiquidClipper(this.p, this.phase);
  final double p, phase;

  @override
  Path getClip(Size size) => _liquidPath(size, p, phase);

  @override
  bool shouldReclip(covariant _LiquidClipper old) => old.p != p || old.phase != phase;
}
