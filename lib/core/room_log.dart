import 'package:flutter/foundation.dart';

import '../models/room_record.dart';
import 'format.dart';

/// Every room the admin has opened, most recently opened first. Kept next to
/// the [MeetingLog] so rooms no one joined still show in history (the owner
/// persists it on change).
class RoomLog extends ChangeNotifier {
  RoomLog([Iterable<RoomRecord> records = const []]) : _records = [...records] {
    _records.sort(_newestFirst);
  }

  static const int limit = 500;

  static int _newestFirst(RoomRecord a, RoomRecord b) => b.openedAt.compareTo(a.openedAt);

  final List<RoomRecord> _records;

  List<RoomRecord> get records => List.unmodifiable(_records);

  RoomRecord? byId(String id) {
    for (final r in _records) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Replaces everything, e.g. with what was saved on disk.
  void load(Iterable<RoomRecord> records) {
    _records
      ..clear()
      ..addAll(records)
      ..sort(_newestFirst);
    if (_records.length > limit) _records.removeRange(limit, _records.length);
    notifyListeners();
  }

  /// Adds a room or replaces the one with the same id. Says nothing if it
  /// hasn't changed, so a busy room doesn't keep saving.
  void upsert(RoomRecord record) {
    final i = _records.indexWhere((r) => r.id == record.id);
    if (i >= 0) {
      if (_records[i].sameAs(record)) return;
      _records[i] = record;
    } else {
      _records
        ..add(record)
        ..sort(_newestFirst);
      if (_records.length > limit) _records.removeRange(limit, _records.length);
    }
    notifyListeners();
  }

  /// The admin closed room [id] at [at].
  void close(String id, DateTime at) {
    final r = byId(id);
    if (r != null && r.closedAt == null) upsert(r.closed(at));
  }

  List<Map<String, dynamic>> toJson() => [for (final r in _records) r.toJson()];

  factory RoomLog.fromJson(List<dynamic> json) => RoomLog([
        for (final r in json)
          if (r is Map) RoomRecord.fromJson(Map<String, dynamic>.from(r)),
      ]);
}

/// How a room no one met in went: "No one joined", "2 joined · no meetings".
String emptyRoomStatus(RoomRecord room) =>
    room.guests == 0 ? 'No one joined' : '${room.guests} joined · no meetings';

/// When [room] was open for meetings, "10:00 – 11:00 AM", or "Closed before
/// 2:00 PM" for one closed before its start time.
String roomOpenTimes(RoomRecord room, {bool use24h = false}) {
  final closed = room.closedAt;
  if (closed != null && closed.isBefore(room.from)) return 'Closed before ${fmtTime(room.from, use24h: use24h)}';
  return fmtTimeRange(room.start, room.end, use24h: use24h);
}
