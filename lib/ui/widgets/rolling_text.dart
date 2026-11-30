import 'package:flutter/material.dart';

/// Text whose digits roll like an odometer when they change.
class RollingText extends StatelessWidget {
  const RollingText(this.text, {super.key, required this.style, this.duration = const Duration(milliseconds: 420)});

  final String text;
  final TextStyle style;
  final Duration duration;

  static final _digit = RegExp(r'\d');

  @override
  Widget build(BuildContext context) {
    final s = style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final chars = text.split('');
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (var i = 0; i < chars.length; i++)
          if (_digit.hasMatch(chars[i]))
            _RollingChar(
              key: ValueKey('pos${chars.length - i}'),
              char: chars[i],
              style: s,
              duration: duration,
            )
          else
            Text(chars[i], style: s),
      ],
    );
  }
}

class _RollingChar extends StatelessWidget {
  const _RollingChar({super.key, required this.char, required this.style, required this.duration});
  final String char;
  final TextStyle style;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final current = ValueKey(char);
    return ClipRect(
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, anim) {
          final incoming = child.key == current;
          final slide = Tween<Offset>(
            begin: incoming ? const Offset(0, 0.9) : const Offset(0, -0.9),
            end: Offset.zero,
          ).animate(anim);
          return SlideTransition(position: slide, child: FadeTransition(opacity: anim, child: child));
        },
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.center,
          children: [...previous, ?current],
        ),
        child: Text(char, key: current, style: style),
      ),
    );
  }
}
