import 'room_state.dart';

DateTime _dt(Object? v) => DateTime.fromMillisecondsSinceEpoch((v as num).toInt());

/// A completed meeting, kept on the admin's device across rooms and days.
/// Guests are identified by the name they gave; there are no guest accounts.
class MeetingRecord {
  const MeetingRecord({
    required this.id,
    required this.guestId,
    required this.guestName,
    required this.roomName,
    required this.meetingWith,
    required this.minutes,
    required this.startedAt,
    required this.endedAt,
    this.agenda = '',
    this.note = '',
    this.next = '',
  });

  /// Same id as the [QueueEntry] it came from.
  final String id;
  final String guestId;
  final String guestName;
  final String roomName;
  final String meetingWith;

  /// The room's agenda (e.g. "Technical Discussions"); may be empty.
  final String agenda;

  /// Time the guest asked for.
  final int minutes;
  final DateTime startedAt;
  final DateTime endedAt;
  final String note;

  /// Tentative next meeting, e.g. "Next week · Mon 7 Dec".
  final String next;

  Duration get actual => endedAt.difference(startedAt);

  /// Grouping key: history is shown against guest names.
  String get nameKey => guestName.trim().toLowerCase();

  /// [clockOffset] (host minus local) turns the host's times into this
  /// device's, for a guest keeping its own copy.
  factory MeetingRecord.fromEntry(QueueEntry e, RoomState room, {Duration clockOffset = Duration.zero}) => MeetingRecord(
        id: e.id,
        guestId: e.member.id,
        guestName: e.member.name,
        roomName: room.name,
        meetingWith: room.meetingWith.trim().isEmpty ? room.host.name : room.meetingWith,
        agenda: room.agenda.trim(),
        minutes: e.minutes,
        startedAt: e.startedAt!.subtract(clockOffset),
        endedAt: e.endedAt!.subtract(clockOffset),
        note: e.note,
        next: e.next,
      );

  MeetingRecord copyWith({String? next, String? note}) => MeetingRecord(
        id: id,
        guestId: guestId,
        guestName: guestName,
        roomName: roomName,
        meetingWith: meetingWith,
        agenda: agenda,
        minutes: minutes,
        startedAt: startedAt,
        endedAt: endedAt,
        note: note ?? this.note,
        next: next ?? this.next,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'gid': guestId,
        'g': guestName,
        'r': roomName,
        'w': meetingWith,
        if (agenda.isNotEmpty) 'ag': agenda,
        'min': minutes,
        'st': startedAt.millisecondsSinceEpoch,
        'en': endedAt.millisecondsSinceEpoch,
        if (note.isNotEmpty) 'note': note,
        if (next.isNotEmpty) 'nx': next,
      };

  factory MeetingRecord.fromJson(Map<String, dynamic> j) => MeetingRecord(
        id: j['id'] as String,
        guestId: (j['gid'] as String?) ?? '',
        guestName: (j['g'] as String?) ?? 'Guest',
        roomName: (j['r'] as String?) ?? '',
        meetingWith: (j['w'] as String?) ?? '',
        agenda: (j['ag'] as String?) ?? '',
        minutes: (j['min'] as num?)?.toInt() ?? 0,
        startedAt: _dt(j['st']),
        endedAt: _dt(j['en']),
        note: (j['note'] as String?) ?? '',
        next: (j['nx'] as String?) ?? '',
      );
}
