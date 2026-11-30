import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/core/room_engine.dart';
import 'package:call_slot/models/meeting_record.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const host = Member(id: 'host', name: 'Priya Manager');
  const ana = Member(id: 'ana', name: 'Ana Lopez');
  const ben = Member(id: 'ben', name: 'Ben');
  const cat = Member(id: 'cat', name: 'Cat');
  final t0 = DateTime(2026, 11, 14, 14, 0);
  Duration min(int m) => Duration(minutes: m);

  /// Admin available from [from] (default t0) for [minutes].
  RoomEngine engine({DateTime? from, int minutes = 120}) {
    final e = RoomEngine(RoomState(
      id: 'r1',
      name: '1:1s',
      emoji: '☕️',
      meetingWith: 'Priya',
      host: host,
      createdAt: t0,
      availableFrom: from ?? t0,
      availableMinutes: minutes,
    ));
    e.setOnline([ana, ben, cat]);
    return e;
  }

  String idOf(RoomEngine e, String member) => e.state.entryOf(member)!.id;

  test('guests join in order and get ETAs from the time they asked for', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10, 'note': 'Q4 goals'}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);

    expect(e.state.waiting.map((x) => x.member.id), ['ana', 'ben']);
    final s = e.state.schedule(t0);
    expect(s.etas[idOf(e, 'ana')], t0);
    expect(s.etas[idOf(e, 'ben')], t0.add(min(10)));
    expect(s.freeAt, t0.add(min(30)));
    expect(e.state.minutesLeft(t0), 90);
  });

  test('nobody is scheduled before the admin is available', () {
    final later = t0.add(const Duration(hours: 2));
    final e = engine(from: later, minutes: 60);
    e.apply('ana', {'t': 'join', 'minutes': 15}, t0);
    expect(e.state.schedule(t0).etas[idOf(e, 'ana')], later);
    expect(e.state.minutesLeft(t0), 45);
  });

  test('the queue can never run past the available time', () {
    final e = engine(minutes: 60);
    expect(e.apply('ana', {'t': 'join', 'minutes': 30}, t0).error, isNull);
    expect(e.apply('ben', {'t': 'join', 'minutes': 30}, t0).error, isNull);
    expect(e.state.isFull(t0), isTrue);

    final r = e.apply('cat', {'t': 'join', 'minutes': 5}, t0);
    expect(r.error, contains('full'));
    expect(e.state.entryOf('cat'), isNull);

    // Asking for more time is refused too, asking for less is fine.
    expect(e.apply('ben', {'t': 'edit', 'id': idOf(e, 'ben'), 'minutes': 40}, t0).error, isNotNull);
    expect(e.apply('ben', {'t': 'edit', 'id': idOf(e, 'ben'), 'minutes': 20}, t0).error, isNull);
    expect(e.apply('cat', {'t': 'join', 'minutes': 15}, t0).error, contains('10m'));
    expect(e.apply('cat', {'t': 'join', 'minutes': 10}, t0).error, isNull);
  });

  test('time the admin spends idle in the window is gone; finishing early frees time', () {
    final e = engine(minutes: 60);
    // Half the window passes with nobody in line.
    expect(e.state.minutesLeft(t0.add(min(30))), 30);

    e.apply('ana', {'t': 'join', 'minutes': 60}, t0);
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
    expect(e.state.isFull(t0), isTrue);
    e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, t0.add(min(10)));
    expect(e.state.minutesLeft(t0.add(min(10))), 50);
    expect(e.state.hasEnded(t0.add(min(60))), isTrue);
    expect(e.apply('ben', {'t': 'join', 'minutes': 5}, t0.add(min(61))).error, isNotNull);
  });

  test('only the admin starts and completes meetings', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    final anaId = idOf(e, 'ana');
    final benId = idOf(e, 'ben');

    expect(e.apply('ana', {'t': 'start', 'id': anaId}, t0).error, isNotNull);
    final started = e.apply('host', {'t': 'start', 'id': anaId}, t0);
    expect(started.events.single.kind, 'started');
    expect(started.events.single.targetId, 'ana');
    expect(e.state.active?.member.id, 'ana');

    // ETA for Ben is when Ana's requested time ends; running over pushes him back.
    expect(e.state.schedule(t0).etas[benId], t0.add(min(10)));
    final late = t0.add(min(14));
    expect(e.state.schedule(late).etas[benId], late);

    expect(e.apply('ana', {'t': 'finish', 'id': anaId}, late).error, isNotNull);
    expect(e.apply('ana', {'t': 'leave', 'id': anaId}, late).error, isNotNull);
    expect(e.state.active?.member.id, 'ana');

    final r = e.apply('host', {'t': 'finish', 'id': anaId}, late);
    expect(r.events.map((x) => x.kind), containsAll(['finished', 'called']));
    expect(r.events.firstWhere((x) => x.kind == 'called').targetId, 'ben');
    expect(e.state.active, isNull);
    expect(e.state.upNext?.member.id, 'ben');
    expect(e.state.completed.single.actual, min(14));
  });

  test('the admin cannot queue in their own room', () {
    final e = engine();
    expect(e.apply('host', {'t': 'join', 'minutes': 10}, t0).error, isNotNull);
    expect(e.state.queue, isEmpty);
  });

  test('guests swap slots only when the other guest accepts', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    e.apply('cat', {'t': 'join', 'minutes': 5}, t0);

    // Cat asks Ana to trade places.
    final ask = e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana')}, t0);
    expect(ask.events.single.kind, 'swap_request');
    expect(ask.events.single.targetId, 'ana');
    final req = e.state.swapsTo('ana').single;
    expect(e.state.swapFrom('cat')?.id, req.id);
    expect(e.state.waiting.first.member.id, 'ana'); // nothing moved yet

    // Ben can't answer a request meant for Ana.
    expect(e.apply('ben', {'t': 'swap_respond', 'id': req.id, 'accept': true}, t0).error, isNotNull);

    final ok = e.apply('ana', {'t': 'swap_respond', 'id': req.id, 'accept': true}, t0);
    expect(ok.events.first.kind, 'swapped');
    expect(e.state.waiting.map((x) => x.member.id), ['cat', 'ben', 'ana']);
    expect(e.state.swaps, isEmpty);
    // A swap never changes how much time is booked.
    expect(e.state.schedule(t0).freeAt, t0.add(min(35)));
  });

  test('declined, cancelled and stale swap requests go away', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    e.apply('cat', {'t': 'join', 'minutes': 10}, t0);

    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ben')}, t0);
    final declined = e.apply('ben', {'t': 'swap_respond', 'id': e.state.swaps.single.id, 'accept': false}, t0);
    expect(declined.events.single.kind, 'swap_declined');
    expect(declined.events.single.targetId, 'cat');
    expect(e.state.waiting.map((x) => x.member.id), ['ana', 'ben', 'cat']);

    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ben')}, t0);
    e.apply('cat', {'t': 'swap_cancel', 'id': e.state.swaps.single.id}, t0);
    expect(e.state.swaps, isEmpty);

    // A request dies once its slot starts.
    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana')}, t0);
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
    expect(e.state.swaps, isEmpty);
  });

  test('asking someone who already asked you swaps straight away', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'swap_request', 'id': idOf(e, 'ana')}, t0);
    final r = e.apply('ana', {'t': 'swap_request', 'id': idOf(e, 'ben')}, t0);
    expect(r.events.first.kind, 'swapped');
    expect(e.state.waiting.first.member.id, 'ben');
  });

  test('guests can only move themselves back; the admin can move anyone', () {
    final e = engine();
    e.apply('ana', {'t': 'join'}, t0);
    e.apply('ben', {'t': 'join'}, t0);
    final anaId = idOf(e, 'ana');
    final benId = idOf(e, 'ben');

    expect(e.apply('ben', {'t': 'move', 'id': benId, 'delta': -1}, t0).error, isNotNull);
    expect(e.apply('ana', {'t': 'move', 'id': anaId, 'delta': 1}, t0).changed, isTrue);
    expect(e.state.waiting.first.member.id, 'ben');
    expect(e.apply('host', {'t': 'move', 'id': anaId, 'delta': -1}, t0).changed, isTrue);
    expect(e.state.waiting.first.member.id, 'ana');
  });

  test('the admin notes a tentative next meeting; only the guest is told', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    final anaId = idOf(e, 'ana');
    e.apply('host', {'t': 'start', 'id': anaId}, t0);
    e.apply('host', {'t': 'finish', 'id': anaId}, t0.add(min(8)));

    expect(e.apply('ana', {'t': 'set_next', 'id': anaId, 'text': 'Never'}, t0).error, isNotNull);
    final r = e.apply('host', {'t': 'set_next', 'id': anaId, 'text': 'Tomorrow evening · Sun 15 Nov'}, t0);
    expect(r.events.single.kind, 'next');
    expect(r.events.single.targetId, 'ana');
    expect(e.state.completed.single.next, 'Tomorrow evening · Sun 15 Nov');
  });

  test('the admin can extend availability but not cut into the queue', () {
    final e = engine(minutes: 60);
    e.apply('ana', {'t': 'join', 'minutes': 40}, t0);
    final short = e.apply('host', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 30}, t0);
    expect(short.error, isNotNull);
    expect(e.apply('ana', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 90}, t0).error,
        isNotNull);

    final ok = e.apply('host', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 90}, t0);
    expect(ok.error, isNull);
    expect(e.state.availableUntil, t0.add(min(90)));
    expect(e.state.minutesLeft(t0), 50);
  });

  test('the admin can remove someone; guests cannot remove others', () {
    final e = engine();
    e.apply('ana', {'t': 'join'}, t0);
    final anaId = idOf(e, 'ana');
    expect(e.apply('ben', {'t': 'leave', 'id': anaId}, t0).error, isNotNull);
    final r = e.apply('host', {'t': 'leave', 'id': anaId}, t0);
    expect(r.events.single.kind, 'removed');
    expect(e.state.history.first.status, EntryStatus.skipped);
  });

  test('state survives a JSON round trip', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 12, 'note': 'hi'}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 5}, t0);
    e.apply('ben', {'t': 'swap_request', 'id': idOf(e, 'ana')}, t0);
    final copy = RoomState.fromJson(e.state.toJson());
    expect(copy.waiting.first.member.name, 'Ana Lopez');
    expect(copy.availableFrom, t0);
    expect(copy.availableMinutes, 120);
    expect(copy.swaps.single.fromMemberId, 'ben');
    expect(copy.online.length, 4);
  });

  test('meeting history groups by guest name, newest first', () {
    MeetingRecord rec(String id, String name, int day, {String next = ''}) => MeetingRecord(
          id: id,
          guestId: name,
          guestName: name,
          roomName: '1:1s',
          meetingWith: 'Priya',
          minutes: 15,
          startedAt: DateTime(2026, 11, day, 10),
          endedAt: DateTime(2026, 11, day, 10, 12),
          next: next,
        );
    final log = MeetingLog([
      rec('1', 'Ana', 10),
      rec('2', 'ben', 12),
      rec('3', 'Ana ', 13, next: 'Next week'),
      rec('4', 'Ben', 11),
    ]);
    final groups = groupByGuest(log.records);
    expect(groups.map((g) => g.name), ['Ana', 'ben']);
    expect(groups.first.meetings.map((m) => m.id), ['3', '1']);
    expect(groups.first.meetings.first.next, 'Next week');

    log.setNext('1', 'Tomorrow');
    final restored = MeetingLog.fromJson(log.toJson());
    expect(restored.byId('1')?.next, 'Tomorrow');
    expect(restored.records.first.id, '3');
  });
}
