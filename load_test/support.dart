// ignore_for_file: invalid_use_of_visible_for_testing_member
// Shared helpers for the load / sanity tests in this folder.
import 'dart:async';
import 'dart:math';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral, UUID;
import 'package:call_slot/core/room_engine.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:call_slot/net/ble/ble_wire.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:call_slot/net/room_session.dart';

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 10), String what = ''}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class FakePeripheral implements Peripheral {
  @override
  UUID get uuid => UUID.fromString('11111111-2222-3333-4444-555555555555');
}

/// An in-memory link that behaves like the app's Bluetooth link: messages are
/// deflated, cut into [chunk]-byte packets and put back together.
class MemLink implements RoomLink {
  MemLink(this.chunk);
  final int chunk;
  late MemLink other;
  final BleReassembler _in = BleReassembler();
  void Function(String)? _onMessage;
  void Function()? _onDone;
  bool closed = false;

  static (MemLink, MemLink) pair({int chunk = 185}) {
    final a = MemLink(chunk);
    final b = MemLink(chunk);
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
      scheduleMicrotask(() {
        if (other.closed) return;
        final m = other._in.add(p);
        if (m != null) other._onMessage?.call(m);
      });
    }
  }

  /// Drops the link at once, like walking out of range (nothing queued goes out).
  void cut() {
    if (closed) return;
    closed = true;
    _onDone?.call();
    other.cut();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    await Future<void>(() {}); // what was already sent goes out first
    if (closed) return;
    closed = true;
    _onDone?.call();
    if (!other.closed) await other.close();
  }
}

/// Routes every Bluetooth dial from a [ClientSession] to [host] over a [MemLink].
/// Returns the host-side ends so a test can cut them.
List<MemLink> wireBluetoothTo(HostSession Function() host) {
  final hostEnds = <MemLink>[];
  ClientSession.debugDialBluetooth = (p) async {
    final (guestEnd, hostEnd) = MemLink.pair();
    hostEnds.add(hostEnd);
    host().debugAttach(hostEnd);
    return guestEnd;
  };
  return hostEnds;
}

/// One simulated guest phone.
class Bot {
  Bot(this.member, this.transport, this.port);
  final Member member;
  final RoomTransport transport;
  final int port;
  ClientSession? s;
  final List<RoomEvent> events = [];
  final Map<int, DateTime> firstSeen = {};
  int states = 0;
  int reconnects = 0;
  int sent = 0;

  ClientSession open() {
    final c = transport == RoomTransport.wifi
        ? ClientSession(self: member, candidates: [wsUri('127.0.0.1', port)], displayName: 'Load', displayEmoji: '☕️')
        : ClientSession(
            self: member, candidates: const [], bluetooth: FakePeripheral(), displayName: 'Load', displayEmoji: '☕️');
    c.events.listen(events.add);
    c.addListener(() {
      final r = c.state?.revision;
      if (r != null && firstSeen[r] == null) {
        firstSeen[r] = DateTime.now();
        states++;
      }
    });
    s = c;
    unawaited(c.connect());
    return c;
  }

  Future<void> reconnect() async {
    final old = s;
    s = null;
    await old?.close();
    reconnects++;
    open();
  }

  bool get live => s?.status == LinkStatus.live;

  void send(String type, [Map<String, dynamic> payload = const {}]) {
    sent++;
    s?.send(type, payload);
  }

  Future<void> close() async => s?.close();
}

/// Errors a well-behaved guest should never see: they mean the host lost track
/// of something, not that a room rule said no.
const unexpectedErrors = {
  'Unknown action.',
  'You are not connected to this room.',
  'Something went wrong',
  'Not connected',
};

/// Room rules that must hold after every change. Returns what's broken.
List<String> invariants(RoomState st) {
  final out = <String>[];
  final active = st.queue.where((e) => e.isActive).toList();
  if (active.length > 1) out.add('${active.length} meetings active at once');
  if (active.isNotEmpty && !st.queue.first.isActive) out.add('active meeting is not first in the queue');
  for (final e in st.queue) {
    if (!e.isActive && !e.isWaiting) out.add('queue holds a ${e.status.name} entry (${e.member.name})');
  }
  final members = st.queue.map((e) => e.member.id).toList();
  if (members.toSet().length != members.length) out.add('someone is in the queue twice');
  final ids = [...st.queue.map((e) => e.id), ...st.history.map((e) => e.id)];
  if (ids.toSet().length != ids.length) out.add('entry id appears twice across queue + history');
  if (st.online.isEmpty || st.online.first.id != st.host.id) out.add('host is not first in the online list');
  final online = st.online.map((m) => m.id).toList();
  if (online.toSet().length != online.length) out.add('someone is listed online twice');
  if (st.history.length > RoomEngine.historyLimit) out.add('history over its limit: ${st.history.length}');
  for (final s in st.swaps) {
    final to = st.entryById(s.toEntryId);
    if (to == null || !to.isWaiting) out.add('swap ${s.id} points at a slot that is not waiting');
    final from = s.fromEntryId;
    if (from != null) {
      final f = st.entryById(from);
      if (f == null || !f.isWaiting) out.add('swap ${s.id} comes from a slot that is not waiting');
    }
  }
  final booked = st.queue.fold<int>(0, (sum, e) => sum + e.minutes);
  if (booked > st.availableMinutes) out.add('queue books $booked min of a ${st.availableMinutes} min window');
  return out;
}

/// Percentile of [xs] (sorted copy), in ms.
double pct(List<int> xs, double p) {
  if (xs.isEmpty) return double.nan;
  final s = [...xs]..sort();
  return s[min(s.length - 1, (s.length * p).floor())].toDouble();
}

/// Runs [body] catching every uncaught async error (from socket callbacks,
/// timers…) instead of failing on the first, and returns them.
Future<List<String>> collectUncaught(Future<void> Function() body) async {
  final uncaught = <String>[];
  final done = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
      done.complete();
    } catch (e, st) {
      done.completeError(e, st);
    }
  }, (e, st) {
    final where = st.toString().split('\n').where((l) => l.contains('call_slot')).take(4).join('\n    ');
    uncaught.add('$e\n    $where');
  });
  await done.future;
  return uncaught;
}

final names = [
  'Ana Lopez', 'Ben Okafor', 'Cat Nguyen', 'Dan Ross', 'Eve Martins', 'Farhan Siddiqui', 'Gita Rao',
  'Hiro Tanaka', 'Ines García-Fernández', 'Jon O’Neill', 'Kavya Krishnamurthy', 'Lars Øvergaard',
  'Mei 王', 'Nikolai Alexandrovich Petrovsky', 'Olu Adeyemi', 'Priyanka 🎉', 'Quinn', 'Rania العلي',
  'Sven Bartholomew Montgomery-Fitzgerald III', 'Tom', 'Uma Venkataraman', 'Vic', 'Wen', 'Xavi',
];

final notes = [
  '',
  'Promo case',
  'Q4 roadmap and the hiring plan for next quarter, plus a quick word about the offsite budget',
  'Visa letter 📄',
  '1:1',
  'Need to talk about the on-call rotation — it has been rough the last three weeks and I would like to propose a fix',
];
