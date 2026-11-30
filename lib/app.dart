import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'models/room_event.dart';
import 'models/room_state.dart';
import 'theme/app_theme.dart';
import 'ui/screens/home_screen.dart';
import 'ui/screens/onboarding_screen.dart';
import 'ui/screens/your_turn_overlay.dart';
import 'ui/widgets/island.dart';
import 'ui/widgets/liquid_background.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

OverlayState? get rootOverlay => navigatorKey.currentState?.overlay;

class CallSlotApp extends StatefulWidget {
  const CallSlotApp({super.key, required this.controller});
  final AppController controller;

  @override
  State<CallSlotApp> createState() => _CallSlotAppState();
}

class _CallSlotAppState extends State<CallSlotApp> with WidgetsBindingObserver {
  late final List<StreamSubscription<Object>> _subs;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subs = [
      c.events.listen(_onEvent),
      c.turnCalls.listen(_onTurn),
      c.timeUp.listen(_onTimeUp),
    ];
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setBackdropPaused(state != AppLifecycleState.resumed);
    c.appLifecycleChanged(state);
  }

  void _onEvent(RoomEvent e) {
    final s = c.session;
    if (s == null) return;
    final mine = e.actorId == s.selfId;
    if (e.kind == 'called' && e.targetId == s.selfId) return; // the full-screen overlay handles this
    if (!e.isError && mine) return; // you already saw your own action happen
    Island.show(rootOverlay, title: e.title, subtitle: e.subtitle, icon: _eventIcon(e.kind));
  }

  static IconData _eventIcon(String kind) => switch (kind) {
        'joined' => CupertinoIcons.person_badge_plus_fill,
        'left' || 'removed' => CupertinoIcons.person_badge_minus_fill,
        'started' => CupertinoIcons.phone_fill,
        'finished' => CupertinoIcons.checkmark_alt,
        'moved' => CupertinoIcons.arrow_up_arrow_down,
        'extended' => CupertinoIcons.timer,
        'presence' => CupertinoIcons.person_fill,
        'error' => CupertinoIcons.exclamationmark_circle_fill,
        _ => CupertinoIcons.bell_fill,
      };

  void _onTurn(QueueEntry entry) {
    final nav = navigatorKey.currentState;
    final s = c.session;
    if (nav == null || s == null) return;
    showYourTurn(nav, session: s, entry: entry);
  }

  void _onTimeUp(QueueEntry entry) {
    HapticFeedback.heavyImpact();
    Island.show(
      rootOverlay,
      title: 'Your ${entry.minutes} min are up',
      subtitle: 'Hold “done” when you wrap up — or add time',
      icon: CupertinoIcons.timer,
      hold: const Duration(seconds: 4),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: c,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        title: 'Call Slot',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        builder: (context, child) => LiquidBackground(child: child!),
        home: c.profile == null ? const OnboardingScreen() : const HomeScreen(),
      ),
    );
  }
}
