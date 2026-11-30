import 'package:call_slot/core/room_engine.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const host = Member(id: 'host', name: 'Priya Manager');
  const ana = Member(id: 'ana', name: 'Ana Lopez');
  const ben = Member(id: 'ben', name: 'Ben');
  final t0 = DateTime(2026, 11, 14, 14, 0);

  RoomEngine engine() {
    final e = RoomEngine(RoomState(
      id: 'r1',
      name: '1:1s',
      emoji: '☕️',
      meetingWith: 'Priya',
      host: host,
      createdAt: t0,
    ));
    e.setOnline([ana, ben]);
    return e;
  }

  test('people join in order and get ETAs from estimates', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10, 'note': 'Q4 goals'}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);

    expect(e.state.waiting.map((x) => x.member.id), ['ana', 'ben']);
    final s = e.state.schedule(t0);
    expect(s.etas[e.state.entryOf('ana')!.id], t0);
    expect(s.etas[e.state.entryOf('ben')!.id], t0.add(const Duration(minutes: 10)));
    expect(s.freeAt, t0.add(const Duration(minutes: 30)));
  });

  test('cannot join twice', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    final r = e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    expect(r.error, isNotNull);
    expect(e.state.queue.length, 1);
  });

  test('only the person at the front can start; finishing calls the next', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    final benId = e.state.entryOf('ben')!.id;
    final anaId = e.state.entryOf('ana')!.id;

    expect(e.apply('ben', {'t': 'start', 'id': benId}, t0).error, isNotNull);
    expect(e.apply('ana', {'t': 'start', 'id': anaId}, t0).changed, isTrue);
    expect(e.state.active?.member.id, 'ana');

    // ETA for Ben is when Ana's estimate ends.
    expect(e.state.schedule(t0).etas[benId], t0.add(const Duration(minutes: 10)));
    // Overtime pushes Ben to "now".
    final late = t0.add(const Duration(minutes: 14));
    expect(e.state.schedule(late).etas[benId], late);

    // Ben can't end Ana's session.
    expect(e.apply('ben', {'t': 'finish', 'id': anaId}, late).error, isNotNull);

    final r = e.apply('ana', {'t': 'finish', 'id': anaId}, late);
    expect(r.changed, isTrue);
    expect(r.events.map((x) => x.kind), containsAll(['finished', 'called']));
    expect(r.events.firstWhere((x) => x.kind == 'called').targetId, 'ben');
    expect(e.state.active, isNull);
    expect(e.state.upNext?.member.id, 'ben');
    expect(e.state.history.first.actual, const Duration(minutes: 14));
  });

  test('guests can only move themselves back; host can move anyone', () {
    final e = engine();
    e.apply('ana', {'t': 'join'}, t0);
    e.apply('ben', {'t': 'join'}, t0);
    final anaId = e.state.entryOf('ana')!.id;
    final benId = e.state.entryOf('ben')!.id;

    expect(e.apply('ben', {'t': 'move', 'id': benId, 'delta': -1}, t0).error, isNotNull);
    expect(e.apply('ana', {'t': 'move', 'id': anaId, 'delta': 1}, t0).changed, isTrue);
    expect(e.state.waiting.first.member.id, 'ben');
    expect(e.apply('host', {'t': 'move', 'id': anaId, 'delta': -1}, t0).changed, isTrue);
    expect(e.state.waiting.first.member.id, 'ana');
  });

  test('extend shifts everyone behind; leaving during a session finishes it', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    final anaId = e.state.entryOf('ana')!.id;
    final benId = e.state.entryOf('ben')!.id;
    e.apply('ana', {'t': 'start', 'id': anaId}, t0);
    e.apply('ana', {'t': 'extend', 'id': anaId, 'minutes': 5}, t0);
    expect(e.state.schedule(t0).etas[benId], t0.add(const Duration(minutes: 15)));

    e.apply('ana', {'t': 'leave', 'id': anaId}, t0.add(const Duration(minutes: 3)));
    expect(e.state.active, isNull);
    expect(e.state.history.first.status, EntryStatus.done);
  });

  test('host can remove someone; guests cannot remove others', () {
    final e = engine();
    e.apply('ana', {'t': 'join'}, t0);
    final anaId = e.state.entryOf('ana')!.id;
    expect(e.apply('ben', {'t': 'leave', 'id': anaId}, t0).error, isNotNull);
    final r = e.apply('host', {'t': 'leave', 'id': anaId}, t0);
    expect(r.events.single.kind, 'removed');
    expect(e.state.history.first.status, EntryStatus.skipped);
  });

  test('state survives a JSON round trip', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 12, 'note': 'hi'}, t0);
    e.apply('ana', {'t': 'start', 'id': e.state.entryOf('ana')!.id}, t0);
    final copy = RoomState.fromJson(e.state.toJson());
    expect(copy.active?.member.name, 'Ana Lopez');
    expect(copy.active?.startedAt, t0);
    expect(copy.online.length, 3);
  });
}
