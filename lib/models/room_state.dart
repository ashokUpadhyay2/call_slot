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
    this.next = '',
  });

  final String id;
  final Member member;

  /// How long the guest asked for. Used for ETAs and to fit the queue into
  /// the admin's available time; meetings themselves are not timed.
  final int minutes;
  final String note;
  final EntryStatus status;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? endedAt;

  /// Tentative next meeting the admin noted after this one, e.g.
  /// "Tomorrow evening · Tue 1 Dec". Empty when none.
  final String next;

  bool get isActive => status == EntryStatus.active;
  bool get isWaiting => status == EntryStatus.waiting;
  bool get isDone => status == EntryStatus.done;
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
    String? next,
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
        next: next ?? this.next,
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
        if (next.isNotEmpty) 'nx': next,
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
        next: (j['nx'] as String?) ?? '',
      );
}

/// A guest asking another guest to trade places in the queue. Takes effect
/// only once the other guest accepts.
///
/// Usually both are in line and swap positions. When the queue is full, a
/// guest who isn't in it can ask for someone's slot instead (a [takeover]):
/// if they agree, the asker takes that place. Asked for part of the slot, its
/// owner keeps the rest, right after the asker; asked for all of it, the
/// owner leaves the queue.
class SwapRequest {
  const SwapRequest({
    required this.id,
    required this.fromEntryId,
    required this.toEntryId,
    required this.fromMemberId,
    required this.toMemberId,
    required this.createdAt,
    this.fromName = '',
    this.minutes = 0,
    this.note = '',
  });

  final String id;

  /// The asker's own slot; null when they aren't in the queue.
  final String? fromEntryId;
  final String toEntryId;
  final String fromMemberId;
  final String toMemberId;
  final DateTime createdAt;

  /// Takeovers only: who is asking, how long they need, and what about. (They
  /// have no queue entry to read these from.)
  final String fromName;
  final int minutes;
  final String note;

  /// Someone outside the queue wants this slot for themselves.
  bool get takeover => fromEntryId == null;

  /// For a takeover of [slot]: the minutes its owner keeps (going right after
  /// the asker), or 0 when the asker takes all of it and the owner leaves.
  int keptFrom(QueueEntry slot) => (slot.minutes - minutes).clamp(0, slot.minutes);

  String get fromFirstName {
    final parts = fromName.trim().split(RegExp(r'\s+'));
    return parts.isEmpty || parts.first.isEmpty ? 'Someone' : parts.first;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'fe': ?fromEntryId,
        'te': toEntryId,
        'fm': fromMemberId,
        'tm': toMemberId,
        'c': createdAt.millisecondsSinceEpoch,
        if (fromName.isNotEmpty) 'fn': fromName,
        if (minutes > 0) 'min': minutes,
        if (note.isNotEmpty) 'note': note,
      };

  factory SwapRequest.fromJson(Map<String, dynamic> j) => SwapRequest(
        id: j['id'] as String,
        fromEntryId: j['fe'] as String?,
        toEntryId: j['te'] as String,
        fromMemberId: j['fm'] as String,
        toMemberId: j['tm'] as String,
        createdAt: _dt(j['c'])!,
        fromName: (j['fn'] as String?) ?? '',
        minutes: (j['min'] as num?)?.toInt() ?? 0,
        note: (j['note'] as String?) ?? '',
      );
}

/// The full, authoritative state of a room. Owned by the host (the admin)
/// and mirrored to every connected device.
class RoomState {
  const RoomState({
    required this.id,
    required this.name,
    required this.emoji,
    required this.meetingWith,
    this.agenda = '',
    required this.host,
    required this.createdAt,
    required this.availableFrom,
    required this.availableMinutes,
    this.online = const [],
    this.queue = const [],
    this.history = const [],
    this.swaps = const [],
    this.revision = 0,
  });

  final String id;
  final String name;
  final String emoji;

  /// Who people are lining up to talk to (e.g. "Priya · Manager"). Rooms
  /// no longer ask for it (they show the admin); kept for older rooms.
  final String meetingWith;

  /// What the room's meetings are about (e.g. "Technical Discussions"),
  /// set when the room is opened. May be empty.
  final String agenda;

  /// The admin running the room.
  final Member host;
  final DateTime createdAt;

  /// When the admin is available for meetings, and for how long. The queue
  /// can never run past the end of this window.
  final DateTime availableFrom;
  final int availableMinutes;

  /// Members currently connected (host first).
  final List<Member> online;

  /// Active entry (if any) first, then waiting entries in order.
  final List<QueueEntry> queue;

  /// Finished / skipped entries, newest first.
  final List<QueueEntry> history;

  /// Pending swap requests between guests.
  final List<SwapRequest> swaps;
  final int revision;

  DateTime get availableUntil => availableFrom.add(Duration(minutes: availableMinutes));

  QueueEntry? get active {
    for (final e in queue) {
      if (e.isActive) return e;
    }
    return null;
  }

  List<QueueEntry> get waiting => [for (final e in queue) if (e.isWaiting) e];

  /// Meetings that were completed (not people who left or were removed).
  List<QueueEntry> get completed => [for (final e in history) if (e.isDone) e];

  QueueEntry? entryOf(String memberId) {
    for (final e in queue) {
      if (e.member.id == memberId) return e;
    }
    return null;
  }

  QueueEntry? entryById(String id) {
    for (final e in queue) {
      if (e.id == id) return e;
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

  /// The first waiting person, when nobody is in a meeting.
  QueueEntry? get upNext => active == null && queue.isNotEmpty ? waiting.firstOrNull : null;

  /// Swap requests other guests have sent to [memberId].
  List<SwapRequest> swapsTo(String memberId) => [for (final s in swaps) if (s.toMemberId == memberId) s];

  /// The swap request [memberId] has sent, if any.
  SwapRequest? swapFrom(String memberId) {
    for (final s in swaps) {
      if (s.fromMemberId == memberId) return s;
    }
    return null;
  }

  /// Estimated start time for each waiting entry, and when the queue clears.
  ///
  /// Nobody starts before the admin is available. A meeting in progress is
  /// assumed to take what was asked for; one that ran past it is assumed to
  /// end "now", pushing everyone behind it back.
  ({Map<String, DateTime> etas, DateTime freeAt}) schedule(DateTime now) {
    var cursor = now;
    final a = active;
    if (a != null) {
      final end = a.plannedEnd;
      if (end != null && end.isAfter(cursor)) cursor = end;
    } else if (availableFrom.isAfter(cursor)) {
      cursor = availableFrom;
    }
    final etas = <String, DateTime>{};
    for (final e in waiting) {
      etas[e.id] = cursor;
      cursor = cursor.add(e.planned);
    }
    return (etas: etas, freeAt: cursor);
  }

  /// Minutes of the admin's available time that nobody has asked for yet.
  /// Rounded, not truncated: seconds ticking by right after the room opens
  /// shouldn't make a full "1 hour" unbookable.
  int minutesLeft(DateTime now) {
    final left = (availableUntil.difference(schedule(now).freeAt).inSeconds / 60).round();
    return left < 0 ? 0 : left;
  }

  /// No one else can join: the queue already fills the available time.
  bool isFull(DateTime now) => minutesLeft(now) < 1;

  bool hasEnded(DateTime now) => !now.isBefore(availableUntil);
  bool hasStarted(DateTime now) => !now.isBefore(availableFrom);

  RoomState copyWith({
    String? name,
    String? emoji,
    String? meetingWith,
    String? agenda,
    Member? host,
    DateTime? availableFrom,
    int? availableMinutes,
    List<Member>? online,
    List<QueueEntry>? queue,
    List<QueueEntry>? history,
    List<SwapRequest>? swaps,
    int? revision,
  }) =>
      RoomState(
        id: id,
        name: name ?? this.name,
        emoji: emoji ?? this.emoji,
        meetingWith: meetingWith ?? this.meetingWith,
        agenda: agenda ?? this.agenda,
        host: host ?? this.host,
        createdAt: createdAt,
        availableFrom: availableFrom ?? this.availableFrom,
        availableMinutes: availableMinutes ?? this.availableMinutes,
        online: online ?? this.online,
        queue: queue ?? this.queue,
        history: history ?? this.history,
        swaps: swaps ?? this.swaps,
        revision: revision ?? this.revision,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'emoji': emoji,
        'with': meetingWith,
        if (agenda.isNotEmpty) 'agenda': agenda,
        'host': host.toJson(),
        'c': createdAt.millisecondsSinceEpoch,
        'af': availableFrom.millisecondsSinceEpoch,
        'am': availableMinutes,
        'online': [for (final m in online) m.toJson()],
        'queue': [for (final e in queue) e.toJson()],
        'history': [for (final e in history) e.toJson()],
        'swaps': [for (final s in swaps) s.toJson()],
        'rev': revision,
      };

  factory RoomState.fromJson(Map<String, dynamic> j) {
    List<Map<String, dynamic>> list(String key) =>
        [for (final e in (j[key] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
    final created = _dt(j['c']) ?? DateTime.now();
    return RoomState(
      id: j['id'] as String,
      name: j['name'] as String,
      emoji: (j['emoji'] as String?) ?? '💬',
      meetingWith: (j['with'] as String?) ?? '',
      agenda: j['agenda'] is String ? j['agenda'] as String : '',
      host: Member.fromJson(Map<String, dynamic>.from(j['host'] as Map)),
      createdAt: created,
      // Rooms saved by older versions had no window: treat them as open for
      // a few hours from when they were created.
      availableFrom: _dt(j['af']) ?? created,
      availableMinutes: (j['am'] as num?)?.toInt() ?? 240,
      online: [for (final m in list('online')) Member.fromJson(m)],
      queue: [for (final e in list('queue')) QueueEntry.fromJson(e)],
      history: [for (final e in list('history')) QueueEntry.fromJson(e)],
      swaps: [for (final s in list('swaps')) SwapRequest.fromJson(s)],
      revision: (j['rev'] as num?)?.toInt() ?? 0,
    );
  }
}
