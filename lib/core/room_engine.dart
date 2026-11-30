import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'format.dart';
import 'ids.dart';

class EngineResult {
  const EngineResult({this.changed = false, this.events = const [], this.error});

  final bool changed;
  final List<RoomEvent> events;
  final String? error;

  static const none = EngineResult();
}

/// Pure, deterministic queue logic. Only the host runs this; everyone else
/// receives the resulting [RoomState].
class RoomEngine {
  RoomEngine(RoomState initial) : _state = initial.copyWith(online: [initial.host]);

  RoomState _state;
  RoomState get state => _state;

  static const int minMinutes = 1;
  static const int maxMinutes = 240;
  static const int historyLimit = 100;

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
    final entry = id == null ? null : _find(id);
    final upBefore = _state.upNext?.id;

    final EngineResult result = switch (type) {
      'join' => _join(actorId, msg, now),
      'leave' => _leave(actorId, isHost, entry, now),
      'start' => _start(actorId, isHost, entry, now),
      'finish' => _finish(actorId, isHost, entry, now),
      'move' => _move(actorId, isHost, entry, msg),
      'extend' => _extend(actorId, isHost, entry, msg),
      'edit' => _edit(actorId, isHost, entry, msg),
      'clear_history' => isHost
          ? _commit(() => _state = _state.copyWith(history: const []))
          : _err('Only the host can clear history.'),
      _ => _err('Unknown action.'),
    };

    // Whenever the room becomes free with a new person at the front, call them.
    final up = _state.upNext;
    if (result.changed && type != 'join' && up != null && up.id != upBefore) {
      return EngineResult(changed: true, events: [
        ...result.events,
        RoomEvent(
          kind: 'called',
          title: '${up.member.firstName} is up next',
          subtitle: 'The room is free',
          actorId: actorId,
          targetId: up.member.id,
        ),
      ]);
    }
    return result;
  }

  // ---------------------------------------------------------------------------

  EngineResult _join(String actorId, Map<String, dynamic> msg, DateTime now) {
    final actor = _member(actorId);
    if (actor == null) return _err('You are not connected to this room.');
    if (_state.entryOf(actorId) != null) return _err("You're already in the queue.");
    final minutes = _minutes(msg['minutes']);
    final entry = QueueEntry(
      id: newId(8),
      member: actor,
      minutes: minutes,
      note: _note(msg['note']),
      createdAt: now,
    );
    _commit(() => _state = _state.copyWith(queue: [..._state.queue, entry]));
    final pos = _state.positionOf(actorId)!;
    final free = _state.active == null && pos == 1;
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'joined',
        title: free ? '${actor.firstName} is up — room is free' : '${actor.firstName} joined the queue',
        subtitle: free ? '$minutes min planned' : '#$pos in line · $minutes min',
        actorId: actorId,
        targetId: actorId,
      ),
    ]);
  }

  EngineResult _leave(String actorId, bool isHost, QueueEntry? entry, DateTime now) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!isHost && entry.member.id != actorId) return _err('Only the host can remove other people.');
    if (entry.isActive) return _finish(actorId, isHost, entry, now);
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

  EngineResult _start(String actorId, bool isHost, QueueEntry? entry, DateTime now) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!entry.isWaiting) return _err('That session already started.');
    final active = _state.active;
    if (active != null) return _err('${active.member.firstName} is still in session.');
    if (!isHost && entry.member.id != actorId) {
      return _err('Only ${entry.member.firstName} or the host can start this.');
    }
    if (!isHost && _state.waiting.first.id != entry.id) return _err("It's not your turn yet.");
    final started = entry.copyWith(status: EntryStatus.active, startedAt: now);
    _commit(() => _state = _state.copyWith(
          queue: [started, ..._state.queue.where((e) => e.id != entry.id)],
        ));
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'started',
        title: '${entry.member.firstName} is in with ${_with()}',
        subtitle: '${entry.minutes} min planned',
        actorId: actorId,
        targetId: entry.member.id,
      ),
    ]);
  }

  EngineResult _finish(String actorId, bool isHost, QueueEntry? entry, DateTime now) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!entry.isActive) return _err('That session is not running.');
    if (!isHost && entry.member.id != actorId) {
      return _err('Only ${entry.member.firstName} or the host can end this.');
    }
    final done = entry.copyWith(status: EntryStatus.done, endedAt: now);
    _commit(() => _state = _state.copyWith(
          queue: _state.queue.where((e) => e.id != entry.id).toList(),
          history: _pushHistory(done),
        ));
    return EngineResult(changed: true, events: [
      RoomEvent(
        kind: 'finished',
        title: '${entry.member.firstName} is done',
        subtitle: 'Took ${fmtElapsed(done.actual!)} · planned ${fmtMinutes(entry.minutes)}',
        actorId: actorId,
        targetId: entry.member.id,
      ),
    ]);
  }

  EngineResult _move(String actorId, bool isHost, QueueEntry? entry, Map<String, dynamic> msg) {
    if (entry == null || !entry.isWaiting) return _err('Only waiting spots can move.');
    final delta = (msg['delta'] as num?)?.toInt() ?? 0;
    if (delta == 0) return EngineResult.none;
    final self = entry.member.id == actorId;
    if (!isHost && (!self || delta < 0)) return _err('Only the host can move people ahead.');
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

  EngineResult _extend(String actorId, bool isHost, QueueEntry? entry, Map<String, dynamic> msg) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!isHost && entry.member.id != actorId) return _err('Only the host can change this.');
    final add = ((msg['minutes'] as num?)?.toInt() ?? 5).clamp(1, 120);
    final minutes = (entry.minutes + add).clamp(minMinutes, maxMinutes);
    _replace(entry.copyWith(minutes: minutes));
    return EngineResult(changed: true, events: [
      if (entry.isActive)
        RoomEvent(
          kind: 'extended',
          title: '${entry.member.firstName} needs $add more min',
          subtitle: 'Everyone behind shifts by $add min',
          actorId: actorId,
          targetId: entry.member.id,
        ),
    ]);
  }

  EngineResult _edit(String actorId, bool isHost, QueueEntry? entry, Map<String, dynamic> msg) {
    if (entry == null) return _err('That spot no longer exists.');
    if (!isHost && entry.member.id != actorId) return _err('Only the host can change this.');
    _replace(entry.copyWith(
      minutes: msg.containsKey('minutes') ? _minutes(msg['minutes']) : null,
      note: msg.containsKey('note') ? _note(msg['note']) : null,
    ));
    return const EngineResult(changed: true);
  }

  // ---------------------------------------------------------------------------

  QueueEntry? _find(String id) {
    for (final e in _state.queue) {
      if (e.id == id) return e;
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

  String _with() => _state.meetingWith.trim().isEmpty ? _state.host.firstName : _state.meetingWith;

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
