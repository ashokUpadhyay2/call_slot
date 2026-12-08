import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/core/over_time.dart';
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
    ), now: t0);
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

    // Ana's meeting ends and Ben, next in line, goes straight in.
    final r = e.apply('host', {'t': 'finish', 'id': anaId}, late);
    expect(r.events.map((x) => x.kind), ['finished', 'started']);
    expect(r.events.last.targetId, 'ben');
    expect(e.state.active?.member.id, 'ben');
    expect(e.state.active?.startedAt, late);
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

  test('when a meeting ends, the next person in line goes straight in', () {
    final e = engine();
    for (final g in ['ana', 'ben', 'cat']) {
      e.apply(g, {'t': 'join', 'minutes': 10}, t0);
    }
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
    // Cat's request for Ben's slot dies as Ben's meeting starts.
    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ben')}, t0);

    final end = t0.add(min(8));
    final r = e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, end);
    expect(r.events.map((x) => x.kind), ['finished', 'started']);
    expect(r.events.last.targetId, 'ben');
    expect(e.state.active?.member.id, 'ben');
    expect(e.state.active?.startedAt, end);
    expect(e.state.waiting.map((x) => x.member.id), ['cat']);
    expect(e.state.completed.single.member.id, 'ana');
    expect(e.state.swaps, isEmpty);

    // Removing the person in the meeting ends it the same way.
    final removed = e.apply('host', {'t': 'leave', 'id': idOf(e, 'ben')}, end.add(min(5)));
    expect(removed.events.map((x) => x.kind), ['finished', 'started']);
    expect(e.state.active?.member.id, 'cat');

    // Nobody left: the room waits for the next guest.
    final last = e.apply('host', {'t': 'finish', 'id': idOf(e, 'cat')}, end.add(min(15)));
    expect(last.events.map((x) => x.kind), ['finished']);
    expect(e.state.active, isNull);
    expect(e.state.queue, isEmpty);
  });

  test('planning a next meeting is no longer an action', () {
    final e = engine();
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    final anaId = idOf(e, 'ana');
    e.apply('host', {'t': 'start', 'id': anaId}, t0);
    e.apply('host', {'t': 'finish', 'id': anaId}, t0.add(min(8)));
    expect(e.apply('host', {'t': 'set_next', 'id': anaId, 'text': 'Next week'}, t0).error, 'Unknown action.');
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

  test('a new start time cannot be in the past; a window that began keeps its start', () {
    final e = engine(minutes: 60);
    final now = t0.add(min(30));
    // Moving the start to before now is refused.
    final past = e.apply('host', {'t': 'set_window', 'from': t0.add(min(10)).millisecondsSinceEpoch, 'minutes': 90}, now);
    expect(past.error, contains('already passed'));
    // Keeping the start it already had (only changing the length) is fine.
    expect(e.apply('host', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 90}, now).error, isNull);
    // So is a start a moment ago (the picker's 5-minute steps) or later.
    final recent = now.subtract(min(3));
    expect(e.apply('host', {'t': 'set_window', 'from': recent.millisecondsSinceEpoch, 'minutes': 60}, now).error, isNull);
    expect(e.state.availableFrom, recent);
    final later = now.add(min(45));
    expect(e.apply('host', {'t': 'set_window', 'from': later.millisecondsSinceEpoch, 'minutes': 60}, now).error, isNull);
  });

  test('when the available time runs out mid-queue, everyone is told once', () {
    final e = engine(minutes: 30);
    e.apply('ana', {'t': 'join', 'minutes': 20}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0.add(min(5)));

    // Ana asked for 20 minutes from 0:05, so her meeting runs over at 0:25
    // (announced on its own, every minute — see the over-time test below).
    List<String> kinds(DateTime at) => [for (final x in e.checkTime(at).events) x.kind];
    expect(kinds(t0.add(min(25))), ['over_time']);
    expect(kinds(t0.add(min(29))), ['over_time']);
    final up = e.checkTime(t0.add(min(30))).events.singleWhere((x) => x.kind == 'time_up');
    expect(up.subtitle, 'Ana’s meeting is still going · 1 still waiting');
    expect(up.targetId, 'ana');
    expect(up.actorId, isNull); // for everyone, the admin included
    expect(kinds(t0.add(min(31))), isNot(contains('time_up'))); // only once

    // Extending the window arms it again for the new end.
    e.apply('host', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 60}, t0.add(min(31)));
    expect(kinds(t0.add(min(45))), isNot(contains('time_up')));
    expect(kinds(t0.add(min(60))), contains('time_up'));
  });

  test('a meeting running past the time asked for is announced to the admin and that guest, then every minute', () {
    final e = engine(minutes: 120);
    e.apply('ana', {'t': 'join', 'minutes': 15}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    final start = t0.add(min(2));
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, start);
    final due = start.add(min(15));
    expect(e.activeDueAt, due);
    expect(e.nextOverTimeAt, due);

    // Not a second early.
    expect(e.checkTime(due.subtract(const Duration(seconds: 1))).events, isEmpty);
    final event = e.checkTime(due).events.single;
    expect(event.kind, 'over_time');
    expect(event.targetId, 'ana'); // the guest it's about (the admin hears it too)
    expect(event.actorId, isNull);
    expect(event.title, 'Ana’s meeting is over time');
    expect(event.subtitle, 'Asked for 15m');
    expect(e.nextOverTimeAt, due.add(min(1)));

    // Nothing more within the minute; then a reminder each minute.
    expect(e.checkTime(due.add(const Duration(seconds: 59))).events, isEmpty);
    expect(e.checkTime(due.add(min(1))).events.single.title, 'Ana’s meeting is 1 min over time');
    expect(e.checkTime(due.add(min(1))).events, isEmpty); // once each
    expect(e.checkTime(due.add(min(2))).events.single.title, 'Ana’s meeting is 2 min over time');
    expect(e.nextOverTimeAt, due.add(min(3)));

    // Reminders missed (the admin's phone asleep) come as one: the latest.
    final late = e.checkTime(due.add(min(9)).add(const Duration(seconds: 20))).events;
    expect(late.single.title, 'Ana’s meeting is 9 min over time');
    expect(e.nextOverTimeAt, due.add(min(10)));

    // Given more time, the reminders stop, and start over when that runs out.
    e.apply('host', {'t': 'edit', 'id': idOf(e, 'ana'), 'minutes': 45}, due.add(min(10)));
    expect(e.nextOverTimeAt, start.add(min(45)));
    expect(e.checkTime(start.add(min(44))).events, isEmpty);
    expect(e.checkTime(start.add(min(45))).events.single.title, 'Ana’s meeting is over time');

    // The next guest, called in as Ana's meeting ends, has their own.
    e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, start.add(min(46)));
    expect(e.state.active?.member.id, 'ben');
    expect(e.activeDueAt, start.add(min(56)));
    expect(e.nextOverTimeAt, start.add(min(56)));
    expect(e.checkTime(start.add(min(55))).events, isEmpty);
    final benOver = e.checkTime(start.add(min(56))).events.single;
    expect((benOver.kind, benOver.targetId, benOver.title), ('over_time', 'ben', 'Ben’s meeting is over time'));

    // Completed: no more reminders.
    e.apply('host', {'t': 'finish', 'id': idOf(e, 'ben')}, start.add(min(57)));
    expect(e.nextOverTimeAt, isNull);
    expect(e.checkTime(start.add(min(70))).events, isEmpty);
  });

  test('over-time reminders buzz a little longer each time, up to a limit', () {
    final lengths = [for (var r = 1; r <= 9; r++) OverTime.buzzFor(r)];
    expect(lengths.first, 300); // a slight buzz first
    for (var i = 1; i < OverTime.buzzMs.length; i++) {
      expect(lengths[i], greaterThan(lengths[i - 1]));
    }
    expect(lengths.skip(OverTime.buzzMs.length - 1).toSet(), {OverTime.buzzMs.last});
    final due = DateTime(2026, 12, 4, 10);
    expect(OverTime.dueBy(due, due.subtract(const Duration(seconds: 1))), 0);
    expect(OverTime.dueBy(due, due), 1);
    expect(OverTime.dueBy(due, due.add(const Duration(seconds: 119))), 2);
    expect(OverTime.at(due, 3), due.add(min(2)));
  });

  test('a meeting finished within its time is never announced as over', () {
    final e = engine(minutes: 120);
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
    e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, t0.add(min(8)));
    expect(e.checkTime(t0.add(min(30))).events, isEmpty);
  });

  test('a restored room doesn’t replay over-time reminders it missed; it carries on from the next', () {
    final e = engine(minutes: 120);
    e.apply('ana', {'t': 'join', 'minutes': 5}, t0);
    e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
    // Closed, and reopened 4½ minutes into the overrun.
    final restored = RoomEngine(RoomState.fromJson(e.state.toJson()), now: t0.add(min(9)).add(const Duration(seconds: 30)));
    expect(restored.checkTime(t0.add(min(9)).add(const Duration(seconds: 59))).events, isEmpty);
    expect(restored.nextOverTimeAt, t0.add(min(10)));
    expect(restored.checkTime(t0.add(min(10))).events.single.title, 'Ana’s meeting is 5 min over time');
  });

  test('time running out with nobody in the queue is not announced', () {
    final e = engine(minutes: 30);
    expect(e.checkTime(t0.add(min(31))).events, isEmpty);
    // A room restored after its time ran out has nothing to announce either.
    final restored = RoomEngine(e.state, now: t0.add(min(90)));
    restored.apply('ana', {'t': 'join', 'minutes': 5}, t0); // (refused: ended)
    expect(restored.checkTime(t0.add(min(91))).events, isEmpty);
  });

  test('when the queue is full, a guest outside it can ask for a slot', () {
    final e = engine(minutes: 30);
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    expect(e.state.isFull(t0), isTrue);
    expect(e.apply('cat', {'t': 'join', 'minutes': 10}, t0).error, isNotNull);

    // More than the slot (plus what's free) can hold is refused.
    expect(e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana'), 'minutes': 15}, t0).error,
        contains('Only 10m'));
    final ask = e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ben'), 'minutes': 15, 'note': 'Visa'}, t0);
    expect(ask.error, isNull);
    expect(ask.events.single.kind, 'swap_request');
    expect(ask.events.single.targetId, 'ben');
    final req = e.state.swapsTo('ben').single;
    expect(req.takeover, isTrue);
    expect(req.fromName, 'Cat');
    expect(e.state.swapFrom('cat')?.id, req.id);

    expect(ask.events.single.title, 'Cat asks for 15m of your slot');
    expect(ask.events.single.subtitle, 'They’d take #2 for 15m · you’d go next with 5m');

    // Cat asked for 15 of Ben's 20 minutes: Cat goes first, and Ben keeps
    // the other 5, right after — he doesn't lose his place in line.
    final benEntry = idOf(e, 'ben');
    final ok = e.apply('ben', {'t': 'swap_respond', 'id': req.id, 'accept': true}, t0);
    expect(ok.error, isNull);
    expect(ok.events.first.kind, 'swapped_in');
    expect(ok.events.first.targetId, 'cat');
    expect(ok.events.first.title, 'Cat took 15m of Ben’s slot');
    expect(ok.events.first.subtitle, 'Cat is now #2 · Ben is next with 5m');
    expect(e.state.waiting.map((x) => x.member.id), ['ana', 'cat', 'ben']);
    final cat_ = e.state.entryOf('cat')!;
    expect((cat_.minutes, cat_.note), (15, 'Visa'));
    final ben_ = e.state.entryOf('ben')!;
    expect((ben_.id, ben_.minutes, ben_.isWaiting), (benEntry, 5, true));
    expect(e.state.history, isEmpty); // nobody left
    expect(e.state.swaps, isEmpty);
    expect(e.state.minutesLeft(t0), 0); // 10 + 15 + 5: the same 30 as before
  });

  test('asking for a whole slot (or more) takes it, and its owner leaves the queue', () {
    final e = engine(minutes: 40);
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 25}, t0);
    expect(e.state.minutesLeft(t0), 5);
    // 30 minutes: all of Ben's 25 plus the 5 still free.
    final ask = e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ben'), 'minutes': 30}, t0);
    expect(ask.events.single.title, 'Cat wants your slot');
    expect(ask.events.single.subtitle, 'They’d take #2 and you’d leave the queue');
    final req = e.state.swapsTo('ben').single;
    final ok = e.apply('ben', {'t': 'swap_respond', 'id': req.id, 'accept': true}, t0);
    expect(ok.error, isNull);
    expect(ok.events.first.subtitle, 'Cat is now #2 · Ben left the queue');
    expect(e.state.waiting.map((x) => x.member.id), ['ana', 'cat']);
    expect(e.state.entryOf('ben'), isNull);
    expect(e.state.history.first.member.id, 'ben');
    expect(e.state.history.first.status, EntryStatus.left);
    expect(e.state.minutesLeft(t0), 0);

    // Exactly the whole slot counts as all of it too.
    final f = engine(minutes: 30);
    f.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    f.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    f.apply('cat', {'t': 'swap_request', 'id': idOf(f, 'ben'), 'minutes': 20}, t0);
    f.apply('ben', {'t': 'swap_respond', 'id': f.state.swapsTo('ben').single.id, 'accept': true}, t0);
    expect(f.state.waiting.map((x) => x.member.id), ['ana', 'cat']);
  });

  test('taking part of the first slot puts the asker next and the owner right after', () {
    // The scenario as reported: a 40-minute slot, asked for 15.
    final e = engine(minutes: 60);
    e.apply('ana', {'t': 'join', 'minutes': 40}, t0);
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    expect(e.state.isFull(t0), isTrue);
    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana'), 'minutes': 15}, t0);
    e.apply('ana', {'t': 'swap_respond', 'id': e.state.swapsTo('ana').single.id, 'accept': true}, t0);
    expect(e.state.waiting.map((x) => (x.member.id, x.minutes)), [('cat', 15), ('ana', 25), ('ben', 20)]);
    final s = e.state.schedule(t0);
    expect(s.etas[idOf(e, 'cat')], t0);
    expect(s.etas[idOf(e, 'ana')], t0.add(min(15)));
    expect(s.etas[idOf(e, 'ben')], t0.add(min(40)));
  });

  test('taking over a slot is refused while there is room, and dropped once stale', () {
    final e = engine(minutes: 30);
    e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
    // 20 minutes are still free: just join.
    expect(e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana'), 'minutes': 15}, t0).error,
        contains('join the queue instead'));
    e.apply('ben', {'t': 'join', 'minutes': 20}, t0);
    e.apply('cat', {'t': 'swap_request', 'id': idOf(e, 'ana'), 'minutes': 10}, t0);
    expect(e.state.swaps, hasLength(1));
    // Ben leaves, so Cat joins normally: the takeover request goes away.
    e.apply('ben', {'t': 'leave', 'id': idOf(e, 'ben')}, t0);
    e.apply('cat', {'t': 'join', 'minutes': 10}, t0);
    expect(e.state.swaps, isEmpty);
    // A takeover survives the JSON round trip.
    e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
    e.apply('host', {'t': 'set_window', 'from': t0.millisecondsSinceEpoch, 'minutes': 30}, t0);
    final dan = const Member(id: 'dan', name: 'Dan');
    e.setOnline([ana, ben, cat, dan]);
    e.apply('dan', {'t': 'swap_request', 'id': idOf(e, 'ana'), 'minutes': 5}, t0);
    final copy = RoomState.fromJson(e.state.toJson());
    expect(copy.swaps.single.takeover, isTrue);
    expect((copy.swaps.single.fromName, copy.swaps.single.minutes), ('Dan', 5));
  });

  group('the admin calls someone in', () {
    test('someone whose meeting ended goes straight back in, for the time they asked last', () {
      final e = engine();
      e.apply('ana', {'t': 'join', 'minutes': 20, 'note': 'Q4 goals'}, t0);
      e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
      e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, t0.add(min(18)));
      expect(e.state.active, isNull);

      final r = e.apply('host', {'t': 'pull', 'member': 'ana'}, t0.add(min(25)));
      expect(r.error, isNull);
      final a = e.state.active!;
      expect((a.member.id, a.minutes, a.note, a.startedAt), ('ana', 20, 'Q4 goals', t0.add(min(25))));
      final ev = r.events.single;
      expect((ev.kind, ev.targetId, ev.title), ('pulled_in', 'ana', 'Ana was called back in'));
      // No "you're next" on top of it.
      expect(r.events.where((x) => x.kind == 'called'), isEmpty);
    });

    test('someone in the room but not in line starts ahead of anyone waiting', () {
      final e = engine();
      e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
      final r = e.apply('host', {'t': 'pull', 'member': 'cat'}, t0);
      expect(r.events.single.kind, 'pulled_in');
      expect(r.events.single.title, 'Cat was called in');
      expect(e.state.active!.member.id, 'cat');
      expect(e.state.active!.minutes, RoomEngine.pullDefaultMinutes);
      expect(e.state.waiting.map((x) => x.member.id), ['ben']);
    });

    test('during a meeting they go next, and in when it ends', () {
      final e = engine();
      e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
      e.apply('ben', {'t': 'join', 'minutes': 10}, t0);
      e.apply('host', {'t': 'start', 'id': idOf(e, 'ana')}, t0);
      final r = e.apply('host', {'t': 'pull', 'member': 'cat'}, t0.add(min(2)));
      expect(r.events.single.kind, 'pulled_next');
      expect(e.state.active!.member.id, 'ana');
      expect(e.state.waiting.map((x) => x.member.id), ['cat', 'ben']);
      e.apply('host', {'t': 'finish', 'id': idOf(e, 'ana')}, t0.add(min(10)));
      expect(e.state.active!.member.id, 'cat');

      // Someone already waiting is moved up the same way; already next, nothing changes.
      expect(e.apply('host', {'t': 'pull', 'member': 'ben'}, t0.add(min(11))).changed, isFalse);
    });

    test('someone waiting in line is started straight away when the admin is free', () {
      final e = engine();
      e.apply('ana', {'t': 'join', 'minutes': 10}, t0);
      e.apply('ben', {'t': 'join', 'minutes': 25}, t0);
      e.apply('host', {'t': 'pull', 'member': 'ben'}, t0);
      expect(e.state.active!.member.id, 'ben');
      expect(e.state.active!.minutes, 25);
      expect(e.state.waiting.map((x) => x.member.id), ['ana']);
    });

    test('only within the available time, never past it', () {
      final e = engine(minutes: 30);
      e.apply('ana', {'t': 'join', 'minutes': 20}, t0);
      // 10 minutes are left: Cat's meeting is cut down to fit.
      e.apply('host', {'t': 'pull', 'member': 'cat'}, t0);
      expect(e.state.active!.member.id, 'cat');
      expect(e.state.active!.minutes, 10);
      expect(e.state.isFull(t0), isTrue);
      expect(e.apply('host', {'t': 'pull', 'member': 'ben'}, t0).error, contains('booked up'));
    });

    test('only the admin, only people in the room, never someone already in a meeting', () {
      final e = engine();
      expect(e.apply('ana', {'t': 'pull', 'member': 'ben'}, t0).error, isNotNull);
      expect(e.apply('host', {'t': 'pull', 'member': 'host'}, t0).error, isNotNull);
      expect(e.apply('host', {'t': 'pull', 'member': 'zed'}, t0).error, contains('not in the room'));
      e.apply('host', {'t': 'pull', 'member': 'ana'}, t0);
      expect(e.apply('host', {'t': 'pull', 'member': 'ana'}, t0).error, contains('already in a meeting'));
      expect(e.state.queue, hasLength(1));
    });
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
    MeetingRecord rec(String id, String name, int day, {String note = ''}) => MeetingRecord(
          id: id,
          guestId: name,
          guestName: name,
          roomName: '1:1s',
          meetingWith: 'Priya',
          minutes: 15,
          startedAt: DateTime(2026, 11, day, 10),
          endedAt: DateTime(2026, 11, day, 10, 12),
          note: note,
        );
    final log = MeetingLog([
      rec('1', 'Ana', 10),
      rec('2', 'ben', 12),
      rec('3', 'Ana ', 13, note: 'Promo'),
      rec('4', 'Ben', 11),
    ]);
    final groups = groupByGuest(log.records);
    expect(groups.map((g) => g.name), ['Ana', 'ben']);
    expect(groups.first.meetings.map((m) => m.id), ['3', '1']);
    expect(groups.first.meetings.first.note, 'Promo');

    log.upsert(log.byId('1')!.copyWith(note: 'Follow-up'));
    final restored = MeetingLog.fromJson(log.toJson());
    expect(restored.byId('1')?.note, 'Follow-up');
    expect(restored.records.first.id, '3');
  });
}
