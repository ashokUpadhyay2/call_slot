import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';
import 'glass.dart';

/// Segmented picker whose selection blob stretches like a drop of liquid as
/// it travels — the leading edge races ahead and the trailing edge catches up.
class LiquidSelector<V> extends StatefulWidget {
  const LiquidSelector({
    super.key,
    required this.values,
    required this.selected,
    required this.onChanged,
    required this.label,
    this.height = 58,
  });

  final List<V> values;
  final V selected;
  final ValueChanged<V> onChanged;
  final String Function(V value) label;
  final double height;

  @override
  State<LiquidSelector<V>> createState() => _LiquidSelectorState<V>();
}

class _LiquidSelectorState<V> extends State<LiquidSelector<V>> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 620), value: 1);
  late int _from = widget.values.indexOf(widget.selected);
  late int _to = _from;

  @override
  void didUpdateWidget(covariant LiquidSelector<V> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final idx = widget.values.indexOf(widget.selected);
    if (idx != _to) {
      _from = _to < 0 ? idx : _to;
      _to = idx;
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.values.length;
    final h = widget.height;
    return Glass(
      radius: h / 2,
      blur: 14,
      elevated: false,
      height: h,
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth / n;
        return Stack(
          children: [
            AnimatedBuilder(
              animation: _c,
              builder: (context, _) {
                if (_to < 0) return const SizedBox.shrink();
                final t = _c.value;
                final lead = Curves.easeOutCubic.transform(t);
                final trail = Curves.easeInOutCubic.transform(((t - 0.12) / 0.88).clamp(0.0, 1.0));
                final fromL = _from * w, toL = _to * w;
                final right = _to >= _from;
                final left = lerpDouble(fromL, toL, right ? trail : lead)!;
                final rightEdge = lerpDouble(fromL + w, toL + w, right ? lead : trail)!;
                return Positioned(
                  left: left + 4,
                  width: (rightEdge - left - 8).clamp(0, double.infinity),
                  top: 4,
                  bottom: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(h),
                      gradient: const LinearGradient(colors: [Palette.mint, Palette.sage]),
                      boxShadow: [BoxShadow(color: Palette.sage.withValues(alpha: 0.45), blurRadius: 16)],
                    ),
                  ),
                );
              },
            ),
            Row(
              children: [
                for (var i = 0; i < n; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.onChanged(widget.values[i]);
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 260),
                          style: T.headline.copyWith(
                            color: i == _to ? Palette.ink : Palette.mint.withValues(alpha: 0.8),
                            fontWeight: i == _to ? FontWeight.w800 : FontWeight.w600,
                            fontFeatures: T.tabular,
                          ),
                          child: Text(widget.label(widget.values[i])),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      }),
    );
  }
}
