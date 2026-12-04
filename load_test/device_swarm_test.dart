// ignore_for_file: invalid_use_of_visible_for_testing_member
// Bot swarm for testing the real app on a phone over USB.
//
// Phone is the ADMIN (it hosts a room; 20 bots on this PC join it):
//   adb forward tcp:47820 tcp:47820
//   flutter test load_test/device_swarm_test.dart --dart-define=MODE=join --dart-define=LOAD_SECONDS=180
//
// Phone is a GUEST (this PC hosts a room with 19 bots; the phone joins it at
// 127.0.0.1 with "Join by address"):
//   adb reverse tcp:47820 tcp:47820
//   flutter test load_test/device_swarm_test.dart --dart-define=MODE=host --dart-define=LOAD_SECONDS=180
import 'dart:async';
import 'dart:math';

import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _mode = String.fromEnvironment('MODE', defaultValue: 'join');
const _seconds = int.fromEnvironment('LOAD_SECONDS', defaultValue: 180);
const _port = int.fromEnvironment('PORT', defaultValue: kPreferredPort);
const _bots = int.fromEnvironment('BOTS', defaultValue: 20);

// ignore: avoid_print
void say(Object o) => print('[swarm ${DateTime.now().toIso8601String().substring(11, 19)}] $o');

Future<void> _churn(List<Bot> bots, DateTime end, {HostSession? admin}) async {
  final counts = <String, int>{};
  void count(String k) => counts.update(k, (n) => n + 1, ifAbsent: () => 1);
  Future<void> guest(Bot b, Random r) async {
    while (DateTime.now().isBefore(end)) {
      // Slower than the in-process test: closer to people tapping on phones.
      await Future<void>.delayed(Duration(milliseconds: 400 + r.nextInt(2600)));
      final st = b.s?.state;
      if (st == null || !b.live) continue;
      final mine = st.entryOf(b.member.id);
      final toMe = st.swapsTo(b.member.id);
      final others = st.waiting.where((e) => e.member.id != b.member.id).toList();
      final roll = r.nextInt(100);
      if (toMe.isNotEmpty && roll < 50) {
        count('swap_respond');
        b.send('swap_respond', {'id': toMe.first.id, 'accept': r.nextInt(10) < 6});
      } else if (mine == null) {
        count('join');
        b.send('join', {'minutes': 5 + r.nextInt(16), 'note': notes[r.nextInt(notes.length)]});
      } else if (mine.isWaiting) {
        if (roll < 15) {
          count('edit');
          b.send('edit', {'id': mine.id, 'minutes': 5 + r.nextInt(20), 'note': notes[r.nextInt(notes.length)]});
        } else if (roll < 35 && others.isNotEmpty) {
          count('swap_request');
          b.send('swap_request', {'id': others[r.nextInt(others.length)].id});
        } else if (roll < 45) {
          count('move');
          b.send('move', {'id': mine.id, 'delta': 1});
        } else if (roll < 53) {
          count('leave');
          b.send('leave', {'id': mine.id});
        } else if (roll < 56) {
          count('reconnect');
          await b.reconnect();
        }
      }
    }
  }

  Future<void> host(HostSession h, Random r) async {
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(Duration(milliseconds: 2000 + r.nextInt(5000)));
      final st = h.state;
      if (st.active != null) {
        count('admin:finish');
        h.send('finish', {'id': st.active!.id});
      } else if (st.upNext != null) {
        count('admin:start');
        h.send('start', {'id': st.upNext!.id});
      }
    }
  }

  var tick = 0;
  final ticker = Timer.periodic(const Duration(seconds: 15), (_) {
    tick += 15;
    final live = bots.where((b) => b.live).length;
    final st = bots.firstWhere((b) => b.live, orElse: () => bots.first).s?.state;
    say('${tick}s: $live/${bots.length} bots live; queue ${st?.queue.length ?? '?'}; $counts');
  });
  await Future.wait([
    for (var i = 0; i < bots.length; i++) guest(bots[i], Random(i + 1)),
    if (admin != null) host(admin, Random(99)),
  ]);
  ticker.cancel();
  say('done: $counts');
}

void main() {
  test('device swarm ($_mode, $_bots bots, $_seconds s)', () async {
    final end = DateTime.now().add(const Duration(seconds: _seconds));
    if (_mode == 'join') {
      final bots = [
        for (var i = 0; i < _bots; i++)
          Bot(Member(id: 'swarm-$i', name: names[i % names.length]), RoomTransport.wifi, _port),
      ];
      for (final b in bots) {
        b.open();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await until(() => bots.every((b) => b.live), timeout: const Duration(seconds: 30), what: 'bots reached the phone');
      say('all ${bots.length} bots in "${bots.first.s!.state!.name}"');
      await _churn(bots, end);
      final errors = <String, int>{};
      for (final b in bots) {
        for (final e in b.events.where((e) => e.isError)) {
          errors.update(e.title, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      say('refusals: $errors');
      final lost = bots.where((b) => !b.live).length;
      for (final b in bots) {
        await b.close();
      }
      expect(lost, 0, reason: 'bots lost their connection to the phone');
      expect(errors.keys.where(unexpectedErrors.contains), isEmpty);
    } else {
      final h = await HostSession.create(
        self: const Member(id: 'pc-admin', name: 'Priya Sharma'),
        name: 'Load test room',
        meetingWith: 'Priya · Eng Manager',
        availableMinutes: 720,
        advertise: false,
      );
      say('hosting on port ${h.port}; join from the phone at 127.0.0.1 (adb reverse tcp:47820 tcp:${h.port})');
      final bots = [
        for (var i = 0; i < _bots - 1; i++)
          Bot(Member(id: 'swarm-$i', name: names[i % names.length]), RoomTransport.wifi, h.port),
      ];
      for (final b in bots) {
        b.open();
      }
      await until(() => bots.every((b) => b.live), what: 'bots live');
      for (final b in bots) {
        b.send('join', {'minutes': 5 + Random().nextInt(16), 'note': notes[Random().nextInt(notes.length)]});
      }
      say('waiting up to 3 min for the phone to join…');
      await until(() => h.state.online.length > bots.length + 1, timeout: const Duration(minutes: 3), what: 'phone joined');
      final phone = h.state.online.firstWhere((m) => m.id != h.self.id && !m.id.startsWith('swarm-'));
      say('phone joined as "${phone.name}"; churning for $_seconds s');
      await _churn(bots, end, admin: h);
      say('phone still online: ${h.state.online.any((m) => m.id == phone.id)}');
      for (final b in bots) {
        await b.close();
      }
      await h.close();
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}
