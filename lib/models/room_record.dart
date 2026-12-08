import 'room_state.dart';

DateTime _dt(Object? v) => DateTime.fromMillisecondsSinceEpoch((v as num).toInt());

/// A room the admin opened, kept on their device with the meeting history,
/// so a room shows in history even when no one joined it (meetings are
/// only recorded once they're done; see [MeetingRecord]).
class RoomRecord {
  const RoomRecord({
    required this.id,
    required this.name,
    required this.openedAt,
    required this.from,
    required this.until,
    this.agenda = '',
    this.closedAt,
    this.guests = 0,
    this.meetings = 0,
  });

  /// The room's id: the same for a room resumed after the app closed.
  final String id;
  final String name;
  final String agenda;
  final DateTime openedAt;

  /// The time the admin said they were available.
  final DateTime from;
  final DateTime until;

  /// When the admin closed it. Null while it's open, and for a room left
  /// open when the app closed (it was there till its time ran out).
  final DateTime? closedAt;

  /// How many people joined its queue, and how many meetings were done.
  final int guests;
  final int meetings;

  /// When it was open for meetings: its available time, cut short if it was
  /// closed early (or before it started).
  DateTime get end => closedAt != null && closedAt!.isBefore(until) ? closedAt! : until;
  DateTime get start => from.isAfter(end) ? end : from;

  /// Grouping key: rooms are told apart by name, as in the meeting history.
  String get nameKey => name.trim().toLowerCase();

  /// [room] as it is now. Counts never go down: the room keeps only its
  /// last hundred finished entries, and the admin can clear them.
  factory RoomRecord.fromState(RoomState room, {RoomRecord? before}) {
    final people = {for (final e in [...room.queue, ...room.history]) e.member.id};
    final done = room.completed.length;
    return RoomRecord(
      id: room.id,
      name: room.name.trim(),
      agenda: room.agenda.trim(),
      openedAt: room.createdAt,
      from: room.availableFrom,
      until: room.availableUntil,
      guests: before == null || people.length > before.guests ? people.length : before.guests,
      meetings: before == null || done > before.meetings ? done : before.meetings,
    );
  }

  RoomRecord closed(DateTime at) => RoomRecord(
        id: id,
        name: name,
        agenda: agenda,
        openedAt: openedAt,
        from: from,
        until: until,
        closedAt: at,
        guests: guests,
        meetings: meetings,
      );

  bool sameAs(RoomRecord o) =>
      o.id == id &&
      o.name == name &&
      o.agenda == agenda &&
      o.openedAt == openedAt &&
      o.from == from &&
      o.until == until &&
      o.closedAt == closedAt &&
      o.guests == guests &&
      o.meetings == meetings;

  Map<String, dynamic> toJson() => {
        'id': id,
        'n': name,
        if (agenda.isNotEmpty) 'ag': agenda,
        'o': openedAt.millisecondsSinceEpoch,
        'f': from.millisecondsSinceEpoch,
        'u': until.millisecondsSinceEpoch,
        if (closedAt != null) 'c': closedAt!.millisecondsSinceEpoch,
        if (guests > 0) 'g': guests,
        if (meetings > 0) 'm': meetings,
      };

  factory RoomRecord.fromJson(Map<String, dynamic> j) => RoomRecord(
        id: j['id'] as String,
        name: (j['n'] as String?) ?? '',
        agenda: (j['ag'] as String?) ?? '',
        openedAt: _dt(j['o']),
        from: _dt(j['f']),
        until: _dt(j['u']),
        closedAt: j['c'] == null ? null : _dt(j['c']),
        guests: (j['g'] as num?)?.toInt() ?? 0,
        meetings: (j['m'] as num?)?.toInt() ?? 0,
      );
}
