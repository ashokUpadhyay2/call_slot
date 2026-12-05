import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/member.dart';

/// Alerts for rooms opening only work on Android (see [RoomWatch]).
bool get roomAlertsSupported => defaultTargetPlatform == TargetPlatform.android;

/// What keeps this phone from hearing about rooms opening while Call Slot is
/// in the background or closed.
enum WatchBlocker {
  /// Bluetooth is off.
  bluetoothOff,

  /// "Nearby devices" (Bluetooth) isn't allowed for Call Slot.
  bluetoothDenied,

  /// Call Slot's notifications are turned off.
  notificationsOff,
}

/// Tells people when an admin opens a room nearby, even with Call Slot in the
/// background or swiped away. Android only, over Bluetooth. (Rooms opening on
/// the same Wi-Fi come by push instead, see push.dart, and end up in the same
/// place: RoomWatch.onRoomPushed, one alert per room either way.)
///
/// The admin's phone adds a short tag to the room's Bluetooth advertisement
/// ([advertisement]): who the admin is and which room it is, as hashes (an
/// advertisement has room for just 6 more bytes). Everyone else's phone asks
/// Android to watch for those tags. Android does the scanning itself at low
/// power and wakes the app's receiver when one shows up, which posts the
/// notification (RoomWatch.kt), naming the admin if this phone has seen them
/// before ([learn]). Muted admins are skipped. No Dart runs for that, so it
/// works with the app closed.
class RoomWatch {
  RoomWatch._();

  static const _channel = MethodChannel('call_slot/watch');

  /// The Bluetooth SIG's id for testing and internal use: Call Slot has no
  /// company id of its own.
  static const int manufacturerId = 0xFFFF;

  /// First byte of the tag, so its layout can change later.
  static const int _version = 1;

  static int _fnv1a(String s) {
    var h = 0x811c9dc5;
    for (final b in utf8.encode(s)) {
      h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  /// 24-bit tag for an admin (their member id, which stays the same across
  /// rooms on one phone).
  static int adminTag(String memberId) => _fnv1a(memberId) & 0xFFFFFF;

  /// 16-bit tag for a room.
  static int roomTag(String roomId) => _fnv1a(roomId) & 0xFFFF;

  /// What the admin's phone advertises: version, admin tag (3 bytes), room
  /// tag (2 bytes).
  static Uint8List advertisement({required String adminId, required String roomId}) {
    final a = adminTag(adminId);
    final r = roomTag(roomId);
    return Uint8List.fromList([_version, a >> 16 & 0xFF, a >> 8 & 0xFF, a & 0xFF, r >> 8 & 0xFF, r & 0xFF]);
  }

  /// How the watcher names a room it has already told about.
  static String seenKey({required String adminId, required String roomId}) => '${adminTag(adminId)}:${roomTag(roomId)}';

  /// Watches for rooms opening nearby ([enabled]), except this phone's own
  /// ([selfId]) and those of [muted] admins. Also restarts the watch, so it's
  /// called on every launch.
  static Future<void> configure({
    required bool enabled,
    required String selfId,
    required Iterable<String> muted,
  }) =>
      _call('configure', {
        'enabled': enabled,
        'self': adminTag(selfId),
        'muted': [for (final id in muted) adminTag(id)],
      });

  /// Remembers [admin]'s name, so alerts about their rooms can say who it is.
  static Future<void> learn(Member admin) => _call('learn', {'tag': adminTag(admin.id), 'name': admin.name});

  /// No alert for this room: the guest has already seen it in the app.
  static Future<void> markSeen({required String adminId, required String roomId}) =>
      _call('markSeen', {'key': seenKey(adminId: adminId, roomId: roomId)});

  /// What, if anything, keeps alerts from reaching this phone right now.
  /// Null when nothing does (or on platforms without the watch).
  static Future<WatchBlocker?> blocker() async {
    try {
      final h = await _channel.invokeMapMethod<String, Object?>('health');
      if (h == null) return null;
      return switch (h['bluetooth']) {
        'off' => WatchBlocker.bluetoothOff,
        'denied' => WatchBlocker.bluetoothDenied,
        _ => h['notifications'] == false ? WatchBlocker.notificationsOff : null,
      };
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('CallSlot: room watch status unavailable ($e)');
      return null;
    }
  }

  static Future<void> _call(String method, Map<String, Object?> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Not on this platform (or in tests).
    } catch (e) {
      debugPrint('CallSlot: room watch $method failed ($e)');
    }
  }
}
