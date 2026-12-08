import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../models/room_state.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/droplets.dart';
import '../widgets/ripples.dart';
import 'room_widgets.dart';

/// Full-screen "You're up!" moment when the admin starts my meeting.
Future<void> showYourTurn(NavigatorState nav, {required RoomSession session, required QueueEntry entry}) =>
    nav.push(_YourTurnRoute(session, entry));

class _YourTurnRoute extends PopupRoute<void> {
  _YourTurnRoute(this.session, this.entry);
  final RoomSession session;
  final QueueEntry entry;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => false;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 750);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 420);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      _YourTurnOverlay(session: session, entry: entry);

  @override
  Widget buildTransitions(
      BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return Stack(
      children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: animation,
            builder: (context, _) {
              final v = animation.value;
              return BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 26 * v, sigmaY: 26 * v),
                child: ColoredBox(color: Palette.scrim(0.62 * v)),
              );
            },
          ),
        ),
        FadeTransition(
          opacity: curved,
          child: ScaleTransition(scale: Tween(begin: 1.15, end: 1.0).animate(curved), child: child),
        ),
      ],
    );
  }
}

class _YourTurnOverlay extends StatefulWidget {
  const _YourTurnOverlay({required this.session, required this.entry});
  final RoomSession session;
  final QueueEntry entry;

  @override
  State<_YourTurnOverlay> createState() => _YourTurnOverlayState();
}

class _YourTurnOverlayState extends State<_YourTurnOverlay> {
  bool _closed = false;

  RoomSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_check);
    _buzz();
  }

  @override
  void dispose() {
    s.removeListener(_check);
    super.dispose();
  }

  Future<void> _buzz() async {
    for (final d in const [0, 170, 170, 400, 170]) {
      await Future<void>.delayed(Duration(milliseconds: d));
      if (!mounted) return;
      HapticFeedback.heavyImpact();
    }
  }

  /// Dismiss automatically once my meeting is no longer the one in progress.
  void _check() {
    final st = s.state;
    if (st == null || st.active?.id != widget.entry.id || s.status == LinkStatus.ended) _close();
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final st = s.state;
    final with_ = st == null ? 'The admin' : meetingLabel(st);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          const Positioned.fill(child: DropletBurst(trigger: 1, spread: 2.6, count: 36)),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Ripples(
                        size: 290,
                        intensity: 1.6,
                        period: const Duration(milliseconds: 2400),
                        child: Avatar(member: s.self, size: 116, ring: true)
                            .animate(onPlay: (c) => c.repeat(reverse: true))
                            .scaleXY(begin: 0.94, end: 1.06, duration: 1100.ms, curve: Curves.easeInOut),
                      ),
                      Text('You’re up!', style: T.largeTitle.copyWith(fontSize: 48))
                          .animate()
                          .fadeIn(duration: 300.ms)
                          .scaleXY(begin: 0.6, end: 1, duration: 1100.ms, curve: Curves.elasticOut)
                          .then(delay: 200.ms)
                          .shimmer(duration: 1500.ms, color: Colors.white),
                      const SizedBox(height: 10),
                      Text(
                        // Called back in by the admin after a meeting already.
                        (st?.completed.any((e) => e.member.id == s.selfId) ?? false)
                            ? '$with_ called you back in.\nHead in now — your meeting has started.'
                            : '$with_ is ready for you.\nHead in now — your meeting has started.',
                        textAlign: TextAlign.center,
                        style: T.body.copyWith(fontSize: 17, color: Palette.mint.withValues(alpha: 0.8)),
                      ).animate(delay: 250.ms).fadeIn(duration: 500.ms).moveY(begin: 10, end: 0),
                      const SizedBox(height: 32),
                      PrimaryButton(
                        label: 'On my way',
                        icon: CupertinoIcons.arrow_right,
                        onTap: _close,
                      ).animate(delay: 400.ms).fadeIn().moveY(begin: 20, end: 0, curve: Curves.easeOutBack),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
