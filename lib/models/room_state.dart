import 'member.dart';

enum EntryStatus { waiting, active, done, skipped, left }

DateTime? _dt(Object? v) => v == null ? null : DateTime.fromMillisecondsSinceEpoch((v as num).toInt());

/// One person's slot in the queue.
class QueueEntry {
  const QueueEntry({
    required this.id,
    required this.member,
    required this.minutes,
    required this.createdAt,
    this.note = '',
    this.status = EntryStatus.waiting,
    this.startedAt,
    this.endedAt,
  });

  final String id;
  final Member member;

  /// Estimated length of the conversation.
  final int minutes;
  final String note;
  final EntryStatus status;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? endedAt;

  bool get isActive => status == EntryStatus.active;
  bool get isWaiting => status == EntryStatus.waiting;
  Duration get planned => Duration(minutes: minutes);
  DateTime? get plannedEnd => startedAt?.add(planned);
  Duration? get actual =>
      (startedAt != null && endedAt != null) ? endedAt!.difference(startedAt!) : null;

  QueueEntry copyWith({
    Member? member,
    int? minutes,
    String? note,
    EntryStatus? status,
    DateTime? startedAt,
    DateTime? endedAt,
  }) =>
      QueueEntry(
        id: id,
        member: member ?? this.member,
        minutes: minutes ?? this.minutes,
        note: note ?? this.note,
        status: status ?? this.status,
        createdAt: createdAt,
        startedAt: startedAt ?? this.startedAt,
        endedAt: endedAt ?? this.endedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'm': member.toJson(),
        'min': minutes,
        'note': note,
        's': status.name,
        'c': createdAt.millisecondsSinceEpoch,
        if (startedAt != null) 'st': startedAt!.millisecondsSinceEpoch,
        if (endedAt != null) 'en': endedAt!.millisecondsSinceEpoch,
      };

  factory QueueEntry.fromJson(Map<String, dynamic> j) => QueueEntry(
        id: j['id'] as String,
        member: Member.fromJson(Map<String, dynamic>.from(j['m'] as Map)),
        minutes: (j['min'] as num).toInt(),
        note: (j['note'] as String?) ?? '',
        status: EntryStatus.values.asNameMap()[j['s']] ?? EntryStatus.waiting,
        createdAt: _dt(j['c'])!,
        startedAt: _dt(j['st']),
        endedAt: _dt(j['en']),
      );
}

/// The full, authoritative state of a room. Owned by the host and mirrored
/// to every connected device.
class RoomState {
  const RoomState({
    required this.id,
    required this.name,
    required this.emoji,
    required this.meetingWith,
    required this.host,
    required this.createdAt,
    this.online = const [],
    this.queue = const [],
    this.history = const [],
    this.revision = 0,
  });

  final String id;
  final String name;
  final String emoji;

  /// Who people are lining up to talk to (e.g. "Priya · Manager").
  final String meetingWith;
  final Member host;
  final DateTime createdAt;

  /// Members currently connected (host first).
  final List<Member> online;

  /// Active entry (if any) first, then waiting entries in order.
  final List<QueueEntry> queue;

  /// Finished / skipped entries, newest first.
  final List<QueueEntry> history;
  final int revision;

  QueueEntry? get active {
    for (final e in queue) {
      if (e.isActive) return e;
    }
    return null;
  }

  List<QueueEntry> get waiting => [for (final e in queue) if (e.isWaiting) e];

  QueueEntry? entryOf(String memberId) {
    for (final e in queue) {
      if (e.member.id == memberId) return e;
    }
    return null;
  }

  /// 1-based position among waiting entries.
  int? positionOf(String memberId) {
    final w = waiting;
    for (var i = 0; i < w.length; i++) {
      if (w[i].member.id == memberId) return i + 1;
    }
    return null;
  }

  /// The first waiting person, when nobody is in session.
  QueueEntry? get upNext => active == null && queue.isNotEmpty ? waiting.firstOrNull : null;

  /// Estimated start time for each waiting entry, and when the room frees up.
  /// Overtime pushes everyone back: an active session that ran past its
  /// estimate is assumed to end "now".
  ({Map<String, DateTime> etas, DateTime freeAt}) schedule(DateTime now) {
    var cursor = now;
    final a = active;
    if (a != null && a.plannedEnd != null && a.plannedEnd!.isAfter(now)) {
      cursor = a.plannedEnd!;
    }
    final etas = <String, DateTime>{};
    for (final e in waiting) {
      etas[e.id] = cursor;
      cursor = cursor.add(e.planned);
    }
    return (etas: etas, freeAt: cursor);
  }

  RoomState copyWith({
    String? name,
    String? emoji,
    String? meetingWith,
    Member? host,
    List<Member>? online,
    List<QueueEntry>? queue,
    List<QueueEntry>? history,
    int? revision,
  }) =>
      RoomState(
        id: id,
        name: name ?? this.name,
        emoji: emoji ?? this.emoji,
        meetingWith: meetingWith ?? this.meetingWith,
        host: host ?? this.host,
        createdAt: createdAt,
        online: online ?? this.online,
        queue: queue ?? this.queue,
        history: history ?? this.history,
        revision: revision ?? this.revision,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'emoji': emoji,
        'with': meetingWith,
        'host': host.toJson(),
        'c': createdAt.millisecondsSinceEpoch,
        'online': [for (final m in online) m.toJson()],
        'queue': [for (final e in queue) e.toJson()],
        'history': [for (final e in history) e.toJson()],
        'rev': revision,
      };

  factory RoomState.fromJson(Map<String, dynamic> j) {
    List<Map<String, dynamic>> list(String key) =>
        [for (final e in (j[key] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
    return RoomState(
      id: j['id'] as String,
      name: j['name'] as String,
      emoji: (j['emoji'] as String?) ?? '💬',
      meetingWith: (j['with'] as String?) ?? '',
      host: Member.fromJson(Map<String, dynamic>.from(j['host'] as Map)),
      createdAt: _dt(j['c']) ?? DateTime.now(),
      online: [for (final m in list('online')) Member.fromJson(m)],
      queue: [for (final e in list('queue')) QueueEntry.fromJson(e)],
      history: [for (final e in list('history')) QueueEntry.fromJson(e)],
      revision: (j['rev'] as num?)?.toInt() ?? 0,
    );
  }
}
