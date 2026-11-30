import 'dart:math';

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// A glass sphere holding liquid that drains as the session's time runs out,
/// circled by a glowing progress ring. Idle mode gently sloshes at half full.
class LiquidOrb extends StatefulWidget {
  const LiquidOrb({
    super.key,
    required this.progress,
    this.size = 240,
    this.overtime = false,
    this.idle = false,
    this.child,
  });

  /// Elapsed fraction of the planned time: 0 = just started, 1 = time's up.
  final double progress;
  final double size;
  final bool overtime;
  final bool idle;
  final Widget? child;

  @override
  State<LiquidOrb> createState() => _LiquidOrbState();
}

class _LiquidOrbState extends State<LiquidOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _wave =
      AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(end: widget.progress.clamp(0.0, 1.0)),
            duration: const Duration(milliseconds: 1200),
            curve: Curves.easeOutCubic,
            // Own layer: the 60 fps slosh re-records just the orb, not the card.
            builder: (context, p, _) => RepaintBoundary(
              child: AnimatedBuilder(
                animation: _wave,
                builder: (context, _) => CustomPaint(
                  size: Size.square(widget.size),
                  painter: _OrbPainter(
                    progress: p,
                    phase: _wave.value,
                    overtime: widget.overtime,
                    idle: widget.idle,
                  ),
                ),
              ),
            ),
          ),
          if (widget.child != null) widget.child!,
        ],
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({required this.progress, required this.phase, required this.overtime, required this.idle});

  final double progress, phase;
  final bool overtime, idle;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outer = size.width / 2;
    final ringW = max(6.0, outer * 0.065);
    final ringR = outer - ringW;
    final tau = 2 * pi;
    final pulse = (sin(phase * tau * 2) + 1) / 2;

    // Overtime aura.
    if (overtime) {
      canvas.drawCircle(
        c,
        ringR,
        Paint()
          ..color = Palette.mint.withValues(alpha: 0.10 + 0.18 * pulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = ringW * 2.4
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, ringW * 1.6),
      );
    }

    // Track.
    canvas.drawCircle(
      c,
      ringR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringW
        ..color = Palette.mint.withValues(alpha: 0.07),
    );

    // Progress arc.
    if (!idle) {
      final sweep = tau * (overtime ? 1.0 : progress.clamp(0.0, 1.0));
      if (sweep > 0.002) {
        final rect = Rect.fromCircle(center: c, radius: ringR);
        canvas.drawArc(
          rect,
          -pi / 2,
          sweep,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = ringW
            ..strokeCap = StrokeCap.round
            ..shader = const SweepGradient(
              colors: [Palette.pine, Palette.sage, Palette.mint, Palette.pine],
              stops: [0, 0.45, 0.9, 1],
              transform: GradientRotation(-pi / 2),
            ).createShader(rect),
        );
        final angle = -pi / 2 + sweep;
        final head = c + Offset(cos(angle), sin(angle)) * ringR;
        canvas.drawCircle(
          head,
          ringW * 1.1,
          Paint()
            ..color = Palette.mint.withValues(alpha: 0.55)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, ringW),
        );
        canvas.drawCircle(head, ringW * 0.42, Paint()..color = Palette.mint);
      }
    }

    // Inner glass sphere.
    final innerR = ringR - ringW * 1.5;
    final inner = Rect.fromCircle(center: c, radius: innerR);
    canvas.drawCircle(
      c,
      innerR,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.4),
          colors: [Palette.mint.withValues(alpha: 0.10), Palette.ink.withValues(alpha: 0.35)],
        ).createShader(inner),
    );

    canvas.save();
    canvas.clipPath(Path()..addOval(inner));

    final level = idle
        ? 0.46 + 0.03 * sin(phase * tau)
        : overtime
            ? 0.05 + 0.02 * pulse
            : 0.07 + 0.78 * (1 - progress).clamp(0.0, 1.0); // waves stay visible even when full
    final baseY = inner.bottom - inner.height * level;
    final amp = innerR * (idle ? 0.06 : 0.045);

    _wave(canvas, inner, baseY, amp, phase * tau + pi, 2,
        Paint()..color = Palette.pine.withValues(alpha: 0.6));
    _wave(
      canvas,
      inner,
      baseY + amp * 0.4,
      amp,
      phase * tau,
      1,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Palette.sage.withValues(alpha: 0.9), Palette.pine.withValues(alpha: 0.95)],
        ).createShader(Rect.fromLTRB(inner.left, baseY - amp, inner.right, inner.bottom)),
    );

    // Bubbles rising through the liquid.
    final rnd = Random(3);
    for (var i = 0; i < 9; i++) {
      final x = inner.left + inner.width * (0.18 + 0.64 * rnd.nextDouble());
      final cycles = 1 + rnd.nextInt(3);
      final off = rnd.nextDouble();
      final r = 1.5 + rnd.nextDouble() * innerR * 0.03;
      final p = (phase * cycles + off) % 1.0;
      final y = inner.bottom - p * (inner.bottom - baseY);
      if (y > baseY + r * 2) {
        canvas.drawCircle(
          Offset(x + sin(p * tau * 2 + i) * 3, y),
          r,
          Paint()..color = Palette.mint.withValues(alpha: 0.35 * (1 - p)),
        );
      }
    }
    canvas.restore();

    // Specular highlight + rim.
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: innerR * 0.84),
      pi * 1.1,
      pi * 0.38,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = innerR * 0.05
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.22),
    );
    canvas.drawCircle(
      c,
      innerR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Palette.mint.withValues(alpha: 0.55),
            Palette.mint.withValues(alpha: 0.05),
            Palette.sage.withValues(alpha: 0.35),
          ],
        ).createShader(inner),
    );
  }

  void _wave(Canvas canvas, Rect r, double baseY, double amp, double phase, int freq, Paint paint) {
    final path = Path()..moveTo(r.left, r.bottom);
    for (double x = r.left; x <= r.right + 3; x += 3) {
      final y = baseY + amp * sin((x - r.left) / r.width * 2 * pi * freq + phase);
      path.lineTo(x, y);
    }
    path
      ..lineTo(r.right, r.bottom)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _OrbPainter old) =>
      old.progress != progress || old.phase != phase || old.overtime != overtime || old.idle != idle;
}
