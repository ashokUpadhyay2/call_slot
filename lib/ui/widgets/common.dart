import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../theme/app_theme.dart';
import 'liquid_background.dart';

/// Rebuilds every [interval] — for countdowns and ETAs.
class TickBuilder extends StatefulWidget {
  const TickBuilder({super.key, required this.builder, this.interval = const Duration(seconds: 1)});
  final WidgetBuilder builder;
  final Duration interval;

  @override
  State<TickBuilder> createState() => _TickBuilderState();
}

class _TickBuilderState extends State<TickBuilder> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(widget.interval, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Breathing presence dot.
class LiveDot extends StatelessWidget {
  const LiveDot({super.key, this.size = 8, this.color = Palette.mint, this.animate = true});
  final double size;
  final Color color;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final dot = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        boxShadow: [BoxShadow(color: color.withValues(alpha: 0.8), blurRadius: size)],
      ),
    );
    if (!animate) return dot;
    // Painted on the shared 30 fps ambient clock in its own layer, rather than
    // a 60 fps opacity layer + transform per dot.
    return AmbientPaint(size: Size.square(size), painter: _BreathPainter(color));
  }
}

/// The [LiveDot] breathing: grows 0.75→1.15× and brightens, then back.
class _BreathPainter extends CustomPainter {
  _BreathPainter(this.color) : super(repaint: AmbientClock.instance);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = AmbientClock.instance.phase(const Duration(milliseconds: 1800));
    final k = Curves.easeInOut.transform(p < 0.5 ? p * 2 : 2 - p * 2);
    final scale = 0.75 + 0.40 * k;
    final alpha = 0.55 + 0.45 * k;
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 * scale;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = color.withValues(alpha: color.a * 0.8 * alpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, Shadow.convertRadiusToSigma(size.shortestSide) * scale),
    );
    canvas.drawCircle(c, r, Paint()..color = color.withValues(alpha: color.a * alpha));
  }

  @override
  bool shouldRepaint(covariant _BreathPainter old) => old.color != color;
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.count, this.trailing});
  final String title;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Text(title, style: T.title),
          if (count != null) ...[
            const SizedBox(width: 10),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 400),
              transitionBuilder: (child, a) => ScaleTransition(
                scale: CurvedAnimation(parent: a, curve: Curves.elasticOut),
                child: child,
              ),
              child: Container(
                key: ValueKey(count),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: Palette.mint.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('$count', style: T.caption.copyWith(color: Palette.mint, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
          const Spacer(),
          ?trailing,
        ],
      );
}

/// Frosted text input.
class GlassField extends StatelessWidget {
  const GlassField({
    super.key,
    required this.controller,
    this.hint,
    this.icon,
    this.keyboardType,
    this.onSubmitted,
    this.onChanged,
    this.autofocus = false,
    this.maxLength,
    this.textCapitalization = TextCapitalization.sentences,
    this.textInputAction,
    this.obscure = false,
    this.autofillHints,
  });

  final TextEditingController controller;
  final String? hint;
  final IconData? icon;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final int? maxLength;
  final TextCapitalization textCapitalization;
  final TextInputAction? textInputAction;

  /// Hide what's typed (passwords).
  final bool obscure;
  final Iterable<String>? autofillHints;

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: c, width: w),
        );
    return TextField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: keyboardType,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      maxLength: maxLength,
      textCapitalization: textCapitalization,
      textInputAction: textInputAction,
      obscureText: obscure,
      enableSuggestions: !obscure,
      autocorrect: !obscure,
      autofillHints: autofillHints,
      keyboardAppearance: Brightness.dark,
      style: T.headline.copyWith(fontWeight: FontWeight.w500),
      cursorColor: Palette.mint,
      decoration: InputDecoration(
        filled: true,
        fillColor: Palette.mint.withValues(alpha: 0.06),
        hintText: hint,
        hintStyle: T.headline.copyWith(color: Palette.mint.withValues(alpha: 0.32), fontWeight: FontWeight.w400),
        prefixIcon: icon == null ? null : Icon(icon, color: Palette.sage, size: 20),
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 17),
        border: border(Palette.mint.withValues(alpha: 0.10)),
        enabledBorder: border(Palette.mint.withValues(alpha: 0.10)),
        focusedBorder: border(Palette.sage.withValues(alpha: 0.85), 1.4),
      ),
    );
  }
}

/// The app mark: the six palette pills cascading into a stack, like the
/// reference swatch — each one drops in with a spring, then they gently bob.
class PaletteLogo extends StatefulWidget {
  const PaletteLogo({super.key, this.width = 180, this.animateIn = true});
  final double width;
  final bool animateIn;

  @override
  State<PaletteLogo> createState() => _PaletteLogoState();
}

class _PaletteLogoState extends State<PaletteLogo> with SingleTickerProviderStateMixin {
  late final AnimationController _bob =
      AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();

  static const _colors = [Palette.ink, Palette.deep, Palette.forest, Palette.pine, Palette.sage, Palette.mint];

  @override
  void dispose() {
    _bob.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    final pillH = w * 0.42;
    final step = w * 0.15;
    final total = pillH + step * (_colors.length - 1);
    return SizedBox(
      width: w,
      height: total + 8,
      child: AnimatedBuilder(
        animation: _bob,
        builder: (context, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < _colors.length; i++)
              Positioned(
                top: i * step + sin(_bob.value * 2 * pi + i * 0.7) * 1.6,
                left: 0,
                right: 0,
                height: pillH,
                child: _pill(i, pillH),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pill(int i, double h) {
    final c = _colors[i];
    Widget pill = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(h / 2),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(c, Colors.white, 0.10)!, c, Color.lerp(c, Colors.black, 0.12)!],
          stops: const [0, 0.35, 1],
        ),
        border: Border.all(color: Palette.mint.withValues(alpha: i == 0 ? 0.18 : 0.10)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 18,
            offset: const Offset(0, -6),
          ),
        ],
      ),
    );
    if (!widget.animateIn) return pill;
    return pill
        .animate(delay: (120 + i * 110).ms)
        .fadeIn(duration: 300.ms)
        .moveY(begin: -70, end: 0, duration: 900.ms, curve: Curves.elasticOut)
        .scaleXY(begin: 0.85, end: 1, duration: 700.ms, curve: Curves.easeOutBack);
  }
}

/// Pill-shaped label, e.g. "YOU", "HOST", "LIVE".
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.filled = false, this.icon});
  final String text;
  final bool filled;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: filled ? Palette.mint : Palette.mint.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 11, color: filled ? Palette.ink : Palette.sage),
              const SizedBox(width: 4),
            ],
            Text(
              text,
              style: T.overline.copyWith(
                fontSize: 10,
                letterSpacing: 1,
                color: filled ? Palette.ink : Palette.sage,
              ),
            ),
          ],
        ),
      );
}
