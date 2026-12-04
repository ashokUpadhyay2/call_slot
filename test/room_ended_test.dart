import 'dart:async';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral, UUID;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/net/ble/ble_wire.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class FakePeripheral implements Peripheral {
  @override
  UUID get uuid => UUID.fromString('11111111-2222-3333-4444-555555555555');
}

/// An in-memory Bluetooth-like link (deflated, chunked, reassembled).
class PipeLink implements RoomLink {
  PipeLink();
  late PipeLink other;
  final BleReassembler _in = BleReassembler();
  void Function(String)? _onMessage;
  void Function()? _onDone;
  bool closed = false;

  static (PipeLink, PipeLink) pair() {
    final a = PipeLink();
    final b = PipeLink();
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
    for (final p in bleFrames(message, 185)) {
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
    // Like the real links: what was already sent goes out before it closes.
    await Future<void>(() {});
    if (closed) return;
    closed = true;
    _onDone?.call();
    if (!other.closed) await other.close();
  }
}

void main() {
  const priya = Member(id: 'host', name: 'Priya');
  const ana = Member(id: 'ana', name: 'Ana');

  tearDown(() => ClientSession.debugDialBluetooth = null);

  test('a guest cut off while its room ended is told so on reaching the admin’s next room', () async {
    // The admin's device, as seen over Bluetooth: whichever room it hosts now.
    var hosting = await HostSession.create(self: priya, name: 'Morning 1:1s', advertise: false);
    final firstRoom = hosting.roomId;
    PipeLink? hostEnd;
    var reachable = true;
    ClientSession.debugDialBluetooth = (p) async {
      if (!reachable) throw StateError('out of range');
      final (guestEnd, toHost) = PipeLink.pair();
      hostEnd = toHost;
      hosting.debugAttach(toHost);
      return guestEnd;
    };
    final c = ClientSession(
      self: ana,
      candidates: const [],
      bluetooth: FakePeripheral(),
      displayName: 'Morning 1:1s',
      displayEmoji: '☕️',
    );
    final events = <RoomEvent>[];
    c.events.listen(events.add);
    try {
      unawaited(c.connect());
      await until(() => c.status == LinkStatus.live);
      expect(c.roomId, firstRoom);

      // The guest is cut off (the admin switched networks, walked away…)…
      reachable = false;
      await hostEnd!.close();
      await until(() => c.status == LinkStatus.reconnecting);

      // …and while it can't hear, the admin ends the room and opens another.
      await hosting.close();
      hosting = await HostSession.create(self: priya, name: 'Afternoon 1:1s', advertise: false);
      reachable = true;

      // Back in reach: the guest learns its room ended instead of reconnecting
      // forever — and isn't slipped into the new room.
      await until(() => c.status == LinkStatus.ended, timeout: const Duration(seconds: 10));
      expect(events.any((e) => e.isError && e.title.contains('ended')), isTrue);
      expect(hosting.state.online.map((m) => m.id), ['host']);
    } finally {
      await c.close();
      await hosting.close();
    }
  });

  test('a guest stops reconnecting to a room that vanished, and rejoins when it’s back', () async {
    final h = await HostSession.create(self: priya, name: 'Standup', advertise: false);
    PipeLink? hostEnd;
    var reachable = true;
    var dials = 0;
    ClientSession.debugDialBluetooth = (p) async {
      dials++;
      if (!reachable) throw StateError('out of range');
      final (guestEnd, toHost) = PipeLink.pair();
      hostEnd = toHost;
      h.debugAttach(toHost);
      return guestEnd;
    };
    final c = ClientSession(
      self: ana,
      candidates: const [],
      bluetooth: FakePeripheral(),
      displayName: 'Standup',
      displayEmoji: '🚀',
    );
    try {
      unawaited(c.connect());
      await until(() => c.status == LinkStatus.live);
      expect(c.cutOffFor, Duration.zero);

      reachable = false;
      await hostEnd!.close();
      await until(() => c.status == LinkStatus.reconnecting);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.cutOffFor, greaterThan(Duration.zero));

      // The room is nowhere to be seen for long enough: stop trying.
      c.giveUp();
      expect(c.status, LinkStatus.failed);
      expect(c.lostRoom, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final after = dials;
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(dials, after, reason: 'no more attempts once given up');

      // It shows up again: trying again gets the guest straight back in.
      reachable = true;
      c.retry();
      await until(() => c.status == LinkStatus.live);
      expect(c.lostRoom, isFalse);
      expect(c.cutOffFor, Duration.zero);
      expect(h.state.online.map((m) => m.id), containsAll(['host', 'ana']));
    } finally {
      await c.close();
      await h.close();
    }
  });

  test('giving up only applies while cut off', () async {
    final h = await HostSession.create(self: priya, name: 'Standup', advertise: false);
    ClientSession.debugDialBluetooth = (p) async {
      final (guestEnd, toHost) = PipeLink.pair();
      h.debugAttach(toHost);
      return guestEnd;
    };
    final c = ClientSession(
      self: ana,
      candidates: const [],
      bluetooth: FakePeripheral(),
      displayName: 'Standup',
      displayEmoji: '🚀',
    );
    try {
      unawaited(c.connect());
      await until(() => c.status == LinkStatus.live);
      c.giveUp(); // live: nothing to give up on
      expect(c.status, LinkStatus.live);
      expect(c.lostRoom, isFalse);
    } finally {
      await c.close();
      await h.close();
    }
  });
}
