// LOAD RUN, ADMIN SIDE: the app signs in as the admin and opens a room through
// its own screens; 20 bot guests (real WebSockets, same device) join and keep
// joining, swapping, editing, leaving and reconnecting for LOAD_SECONDS while
// the admin starts meetings from the dock and swipes them complete. Then the
// room is shown at 200% text. Flutter errors and frame times are reported.
//
//   flutter test integration_test/load_admin_20_test.dart -d <device> --dart-define=LOAD_SECONDS=90
//
// "SNAP:<name>" lines mark moments for a screenshot (taken from the PC side).
import 'dart:math';

import 'package:call_slot/core/admin_auth.dart';
import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:call_slot/ui/screens/room_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../load_test/support.dart' show Bot, invariants, names, notes, unexpectedErrors;
import 'load_helpers.dart';
import 'tour_helpers.dart';

const _seconds = int.fromEnvironment('LOAD_SECONDS', defaultValue: 90);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('admin with 20 guests', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));

    // Sign in and open a room, through the app's own screens.
    await t.tap(find.text('Admin'));
    await pumpFor(t, const Duration(milliseconds: 900));
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(0), 'Priya Sharma');
    await t.enterText(fields.at(1), kAdminUsername);
    await t.enterText(fields.at(2), kAdminPassword);
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.tap(find.text('Log in'));
    await pumpUntilFound(t, find.text('Create a room'), timeout: const Duration(seconds: 20));
    await pumpFor(t, const Duration(milliseconds: 1500));
    await t.ensureVisible(find.text('Create a room'));
    await pumpFor(t, const Duration(milliseconds: 400));
    await t.tap(find.text('Create a room'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await t.enterText(find.byType(EditableText).at(0), 'Weekly 1:1s with Priya');
    await t.tap(find.text('Management Discussions')); // agenda preset
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.ensureVisible(find.text('Create room'));
    await t.tap(find.text('Create room'));
    await pumpUntil(t, () => controllerOf(t).session is HostSession, what: 'room open');
    await pumpFor(t, const Duration(milliseconds: 2000));
    final host = controllerOf(t).session! as HostSession;
    // Room for 20: the admin extends their availability to 10 hours.
    host.send('set_window', {'from': host.state.availableFrom.millisecondsSinceEpoch, 'minutes': 600});
    await pumpFor(t, const Duration(milliseconds: 800));

    final errors = LoadErrors()..start();
    final frames = FrameStats();
    final violations = <String>{};
    void watch() => violations.addAll(invariants(host.state));
    host.addListener(watch);
    try {
      // 20 guests arrive at once.
      errors.phase = 'connect + join storm';
      final bots = [
        for (var i = 0; i < 20; i++) Bot(Member(id: 'bot-$i', name: names[i]), RoomTransport.wifi, host.port),
      ];
      final t0 = DateTime.now();
      for (final b in bots) {
        b.open();
      }
      await pumpUntil(t, () => bots.every((b) => b.live), what: '20 bots connected', timeout: const Duration(seconds: 30));
      final connectMs = DateTime.now().difference(t0).inMilliseconds;
      final r = Random(5);
      for (final b in bots) {
        b.send('join', {'minutes': 5 + r.nextInt(21), 'note': notes[r.nextInt(notes.length)]});
      }
      await pumpUntil(t, () => host.state.waiting.length == 20, what: '20 in line');
      await pumpFor(t, const Duration(milliseconds: 2500));
      await snap(t, 'admin20_01_full_queue');

      // Chaos: bots churn on their own; the admin works the dock like a person.
      errors.phase = 'churn';
      frames.start();
      final end = DateTime.now().add(const Duration(seconds: _seconds));
      final churn = churnBots(bots, end);
      var starts = 0, completes = 0, round = 0;
      final answered = <String, int>{};
      while (DateTime.now().isBefore(end)) {
        round++;
        await pumpFor(t, Duration(milliseconds: 2500 + r.nextInt(2000)));
        final a = await answerPrompts(t, r);
        if (a != null) answered.update(a, (n) => n + 1, ifAbsent: () => 1);
        if (host.state.active == null) {
          final start = find.textContaining('Start with').hitTestable();
          if (start.evaluate().isNotEmpty) {
            await t.tap(start.first, warnIfMissed: false);
            starts++;
          }
        } else {
          final tile = find
              .ancestor(of: find.textContaining('swipe when done'), matching: find.byType(MeetingTile))
              .hitTestable();
          if (tile.evaluate().isNotEmpty) {
            final g = await t.startGesture(t.getCenter(tile.first));
            for (var i = 0; i < 14; i++) {
              await g.moveBy(const Offset(22, 0));
              await t.pump(const Duration(milliseconds: 16));
            }
            await g.up();
            completes++;
          }
        }
        if (round % 3 == 0) {
          // Look down the queue and back, as the admin would.
          final list = find.byType(Scrollable).first;
          await t.drag(list, const Offset(0, -700), warnIfMissed: false);
          await pumpFor(t, const Duration(milliseconds: 600));
          await t.drag(list, const Offset(0, 900), warnIfMissed: false);
        }
        if (round == 6) await snap(t, 'admin20_02_mid_churn');
      }
      final counts = await churn;
      frames.stop();
      await pumpFor(t, const Duration(seconds: 2));
      await answerPrompts(t, r);
      await snap(t, 'admin20_03_after_churn');

      // Everyone ends up with the same room.
      errors.phase = 'converge';
      await pumpUntil(t, () => converged(host, bots), what: 'guests converged', timeout: const Duration(seconds: 30));

      // The same room with text at 200 % (largest accessibility size).
      errors.phase = 'text 200%';
      t.binding.platformDispatcher.textScaleFactorTestValue = 2.0;
      await pumpFor(t, const Duration(milliseconds: 1500));
      await snap(t, 'admin20_04_text200_top');
      await t.drag(find.byType(Scrollable).first, const Offset(0, -900), warnIfMissed: false);
      await pumpFor(t, const Duration(milliseconds: 800));
      await snap(t, 'admin20_05_text200_queue');
      t.binding.platformDispatcher.clearTextScaleFactorTestValue();
      await pumpFor(t, const Duration(milliseconds: 800));

      final guestErrors = <String, int>{};
      for (final b in bots) {
        for (final e in b.events.where((e) => e.isError)) {
          guestErrors.update(e.title, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      say('connect storm: 20 live in $connectMs ms');
      say('churn ${_seconds}s: bots $counts; admin started $starts, completed $completes; answered $answered');
      say('host: revision ${host.state.revision}, ${host.state.queue.length} in queue, '
          '${host.state.completed.length} completed, ${host.state.online.length} online');
      say('frames during churn: ${frames.summary()}');
      say('rule violations: ${violations.isEmpty ? 'none' : violations.join('; ')}');
      say('unexpected guest errors: ${guestErrors.keys.where(unexpectedErrors.contains).toList()}');
      for (final b in bots) {
        await b.close();
      }
      await pumpFor(t, const Duration(seconds: 1));
    } finally {
      host.removeListener(watch);
      errors.stop();
    }
    errors.report();
    final outside200 = {
      for (final e in errors.byKind.entries)
        if (e.value.any((p) => p != 'text 200%')) e.key: e.value,
    };
    expect(violations, isEmpty);
    expect(outside200, isEmpty, reason: 'errors at normal text size');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
