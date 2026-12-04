// Shared pieces for the 20-guest load runs on a device (load_*_20_test.dart).
import 'dart:math';

import 'package:call_slot/net/host_session.dart';
import 'package:flutter/foundation.dart' show FlutterExceptionHandler, FlutterError;
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../load_test/support.dart' show Bot, notes;

// ignore: avoid_print
void say(Object o) => print('LOAD: $o');

/// Every Flutter error while the run is on, grouped by kind and phase.
class LoadErrors {
  final Map<String, Set<String>> byKind = {};
  final Map<String, String> firstText = {};
  String phase = 'start';
  FlutterExceptionHandler? _old;

  void start() {
    _old = FlutterError.onError;
    FlutterError.onError = (d) {
      final text = d.toString();
      final first = d.exceptionAsString().split('\n').first.trim();
      final loc = RegExp(r'package:call_slot/[\w/.]+\.dart:\d+').firstMatch(text)?.group(0) ??
          RegExp(r'lib/[\w/.]+\.dart:\d+').firstMatch(text)?.group(0) ??
          '(no app frame)';
      final kind = '$first @ $loc';
      byKind.putIfAbsent(kind, () => {}).add(phase);
      firstText.putIfAbsent(kind, () => text.split('\n').take(25).join('\n'));
    };
  }

  void stop() => FlutterError.onError = _old;

  void report() {
    if (byKind.isEmpty) {
      say('flutter errors: none');
      return;
    }
    say('flutter errors (${byKind.length} kinds):');
    byKind.forEach((k, phases) => say('  • $k  [${phases.join(', ')}]'));
  }
}

/// Frame build/raster times while the run is on.
class FrameStats {
  final List<int> totalUs = [];
  void _add(List<FrameTiming> ts) {
    for (final t in ts) {
      totalUs.add(t.totalSpan.inMicroseconds);
    }
  }

  void start() => SchedulerBinding.instance.addTimingsCallback(_add);
  void stop() => SchedulerBinding.instance.removeTimingsCallback(_add);

  String summary() {
    if (totalUs.isEmpty) return 'no frames recorded';
    final s = [...totalUs]..sort();
    double p(double q) => s[min(s.length - 1, (s.length * q).floor())] / 1000;
    final slow = s.where((u) => u > 16667).length;
    final janky = s.where((u) => u > 33333).length;
    return '${s.length} frames; p50 ${p(.5).toStringAsFixed(1)} ms, p90 ${p(.9).toStringAsFixed(1)} ms, '
        'p99 ${p(.99).toStringAsFixed(1)} ms, worst ${p(1).toStringAsFixed(0)} ms; '
        '${(100 * slow / s.length).toStringAsFixed(1)}% over 16.7 ms, ${(100 * janky / s.length).toStringAsFixed(1)}% over 33 ms';
  }
}

/// Guests acting like people on phones: join, edit, swap, move back, leave,
/// reconnect, every 0.4–3 s each. [target] is someone to ask for swaps now and then.
Future<Map<String, int>> churnBots(List<Bot> bots, DateTime end, {String? target}) async {
  final counts = <String, int>{};
  void count(String k) => counts.update(k, (n) => n + 1, ifAbsent: () => 1);
  Future<void> one(Bot b, Random r) async {
    while (DateTime.now().isBefore(end)) {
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
        final t = target == null ? null : st.entryOf(target);
        if (roll < 4 && t != null && t.isWaiting) {
          count('swap_request→app');
          b.send('swap_request', {'id': t.id});
        } else if (roll < 18) {
          count('edit');
          b.send('edit', {'id': mine.id, 'minutes': 5 + r.nextInt(20), 'note': notes[r.nextInt(notes.length)]});
        } else if (roll < 35 && others.isNotEmpty) {
          count('swap_request');
          b.send('swap_request', {'id': others[r.nextInt(others.length)].id});
        } else if (roll < 45) {
          count('move');
          b.send('move', {'id': mine.id, 'delta': 1});
        } else if (roll < 52) {
          count('leave');
          b.send('leave', {'id': mine.id});
        } else if (roll < 55) {
          count('reconnect');
          await b.reconnect();
        }
      }
    }
  }

  await Future.wait([for (var i = 0; i < bots.length; i++) one(bots[i], Random(i + 1))]);
  return counts;
}

/// Answers whatever the app put up meanwhile: "You're up!", a swap request,
/// "Next meeting with …?". Returns what it answered.
Future<String?> answerPrompts(WidgetTester t, Random r) async {
  for (final label in ['On my way', 'Swap', 'Decline', 'Keep my slot', 'Not now']) {
    final f = find.text(label).hitTestable();
    if (f.evaluate().isEmpty) continue;
    // Swap prompts: accept about half of them.
    if ((label == 'Swap') && r.nextBool()) continue;
    await t.tap(f.first, warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 300));
    return label;
  }
  return null;
}

/// Everyone (live) has exactly the host's room.
bool converged(HostSession h, List<Bot> bots) {
  final want = h.state.revision;
  return bots.every((b) => b.live && b.s!.state?.revision == want);
}
