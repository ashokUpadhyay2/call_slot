// ignore_for_file: invalid_use_of_visible_for_testing_member
// Load and sanity tests for the room protocol: one admin's phone hosting, 20
// guests (WebSocket and Bluetooth-style links) all acting at once.
//
//   flutter test load_test/room_load_test.dart --reporter expanded
//   flutter test load_test/room_load_test.dart --dart-define=LOAD_SECONDS=120
//
// Everything runs in one process on loopback, so timings include all 21
// devices sharing one CPU: read them as an upper bound.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _seconds = int.fromEnvironment('LOAD_SECONDS', defaultValue: 30);
const _seed = int.fromEnvironment('LOAD_SEED', defaultValue: 7);

// ignore: avoid_print
void say(Object o) => print(o);

void main() {
  const admin = Member(id: 'admin', name: 'Priya Sharma');

  tearDown(() => ClientSession.debugDialBluetooth = null);

  test('20 guests hammer one room for $_seconds s: no crashes, rules hold, everyone converges', () async {
    final rng = Random(_seed);
    late HostSession h;
    final bots = <Bot>[];
    final violations = <String>{};
    final hostAt = <int, DateTime>{};
    final hostErrors = <String, int>{};
    final guestErrors = <String, int>{};
    final actions = <String, int>{};
    var maxPayload = 0;
    var changes = 0;
    var lastRevision = -1;

    final uncaught = await collectUncaught(() async {
      final log = MeetingLog();
      h = await HostSession.create(
        self: admin,
        name: '1:1s with Priya',
        meetingWith: 'Priya · Eng Manager',
        availableMinutes: 360,
        log: log,
        advertise: false,
      );
      wireBluetoothTo(() => h);
      h.addListener(() {
        final st = h.state;
        if (st.revision < lastRevision) violations.add('host revision went backwards');
        lastRevision = st.revision;
        hostAt.putIfAbsent(st.revision, DateTime.now);
        violations.addAll(invariants(st));
        if (changes++ % 10 == 0) maxPayload = max(maxPayload, utf8.encode(jsonEncode(st.toJson())).length);
      });
      h.events.where((e) => e.isError).listen((e) => hostErrors.update(e.title, (n) => n + 1, ifAbsent: () => 1));

      // 14 on Wi-Fi, 6 over Bluetooth.
      for (var i = 0; i < 20; i++) {
        bots.add(Bot(
          Member(id: 'g$i', name: names[i]),
          i % 10 < 7 ? RoomTransport.wifi : RoomTransport.bluetooth,
          h.port,
        ));
      }

      // 1. Everyone connects at once.
      final t0 = DateTime.now();
      for (final b in bots) {
        b.open();
      }
      await until(() => bots.every((b) => b.live) && h.state.online.length == 21,
          timeout: const Duration(seconds: 30), what: 'all 20 connected');
      final connectMs = DateTime.now().difference(t0).inMilliseconds;

      // 2. Everyone joins at the same moment.
      final t1 = DateTime.now();
      for (final b in bots) {
        b.send('join', {'minutes': 5 + rng.nextInt(21), 'note': notes[rng.nextInt(notes.length)]});
      }
      await until(() {
        final rev = h.state.revision;
        return bots.every((b) => b.s?.state?.revision == rev) &&
            bots.every((b) => b.s!.state!.entryOf(b.member.id) != null || b.events.any((e) => e.isError));
      }, timeout: const Duration(seconds: 20), what: 'join storm settled');
      final joinMs = DateTime.now().difference(t1).inMilliseconds;
      final joined = h.state.queue.length;

      // 3. Chaos: every guest and the admin act at random for _seconds.
      final end = DateTime.now().add(const Duration(seconds: _seconds));
      Future<void> guest(Bot b, Random r) async {
        while (DateTime.now().isBefore(end)) {
          await Future<void>.delayed(Duration(milliseconds: 40 + r.nextInt(220)));
          final s = b.s;
          final st = s?.state;
          if (s == null || st == null || !b.live) continue;
          final mine = st.entryOf(b.member.id);
          final toMe = st.swapsTo(b.member.id);
          final others = st.waiting.where((e) => e.member.id != b.member.id).toList();
          final roll = r.nextInt(100);
          void act(String t, [Map<String, dynamic> p = const {}]) {
            actions.update(t, (n) => n + 1, ifAbsent: () => 1);
            b.send(t, p);
          }

          if (toMe.isNotEmpty && roll < 40) {
            act('swap_respond', {'id': toMe[r.nextInt(toMe.length)].id, 'accept': r.nextInt(10) < 6});
          } else if (mine == null) {
            if (roll < 65) {
              act('join', {'minutes': 5 + r.nextInt(21), 'note': notes[r.nextInt(notes.length)]});
            } else if (roll < 85 && others.isNotEmpty) {
              // Outside the queue: ask for someone's slot (a takeover).
              act('swap_request', {'id': others[r.nextInt(others.length)].id, 'minutes': 5 + r.nextInt(10)});
            } else if (roll < 90) {
              act('get_history');
            }
          } else if (mine.isWaiting) {
            if (roll < 12) {
              act('edit', {'id': mine.id, 'minutes': 5 + r.nextInt(30)});
            } else if (roll < 22) {
              act('edit', {'id': mine.id, 'note': notes[r.nextInt(notes.length)]});
            } else if (roll < 40 && others.isNotEmpty) {
              act('swap_request', {'id': others[r.nextInt(others.length)].id});
            } else if (roll < 46) {
              final out = st.swapFrom(b.member.id);
              if (out != null) act('swap_cancel', {'id': out.id});
            } else if (roll < 54) {
              act('move', {'id': mine.id, 'delta': 1});
            } else if (roll < 59) {
              act('leave', {'id': mine.id});
            } else if (roll < 62) {
              actions.update('reconnect', (n) => n + 1, ifAbsent: () => 1);
              await b.reconnect();
            }
          } else if (roll < 3) {
            act('finish', {'id': mine.id}); // not allowed: must be refused, not crash
          }
        }
      }

      Future<void> adminLoop(Random r) async {
        while (DateTime.now().isBefore(end)) {
          await Future<void>.delayed(Duration(milliseconds: 120 + r.nextInt(380)));
          final st = h.state;
          final a = st.active;
          final up = st.upNext;
          final roll = r.nextInt(100);
          void act(String t, [Map<String, dynamic> p = const {}]) {
            actions.update('admin:$t', (n) => n + 1, ifAbsent: () => 1);
            h.send(t, p);
          }

          if (a != null && roll < 45) {
            act('finish', {'id': a.id});
          } else if (a == null && up != null && roll < 70) {
            act('start', {'id': up.id});
          } else if (roll < 80 && st.waiting.length > 2) {
            final e = st.waiting[r.nextInt(st.waiting.length)];
            act('move', {'id': e.id, 'delta': r.nextInt(7) - 3});
          } else if (roll < 84 && st.waiting.isNotEmpty) {
            act('leave', {'id': st.waiting[r.nextInt(st.waiting.length)].id});
          } else if (roll < 90 && st.completed.isNotEmpty) {
            act('set_next', {'id': st.completed[r.nextInt(st.completed.length)].id, 'text': 'Next week · w/c Mon'});
          } else if (roll < 92) {
            act('set_window', {
              'from': st.availableFrom.millisecondsSinceEpoch,
              'minutes': min(720, st.availableMinutes + 30),
            });
          }
        }
      }

      await Future.wait([
        for (var i = 0; i < bots.length; i++) guest(bots[i], Random(_seed * 100 + i)),
        adminLoop(Random(_seed * 1000)),
      ]);

      // 4. Quiet: every guest must end up with exactly the host's room.
      String hostJson() => jsonEncode(h.state.toJson());
      await until(
        () => bots.every((b) => b.live && b.s!.state != null && jsonEncode(b.s!.state!.toJson()) == hostJson()),
        timeout: const Duration(seconds: 20),
        what: 'every guest converged on the host state',
      );
      expect(h.state.online.length, 21);

      // Report.
      for (final b in bots) {
        for (final e in b.events.where((e) => e.isError)) {
          guestErrors.update(e.title, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      final lat = <int>[];
      for (final b in bots) {
        b.firstSeen.forEach((rev, at) {
          final sent = hostAt[rev];
          if (sent != null) lat.add(at.difference(sent).inMilliseconds);
        });
      }
      final wifiLat = <int>[], bleLat = <int>[];
      for (final b in bots) {
        final into = b.transport == RoomTransport.wifi ? wifiLat : bleLat;
        b.firstSeen.forEach((rev, at) {
          final sent = hostAt[rev];
          if (sent != null) into.add(at.difference(sent).inMilliseconds);
        });
      }
      say('''
==== 20-guest load run (seed $_seed, ${_seconds}s chaos) ====
connect storm:      all 20 live in $connectMs ms
join storm:         $joined/20 got a slot, settled in $joinMs ms
host changes:       $changes (final revision ${h.state.revision})
guest actions:      ${actions.entries.where((e) => !e.key.startsWith('admin')).map((e) => '${e.key}=${e.value}').join(', ')}
admin actions:      ${actions.entries.where((e) => e.key.startsWith('admin')).map((e) => '${e.key.substring(6)}=${e.value}').join(', ')}
meetings completed: ${log.records.length}  (history in room: ${h.state.history.length})
reconnects:         ${bots.fold<int>(0, (s, b) => s + b.reconnects)}
state updates seen: ${bots.fold<int>(0, (s, b) => s + b.states)} across 20 guests
largest state JSON: ${(maxPayload / 1024).toStringAsFixed(1)} KB
update latency:     Wi-Fi p50 ${pct(wifiLat, .5)} ms, p95 ${pct(wifiLat, .95)} ms, max ${pct(wifiLat, 1)} ms
                    Bluetooth-sim p50 ${pct(bleLat, .5)} ms, p95 ${pct(bleLat, .95)} ms, max ${pct(bleLat, 1)} ms
refusals to guests: ${guestErrors.entries.map((e) => '\n  ${e.value}× ${e.key}').join()}
refusals to admin:  ${hostErrors.entries.map((e) => '\n  ${e.value}× ${e.key}').join()}
final queue:        ${h.state.queue.length} (${h.state.active != null ? '1 in meeting, ' : ''}${h.state.waiting.length} waiting, ${h.state.swaps.length} swap requests)
''');
      for (final b in bots) {
        await b.close();
      }
      await h.close();
    });

    say(uncaught.isEmpty ? 'uncaught errors:    none' : 'UNCAUGHT ERRORS:\n${uncaught.join('\n')}');
    say(violations.isEmpty ? 'rule violations:    none' : 'RULE VIOLATIONS:\n  ${violations.join('\n  ')}');
    expect(uncaught, isEmpty, reason: 'nothing may throw while 20 guests use the room');
    expect(violations, isEmpty, reason: 'room rules must hold after every change');
    final bad = guestErrors.keys.where(unexpectedErrors.contains).toList();
    expect(bad, isEmpty, reason: 'guests got errors that mean the host lost track of them');
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('20 guests drop and reconnect over and over: everyone keeps their place', () async {
    final rng = Random(_seed + 1);
    late HostSession h;
    final uncaught = await collectUncaught(() async {
      h = await HostSession.create(self: admin, name: 'Churn', availableMinutes: 600, advertise: false);
      final hostEnds = wireBluetoothTo(() => h);
      final bots = [
        for (var i = 0; i < 20; i++)
          Bot(Member(id: 'g$i', name: names[i]), i.isEven ? RoomTransport.wifi : RoomTransport.bluetooth, h.port),
      ];
      for (final b in bots) {
        b.open();
      }
      await until(() => bots.every((b) => b.live), timeout: const Duration(seconds: 30), what: 'connected');
      for (final b in bots) {
        b.send('join', {'minutes': 10 + rng.nextInt(15)});
      }
      await until(() => h.state.waiting.length == 20, what: '20 in line');
      final before = [for (final e in h.state.waiting) e.id];

      final t0 = DateTime.now();
      for (var round = 0; round < 8; round++) {
        final victims = (bots.toList()..shuffle(rng)).take(10).toList();
        await Future.wait([
          for (final b in victims)
            () async {
              await Future<void>.delayed(Duration(milliseconds: rng.nextInt(150)));
              if (b.transport == RoomTransport.bluetooth && rng.nextBool()) {
                // Out of range: a Bluetooth link just dies; its guest reconnects by itself.
                final open = hostEnds.where((e) => !e.closed).toList();
                if (open.isNotEmpty) open[rng.nextInt(open.length)].cut();
              } else {
                await b.reconnect(); // app restarted
              }
            }(),
        ]);
        await Future<void>.delayed(Duration(milliseconds: 100 + rng.nextInt(300)));
      }
      await until(() => bots.every((b) => b.live) && h.state.online.length == 21,
          timeout: const Duration(seconds: 30), what: 'everyone back online');
      final after = [for (final e in h.state.waiting) e.id];
      final rejoinMs = DateTime.now().difference(t0).inMilliseconds;
      say('churn: 8 rounds × 10 drops, all 20 back online and in line; took $rejoinMs ms; '
          'online=${h.state.online.length}, waiting=${h.state.waiting.length}');
      expect(after, before, reason: 'dropping a connection must not cost anyone their place');
      for (final b in bots) {
        await b.close();
      }
      await until(() => h.state.online.length == 1, what: 'host sees everyone gone');
      await h.close();
    });
    expect(uncaught, isEmpty, reason: uncaught.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('malformed and oversized messages from a guest do not take the room down', () async {
    late HostSession h;
    final crashedBy = <String, String>{};
    final uncaught = <String>[];
    final done = Completer<void>();
    runZonedGuarded(() async {
      try {
        h = await HostSession.create(self: admin, name: 'Garbage', availableMinutes: 120, advertise: false);
        final ws = await WebSocket.connect(wsUri('127.0.0.1', h.port).toString());
        final replies = <Map<String, dynamic>>[];
        ws.listen((m) => replies.add(Map<String, dynamic>.from(jsonDecode(m as String) as Map)));
        ws.add(jsonEncode({'t': 'hello', 'v': kProtocolVersion, 'member': const Member(id: 'x', name: 'Mallory').toJson()}));
        await until(() => replies.any((r) => r['t'] == 'state'), what: 'raw client admitted');
        ws.add(jsonEncode({'t': 'join', 'minutes': 10}));
        await until(() => h.state.waiting.length == 1, what: 'raw client joined');
        final myEntry = h.state.waiting.single.id;

        final payloads = <String, String>{
          'not JSON': 'not json',
          'JSON array': '[]',
          'JSON number': '42',
          'JSON null': 'null',
          'empty object': '{}',
          't is null': '{"t":null}',
          't is a number': '{"t":5}',
          'unknown action': '{"t":"dance"}',
          'minutes as text': '{"t":"edit","id":"$myEntry","minutes":"abc"}',
          'minutes huge': '{"t":"edit","id":"$myEntry","minutes":1e12}',
          'minutes negative': '{"t":"edit","id":"$myEntry","minutes":-50}',
          'note as number': '{"t":"edit","id":"$myEntry","note":12345}',
          'id as number': '{"t":"edit","id":123,"minutes":10}',
          'id as list': '{"t":"leave","id":["a"]}',
          'unknown id': '{"t":"edit","id":"nope","minutes":10}',
          'delta as text': '{"t":"move","id":"$myEntry","delta":"up"}',
          'swap id as object': '{"t":"swap_respond","id":{"a":1},"accept":true}',
          'accept as text': '{"t":"swap_respond","id":"zz","accept":"yes"}',
          'set_window as guest': '{"t":"set_window","from":"soon","minutes":60}',
          'set_next text as number': '{"t":"set_next","id":"x","text":5}',
          'start as guest': '{"t":"start","id":"$myEntry"}',
          'hello v as text': '{"t":"hello","v":"3","member":{"id":"m2","name":"Two"}}',
          'hello member id as number': '{"t":"hello","v":$kProtocolVersion,"member":{"id":5,"name":"x"}}',
          'hello room as number': '{"t":"hello","v":$kProtocolVersion,"room":7,"member":{"id":"x","name":"Mallory"}}',
          '100 KB note': jsonEncode({'t': 'edit', 'id': myEntry, 'note': 'x' * 100000}),
          '2 MB message': jsonEncode({'t': 'edit', 'id': myEntry, 'note': 'y' * 2000000}),
          'deeply nested': '${'[' * 5000}${']' * 5000}',
        };
        for (final MapEntry(key: name, value: p) in payloads.entries) {
          final n = uncaught.length;
          ws.add(p);
          await Future<void>.delayed(const Duration(milliseconds: 120));
          if (uncaught.length > n) crashedBy[name] = uncaught.last.split('\n').first;
        }

        // Is the room still working for a normal guest afterwards?
        final b = Bot(const Member(id: 'ok', name: 'Normal Guest'), RoomTransport.wifi, h.port)..open();
        await until(() => b.live, what: 'normal guest still gets in');
        b.send('join', {'minutes': 15});
        await until(() => h.state.entryOf('ok') != null, what: 'normal guest can still join');
        final note = h.state.entryOf('x')?.note ?? '';
        say('after garbage: room alive, ${h.state.waiting.length} waiting; '
            'Mallory\'s note is ${note.length} chars (cap is 120)');
        expect(note.length, lessThanOrEqualTo(120));
        await b.close();
        await ws.close();
        await h.close();
        done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      }
    }, (e, st) {
      final where = st.toString().split('\n').where((l) => l.contains('call_slot')).take(3).join(' <- ');
      uncaught.add('$e @ $where');
    });
    await done.future;
    if (crashedBy.isEmpty) {
      say('malformed messages: none threw');
    } else {
      say('MALFORMED MESSAGES THAT THREW INSIDE THE HOST (${crashedBy.length}):');
      crashedBy.forEach((k, v) => say('  - $k → $v'));
    }
    expect(crashedBy, isEmpty, reason: 'the host should reject bad input, not throw');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a burst of 1000 actions from one guest while 20 watch', () async {
    late HostSession h;
    final uncaught = await collectUncaught(() async {
      h = await HostSession.create(self: admin, name: 'Burst', availableMinutes: 600, advertise: false);
      final bots = [
        for (var i = 0; i < 20; i++) Bot(Member(id: 'g$i', name: names[i]), RoomTransport.wifi, h.port),
      ];
      for (final b in bots) {
        b.open();
      }
      await until(() => bots.every((b) => b.live), timeout: const Duration(seconds: 30), what: 'connected');
      for (final b in bots) {
        b.send('join', {'minutes': 10});
      }
      await until(() => h.state.waiting.length == 20, what: '20 in line');
      final spammer = bots.first;
      final id = h.state.entryOf(spammer.member.id)!.id;
      final rev0 = h.state.revision;
      final t0 = DateTime.now();
      for (var i = 0; i < 1000; i++) {
        spammer.s!.send('edit', {'id': id, 'note': 'burst $i'});
      }
      await until(() => h.state.entryOf(spammer.member.id)!.note == 'burst 999',
          timeout: const Duration(seconds: 60), what: 'host processed the burst');
      final hostMs = DateTime.now().difference(t0).inMilliseconds;
      final rev = h.state.revision;
      await until(() => bots.every((b) => b.s!.state?.revision == rev),
          timeout: const Duration(seconds: 60), what: 'everyone caught up');
      final allMs = DateTime.now().difference(t0).inMilliseconds;
      say('burst: 1000 edits → ${rev - rev0} host changes in $hostMs ms; '
          '20 guests × ${rev - rev0} updates delivered by $allMs ms');
      for (final b in bots) {
        await b.close();
      }
      await h.close();
    });
    expect(uncaught, isEmpty, reason: uncaught.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('headroom: 20, 50 and 100 guests on Wi-Fi', () async {
    final rows = <String>[];
    final uncaught = await collectUncaught(() async {
      for (final n in [20, 50, 100]) {
        final h = await HostSession.create(self: admin, name: 'Ramp $n', availableMinutes: 720, advertise: false);
        final bots = [
          for (var i = 0; i < n; i++) Bot(Member(id: 'g$i', name: '${names[i % names.length]} $i'), RoomTransport.wifi, h.port),
        ];
        final t0 = DateTime.now();
        for (final b in bots) {
          b.open();
        }
        await until(() => bots.every((b) => b.live), timeout: const Duration(seconds: 60), what: '$n connected');
        final connectMs = DateTime.now().difference(t0).inMilliseconds;
        for (final b in bots) {
          b.send('join', {'minutes': 5, 'note': 'Load $n'});
        }
        await until(() => h.state.waiting.length == n, timeout: const Duration(seconds: 60), what: '$n in line');
        // 20 meetings: each start and finish goes out to everyone.
        final fanout = <int>[];
        for (var i = 0; i < 20; i++) {
          for (final t in ['start', 'finish']) {
            final id = t == 'start' ? h.state.upNext!.id : h.state.active!.id;
            final s0 = DateTime.now();
            h.send(t, {'id': id});
            final rev = h.state.revision;
            await until(() => bots.every((b) => (b.s!.state?.revision ?? 0) >= rev),
                timeout: const Duration(seconds: 30), what: 'fan-out');
            fanout.add(DateTime.now().difference(s0).inMilliseconds);
          }
        }
        final kb = utf8.encode(jsonEncode(h.state.toJson())).length / 1024;
        rows.add('${'$n'.padLeft(4)} guests | connect ${'$connectMs'.padLeft(5)} ms | '
            'update reaches everyone p50 ${pct(fanout, .5).toStringAsFixed(0).padLeft(4)} ms, '
            'max ${pct(fanout, 1).toStringAsFixed(0).padLeft(4)} ms | state ${kb.toStringAsFixed(1)} KB');
        for (final b in bots) {
          await b.close();
        }
        await h.close();
      }
    });
    say('==== headroom ====\n${rows.join('\n')}');
    expect(uncaught, isEmpty, reason: uncaught.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
