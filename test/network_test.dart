import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/discovery.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  const host = Member(id: 'host', name: 'Priya');
  const ana = Member(id: 'ana', name: 'Ana');
  const ben = Member(id: 'ben', name: 'Ben');

  ClientSession guest(Member m, List<Uri> candidates) =>
      ClientSession(self: m, candidates: candidates, displayName: 'Room', displayEmoji: '☕️');

  test('guests queue over WebSocket; only the admin starts and completes meetings', () async {
    final log = MeetingLog();
    final h = await HostSession.create(
      self: host,
      name: 'Manager 1:1s',
      emoji: '☕️',
      meetingWith: 'Priya',
      availableMinutes: 60,
      log: log,
      advertise: false,
    );
    final c = guest(ana, [wsUri('10.255.255.1', h.port), wsUri('127.0.0.1', h.port)]); // first is unreachable
    final c2 = guest(ben, [wsUri('127.0.0.1', h.port)]);
    final guestEvents = <RoomEvent>[];
    c.events.listen(guestEvents.add);
    unawaited(c.connect());
    unawaited(c2.connect());

    await until(() => c.status == LinkStatus.live && c2.status == LinkStatus.live,
        timeout: const Duration(seconds: 10));
    expect(c.state!.name, 'Manager 1:1s');
    expect(c.state!.availableMinutes, 60);
    await until(() => h.state.online.length == 3);

    c.send('join', {'minutes': 15, 'note': 'Promo'});
    await until(() => (c.state?.waiting.length ?? 0) == 1);
    c2.send('join', {'minutes': 45, 'note': 'Private'});
    await until(() => (c.state?.waiting.length ?? 0) == 2);
    expect(c.state!.isFull(c.now()), isTrue);

    // Guests can't start or finish meetings.
    c.send('start', {'id': c.state!.entryOf('ana')!.id});
    await until(() => guestEvents.any((e) => e.isError));
    expect(h.state.active, isNull);

    h.send('start', {'id': h.state.entryOf('ana')!.id});
    await until(() => c.state?.active?.member.id == 'ana');
    final errors = guestEvents.where((e) => e.isError).length;
    c.send('finish', {'id': c.state!.active!.id});
    await until(() => guestEvents.where((e) => e.isError).length > errors);
    expect(h.state.active?.member.id, 'ana');

    h.send('finish', {'id': h.state.active!.id});
    await until(() => c.state?.upNext?.member.id == 'ben');
    expect(log.records.single.guestName, 'Ana');

    // The admin plans a follow-up; it lands in the log and Ana hears about it.
    h.send('set_next', {'id': log.records.single.id, 'text': 'Next week'});
    await until(() => guestEvents.any((e) => e.kind == 'next' && e.targetId == 'ana'));
    expect(log.records.single.next, 'Next week');

    // Ben finishes too, then each guest asks for history.
    h.send('start', {'id': h.state.upNext!.id});
    h.send('finish', {'id': h.state.active!.id});
    final forAna = await c.fetchHistory();
    expect(forAna.map((r) => r.guestName), ['Ben', 'Ana']);
    expect(forAna.firstWhere((r) => r.guestId == 'ana').note, 'Promo');
    expect(forAna.firstWhere((r) => r.guestId == 'ben').note, isEmpty); // not Ana's to see
    expect((await h.fetchHistory()).firstWhere((r) => r.guestId == 'ben').note, 'Private');

    // Host ends the room — guests are told.
    await h.close();
    await until(() => c.status == LinkStatus.ended && c2.status == LinkStatus.ended);
    await c.close();
    await c2.close();
  });

  test('a guest cannot take over the admin’s identity', () async {
    final h = await HostSession.create(self: host, name: 'Standup', advertise: false);
    final impostor = guest(const Member(id: 'host', name: 'Not Priya'), [wsUri('127.0.0.1', h.port)]);
    final events = <RoomEvent>[];
    impostor.events.listen(events.add);
    try {
      unawaited(impostor.connect());
      await until(() => impostor.status == LinkStatus.ended);
      expect(events.any((e) => e.isError), isTrue);
      expect(h.state.online.map((m) => m.name), ['Priya']);
    } finally {
      await impostor.close();
      await h.close();
    }
  });

  test('guests on an older app version are turned away', () async {
    final h = await HostSession.create(self: host, name: 'Standup', advertise: false);
    final ws = await WebSocket.connect(wsUri('127.0.0.1', h.port).toString());
    try {
      ws.add(jsonEncode({'t': 'hello', 'v': 1, 'member': ana.toJson()}));
      final replies = await ws.map((m) => jsonDecode(m as String)['t']).take(2).toList();
      expect(replies, ['error', 'closed']);
      expect(h.state.online.length, 1);
    } finally {
      await ws.close();
      await h.close();
    }
  });

  test('isPrivateAddress only admits local ranges', () async {
    bool p(String s) => isPrivateAddress(InternetAddress(s));
    expect(p('192.168.1.20'), isTrue);
    expect(p('10.0.0.5'), isTrue);
    expect(p('172.20.1.1'), isTrue);
    expect(p('127.0.0.1'), isTrue);
    expect(p('8.8.8.8'), isFalse);
    expect(p('172.32.0.1'), isFalse);
    expect(p('::ffff:192.168.0.4'), isTrue);
  });

  test('probeRoom finds a host without mDNS and ignores empty ports', () async {
    final h = await HostSession.create(self: host, name: 'Standup', emoji: '🚀', advertise: false);
    try {
      final info = await probeRoom('127.0.0.1', h.port);
      expect(info, isNotNull);
      expect(info!['id'], h.roomId);
      expect(info['name'], 'Standup');

      // Grab a port that is certainly closed.
      final tmp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closed = tmp.port;
      await tmp.close();
      expect(await probeRoom('127.0.0.1', closed), isNull);
    } finally {
      await h.close();
    }
  });

  test('fetchRoomInfo rejects services that are not Call Slot rooms', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response.write(req.uri.path == '/info' ? '{"hello":"world"}' : 'nope');
      req.response.close();
    });
    try {
      expect(await fetchRoomInfo(infoUri('127.0.0.1', server.port)), isNull);
    } finally {
      await server.close(force: true);
    }
  });

  test('subnetHosts covers the /24 around each address', () {
    final hosts = subnetHosts(['10.11.6.97', '10.11.6.42', 'bogus']);
    expect(hosts.length, 254);
    expect(hosts.first, '10.11.6.1');
    expect(hosts.last, '10.11.6.254');
    expect(hosts, contains('10.11.6.42'));
  });

  test('host reopens its server on the same port after the OS drops it', () async {
    final h = await HostSession.create(self: host, name: 'Standup', advertise: false);
    try {
      final port = h.port;
      await h.debugDropListener(); // what iOS may do to a suspended app
      await h.recover();
      expect(h.port, port);
      expect((await probeRoom('127.0.0.1', h.port))?['id'], h.roomId);
    } finally {
      await h.close();
    }
  });

  test('a cut-off guest reconnects as soon as it learns a new address', () async {
    final h = await HostSession.create(self: host, name: 'Standup', advertise: false);
    final tmp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final oldAddress = wsUri('127.0.0.1', tmp.port); // nothing listens here any more
    await tmp.close();
    final newAddress = wsUri('127.0.0.1', h.port);
    final c = ClientSession(
      self: ana,
      candidates: [oldAddress],
      displayName: 'Standup',
      displayEmoji: '🚀',
    );
    try {
      unawaited(c.connect());
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(c.status, isNot(LinkStatus.live));

      // Well inside the 700 ms back-off: only an immediate retry makes this.
      c.updateCandidates([newAddress]);
      await until(() => c.status == LinkStatus.live, timeout: const Duration(milliseconds: 500));
      expect(c.address, newAddress);

      // While live, news of other addresses doesn't displace the working one.
      c.updateCandidates([oldAddress]);
      expect(c.address, newAddress);
    } finally {
      await c.close();
      await h.close();
    }
  });
}
