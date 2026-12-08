import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'format.dart';
import 'ids.dart';
import 'over_time.dart';

class EngineResult {
  const EngineResult({this.changed = false, this.events = const [], this.error});

  final bool changed;
  final List<RoomEvent> events;
  final String? error;

  static const none = EngineResult();
}

/// Pure, deterministic queue logic. Only the host (the admin who created the
/// room) runs this; everyone else receives the resulting [RoomState].
///
/// Rules:
///  * Guests join the queue with the time they need; the queue can never run
///    past the end of the admin's available time.
///  * Only the admin starts meetings and marks them complete.
///  * Guests can trade places with each other, but only when both agree.
///    When the queue is full, a guest outside it can ask for someone's slot.
///  * When a meeting ends, the next person in line goes straight in.
///  * The admin can call in anyone in the room who isn't in line (often
///    someone whose meeting already ended): straight away when no meeting is
///    in progress, otherwise next (see [pullMinutes]).
///  * A meeting running past the time asked for is announced to the admin
///    and that guest, again every minute until it ends (see [OverTime]).
///  * When the admin's available time runs out with people still in the
///    room's queue, everyone involved is told (see [checkTime]).
class RoomEngine {
  RoomEngine(RoomState initial, {DateTime? now})
      : _state = initial.copyWith(online: [initial.host]) {
    final at = now ?? DateTime.now();
    // A room restored after its time ran out has nothing left to announce.
    if (initial.hasEnded(at)) _timeUpFor = initial.availableUntil;
    // A meeting already over its time when the room closed picks up its
    // reminders from the next one due, without repeating the missed ones.
    final a = initial.active;
    final due = activeDueAt;
    if (a != null && due != null && !at.isBefore(due)) {
      _overTimeFor = _overTimeKey(a);
      _overTimeSent = OverTime.dueBy(due, at);
    }
  }

  RoomState _state;
  RoomState get state => _state;

  /// The end of availability that [checkTime] last announced.
  DateTime? _timeUpFor;

  /// The meeting (and length asked for) [checkTime] last said had run over,
  /// and how many reminders about it have gone out.
  String? _overTimeFor;
  int _overTimeSent = 0;

  /// Asking for more time and running past that too is announced again.
  static String _overTimeKey(QueueEntry a) => '${a.id}:${a.minutes}';

  /// When the meeting in progress reaches the time its guest asked for.
  DateTime? get activeDueAt {
    final a = _state.active;
    final started = a?.startedAt;
    return started?.add(Duration(minutes: a!.minutes));
  }

  /// When the next over-time reminder for the meeting in progress is due:
  /// [activeDueAt] for the first, then every [OverTime.every].
  DateTime? get nextOverTimeAt {
    final a = _state.active;
    final due = activeDueAt;
    if (a == null || due == null) return null;
    final sent = _overTimeFor == _overTimeKey(a) ? _overTimeSent : 0;
    return OverTime.at(due, sent + 1);
  }

  static const int minMinutes = 1;
  static const int maxMinutes = 240;
  static const int minWindowMinutes = 15;
  static const int maxWindowMinutes = 12 * 60;
  static const int historyLimit = 100;

  /// How far in the past a start time may be and still count as "now": the
  /// time picker steps in 5 minutes, and a sheet can sit open for a while.
  static const Duration startGrace = Duration(minutes: 5);

  bool isOnline(String memberId) => _state.online.any((m) => m.id == memberId);

  /// Replace the online roster. The host is always online and listed first.
  /// Also refreshes names on queue entries if someone edited their profile.
  void setOnline(Iterable<Member> members) {
    final byId = <String, Member>{_state.host.id: _state.host};
    for (final m in members) {
      byId[m.id] = m;
    }
    final host = byId[_state.host.id]!;
    final queue = [
      for (final e in _state.queue)
        if (byId[e.member.id] case final m? when m != e.member) e.copyWith(member: m) else e,
    ];
    _state = _state.copyWith(
      host: host,
      online: [host, ...byId.values.where((m) => m.id != host.id)],
      queue: queue,
      revision: _state.revision + 1,
    );
  }

  EngineResult apply(String actorId, Map<String, dynamic> msg, DateTime now) {
    final type = msg['t'] as String?;
    final isHost = actorId == _state.host.id;
    final id = msg['id'] as String?;
    final entry = id == null ? null : _state.entryById(id);
    final upBefore = _state.upNext?.id;

    final EngineResult result = switch (type) {
      'join' => _join(actorId, isHost, msg, now),
      'leave' => _leave(actorId, isHost, entry, now),
      'start' => _start(isHost, entry, now),
      'pull' => _pull(isHost, msg, now),
      'finish' => _finish(actorId, isHost, entry, now),
      'move' => _move(actorId, isHost, entry, msg),
      'edit' => _edit(actorId, isHost, entry, msg, now),
      'swap_request' => _swapRequest(actorId, isHost, entry, msg, now),
      'swap_respond' => _swapRespond(actorId, msg, now),
      'swap_cancel' => _swapCancel(actorId, isHost, msg),
      'set_window' => _setWindow(actorId, isHost, msg, now),
      'clear_history' => isHost
          ? _commit(() => _state = _state.copyWith(history: const []))
          : _err('Only the admin can clear history.'),
      _ => _err('Unknown action.'),
    };

    if (result.changed) _pruneSwaps();

    // Whenever the admin becomes available with a new person at the front,
    // let them know they're next.
    final up = _state.upNext;
    if (result.changed && type != 'join' && up != null && up.id != upBefore) {
      return EngineResult(changed: true, events: [
        ...result.events,
        RoomEvent(
          kind: 'called',
          title: '${up.member.firstName} is next',
          subtitle: '${_with()} is available',
          actorId: actorId,
          targetId: up.member.id,
        ),
      ]);
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Queue

  EngineResult _join(String actorId, bool isHost, Map<String, dynamic> msg, DateTime now) {
    if (isHost) return _err('You’re the admin here — guests join your queue.');
    final actor = _member(actorId);
    if (actor == null) return _err('You are not connected to this room.');
    if (_state.entryOf(actorId) != null) return _err("You're already in the queue.");
    if (_state.hasEnded(now)) return _err('${_with()} is no longer available today.');
    final minutes = _minutes(msg['minutes']);
    final left = _state.minutesLeft(now);
    if (minutes > left) return _err(_noRoom(left));
    final entry = QueueEntry(
      id: newId(8),
      member: actor,
      minutes: minutes,
      note: _note(msg['note']),
      createdAt: now,
    );
    _commit(() => _state = _state.copyWith(queue: [..._state.queue, entry]));
    final pos = _state.positionOf(actorId)!;
    final first = _state.active == null && pos == 1;
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'joined',
        title: first ? '${actor.firstName} is first in line' : '${actor.firstName} joined the queue',
        subtitle: first ? '$minutes min requested' : '#$pos in line · $minutes min',
        actorId: actorId,
        targetId: actorId,
      ),
    ]);
  }

  EngineResult _leave(String actorId, bool isHost, QueueEntry? entry, DateTime now) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!isHost && entry.member.id != actorId) return _err('Only the admin can remove other people.');
    if (entry.isActive) {
      if (isHost) return _finish(actorId, isHost, entry, now);
      return _err('Your meeting is in progress — ${_with()} will mark it complete.');
    }
    final self = entry.member.id == actorId;
    final updated = entry.copyWith(status: self ? EntryStatus.left : EntryStatus.skipped, endedAt: now);
    _commit(() => _state = _state.copyWith(
          queue: _state.queue.where((e) => e.id != entry.id).toList(),
          history: _pushHistory(updated),
        ));
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: self ? 'left' : 'removed',
        title: self
            ? '${entry.member.firstName} left the queue'
            : '${entry.member.firstName} was removed from the queue',
        actorId: actorId,
        targetId: entry.member.id,
      ),
    ]);
  }

  EngineResult _start(bool isHost, QueueEntry? entry, DateTime now) {
    if (!isHost) return _err('Only the admin can start meetings.');
    if (entry == null) return _err('That spot no longer exists.');
    if (!entry.isWaiting) return _err('That meeting already started.');
    final active = _state.active;
    if (active != null) return _err('You’re still in a meeting with ${active.member.firstName}.');
    final started = entry.copyWith(status: EntryStatus.active, startedAt: now);
    _commit(() => _state = _state.copyWith(
          queue: [started, ..._state.queue.where((e) => e.id != entry.id)],
        ));
    return EngineResult(changed: true, events: [_started(entry)]);
  }

  /// How long a meeting the admin calls [memberId] in for lasts: what they
  /// asked for last time in this room, or [pullDefaultMinutes], cut down to
  /// the available time nobody has booked. Below [minMinutes] there's no
  /// room for it. Someone already in line keeps their own time.
  static int pullMinutes(RoomState st, String memberId, DateTime now) {
    final current = st.entryOf(memberId);
    if (current != null) return current.minutes;
    final last = st.completed.where((e) => e.member.id == memberId).firstOrNull;
    final want = last?.minutes ?? pullDefaultMinutes;
    final left = st.minutesLeft(now);
    return want < left ? want : left;
  }

  static const int pullDefaultMinutes = 15;

  /// The admin calls someone in the room in (`{'member': id}`): someone not
  /// in line gets a meeting of [pullMinutes], someone waiting keeps theirs.
  /// It starts now if no meeting is in progress, or goes first in line.
  EngineResult _pull(bool isHost, Map<String, dynamic> msg, DateTime now) {
    if (!isHost) return _err('Only the admin can call someone in.');
    final id = msg['member'];
    if (id is! String || id == _state.host.id) return _err('Choose someone in the room to call in.');
    final member = _member(id);
    if (member == null) return _err('They’re not in the room right now.');
    final current = _state.entryOf(id);
    if (current != null && current.isActive) return _err('${member.firstName} is already in a meeting.');
    final active = _state.active;
    final waiting = _state.waiting;
    if (active != null && current != null && waiting.first.id == current.id) return EngineResult.none;
    final QueueEntry entry;
    if (current != null) {
      entry = current;
    } else {
      final minutes = pullMinutes(_state, id, now);
      if (minutes < minMinutes) {
        return _err('Your available time is booked up. Extend it to call ${member.firstName} in.');
      }
      final last = _state.completed.where((e) => e.member.id == id).firstOrNull;
      entry = QueueEntry(id: newId(8), member: member, minutes: minutes, note: last?.note ?? '', createdAt: now);
    }
    final others = waiting.where((e) => e.id != entry.id);
    _commit(() => _state = _state.copyWith(
          queue: active == null
              ? [entry.copyWith(status: EntryStatus.active, startedAt: now), ...others]
              : [active, entry, ...others],
        ));
    final back = _state.completed.any((e) => e.member.id == id);
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: active == null ? 'pulled_in' : 'pulled_next',
        title: '${member.firstName} was called ${back ? 'back ' : ''}in',
        subtitle: active == null
            ? 'Meeting ${_with()} now · ${fmtMinutes(entry.minutes)}'
            : 'Next, after ${active.member.firstName} · ${fmtMinutes(entry.minutes)}',
        actorId: _state.host.id,
        targetId: id,
      ),
    ]);
  }

  RoomEvent _started(QueueEntry e) => RoomEvent(
        kind: 'started',
        title: '${e.member.firstName} is meeting ${_with()}',
        subtitle: '${e.minutes} min requested',
        actorId: _state.host.id,
        targetId: e.member.id,
      );

  /// Ends the meeting in progress. Whoever is first in line goes straight
  /// in: the admin doesn't have to start each meeting by hand.
  EngineResult _finish(String actorId, bool isHost, QueueEntry? entry, DateTime now) {
    if (!isHost) return _err('Only the admin can mark a meeting complete.');
    if (entry == null) return _err('That spot no longer exists.');
    if (!entry.isActive) return _err('That meeting is not in progress.');
    final done = entry.copyWith(status: EntryStatus.done, endedAt: now);
    final rest = _state.queue.where((e) => e.id != entry.id).toList();
    final next = rest.where((e) => e.isWaiting).firstOrNull;
    _commit(() => _state = _state.copyWith(
          queue: next == null
              ? rest
              : [
                  next.copyWith(status: EntryStatus.active, startedAt: now),
                  ...rest.where((e) => e.id != next.id),
                ],
          history: _pushHistory(done),
        ));
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'finished',
        title: '${entry.member.firstName}’s meeting is complete',
        subtitle: 'Took ${fmtElapsed(done.actual!)} · asked for ${fmtMinutes(entry.minutes)}',
        actorId: actorId,
        targetId: entry.member.id,
      ),
      if (next != null) _started(next),
    ]);
  }

  EngineResult _move(String actorId, bool isHost, QueueEntry? entry, Map<String, dynamic> msg) {
    if (entry == null || !entry.isWaiting) return _err('Only waiting spots can move.');
    final delta = (msg['delta'] as num?)?.toInt() ?? 0;
    if (delta == 0) return EngineResult.none;
    final self = entry.member.id == actorId;
    if (!isHost && (!self || delta < 0)) {
      return _err('Only the admin can move people ahead. Ask someone to swap instead.');
    }
    final waiting = _state.waiting;
    final from = waiting.indexWhere((e) => e.id == entry.id);
    final to = (from + delta).clamp(0, waiting.length - 1);
    if (from == to) return EngineResult.none;
    waiting
      ..removeAt(from)
      ..insert(to, entry);
    final active = _state.active;
    _commit(() => _state = _state.copyWith(queue: [?active, ...waiting]));
    final passed = waiting[from];
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'moved',
        title: self && !isHost
            ? '${entry.member.firstName} let ${passed.member.firstName} go first'
            : '${entry.member.firstName} moved to #${to + 1}',
        actorId: actorId,
        targetId: entry.member.id,
      ),
    ]);
  }

  EngineResult _edit(String actorId, bool isHost, QueueEntry? entry, Map<String, dynamic> msg, DateTime now) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!isHost && entry.member.id != actorId) return _err('Only the admin can change this.');
    final minutes = msg.containsKey('minutes') ? _minutes(msg['minutes']) : entry.minutes;
    final extra = minutes - entry.minutes;
    if (extra > 0) {
      final left = _state.minutesLeft(now);
      if (extra > left) return _err(_noRoom(left, extending: true));
    }
    _replace(entry.copyWith(
      minutes: minutes,
      note: msg.containsKey('note') ? _note(msg['note']) : null,
    ));
    return const EngineResult(changed: true);
  }

  // ---------------------------------------------------------------------------
  // Swaps between guests

  EngineResult _swapRequest(
    String actorId,
    bool isHost,
    QueueEntry? target,
    Map<String, dynamic> msg,
    DateTime now,
  ) {
    if (isHost) return _err('As the admin, just move people directly.');
    final mine = _state.entryOf(actorId);
    if (mine == null) return _takeoverRequest(actorId, target, msg, now);
    if (!mine.isWaiting) return _err('Your meeting has already started.');
    if (target == null || !target.isWaiting) return _err('That slot can’t be swapped right now.');
    if (target.id == mine.id) return EngineResult.none;

    // They already asked us: that's agreement from both sides.
    for (final s in _state.swaps) {
      if (s.fromEntryId == target.id && s.toEntryId == mine.id) {
        return _doSwap(s, actorId);
      }
    }
    final request = SwapRequest(
      id: newId(8),
      fromEntryId: mine.id,
      toEntryId: target.id,
      fromMemberId: actorId,
      toMemberId: target.member.id,
      createdAt: now,
    );
    _commit(() => _state = _state.copyWith(swaps: [
          // One outgoing request at a time; a new one replaces the old.
          ..._state.swaps.where((s) => s.fromMemberId != actorId),
          request,
        ]));
    final w = _state.waiting;
    final a = w.indexWhere((e) => e.id == mine.id) + 1;
    final b = w.indexWhere((e) => e.id == target.id) + 1;
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'swap_request',
        title: '${mine.member.firstName} wants to swap slots',
        subtitle: 'You’d move from #$b to #$a',
        actorId: actorId,
        targetId: target.member.id,
      ),
    ]);
  }

  /// Someone who isn't in line asks for [target]'s slot, because the queue
  /// has no room left for the time they need.
  EngineResult _takeoverRequest(String actorId, QueueEntry? target, Map<String, dynamic> msg, DateTime now) {
    final actor = _member(actorId);
    if (actor == null) return _err('You are not connected to this room.');
    if (_state.hasEnded(now)) return _err('${_with()} is no longer available today.');
    if (target == null || !target.isWaiting) return _err('That slot can’t be taken over right now.');
    final minutes = msg.containsKey('minutes') ? _minutes(msg['minutes']) : target.minutes;
    final left = _state.minutesLeft(now);
    if (minutes <= left) return _err('There’s still room for ${fmtMinutes(minutes)} — join the queue instead.');
    final fits = left + target.minutes;
    if (minutes > fits) {
      return _err('Only ${fmtMinutes(fits)} would fit in ${target.member.firstName}’s slot.');
    }
    final request = SwapRequest(
      id: newId(8),
      fromEntryId: null,
      toEntryId: target.id,
      fromMemberId: actorId,
      toMemberId: target.member.id,
      createdAt: now,
      fromName: actor.name,
      minutes: minutes,
      note: _note(msg['note']),
    );
    _commit(() => _state = _state.copyWith(swaps: [
          ..._state.swaps.where((s) => s.fromMemberId != actorId),
          request,
        ]));
    final pos = _state.positionOf(target.member.id) ?? 0;
    final keeps = target.minutes - minutes;
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'swap_request',
        title: keeps > 0
            ? '${actor.firstName} asks for ${fmtMinutes(minutes)} of your slot'
            : '${actor.firstName} wants your slot',
        subtitle: keeps > 0
            ? 'They’d take #$pos for ${fmtMinutes(minutes)} · you’d go next with ${fmtMinutes(keeps)}'
            : 'They’d take #$pos and you’d leave the queue',
        actorId: actorId,
        targetId: target.member.id,
      ),
    ]);
  }

  EngineResult _swapRespond(String actorId, Map<String, dynamic> msg, DateTime now) {
    final req = _swap(msg['id']);
    if (req == null) return _err('That swap request is no longer open.');
    if (req.toMemberId != actorId) return _err('That swap request isn’t for you.');
    if (msg['accept'] == true) return req.takeover ? _doTakeover(req, actorId, now) : _doSwap(req, actorId);
    _commit(() => _state = _state.copyWith(swaps: _state.swaps.where((s) => s.id != req.id).toList()));
    final responder = _member(actorId)?.firstName ?? 'They';
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'swap_declined',
        title: '$responder declined your swap',
        subtitle: 'You keep your spot',
        actorId: actorId,
        targetId: req.fromMemberId,
      ),
    ]);
  }

  EngineResult _swapCancel(String actorId, bool isHost, Map<String, dynamic> msg) {
    final req = _swap(msg['id']);
    if (req == null) return EngineResult.none;
    if (!isHost && req.fromMemberId != actorId) return _err('Only the person who asked can cancel.');
    return _commit(() => _state = _state.copyWith(swaps: _state.swaps.where((s) => s.id != req.id).toList()));
  }

  EngineResult _doSwap(SwapRequest req, String actorId) {
    final a = _state.entryById(req.fromEntryId!);
    final b = _state.entryById(req.toEntryId);
    if (a == null || b == null || !a.isWaiting || !b.isWaiting) {
      _commit(() => _state = _state.copyWith(swaps: _state.swaps.where((s) => s.id != req.id).toList()));
      return const EngineResult(changed: true, error: 'One of those slots has already moved on.');
    }
    final waiting = _state.waiting;
    final i = waiting.indexWhere((e) => e.id == a.id);
    final j = waiting.indexWhere((e) => e.id == b.id);
    waiting[i] = b;
    waiting[j] = a;
    final active = _state.active;
    _commit(() => _state = _state.copyWith(
          queue: [?active, ...waiting],
          swaps: _state.swaps.where((s) => s.id != req.id).toList(),
        ));
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'swapped',
        title: '${a.member.firstName} and ${b.member.firstName} swapped slots',
        subtitle: '${a.member.firstName} is now #${j + 1} · ${b.member.firstName} is #${i + 1}',
        actorId: actorId,
        targetId: req.fromMemberId,
      ),
    ]);
  }

  /// The asker takes over the slot, with the time they asked for.
  ///  * Asked for part of it (15 of a 40-minute slot): the asker goes first,
  ///    and the owner keeps the rest (25 minutes), right behind them.
  ///  * Asked for all of it (or more, using time still free): the owner
  ///    leaves the queue.
  EngineResult _doTakeover(SwapRequest req, String actorId, DateTime now) {
    EngineResult gone(String message) {
      _commit(() => _state = _state.copyWith(swaps: _state.swaps.where((s) => s.id != req.id).toList()));
      return EngineResult(changed: true, error: message);
    }

    final slot = _state.entryById(req.toEntryId);
    if (slot == null || !slot.isWaiting) return gone('Your slot has already moved on.');
    if (_state.entryOf(req.fromMemberId) != null) return gone('${req.fromFirstName} is already in the queue.');
    if (req.minutes > _state.minutesLeft(now) + slot.minutes) {
      return gone('${req.fromFirstName}’s ${fmtMinutes(req.minutes)} no longer fits in your slot.');
    }
    final member = _member(req.fromMemberId) ?? Member(id: req.fromMemberId, name: req.fromName);
    final taken = QueueEntry(
      id: newId(8),
      member: member,
      minutes: req.minutes,
      note: req.note,
      createdAt: now,
    );
    final keeps = slot.minutes - req.minutes;
    if (keeps > 0) {
      // Part of the slot: the owner keeps their place in line (same entry,
      // note and any swap requests) with what's left, right after the asker.
      final rest = slot.copyWith(minutes: keeps);
      _commit(() => _state = _state.copyWith(
            queue: [
              for (final e in _state.queue)
                if (e.id == slot.id) ...[taken, rest] else e,
            ],
            swaps: _state.swaps.where((s) => s.id != req.id).toList(),
          ));
      final pos = _state.positionOf(member.id) ?? 0;
      return EngineResult(changed: true, events: [
        RoomEvent(
          kind: 'swapped_in',
          title: '${member.firstName} took ${fmtMinutes(req.minutes)} of ${slot.member.firstName}’s slot',
          subtitle: '${member.firstName} is now #$pos · ${slot.member.firstName} is next with ${fmtMinutes(keeps)}',
          actorId: actorId,
          targetId: member.id,
        ),
      ]);
    }
    _commit(() => _state = _state.copyWith(
          queue: [for (final e in _state.queue) e.id == slot.id ? taken : e],
          history: _pushHistory(slot.copyWith(status: EntryStatus.left, endedAt: now)),
          swaps: _state.swaps.where((s) => s.id != req.id).toList(),
        ));
    final pos = _state.positionOf(member.id) ?? 0;
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'swapped_in',
        title: '${member.firstName} took ${slot.member.firstName}’s slot',
        subtitle: '${member.firstName} is now #$pos · ${slot.member.firstName} left the queue',
        actorId: actorId,
        targetId: member.id,
      ),
    ]);
  }

  /// Drops requests whose slots are gone or no longer waiting, and takeovers
  /// whose asker has since got into the queue some other way.
  void _pruneSwaps() {
    if (_state.swaps.isEmpty) return;
    bool waiting(String id) => _state.entryById(id)?.isWaiting ?? false;
    final kept = [
      for (final s in _state.swaps)
        if (waiting(s.toEntryId) &&
            (s.takeover ? _state.entryOf(s.fromMemberId) == null : waiting(s.fromEntryId!)))
          s,
    ];
    if (kept.length != _state.swaps.length) _state = _state.copyWith(swaps: kept);
  }

  // ---------------------------------------------------------------------------
  // Time

  /// Call regularly (the host does, right when each reminder is due and when
  /// availability ends). Returns:
  ///  * `over_time` when the meeting in progress runs past the time its
  ///    guest asked for — for the admin and that guest — and again every
  ///    [OverTime.every] until it ends (see [nextOverTimeAt]). Reminders
  ///    missed while the host was asleep collapse into the latest one;
  ///  * `time_up` once the admin's available time is over while someone is
  ///    still in a meeting or waiting — for everyone, once per window.
  EngineResult checkTime(DateTime now) {
    final events = [?_checkOverTime(now), ?_checkTimeUp(now)];
    return events.isEmpty ? EngineResult.none : EngineResult(events: events);
  }

  RoomEvent? _checkOverTime(DateTime now) {
    final a = _state.active;
    final due = activeDueAt;
    if (a == null || due == null) return null;
    final reminder = OverTime.dueBy(due, now);
    if (reminder == 0) return null;
    final key = _overTimeKey(a);
    if (_overTimeFor != key) {
      _overTimeFor = key;
      _overTimeSent = 0;
    }
    if (reminder <= _overTimeSent) return null;
    _overTimeSent = reminder;
    return RoomEvent(
      kind: 'over_time',
      title: '${a.member.firstName}’s meeting is ${OverTime.overBy(reminder)}',
      subtitle: 'Asked for ${fmtMinutes(a.minutes)}',
      targetId: a.member.id,
    );
  }

  RoomEvent? _checkTimeUp(DateTime now) {
    final until = _state.availableUntil;
    if (!_state.hasEnded(now) || _timeUpFor == until) return null;
    _timeUpFor = until;
    final a = _state.active;
    final waiting = _state.waiting.length;
    if (a == null && waiting == 0) return null;
    return RoomEvent(
      kind: 'time_up',
      title: '${_with()}’s available time is over',
      subtitle: [
        if (a != null) '${a.member.firstName}’s meeting is still going',
        if (waiting > 0) '$waiting still waiting',
      ].join(' · '),
      targetId: a?.member.id,
    );
  }

  // ---------------------------------------------------------------------------
  // Admin

  EngineResult _setWindow(String actorId, bool isHost, Map<String, dynamic> msg, DateTime now) {
    if (!isHost) return _err('Only the admin can change availability.');
    final fromMs = (msg['from'] as num?)?.toInt();
    final minutes = (msg['minutes'] as num?)?.toInt();
    if (fromMs == null || minutes == null) return _err('Pick a start time and a length.');
    if (minutes < minWindowMinutes || minutes > maxWindowMinutes) {
      return _err('Availability must be between ${fmtMinutes(minWindowMinutes)} and ${fmtMinutes(maxWindowMinutes)}.');
    }
    final from = DateTime.fromMillisecondsSinceEpoch(fromMs);
    // A window that already began may keep its start; a new start can't be
    // in the past.
    if (from != _state.availableFrom && from.isBefore(now.subtract(startGrace))) {
      return _err('That start time has already passed — pick now or later.');
    }
    final until = from.add(Duration(minutes: minutes));
    final tentative = _state.copyWith(availableFrom: from, availableMinutes: minutes);
    final queueEnds = tentative.schedule(now).freeAt;
    if (until.isBefore(queueEnds)) {
      return _err('Your queue runs until ${fmtTime(queueEnds)} — end at that time or later.');
    }
    _commit(() => _state = tentative);
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'window',
        title: '${_with()} updated their availability',
        subtitle: 'Available ${fmtTimeRange(from, until)}',
        actorId: actorId,
      ),
    ]);
  }

  // ---------------------------------------------------------------------------

  SwapRequest? _swap(Object? id) {
    for (final s in _state.swaps) {
      if (s.id == id) return s;
    }
    return null;
  }

  Member? _member(String id) {
    for (final m in _state.online) {
      if (m.id == id) return m;
    }
    return null;
  }

  void _replace(QueueEntry updated) => _commit(() => _state = _state.copyWith(
        queue: [for (final e in _state.queue) e.id == updated.id ? updated : e],
      ));

  List<QueueEntry> _pushHistory(QueueEntry e) => [e, ..._state.history].take(historyLimit).toList();

  String _with() => _state.meetingWith.trim().isEmpty ? _state.host.firstName : _state.meetingWith.trim();

  String _noRoom(int left, {bool extending = false}) {
    if (left < 1) return 'The queue is full — ${_with()}’s available time is booked up.';
    return extending
        ? 'Only ${fmtMinutes(left)} more is available.'
        : 'Only ${fmtMinutes(left)} is left in ${_with()}’s available time.';
  }

  int _minutes(Object? v) => ((v as num?)?.toInt() ?? 15).clamp(minMinutes, maxMinutes);

  String _note(Object? v) {
    final s = (v as String?)?.trim() ?? '';
    return s.length > 120 ? s.substring(0, 120) : s;
  }

  EngineResult _commit(void Function() mutate) {
    mutate();
    _state = _state.copyWith(revision: _state.revision + 1);
    return const EngineResult(changed: true);
  }

  EngineResult _err(String message) => EngineResult(error: message);
}
