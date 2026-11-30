import 'package:flutter/foundation.dart';

import '../models/meeting_record.dart';
import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';

enum LinkStatus { connecting, live, reconnecting, failed, ended }

/// A live connection to a room — either as its host or as a guest.
abstract class RoomSession extends ChangeNotifier {
  RoomState? get state;
  LinkStatus get status;
  Member get self;
  bool get isHost;
  Stream<RoomEvent> get events;

  /// Best-known room id (may be null for a guest before the first sync).
  String? get roomId;

  /// Shown while connecting, before the first state arrives.
  String get displayName;
  String get displayEmoji;

  String get selfId => self.id;

  /// Host clock minus local clock. All timestamps in [RoomState] are host time.
  Duration get clockOffset => Duration.zero;

  /// "Now" on the host's clock.
  DateTime now() => DateTime.now().add(clockOffset);

  /// Convert a host timestamp to this device's clock for display.
  DateTime toLocal(DateTime hostTime) => hostTime.subtract(clockOffset);

  void send(String type, [Map<String, dynamic> payload = const {}]);

  /// Past meetings with this room's admin, newest first. Guests get them from
  /// the host; other people's topics are left out.
  Future<List<MeetingRecord>> fetchHistory();

  /// Leave the room. For the host, [end] closes the room for everyone.
  Future<void> close({bool end = true});
}
