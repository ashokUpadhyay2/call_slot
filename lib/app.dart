import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'models/room_event.dart';
import 'models/room_state.dart';
import 'theme/app_theme.dart';
import 'ui/screens/home_screen.dart';
import 'ui/screens/onboarding_screen.dart';
import 'ui/screens/room_widgets.dart' show meetingLabel;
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
    final aboutMe = e.targetId == s.selfId;
    switch (e.kind) {
      // Meant for one person only.
      case 'swap_request' || 'swap_declined' || 'next' when !aboutMe:
        return;
      // The full-screen "You're up!" handles this.
      case 'started' when aboutMe:
        return;
      case 'called' when aboutMe:
        final st = s.state;
        Island.show(
          rootOverlay,
          title: 'You’re next!',
          subtitle: '${st == null ? 'The admin' : meetingLabel(st)} will call you in shortly',
          icon: CupertinoIcons.sparkles,
          hold: const Duration(seconds: 4),
        );
        return;
    }
    if (!e.isError && mine) return; // you already saw your own action happen
    Island.show(rootOverlay, title: e.title, subtitle: e.subtitle, icon: _eventIcon(e.kind));
  }

  static IconData _eventIcon(String kind) => switch (kind) {
        'joined' => CupertinoIcons.person_badge_plus_fill,
        'left' || 'removed' => CupertinoIcons.person_badge_minus_fill,
        'started' => CupertinoIcons.phone_fill,
        'finished' => CupertinoIcons.checkmark_alt,
        'moved' || 'swapped' => CupertinoIcons.arrow_up_arrow_down,
        'swap_request' => CupertinoIcons.arrow_2_squarepath,
        'swap_declined' => CupertinoIcons.xmark_circle_fill,
        'next' => CupertinoIcons.calendar_badge_plus,
        'window' => CupertinoIcons.calendar,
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
        home: c.signedIn ? const HomeScreen() : const OnboardingScreen(),
      ),
    );
  }
}
