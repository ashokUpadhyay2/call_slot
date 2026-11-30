import 'dart:async';
import 'dart:io';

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

  test('a guest joins over WebSocket, queues, and gets called', () async {
    final h = await HostSession.create(
      self: host,
      name: 'Manager 1:1s',
      emoji: '☕️',
      meetingWith: 'Priya',
      advertise: false,
    );
    final c = ClientSession(
      self: ana,
      candidates: [wsUri('10.255.255.1', h.port), wsUri('127.0.0.1', h.port)], // first one is unreachable
      displayName: 'Manager 1:1s',
      displayEmoji: '☕️',
    );
    final guestEvents = <RoomEvent>[];
    c.events.listen(guestEvents.add);
    unawaited(c.connect());

    await until(() => c.status == LinkStatus.live, timeout: const Duration(seconds: 10));
    expect(c.state!.name, 'Manager 1:1s');
    await until(() => h.state.online.length == 2);

    // Host queues first, guest second.
    h.send('join', {'minutes': 10});
    c.send('join', {'minutes': 15, 'note': 'Promo'});
    await until(() => (c.state?.waiting.length ?? 0) == 2);
    expect(c.state!.positionOf('ana'), 2);

    // Guest can't start out of turn — gets an error event.
    c.send('start', {'id': c.state!.entryOf('ana')!.id});
    await until(() => guestEvents.any((e) => e.isError));

    h.send('start', {'id': h.state.entryOf('host')!.id});
    await until(() => c.state?.active?.member.id == 'host');
    h.send('finish', {'id': h.state.active!.id});
    await until(() => c.state?.upNext?.member.id == 'ana');
    await until(() => guestEvents.any((e) => e.kind == 'called' && e.targetId == 'ana'));

    c.send('start', {'id': c.state!.entryOf('ana')!.id});
    await until(() => h.state.active?.member.id == 'ana');

    // Host ends the room — guest is told.
    await h.close();
    await until(() => c.status == LinkStatus.ended);
    await c.close();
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
