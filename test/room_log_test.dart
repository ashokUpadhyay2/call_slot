import 'dart:convert';

import 'package:call_slot/app_controller.dart';
import 'package:call_slot/core/admin_auth.dart';
import 'package:call_slot/core/room_log.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_record.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const priya = Member(id: 'priya', name: 'Priya Sharma');

  Future<AppController> admin([Map<String, Object> prefs = const {}]) async {
    SharedPreferences.setMockInitialValues(prefs);
    final c = AppController();
    await c.init();
    await c.loginAdmin(name: priya.name, username: kAdminUsername, password: kAdminPassword);
    return c;
  }

  QueueEntry entry(String id, String who, EntryStatus status, DateTime at) => QueueEntry(
        id: id,
        member: Member(id: who.toLowerCase(), name: who),
        minutes: 10,
        createdAt: at,
        status: status,
        startedAt: status == EntryStatus.done ? at : null,
        endedAt: status == EntryStatus.done ? at.add(const Duration(minutes: 10)) : null,
      );

  RoomState room(DateTime at, {List<QueueEntry> queue = const [], List<QueueEntry> history = const []}) => RoomState(
        id: 'room-1',
        name: ' Design reviews ',
        emoji: '💬',
        meetingWith: '',
        agenda: 'Technical Discussions',
        host: priya,
        createdAt: at,
        availableFrom: at,
        availableMinutes: 60,
        queue: queue,
        history: history,
      );

  test('a room no one joined is still in the admin\'s history once it closes', () async {
    final c = await admin();
    final s = await c.hostRoom(name: 'Design reviews', agenda: 'Technical Discussions', availableMinutes: 60);
    // Kept from the moment it opens, but not shown as empty while it's open.
    expect(c.roomLog.records.single.name, 'Design reviews');
    expect(c.emptyRooms, isEmpty);

    await c.leaveSession();
    final r = c.emptyRooms.single;
    expect(r.id, s.state.id);
    expect(r.agenda, 'Technical Discussions');
    expect(r.guests, 0);
    expect(r.meetings, 0);
    expect(r.until.difference(r.from), const Duration(minutes: 60));
    // Closed long before its hour was up: open until it closed.
    expect(r.closedAt, isNotNull);
    expect(r.end, r.closedAt);

    // After a restart.
    final again = AppController();
    await again.init();
    expect(again.emptyRooms.single.id, r.id);
    expect(again.emptyRooms.single.closedAt?.millisecondsSinceEpoch, r.closedAt!.millisecondsSinceEpoch);

    // A guest's history is the meetings they had.
    await again.logout();
    await again.continueAsGuest('Arjun');
    expect(again.emptyRooms, isEmpty);
  });

  test('a room left open when the app closed shows once it\'s given up, not before', () async {
    final opened = DateTime.now().subtract(const Duration(minutes: 20));
    final state = room(opened);
    final c = await admin({
      'room_log_v1': jsonEncode([RoomRecord.fromState(state).toJson()]),
      'hosted_room_v1': jsonEncode({'savedAt': opened.millisecondsSinceEpoch, 'room': state.toJson()}),
    });
    expect(c.resumableRoom?.id, 'room-1');
    expect(c.emptyRooms, isEmpty);

    await c.discardResumable();
    final r = c.emptyRooms.single;
    expect(r.name, 'Design reviews');
    expect(r.closedAt, isNotNull);
    expect(r.end.difference(r.start).inMinutes, inInclusiveRange(19, 21));
  });

  test('people joining and meetings done are counted, and the counts never go down', () {
    final at = DateTime(2026, 12, 3, 10);
    final busy = RoomRecord.fromState(room(
      at,
      queue: [entry('3', 'Ben', EntryStatus.waiting, at)],
      history: [entry('1', 'Ana', EntryStatus.done, at), entry('2', 'Cat', EntryStatus.left, at)],
    ));
    expect(busy.name, 'Design reviews');
    expect(busy.guests, 3);
    expect(busy.meetings, 1);

    // The admin cleared the room's history.
    final cleared = RoomRecord.fromState(room(at), before: busy);
    expect(cleared.guests, 3);
    expect(cleared.meetings, 1);
  });

  test('the log keeps rooms newest first, only says so when something changed, and saves as JSON', () {
    final at = DateTime(2026, 12, 3, 10);
    RoomRecord rec(String id, DateTime opened) =>
        RoomRecord(id: id, name: 'Room $id', openedAt: opened, from: opened, until: opened.add(const Duration(hours: 1)));
    final log = RoomLog();
    var changes = 0;
    log.addListener(() => changes++);

    log.upsert(rec('a', at));
    log.upsert(rec('b', at.add(const Duration(hours: 2))));
    expect(log.records.map((r) => r.id), ['b', 'a']);
    expect(changes, 2);

    log.upsert(rec('b', at.add(const Duration(hours: 2))));
    expect(changes, 2);

    log.close('a', at.add(const Duration(minutes: 15)));
    log.close('a', at.add(const Duration(minutes: 30)));
    expect(changes, 3);
    expect(log.byId('a')!.end, at.add(const Duration(minutes: 15)));

    final back = RoomLog.fromJson(jsonDecode(jsonEncode(log.toJson())) as List);
    expect(back.records.length, 2);
    for (final r in log.records) {
      expect(back.byId(r.id)!.sameAs(r), isTrue);
    }
  });

  test('how a room no one met in reads', () {
    final at = DateTime(2026, 12, 3, 14);
    final r = RoomRecord(
      id: 'a',
      name: 'Design reviews',
      openedAt: at,
      from: at,
      until: at.add(const Duration(hours: 1)),
      closedAt: at.add(const Duration(minutes: 45)),
    );
    expect(emptyRoomStatus(r), 'No one joined');
    expect(roomOpenTimes(r), '2:00 – 2:45 PM');
    expect(roomOpenTimes(r, use24h: true), '14:00 – 14:45');

    final joined = RoomRecord(id: 'b', name: 'x', openedAt: at, from: at, until: at, guests: 2);
    expect(emptyRoomStatus(joined), '2 joined · no meetings');

    // Opened ahead of time, then closed before it started.
    final early = RoomRecord(
      id: 'c',
      name: 'x',
      openedAt: at.subtract(const Duration(minutes: 30)),
      from: at,
      until: at.add(const Duration(hours: 1)),
      closedAt: at.subtract(const Duration(minutes: 10)),
    );
    expect(roomOpenTimes(early), 'Closed before 2:00 PM');
    expect(early.start, early.end);
  });
}
