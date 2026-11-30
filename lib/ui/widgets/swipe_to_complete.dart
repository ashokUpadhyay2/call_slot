import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';

/// Swipe the child to the right to confirm. A mint track with a checkmark is
/// revealed underneath as it moves; let go past the threshold (or fling it)
/// and the child slides away, handing its last on-screen rect to
/// [onCompleted] so the caller can carry it somewhere else.
///
/// While idle it peeks to the right now and then, hinting that it moves.
class SwipeToComplete extends StatefulWidget {
  const SwipeToComplete({
    super.key,
    required this.child,
    required this.onCompleted,
    this.label = 'Complete',
    this.radius = 26,
  });

  final Widget child;
  final void Function(Rect globalRect) onCompleted;
  final String label;
  final double radius;

  @override
  State<SwipeToComplete> createState() => _SwipeToCompleteState();
}

class _SwipeToCompleteState extends State<SwipeToComplete> with SingleTickerProviderStateMixin {
  /// Horizontal offset of the child in logical pixels.
  late final AnimationController _dx = AnimationController.unbounded(vsync: this);
  final GlobalKey _childKey = GlobalKey();
  Timer? _nudge;
  Timer? _reset;
  double _width = 1;
  double _raw = 0;
  bool _dragging = false;
  bool _armed = false;
  bool _done = false;

  static const _spring = SpringDescription(mass: 1, stiffness: 520, damping: 30);

  /// How far to drag before letting go completes it. Capped so a wide iPad
  /// card doesn't need a much longer swipe than a phone.
  double get _threshold => min(_width * 0.42, 200);

  @override
  void initState() {
    super.initState();
    _nudge = Timer.periodic(const Duration(milliseconds: 5200), (_) => _peek());
    Future.delayed(const Duration(milliseconds: 1400), _peek);
  }

  @override
  void dispose() {
    _nudge?.cancel();
    _reset?.cancel();
    _dx.dispose();
    super.dispose();
  }

  Future<void> _peek() async {
    if (!mounted || _dragging || _done || _dx.value != 0) return;
    await _dx.animateTo(22, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    if (!mounted || _dragging || _done) return;
    _dx.animateWith(SpringSimulation(_spring, _dx.value, 0, 0));
  }

  void _start(DragStartDetails _) {
    if (_done) return;
    _dragging = true;
    _dx.stop();
    _raw = _dx.value;
  }

  void _update(DragUpdateDetails d) {
    if (_done) return;
    _raw = max(0, _raw + d.delta.dx);
    // Rubber-band past most of the width.
    final limit = _width * 0.86;
    _dx.value = _raw <= limit ? _raw : limit + (_raw - limit) * 0.3;
    final armed = _dx.value >= _threshold;
    if (armed != _armed) {
      setState(() => _armed = armed);
      armed ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
    }
  }

  void _end(DragEndDetails d) {
    _dragging = false;
    if (_done) return;
    final v = d.primaryVelocity ?? 0;
    if (_dx.value >= _threshold || (v > 900 && _dx.value > _width * 0.12)) {
      _complete(v);
    } else {
      setState(() => _armed = false);
      _dx.animateWith(SpringSimulation(_spring, _dx.value, 0, v));
    }
  }

  void _complete(double velocity) {
    final box = _childKey.currentContext?.findRenderObject() as RenderBox?;
    final rect = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    setState(() {
      _done = true;
      _armed = true;
    });
    HapticFeedback.heavyImpact();
    _dx.animateTo(_width * 1.05, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    if (rect != null) widget.onCompleted(rect);
    // Normally this widget is gone by then. If the room didn't take the
    // change (e.g. it was already completed elsewhere), come back.
    _reset = Timer(const Duration(milliseconds: 1800), () {
      if (!mounted) return;
      setState(() {
        _done = false;
        _armed = false;
      });
      _dx.animateWith(SpringSimulation(_spring, _dx.value, 0, 0));
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        _width = box.maxWidth.isFinite ? box.maxWidth : 320;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: _start,
          onHorizontalDragUpdate: _update,
          onHorizontalDragEnd: _end,
          onHorizontalDragCancel: () => _end(DragEndDetails(primaryVelocity: 0)),
          child: AnimatedBuilder(
            animation: _dx,
            builder: (context, child) {
              final p = (_dx.value / _threshold).clamp(0.0, 1.0);
              // The card slides inside its track, not over the surroundings.
              return ClipRRect(
                borderRadius: BorderRadius.circular(widget.radius),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: _Track(progress: p, armed: _armed, label: widget.label, radius: widget.radius),
                    ),
                    Transform.translate(offset: Offset(_dx.value, 0), child: child),
                  ],
                ),
              );
            },
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: _done ? 0 : 1,
              child: KeyedSubtree(key: _childKey, child: widget.child),
            ),
          ),
        );
      });
}

class _Track extends StatelessWidget {
  const _Track({required this.progress, required this.armed, required this.label, required this.radius});
  final double progress;
  final bool armed;
  final String label;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final fg = armed ? Palette.ink : Palette.mint;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          colors: armed
              ? const [Palette.mint, Palette.sage]
              : [
                  Palette.sage.withValues(alpha: 0.10 + 0.35 * progress),
                  Palette.pine.withValues(alpha: 0.10 + 0.20 * progress),
                ],
        ),
        boxShadow: armed ? [BoxShadow(color: Palette.sage.withValues(alpha: 0.45), blurRadius: 22)] : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.centerLeft,
      child: Opacity(
        opacity: (progress * 1.6).clamp(0.0, 1.0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Transform.scale(
              scale: 0.6 + 0.4 * progress + (armed ? 0.12 : 0),
              child: Icon(CupertinoIcons.checkmark_circle_fill, color: fg, size: 28),
            ),
            const SizedBox(width: 10),
            Text(label, style: T.headline.copyWith(color: fg, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}
