import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'glass.dart';
import 'pressable.dart';

/// How wide [label] is on one line, at the user's text size.
double _labelWidth(BuildContext context, String label, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: label, style: style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// Glossy mint pill — the main call to action. Periodically shimmers.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.height = 58,
    this.expand = true,
    this.busy = false,
    this.shimmer = true,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height;
  final bool expand;
  final bool busy;
  final bool shimmer;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => _build(context, box.maxWidth));

  Widget _build(BuildContext context, double maxWidth) {
    final enabled = onTap != null && !busy;
    final style = T.headline.copyWith(color: Palette.ink, fontWeight: FontWeight.w700);
    // On a narrow phone the padding, then the icon, give way before the
    // label is cut short; a label that still doesn't fit shrinks a little.
    final text = _labelWidth(context, label, style);
    final pad = maxWidth >= text + 2 * 26 + 30 ? 26.0 : 14.0;
    final showIcon = busy || (icon != null && maxWidth >= text + 2 * pad + 30);
    Widget content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy)
          CupertinoActivityIndicator(color: Palette.ink, radius: 10)
        else if (showIcon)
          Icon(icon, color: Palette.ink, size: 20),
        if (showIcon) const SizedBox(width: 10),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, maxLines: 1, style: style),
          ),
        ),
      ],
    );

    Widget button = Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: pad),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(height / 2),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Palette.mint, Palette.sage],
        ),
        boxShadow: enabled
            ? [
                BoxShadow(
                  color: Palette.sage.withValues(alpha: 0.38),
                  blurRadius: 28,
                  spreadRadius: -4,
                  offset: const Offset(0, 12),
                ),
              ]
            : null,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Top gloss.
          Positioned(
            left: 0,
            right: 0,
            top: 2,
            height: height * 0.45,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(height),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white.withValues(alpha: 0.38), Colors.white.withValues(alpha: 0)],
                ),
              ),
            ),
          ),
          content,
        ],
      ),
    );

    if (enabled && shimmer) button = _Shimmer(radius: height / 2, child: button);

    return Pressable(onTap: enabled ? onTap : null, child: button);
  }
}

/// Frosted pill button.
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.height = 52,
    this.expand = false,
    this.destructive = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height;
  final bool expand;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final color = destructive ? Palette.mint : Palette.mint;
    return Pressable(
      onTap: onTap,
      child: Glass(
        radius: height / 2,
        blur: 18,
        elevated: false,
        tint: destructive ? 0.6 : 1,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[Icon(icon, size: 18, color: color), const SizedBox(width: 8)],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.callout.copyWith(color: color, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Round frosted icon button.
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({super.key, required this.icon, this.onTap, this.size = 44, this.iconSize});

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double? iconSize;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        pressedScale: 0.88,
        child: Glass(
          radius: size / 2,
          blur: 18,
          elevated: false,
          width: size,
          height: size,
          child: Center(child: Icon(icon, size: iconSize ?? size * 0.45, color: Palette.mint)),
        ),
      );
}

/// Small rounded chip action, e.g. "+5 min".
class ChipButton extends StatelessWidget {
  const ChipButton(
      {super.key, required this.label, this.icon, this.onTap, this.selected = false, this.shrinkToFit = false});

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool selected;

  /// Cut the label short ("Management Discu…") rather than overflow when the
  /// chip is given less width than it needs, e.g. in a [Wrap] at large text
  /// sizes. Only for bounded widths: not in a horizontal list.
  final bool shrinkToFit;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      maxLines: shrinkToFit ? 1 : null,
      overflow: shrinkToFit ? TextOverflow.ellipsis : null,
      style: T.callout.copyWith(color: selected ? Palette.ink : Palette.mint, fontWeight: FontWeight.w600, fontSize: 13),
    );
    return Pressable(
      onTap: onTap,
      pressedScale: 0.9,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: selected ? Palette.mint : Palette.mint.withValues(alpha: 0.08),
          border: Border.all(color: Palette.mint.withValues(alpha: selected ? 0 : 0.14)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: selected ? Palette.ink : Palette.mint),
              const SizedBox(width: 6),
            ],
            if (shrinkToFit) Flexible(child: text) else text,
          ],
        ),
      ),
    );
  }
}

/// A band of light sweeping across a pill every few seconds. It sits idle
/// between sweeps: a repeating animation with a delay would keep redrawing
/// (through a ShaderMask) on every frame of the pause.
class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.radius, required this.child});
  final double radius;
  final Widget child;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  static const _pause = Duration(milliseconds: 3800);
  late final AnimationController _sweep =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) _queue();
        });
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _queue();
  }

  void _queue() {
    _timer?.cancel();
    _timer = Timer(_pause, () {
      if (mounted) _sweep.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(child: CustomPaint(painter: _ShimmerPainter(_sweep, widget.radius))),
            ),
          ),
        ],
      );
}

class _ShimmerPainter extends CustomPainter {
  _ShimmerPainter(this.sweep, this.radius) : super(repaint: sweep);
  final Animation<double> sweep;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final v = sweep.value;
    if (v <= 0 || v >= 1) return;
    final band = size.width * 0.45;
    final x = -band + (size.width + 2 * band) * v;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      Paint()
        ..shader = LinearGradient(
          begin: const Alignment(-1, -0.35),
          end: const Alignment(1, 0.35),
          colors: [
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: 0.55),
            Colors.white.withValues(alpha: 0),
          ],
          tileMode: TileMode.decal,
        ).createShader(Rect.fromLTWH(x - band / 2, 0, band, size.height)),
    );
  }

  @override
  bool shouldRepaint(covariant _ShimmerPainter old) => old.radius != radius;
}
