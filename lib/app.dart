import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' show max;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'core/background_hosting.dart';
import 'core/format.dart';
import 'core/haptics.dart';
import 'core/notifications.dart';
import 'core/over_time.dart';
import 'core/push.dart';
import 'core/sounds.dart';
import 'models/member.dart';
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

  /// The over-time reminders scheduled ahead (see [_scheduleOverTime]): for
  /// which meeting (and length asked for), and up to which reminder.
  ({String key, int last})? _overTimeAhead;

  /// The meeting [_scheduleOverTime] last planned for, while in the
  /// background (null: none to plan for).
  String? _overTimePlannedFor;

  /// The room being watched for its meeting changing while in the background.
  RoomSession? _watched;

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
      c.roomOpenedNearby.listen(_onRoomNearby),
      Push.foreground.listen(_onPush),
    ];
  }

  /// A push notification sent from the Firebase console arrived with the app
  /// on screen: Android leaves it to the app, so it shows as an island
  /// instead of in the shade. (Room alerts come through [_onRoomNearby].)
  void _onPush(PushMessage m) {
    unawaited(HapticFeedback.mediumImpact());
    Island.show(
      rootOverlay,
      title: m.title.isEmpty ? m.body : m.title,
      subtitle: m.title.isEmpty ? null : m.body,
      icon: CupertinoIcons.bell_fill,
      hold: const Duration(milliseconds: 4000),
    );
  }

  /// Another admin opened a room nearby or on this Wi-Fi, seen with the app
  /// open.
  void _onRoomNearby(({Member admin, String roomName}) e) {
    unawaited(HapticFeedback.mediumImpact());
    Island.show(
      rootOverlay,
      title: '${e.admin.firstName} is available',
      subtitle: e.roomName.isEmpty
          ? 'Their room is open nearby. Tap it to join the queue.'
          : '“${e.roomName}” is open nearby. Tap it to join the queue.',
      icon: CupertinoIcons.bell_fill,
      hold: const Duration(milliseconds: 4000),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _watchMeeting(null);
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
        _overTimeAhead = null;
        _watchMeeting(null);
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
    unawaited(_scheduleOverTime());
    _watchMeeting(s);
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

  /// What over-time reminder number [reminder] says, to the admin or to the
  /// guest in the meeting.
  (String, String) _overTimeText(RoomSession s, RoomState st, QueueEntry a, int reminder) {
    final asked = fmtMinutes(a.minutes);
    final over = OverTime.overBy(reminder);
    if (s.isHost) {
      return ('${a.member.firstName}’s meeting is $over', 'They asked for $asked. Swipe it complete when you’re done.');
    }
    return ('Your meeting is $over', 'You asked ${meetingLabel(st)} for $asked — time to wrap up.');
  }

  static String _meetingKey(QueueEntry a) => '${a.id}:${a.minutes}';

  /// While in the background, follows the meeting in progress: when it ends,
  /// the next one starts, or it's given more time, the reminders scheduled
  /// ahead are moved (or dropped) to match.
  void _watchMeeting(RoomSession? s) {
    _watched?.removeListener(_onMeetingChange);
    _watched = s;
    s?.addListener(_onMeetingChange);
  }

  void _onMeetingChange() {
    final a = _watched?.state?.active;
    if (_foreground || (a == null ? null : _meetingKey(a)) == _overTimePlannedFor) return;
    unawaited(_scheduleOverTime());
  }

  /// Before the app may be suspended: the over-time reminders for the meeting
  /// in progress, if this device is in it (the admin, or the guest meeting),
  /// scheduled ahead from the next one due. An Android admin's app keeps
  /// running in the background and announces them live instead. Called again
  /// whenever the meeting changes while in the background (see
  /// [_watchMeeting]), to move or drop them.
  Future<void> _scheduleOverTime() async {
    final s = c.session;
    final st = s?.state;
    final a = st?.active;
    final started = a?.startedAt;
    final n = c.notifier;
    _overTimePlannedFor = a == null ? null : _meetingKey(a);
    DateTime? due;
    if (s != null && a != null && started != null && s.status != LinkStatus.ended && (s.isHost || a.member.id == s.selfId)) {
      due = s.toLocal(started.add(Duration(minutes: a.minutes)));
    }
    final live = s != null && s.isHost && Platform.isAndroid && await BackgroundHosting.isRunning();
    if (due == null || live) {
      if (_overTimeAhead != null) await n.cancelScheduledOverTime();
      _overTimeAhead = null;
      return;
    }
    // One due in the next few seconds is announced live.
    final first = OverTime.dueBy(due, DateTime.now().add(const Duration(seconds: 5))) + 1;
    final reminders = <({int reminder, DateTime at, String title, String body})>[];
    for (var r = first; r < first + Notifier.overTimeAhead; r++) {
      final (title, body) = _overTimeText(s!, st!, a!, r);
      reminders.add((reminder: r, at: OverTime.at(due, r), title: title, body: body));
    }
    _overTimeAhead = (key: _meetingKey(a!), last: reminders.last.reminder);
    await n.scheduleOverTime(reminders);
  }

  /// The meeting in progress ran past the time its guest asked for (and
  /// again every minute after; see [OverTime]). The admin and that guest
  /// feel a buzz that grows longer each time and get a notification (the
  /// timeline turns its bar orange at the first); others aren't told.
  void _onOverTime(RoomEvent e, RoomSession s) {
    final st = s.state;
    if (st == null || (!s.isHost && e.targetId != s.selfId)) return;
    final a = st.active;
    final mine = a != null && a.member.id == e.targetId && a.startedAt != null;
    // Which reminder this is, counted here the same way the admin's phone
    // does (with a little slack for the two clocks).
    final reminder = !mine
        ? 1
        : max(1, OverTime.dueBy(a.startedAt!.add(Duration(minutes: a.minutes)), s.now().add(const Duration(seconds: 2))));
    final (title, body) = mine ? _overTimeText(s, st, a, reminder) : (e.title, e.subtitle ?? '');
    if (!_foreground) {
      // Already scheduled ahead, and going off about now.
      final ahead = _overTimeAhead;
      final covered = mine && ahead != null && ahead.key == _meetingKey(a) && reminder <= ahead.last;
      if (!covered) unawaited(c.notifier.showOverTime(reminder, title, body));
      return;
    }
    unawaited(Haptics.buzz(OverTime.buzzFor(reminder)));
    unawaited(c.notifier.showOverTime(reminder, title, body, quiet: true));
    Island.show(
      rootOverlay,
      title: title,
      subtitle: body,
      icon: CupertinoIcons.timer,
      hold: const Duration(seconds: 5),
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
      case 'moved' || 'removed' || 'swapped' || 'swap_declined':
        n.show(Alert.spot, e.title, e.subtitle);
      case 'swapped_in':
        n.show(Alert.spot, 'You’re in the queue', e.subtitle);
      case 'pulled_in':
        n.show(Alert.turn, _calledIn(s), '$with_ is ready for you. Head in now.');
      case 'pulled_next':
        n.show(Alert.turn, _calledIn(s), 'You’re next: $with_ will see you as soon as the current meeting ends.');
    }
  }

  /// What a guest the admin called in is told: "back in" after a meeting
  /// in this room already.
  static String _calledIn(RoomSession s) =>
      (s.state?.completed.any((e) => e.member.id == s.selfId) ?? false)
          ? 'You’ve been called back in'
          : 'You’ve been called in';

  void _onEvent(RoomEvent e) {
    final s = c.session;
    if (s == null) return;
    if (e.kind == 'time_up') {
      _onTimeUp(e, s);
      return;
    }
    if (e.kind == 'over_time') {
      _onOverTime(e, s);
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
      'started' || 'pulled_in' when aboutMe || s.isHost => Sfx.started,
      'pulled_next' when aboutMe || s.isHost => Sfx.queued,
      'finished' when aboutMe || s.isHost => Sfx.ended,
      _ => null,
    };
    if (sfx != null) c.sounds.play(sfx);
    if (!_foreground) _notify(e, s, mine: mine, aboutMe: aboutMe);
    switch (e.kind) {
      // Meant for one person only.
      case 'swap_request' || 'swap_declined' when !aboutMe:
        return;
      // The swap prompt pops up for this one (see [_onSwapRequest]).
      case 'swap_request':
        return;
      // The full-screen "You're up!" handles this.
      case 'started' || 'pulled_in' when aboutMe:
        return;
      case 'pulled_next' when aboutMe:
        final st = s.state;
        Island.show(
          rootOverlay,
          title: _calledIn(s),
          subtitle: 'You’re next: ${st == null ? 'the admin' : meetingLabel(st)} will see you after the current meeting',
          icon: CupertinoIcons.sparkles,
          hold: const Duration(seconds: 5),
        );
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
        'started' || 'pulled_in' => CupertinoIcons.phone_fill,
        'pulled_next' => CupertinoIcons.person_badge_plus_fill,
        'finished' => CupertinoIcons.checkmark_alt,
        'moved' || 'swapped' => CupertinoIcons.arrow_up_arrow_down,
        'swapped_in' => CupertinoIcons.arrow_right_arrow_left,
        'time_up' => CupertinoIcons.alarm_fill,
        'over_time' => CupertinoIcons.timer,
        'swap_request' => CupertinoIcons.arrow_2_squarepath,
        'swap_declined' => CupertinoIcons.xmark_circle_fill,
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
        final slot = st?.entryById(request.toEntryId);
        final keeps = slot == null ? 0 : request.keptFrom(slot);
        c.notifier.show(
          Alert.swap,
          keeps > 0
              ? '${request.fromFirstName} asks for ${fmtMinutes(request.minutes)} of your slot'
              : '${request.fromFirstName} wants your slot',
          keeps > 0
              ? 'You’d go right after them with ${fmtMinutes(keeps)}. Open Call Slot to answer.'
              : 'The queue is full. Open Call Slot to answer.',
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
