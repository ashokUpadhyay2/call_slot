import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'core/background_hosting.dart';
import 'core/format.dart';
import 'core/notifications.dart';
import 'core/sounds.dart';
import 'models/room_event.dart';
import 'models/room_state.dart';
import 'net/room_session.dart';
import 'theme/app_theme.dart';
import 'ui/screens/home_screen.dart';
import 'ui/screens/onboarding_screen.dart';
import 'ui/screens/room_widgets.dart' show meetingLabel;
import 'ui/screens/your_turn_overlay.dart';
import 'ui/sheets/sheets.dart' show SwapPromptSheet;
import 'ui/widgets/transitions.dart' show showGlassSheet;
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

  /// On screen. While it isn't, room events become system notifications.
  bool _foreground = true;

  /// The end of availability a "time's up" notification is scheduled for.
  DateTime? _timeUpScheduledFor;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.addListener(_applyAppearance);
    _subs = [
      c.events.listen(_onEvent),
      c.turnCalls.listen(_onTurn),
      c.swapPrompts.listen(_onSwapRequest),
    ];
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_applyAppearance);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _applyAppearance();

  /// Light or dark changed: the phone's setting (when following it) or the
  /// choice in the profile sheet. Repaints in place, keeping every screen.
  void _applyAppearance() {
    final b = c.appearance.resolve(WidgetsBinding.instance.platformDispatcher.platformBrightness);
    if (b == Palette.brightness) return;
    Palette.brightness = b;
    SystemChrome.setSystemUIOverlayStyle(systemBarsStyle());
    setState(() {});
    refreshForPalette(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setBackdropPaused(state != AppLifecycleState.resumed);
    c.appLifecycleChanged(state);
    // "inactive" alone (a system prompt, Control Centre) isn't leaving.
    switch (state) {
      case AppLifecycleState.resumed when !_foreground:
        _foreground = true;
        _timeUpScheduledFor = null;
        c.notifier.clear();
      case AppLifecycleState.hidden || AppLifecycleState.paused when _foreground:
        _foreground = false;
        _onBackground();
      default:
        break;
    }
  }

  /// Just left the app. A guest waiting in line gets a reminder scheduled
  /// for when their turn is close, in case the system suspends the app before
  /// the admin calls them. An admin whose room can't stay open in the
  /// background (see [BackgroundHosting]) is reminded that it pauses.
  void _onBackground() {
    final s = c.session;
    final st = s?.state;
    if (s == null || st == null || s.status == LinkStatus.ended) return;
    final n = c.notifier;
    unawaited(_scheduleTimeUp());
    if (s.isHost) {
      unawaited(BackgroundHosting.isRunning().then((up) {
        if (up || _foreground) return;
        final waiting = st.waiting.isEmpty ? '' : ' · ${st.waiting.length} waiting';
        n.show(
          Alert.hosting,
          'Keep Call Slot open',
          '“${st.name}” pauses while the app is in the background, so no one can join$waiting',
        );
      }));
      return;
    }
    final mine = st.entryOf(s.selfId);
    if (mine == null || !mine.isWaiting) return;
    final eta = st.schedule(s.now()).etas[mine.id];
    if (eta == null) return;
    final with_ = meetingLabel(st);
    final at = s.toLocal(eta);
    final remind = at.subtract(const Duration(minutes: 3));
    if (remind.isAfter(DateTime.now().add(const Duration(seconds: 30)))) {
      final use24h = PlatformDispatcher.instance.alwaysUse24HourFormat;
      n.scheduleHeadsUp(
        remind,
        'Your turn is coming up',
        'Around ${fmtTime(at, use24h: use24h)} with $with_. Open Call Slot so you’re ready when you’re called.',
      );
    } else if (st.positionOf(s.selfId) == 1) {
      n.show(Alert.turn, 'You’re next in line', 'Keep Call Slot open so you see the moment $with_ calls you in.');
    }
  }

  /// Before the app may be suspended: a notification for when the admin's
  /// available time runs out, if this device is involved then (hosting a
  /// queue, or in one). An Android admin's app keeps running in the
  /// background (see [BackgroundHosting]) and announces it live instead.
  Future<void> _scheduleTimeUp() async {
    final s = c.session;
    final st = s?.state;
    final n = c.notifier;
    if (s == null || st == null || s.status == LinkStatus.ended) return;
    final involved = s.isHost ? st.active != null || st.waiting.isNotEmpty : st.entryOf(s.selfId) != null;
    final at = s.toLocal(st.availableUntil);
    final live = s.isHost && Platform.isAndroid && await BackgroundHosting.isRunning();
    if (!involved || live || !at.isAfter(DateTime.now().add(const Duration(seconds: 5)))) {
      if (_timeUpScheduledFor != null) await n.cancel(Alert.timeUp);
      _timeUpScheduledFor = null;
      return;
    }
    final with_ = meetingLabel(st);
    _timeUpScheduledFor = at;
    await n.schedule(
      Alert.timeUp,
      at,
      s.isHost ? 'Your available time is over' : '$with_’s available time is over',
      s.isHost
          ? 'People are still in your queue. Open Call Slot to extend your time or wrap up.'
          : 'Open Call Slot to see where things stand.',
    );
  }

  /// The admin's available time ran out with people still in the queue.
  /// The admin and everyone in line (in the meeting or waiting) hear it, feel
  /// it, and get a notification, wherever they are in the app.
  void _onTimeUp(RoomEvent e, RoomSession s) {
    final st = s.state;
    final mine = st?.entryOf(s.selfId);
    if (st == null || (!s.isHost && mine == null)) return;
    final with_ = meetingLabel(st);
    final String title;
    final String body;
    if (s.isHost) {
      title = 'Your available time is over';
      final status = e.subtitle ?? '';
      body = '${status.isEmpty ? '' : '$status. '}Extend your availability if you can stay longer.';
    } else if (mine!.isActive) {
      title = '$with_’s available time is over';
      body = 'Your meeting is running past it — time to wrap up.';
    } else {
      title = '$with_’s available time is over';
      body = 'You’re #${st.positionOf(s.selfId) ?? '?'} in line. $with_ may extend their time or end the room.';
    }
    c.sounds.play(Sfx.timeUp);
    unawaited(_alarmHaptics());
    final scheduled = _timeUpScheduledFor;
    _timeUpScheduledFor = null;
    // Already delivered by the one scheduled for this moment.
    final covered = !_foreground && scheduled != null && scheduled.difference(DateTime.now()).abs() < const Duration(seconds: 30);
    if (!covered) unawaited(c.notifier.show(Alert.timeUp, title, body));
    Island.show(
      rootOverlay,
      title: title,
      subtitle: body,
      icon: CupertinoIcons.alarm_fill,
      hold: const Duration(seconds: 6),
    );
  }

  /// Three firm taps, so the alert is felt with the phone in a pocket.
  Future<void> _alarmHaptics() async {
    for (var i = 0; i < 3; i++) {
      if (Platform.isAndroid) {
        await HapticFeedback.vibrate();
      } else {
        await HapticFeedback.heavyImpact();
      }
      await Future<void>.delayed(const Duration(milliseconds: 240));
    }
  }

  /// Room events as system notifications, while the app is in the background.
  /// Only what's about me (as a guest) or my queue (as the admin).
  void _notify(RoomEvent e, RoomSession s, {required bool mine, required bool aboutMe}) {
    if (e.isError || mine) return;
    final n = c.notifier;
    if (s.isHost) {
      if (e.kind case 'joined' || 'left' || 'swapped' || 'swapped_in') n.show(Alert.queue, e.title, e.subtitle);
      return;
    }
    if (!aboutMe) return;
    final st = s.state;
    final with_ = st == null ? 'The admin' : meetingLabel(st);
    switch (e.kind) {
      case 'called':
        n.show(Alert.turn, 'You’re next!', '$with_ will call you in shortly.');
      case 'started':
        n.show(Alert.turn, 'You’re up!', '$with_ is ready for you. Head in now.');
      case 'finished':
        n.show(Alert.meeting, 'Meeting complete', e.subtitle);
      case 'next':
        n.show(Alert.meeting, e.title, e.subtitle);
      case 'moved' || 'removed' || 'swapped' || 'swap_declined':
        n.show(Alert.spot, e.title, e.subtitle);
      case 'swapped_in':
        n.show(Alert.spot, 'You’re in the queue', e.subtitle);
    }
  }

  void _onEvent(RoomEvent e) {
    final s = c.session;
    if (s == null) return;
    if (e.kind == 'time_up') {
      _onTimeUp(e, s);
      return;
    }
    // The admin changed their hours while we're away: move the reminder.
    if (e.kind == 'window' && !_foreground) unawaited(_scheduleTimeUp());
    final mine = e.actorId == s.selfId;
    final aboutMe = e.targetId == s.selfId;
    // Chimes for the people involved: the guest it's about, and the admin.
    final sfx = switch (e.kind) {
      'joined' when mine || s.isHost => Sfx.queued,
      'swapped_in' when aboutMe || s.isHost => Sfx.queued,
      'started' when aboutMe || s.isHost => Sfx.started,
      'finished' when aboutMe || s.isHost => Sfx.ended,
      _ => null,
    };
    if (sfx != null) c.sounds.play(sfx);
    if (!_foreground) _notify(e, s, mine: mine, aboutMe: aboutMe);
    switch (e.kind) {
      // Meant for one person only.
      case 'swap_request' || 'swap_declined' || 'next' when !aboutMe:
        return;
      // The swap prompt pops up for this one (see [_onSwapRequest]).
      case 'swap_request':
        return;
      // The full-screen "You're up!" handles this.
      case 'started' when aboutMe:
        return;
      case 'swapped_in' when aboutMe:
        Island.show(
          rootOverlay,
          title: 'You’re in the queue',
          subtitle: e.subtitle,
          icon: CupertinoIcons.person_badge_plus_fill,
          hold: const Duration(seconds: 4),
        );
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
        'swapped_in' => CupertinoIcons.arrow_right_arrow_left,
        'time_up' => CupertinoIcons.alarm_fill,
        'swap_request' => CupertinoIcons.arrow_2_squarepath,
        'swap_declined' => CupertinoIcons.xmark_circle_fill,
        'next' => CupertinoIcons.calendar_badge_plus,
        'window' => CupertinoIcons.calendar,
        'presence' => CupertinoIcons.person_fill,
        'error' => CupertinoIcons.exclamationmark_circle_fill,
        _ => CupertinoIcons.bell_fill,
      };

  /// Someone asked to trade places with me: ask right away, on whatever
  /// screen I'm on, rather than waiting for me to open the room.
  void _onSwapRequest(SwapRequest request) {
    final nav = navigatorKey.currentState;
    final s = c.session;
    if (nav == null || s == null) return;
    if (!_foreground) {
      final st = s.state;
      final w = st?.waiting ?? const [];
      final my = w.indexWhere((e) => e.id == request.toEntryId) + 1;
      if (request.takeover) {
        c.notifier.show(
          Alert.swap,
          '${request.fromFirstName} wants your slot',
          'The queue is full. Open Call Slot to answer.',
        );
      } else {
        final from = st?.entryById(request.fromEntryId!);
        final theirs = w.indexWhere((e) => e.id == request.fromEntryId) + 1;
        c.notifier.show(
          Alert.swap,
          '${from?.member.firstName ?? 'Someone'} wants to swap slots',
          theirs > 0 && my > 0
              ? 'You’d move from #$my to #$theirs. Open Call Slot to answer.'
              : 'Open Call Slot to answer.',
        );
      }
    }
    HapticFeedback.mediumImpact();
    showGlassSheet<void>(nav.context, builder: (_) => SwapPromptSheet(session: s, request: request));
  }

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
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: systemBarsStyle(),
          child: LiquidBackground(child: child!),
        ),
        home: c.signedIn ? const HomeScreen() : const OnboardingScreen(),
      ),
    );
  }
}
