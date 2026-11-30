import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Springy press feedback: shrinks on touch, bounces back with an elastic
/// overshoot on release, plus a light haptic tick.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.95,
    this.haptic = true,
    this.dimWhenDisabled = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;
  final bool haptic;

  /// Fade the child when there's nothing to tap. Turn off for content that
  /// is simply read-only rather than disabled.
  final bool dimWhenDisabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  DateTime _downAt = DateTime.now();

  bool get _enabled => widget.onTap != null || widget.onLongPress != null;

  void _press() {
    _downAt = DateTime.now();
    setState(() => _down = true);
  }

  void _release() {
    // Keep quick taps visibly "pressed" for a beat so the bounce reads.
    final held = DateTime.now().difference(_downAt);
    const min = Duration(milliseconds: 90);
    if (held < min) {
      Future.delayed(min - held, () {
        if (mounted) setState(() => _down = false);
      });
    } else if (mounted) {
      setState(() => _down = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _enabled ? (_) => _press() : null,
      onTapUp: _enabled ? (_) => _release() : null,
      onTapCancel: _enabled ? _release : null,
      onTap: widget.onTap == null
          ? null
          : () {
              if (widget.haptic) HapticFeedback.selectionClick();
              widget.onTap!();
            },
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              HapticFeedback.mediumImpact();
              _release();
              widget.onLongPress!();
            },
      child: AnimatedScale(
        scale: _down ? widget.pressedScale : 1,
        duration: _down ? const Duration(milliseconds: 110) : const Duration(milliseconds: 650),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: AnimatedOpacity(
          opacity: _enabled || !widget.dimWhenDisabled ? 1 : 0.42,
          duration: const Duration(milliseconds: 220),
          child: widget.child,
        ),
      ),
    );
  }
}
