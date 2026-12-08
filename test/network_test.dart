import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral, UUID;
import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/discovery.dart';
import 'package:call_slot/net/ble/ble_wire.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// A device seen over Bluetooth, for tests.
class FakePeripheral implements Peripheral {
  @override
  UUID get uuid => UUID.fromString('11111111-2222-3333-4444-555555555555');
}

/// One end of an in-memory link that carries messages the way Bluetooth
/// does: deflated, cut into [chunk]-byte packets, and put back together.
class PipeLink implements RoomLink {
  PipeLink(this.chunk);
  final int chunk;
  late PipeLink other;
  final BleReassembler _in = BleReassembler();
  void Function(String)? _onMessage;
  void Function()? _onDone;
  bool closed = false;
  int packets = 0;

  static (PipeLink, PipeLink) pair(int chunk) {
    final a = PipeLink(chunk);
    final b = PipeLink(chunk);
    a.other = b;
    b.other = a;
    return (a, b);
  }

  @override
  RoomTransport get transport => RoomTransport.bluetooth;

  @override
  void listen(void Function(String message) onMessage, {required void Function() onDone}) {
    _onMessage = onMessage;
    _onDone = onDone;
  }

  @override
  void send(String message) {
    if (closed) return;
    for (final p in bleFrames(message, chunk)) {
      expect(p.length, lessThanOrEqualTo(chunk));
      packets++;
      scheduleMicrotask(() {
        if (other.closed) return;
        final m = other._in.add(p);
        if (m != null) other._onMessage?.call(m);
      });
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    _onDone?.call();
    if (!other.closed) await other.close();
  }
}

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

    // Ana's meeting ends and Ben's starts on its own: nobody taps "Start".
    h.send('finish', {'id': h.state.active!.id});
    await until(() => c2.state?.active?.member.id == 'ben');
    expect(log.records.single.guestName, 'Ana');

    // Ben finishes too. Meeting history stays on the admin's device: a guest
    // who asks for it is turned away and sent nothing.
    h.send('finish', {'id': h.state.active!.id});
    expect(log.records.map((r) => r.guestName), ['Ben', 'Ana']);
    expect(log.records.firstWhere((r) => r.guestId == 'ben').note, 'Private');
    final before = guestEvents.where((e) => e.isError).length;
    c.send('get_history');
    await until(() => guestEvents.where((e) => e.isError).length > before);
    expect(guestEvents.where((e) => e.isError).last.title, 'Only the admin can see meeting history.');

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

  test('a guest off the network joins over Bluetooth after Wi-Fi gets a head start', () async {
    final h = await HostSession.create(self: host, name: 'Corridor', availableMinutes: 30, advertise: false);
    PipeLink? hostEnd;
    ClientSession.debugDialBluetooth = (p) async {
      expect(p.uuid, FakePeripheral().uuid);
      final (guestEnd, toHost) = PipeLink.pair(20); // the smallest Bluetooth packet
      hostEnd = toHost;
      h.debugAttach(toHost);
      return guestEnd;
    };
    final c = ClientSession(
      self: ana,
      candidates: [wsUri('10.255.255.1', h.port)], // a network this guest isn't on
      bluetooth: FakePeripheral(),
      displayName: 'Corridor',
      displayEmoji: '☕️',
    );
    try {
      final started = DateTime.now();
      unawaited(c.connect());
      await until(() => c.status == LinkStatus.live, timeout: const Duration(seconds: 10));
      // Wi-Fi was tried first and given its head start.
      expect(DateTime.now().difference(started), greaterThan(const Duration(milliseconds: 1400)));
      expect(c.transport, RoomTransport.bluetooth);
      expect(c.state!.name, 'Corridor');

      c.send('join', {'minutes': 25, 'note': 'Over Bluetooth'});
      await until(() => (h.state.waiting.length) == 1);
      expect(h.state.waiting.single.note, 'Over Bluetooth');
      await until(() => c.state?.waiting.length == 1);
      expect(hostEnd!.packets, greaterThan(5)); // the room state took several packets

      // The admin's actions reach the guest over the same link.
      h.send('start', {'id': h.state.waiting.single.id});
      h.send('finish', {'id': h.state.active!.id});
      await until(() => c.state?.completed.length == 1);
      expect(c.state!.completed.single.member.name, 'Ana');
    } finally {
      ClientSession.debugDialBluetooth = null;
      await c.close();
      await h.close();
    }
  });

  test('everyone in the queue hears when the available time runs out', () async {
    final now = DateTime.now();
    final opened = now.subtract(const Duration(minutes: 15));
    // A room that opened earlier (restored, so its start may be in the past):
    // Ana is in her meeting, Ben is waiting, and the 15 minutes end in 2 s.
    final h = await HostSession.create(
      self: host,
      restore: RoomState(
        id: 'late',
        name: 'Late',
        emoji: '☕️',
        meetingWith: 'Priya',
        host: host,
        createdAt: opened,
        availableFrom: opened.add(const Duration(seconds: 2)),
        availableMinutes: 15,
        queue: [
          QueueEntry(
            id: 'e1',
            member: ana,
            minutes: 10,
            createdAt: opened,
            status: EntryStatus.active,
            startedAt: now.subtract(const Duration(minutes: 5)),
          ),
          QueueEntry(id: 'e2', member: ben, minutes: 5, createdAt: opened),
        ],
      ),
      advertise: false,
    );
    final c = guest(ana, [wsUri('127.0.0.1', h.port)]);
    final c2 = guest(ben, [wsUri('127.0.0.1', h.port)]);
    final hostEvents = <RoomEvent>[];
    final anaEvents = <RoomEvent>[];
    final benEvents = <RoomEvent>[];
    h.events.listen(hostEvents.add);
    c.events.listen(anaEvents.add);
    c2.events.listen(benEvents.add);
    try {
      unawaited(c.connect());
      unawaited(c2.connect());
      await until(() => c.status == LinkStatus.live && c2.status == LinkStatus.live);
      expect(hostEvents.where((e) => e.kind == 'time_up'), isEmpty);

      await until(() => anaEvents.any((e) => e.kind == 'time_up'), timeout: const Duration(seconds: 6));
      final e = anaEvents.firstWhere((e) => e.kind == 'time_up');
      expect(e.title, 'Priya’s available time is over');
      expect(e.subtitle, 'Ana’s meeting is still going · 1 still waiting');
      await until(() => benEvents.any((e) => e.kind == 'time_up'));
      expect(hostEvents.where((e) => e.kind == 'time_up'), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 4500)); // past another host tick
      expect(hostEvents.where((e) => e.kind == 'time_up'), hasLength(1)); // only once
    } finally {
      await c.close();
      await c2.close();
      await h.close();
    }
  });

  test('a guest outside a full queue takes over a slot over the network', () async {
    final h = await HostSession.create(self: host, name: 'Full', availableMinutes: 20, advertise: false);
    final a = guest(ana, [wsUri('127.0.0.1', h.port)]);
    final b = guest(ben, [wsUri('127.0.0.1', h.port)]);
    final benEvents = <RoomEvent>[];
    b.events.listen(benEvents.add);
    try {
      unawaited(a.connect());
      unawaited(b.connect());
      await until(() => a.status == LinkStatus.live && b.status == LinkStatus.live);
      a.send('join', {'minutes': 20});
      await until(() => b.state?.isFull(b.now()) ?? false);
      // Ben is outside the full queue and asks Ana for her slot.
      b.send('swap_request', {'id': b.state!.entryOf('ana')!.id, 'minutes': 15, 'note': 'Quick one'});
      await until(() => a.state?.swapsTo('ana').isNotEmpty ?? false);
      final req = a.state!.swapsTo('ana').single;
      expect((req.takeover, req.fromName, req.minutes), (true, 'Ben', 15));
      a.send('swap_respond', {'id': req.id, 'accept': true});
      await until(() => b.state?.entryOf('ben') != null);
      // 15 of Ana's 20 minutes: Ben goes first, Ana keeps 5 right after.
      expect(b.state!.waiting.map((e) => (e.member.id, e.minutes)), [('ben', 15), ('ana', 5)]);
      expect(b.state!.entryOf('ben')!.note, 'Quick one');
      await until(() => benEvents.any((e) => e.kind == 'swapped_in' && e.targetId == 'ben'));
    } finally {
      await a.close();
      await b.close();
      await h.close();
    }
  });

  test('a guest the admin calls back in hears about it, and their meeting starts', () async {
    final h = await HostSession.create(self: host, name: 'Standup', advertise: false);
    final c = guest(ana, [wsUri('127.0.0.1', h.port)]);
    final events = <RoomEvent>[];
    c.events.listen(events.add);
    try {
      unawaited(c.connect());
      await until(() => c.status == LinkStatus.live && h.state.online.length == 2);
      c.send('join', {'minutes': 10});
      await until(() => h.state.entryOf('ana') != null);
      h.send('start', {'id': h.state.entryOf('ana')!.id});
      h.send('finish', {'id': h.state.entryOf('ana')!.id});
      await until(() => c.state?.completed.length == 1);

      h.send('pull', {'member': 'ana'});
      await until(() => events.any((e) => e.kind == 'pulled_in'));
      final e = events.firstWhere((e) => e.kind == 'pulled_in');
      expect((e.targetId, e.title), ('ana', 'Ana was called back in'));
      expect(c.state!.active?.member.id, 'ana');
      expect(c.state!.active?.minutes, 10);

      // A guest can't call anyone in.
      c.send('pull', {'member': 'ana'});
      await until(() => events.any((e) => e.isError));
    } finally {
      await c.close();
      await h.close();
    }
  });

  group('room-alert topics shared on the same Wi-Fi', () {
    String t(String c) => 'wifi-${c * 22}';

    test('a Wi-Fi is the /24 networks of its addresses; two are the same if they share one', () {
      expect(lanKey(['10.11.6.97', '192.168.43.1', '10.11.6.4', 'bogus']), '10.11.6,192.168.43');
      expect(lanKey(const []), isNull);
      expect(sameLan('10.11.6', '10.11.6,192.168.43'), isTrue);
      expect(sameLan('10.11.6', '10.11.7'), isFalse);
      expect(sameLan(null, '10.11.6'), isFalse);
    });

    test('only what looks like topics is taken from another phone', () {
      final w = wifiTopicsFrom({
        'lan': '10.11.6',
        'topics': [t('a'), 'news', t('a'), 7, '${t('b')}x', t('b'), t('c'), t('d'), t('e'), t('f')],
      })!;
      expect(w.lan, '10.11.6');
      expect(w.topics, [t('a'), t('b'), t('c'), t('d'), t('e')]);
      expect(wifiTopicsFrom({'lan': '10.11.6', 'topics': ['news']}), isNull);
      expect(wifiTopicsFrom({'lan': 'anywhere', 'topics': [t('a')]}), isNull);
      expect(wifiTopicsFrom({'lan': '10.11.6'}), isNull);
      expect(wifiTopicsFrom('10.11.6'), isNull);
      final json = wifiTopicsJson((lan: '10.11.6', topics: [t('a')]));
      expect(wifiTopicsFrom(jsonDecode(jsonEncode(json)))?.topics, [t('a')]);
    });

    test("the admin's phone hands its topics to guests, and takes theirs, over the Wi-Fi", () async {
      final ips = await lanIPv4Addresses();
      if (ips.isEmpty) {
        markTestSkipped('No Wi-Fi on this machine');
        return;
      }
      final lan = lanKey(ips)!;
      final heard = <WifiTopics>[];
      final h = await HostSession.create(
        self: host,
        name: 'Standup',
        advertise: false,
        wifiTopics: () => (lan: lan, topics: [t('a')]),
        onWifiTopics: heard.add,
      );
      final c = ClientSession(
        self: ana,
        candidates: [wsUri(ips.first, h.port)],
        displayName: 'Standup',
        displayEmoji: '🚀',
        wifiTopics: () => (lan: lan, topics: [t('b')]),
      );
      final home = ClientSession(
        self: ben,
        candidates: [wsUri(ips.first, h.port)],
        displayName: 'Standup',
        displayEmoji: '🚀',
        // What Ben's phone saw on his home Wi-Fi isn't passed on.
        wifiTopics: () => (lan: '192.0.2', topics: [t('c')]),
      );
      WebSocket? liar;
      try {
        final info = await fetchRoomInfo(infoUri(ips.first, h.port));
        final shared = wifiTopicsFrom(info?['wifi']);
        expect(shared?.lan, lan);
        expect(shared?.topics, [t('a')]);

        unawaited(c.connect());
        unawaited(home.connect());
        await until(() => c.status == LinkStatus.live && home.status == LinkStatus.live);
        await until(() => heard.isNotEmpty);
        expect(heard.map((w) => '${w.lan} ${w.topics}'), ['$lan ${[t('b')]}']);

        // A guest claiming another Wi-Fi's topics: the admin's phone checks.
        liar = await WebSocket.connect(wsUri(ips.first, h.port).toString());
        final replies = liar.cast<String>().asBroadcastStream();
        liar.add(jsonEncode({
          't': 'hello',
          'v': kProtocolVersion,
          'member': const Member(id: 'eve', name: 'Eve').toJson(),
          'wifi': {'lan': '192.0.2', 'topics': [t('d')]},
        }));
        await replies.firstWhere((m) => (jsonDecode(m) as Map)['t'] == 'state');
        expect(heard, hasLength(1));
      } finally {
        await liar?.close();
        await c.close();
        await home.close();
        await h.close();
      }
    });
  });
}
