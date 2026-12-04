import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'over_time.dart';
import 'permission_gate.dart';

/// What a notification is about. Each kind has its own id, so a newer one
/// replaces an older one of the same kind instead of piling up.
enum Alert {
  /// You're next / you're up: the guest's own turn.
  turn(1),

  /// Another guest asked to swap slots with you.
  swap(2),

  /// The admin's queue changed: someone joined, left, or swapped.
  queue(3),

  /// Your meeting finished.
  meeting(4),

  /// Something about your spot changed (moved, removed, swap answered).
  spot(5),

  /// The admin's room pauses while their app is in the background.
  hosting(6),

  /// The admin's available time is over (shown live, and scheduled ahead
  /// for when the app may be suspended).
  timeUp(7),

  /// A meeting ran past the time its guest asked for: to the admin and that
  /// guest, again every minute (shown live, and scheduled ahead for when the
  /// app may be suspended; see [Notifier.scheduleOverTime]).
  overTime(8),

  /// Scheduled while the app is in the background: your turn is close.
  headsUp(9);

  const Alert(this.id);
  final int id;
}

/// System notifications for room events, for admin and guests alike.
///
/// Call Slot has no server, so these come from the app itself: they appear
/// while it is in the background but still running (on iOS, only until the
/// system suspends it). For the time after that, a guest waiting in line gets
/// one notification scheduled ahead, at about when their turn is due.
class Notifier {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _asked = false;

  static const _channel = AndroidNotificationDetails(
    'room_updates',
    'Room updates',
    channelDescription: 'Your turn, swap requests and changes to the queue',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.event,
  );
  static const _ios = DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true);
  static const _details = NotificationDetails(android: _channel, iOS: _ios);

  /// Over-time reminders get a channel per step, because Android takes a
  /// notification's vibration from its channel (and a channel can't change
  /// once made): reminder n buzzes for [OverTime.buzzFor] n; from the last
  /// step on, they all buzz that long.
  static AndroidNotificationDetails _overTimeChannel(int reminder, {Duration? timeout}) {
    final step = reminder.clamp(1, OverTime.buzzMs.length);
    final last = step == OverTime.buzzMs.length;
    return AndroidNotificationDetails(
      'over_time_$step',
      last ? 'Meeting over time: later reminders' : 'Meeting over time: reminder $step',
      channelDescription: 'A meeting running past the time asked for. Each reminder vibrates a little longer.',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
      enableVibration: true,
      vibrationPattern: Int64List.fromList([0, OverTime.buzzFor(step)]),
      timeoutAfter: timeout?.inMilliseconds,
    );
  }

  /// With Call Slot on screen the app buzzes itself (for exactly as long),
  /// so the notification only waits in the shade.
  static const _overTimeQuiet = NotificationDetails(
    android: AndroidNotificationDetails(
      'over_time_open',
      'Meeting over time: with the app open',
      channelDescription: 'Over-time reminders while Call Slot is on screen (it vibrates on its own).',
      importance: Importance.low,
      priority: Priority.low,
      enableVibration: false,
      playSound: false,
    ),
    iOS: DarwinNotificationDetails(presentAlert: false, presentBanner: false, presentList: true, presentSound: false),
  );

  /// How many over-time reminders are scheduled ahead (see [scheduleOverTime]).
  static const overTimeAhead = 10;
  static const _overTimeAheadId = 100;

  Future<void> init() async {
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          // Asked for later, when someone first opens or joins a room.
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      );
      _ready = true;
    } catch (e) {
      debugPrint('CallSlot: notifications unavailable ($e)');
    }
  }

  /// Asks once per launch, the first time it matters (opening or joining a
  /// room). The system only shows its prompt the first time.
  Future<void> requestPermission() async {
    if (!_ready || _asked) return;
    _asked = true;
    try {
      await PermissionGate.run(() async {
        await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(alert: true, sound: true);
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      });
    } catch (e) {
      debugPrint('CallSlot: notification permission request failed ($e)');
    }
  }

  Future<void> show(Alert kind, String title, [String? body]) async {
    if (!_ready) return;
    try {
      await _plugin.show(id: kind.id, title: title, body: body, notificationDetails: _details);
    } catch (e) {
      debugPrint('CallSlot: couldn’t notify ($e)');
    }
  }

  /// Over-time reminder number [reminder] (see [OverTime]), replacing the one
  /// before. [quiet]: Call Slot is on screen and buzzes on its own.
  Future<void> showOverTime(int reminder, String title, String body, {bool quiet = false}) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: Alert.overTime.id,
        title: title,
        body: body,
        notificationDetails: quiet ? _overTimeQuiet : NotificationDetails(android: _overTimeChannel(reminder), iOS: _ios),
      );
    } catch (e) {
      debugPrint('CallSlot: couldn’t notify ($e)');
    }
  }

  /// Over-time [reminders] scheduled ahead, for while the app may be
  /// suspended (at most [overTimeAhead]), replacing any scheduled before.
  /// Each one but the last clears itself as the next is due, so they don't
  /// pile up in the shade.
  Future<void> scheduleOverTime(List<({int reminder, DateTime at, String title, String body})> reminders) async {
    await cancelScheduledOverTime();
    if (!_ready) return;
    final n = reminders.length.clamp(0, overTimeAhead);
    for (var i = 0; i < n; i++) {
      final r = reminders[i];
      final last = i == n - 1;
      try {
        await _plugin.zonedSchedule(
          id: _overTimeAheadId + i,
          scheduledDate: tz.TZDateTime.from(r.at.toUtc(), tz.UTC),
          notificationDetails: NotificationDetails(
            android: _overTimeChannel(r.reminder, timeout: last ? null : OverTime.every - const Duration(seconds: 2)),
            iOS: _ios,
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          title: r.title,
          body: r.body,
        );
      } catch (e) {
        debugPrint('CallSlot: couldn’t schedule a reminder ($e)');
        return;
      }
    }
  }

  /// Withdraws the over-time reminders [scheduleOverTime] set up.
  Future<void> cancelScheduledOverTime() async {
    if (!_ready) return;
    for (var i = 0; i < overTimeAhead; i++) {
      try {
        await _plugin.cancel(id: _overTimeAheadId + i);
      } catch (_) {}
    }
  }

  /// One "your turn is close" reminder at [at], replacing any earlier one.
  Future<void> scheduleHeadsUp(DateTime at, String title, String body) => schedule(Alert.headsUp, at, title, body);

  /// A notification of [kind] at [at], replacing any earlier one of that kind.
  Future<void> schedule(Alert kind, DateTime at, String title, String body) async {
    if (!_ready) return;
    try {
      await _plugin.zonedSchedule(
        id: kind.id,
        scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: title,
        body: body,
      );
    } catch (e) {
      debugPrint('CallSlot: couldn’t schedule a reminder ($e)');
    }
  }

  /// Withdraws a notification of [kind], shown or scheduled.
  Future<void> cancel(Alert kind) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id: kind.id);
    } catch (_) {}
  }

  /// Back in the app: drop the reminder, and anything already showing.
  Future<void> clear() async {
    if (!_ready) return;
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}
