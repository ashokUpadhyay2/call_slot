import 'package:flutter/foundation.dart';

import '../models/meeting_record.dart';

/// Every completed meeting, newest first. Lives on the admin's device and
/// survives rooms ending and app restarts (the owner persists it on change).
class MeetingLog extends ChangeNotifier {
  MeetingLog([Iterable<MeetingRecord> records = const []]) : _records = [...records] {
    _records.sort((a, b) => b.endedAt.compareTo(a.endedAt));
  }

  static const int limit = 2000;

  final List<MeetingRecord> _records;

  List<MeetingRecord> get records => List.unmodifiable(_records);

  MeetingRecord? byId(String id) {
    for (final r in _records) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Replaces everything, e.g. with what was saved on disk.
  void load(Iterable<MeetingRecord> records) {
    _records
      ..clear()
      ..addAll(records)
      ..sort((a, b) => b.endedAt.compareTo(a.endedAt));
    if (_records.length > limit) _records.removeRange(limit, _records.length);
    notifyListeners();
  }

  /// Adds a meeting or replaces the one with the same id.
  void upsert(MeetingRecord record) {
    final i = _records.indexWhere((r) => r.id == record.id);
    if (i >= 0) {
      _records[i] = record;
    } else {
      _records.add(record);
      _records.sort((a, b) => b.endedAt.compareTo(a.endedAt));
      if (_records.length > limit) _records.removeRange(limit, _records.length);
    }
    notifyListeners();
  }

  void setNext(String id, String next) {
    final i = _records.indexWhere((r) => r.id == id);
    if (i < 0 || _records[i].next == next) return;
    _records[i] = _records[i].copyWith(next: next);
    notifyListeners();
  }

  List<Map<String, dynamic>> toJson() => [for (final r in _records) r.toJson()];

  factory MeetingLog.fromJson(List<dynamic> json) => MeetingLog([
        for (final r in json)
          if (r is Map) MeetingRecord.fromJson(Map<String, dynamic>.from(r)),
      ]);
}

/// Meetings grouped by guest name (case-insensitive), most recent guest first.
List<({String name, List<MeetingRecord> meetings})> groupByGuest(Iterable<MeetingRecord> records) {
  final groups = <String, List<MeetingRecord>>{};
  for (final r in records) {
    (groups[r.nameKey] ??= []).add(r);
  }
  final out = [
    for (final list in groups.values)
      (name: (list..sort((a, b) => b.endedAt.compareTo(a.endedAt))).first.guestName.trim(), meetings: list),
  ];
  out.sort((a, b) => b.meetings.first.endedAt.compareTo(a.meetings.first.endedAt));
  return out;
}
