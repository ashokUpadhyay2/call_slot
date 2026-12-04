import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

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

  /// Your meeting finished, or the admin planned your next one.
  meeting(4),

  /// Something about your spot changed (moved, removed, swap answered).
  spot(5),

  /// The admin's room pauses while their app is in the background.
  hosting(6),

  /// The admin's available time is over (shown live, and scheduled ahead
  /// for when the app may be suspended).
  timeUp(7),

  /// A meeting ran past the time its guest asked for: to the admin and that
  /// guest (shown live, and scheduled ahead like [timeUp]).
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
  static const _details = NotificationDetails(
    android: _channel,
    iOS: DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true),
  );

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
