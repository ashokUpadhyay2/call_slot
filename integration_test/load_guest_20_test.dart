// LOAD RUN, GUEST SIDE: the admin is a bot hosting a real room on this device
// with 19 bot guests; the app joins as the 20th guest through its own screens
// (join by address), lines up, and then lives through LOAD_SECONDS of churn:
// swap requests aimed at it, being moved to the front and called in ("You're
// up!"), meetings completing around it. Then the room is shown at 200% text.
//
//   flutter test integration_test/load_guest_20_test.dart -d <device> --dart-define=LOAD_SECONDS=90
import 'dart:async';
import 'dart:math';

import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:flutter/cupertino.dart';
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

  testWidgets('guest among 20', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));
    await t.enterText(find.byType(EditableText), 'Alexandra Konstantinopoulou-Whitfield');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.tap(find.text('Continue as guest'));
    await pumpFor(t, const Duration(milliseconds: 2500));

    final host = await HostSession.create(
      self: const Member(id: 'bot-priya', name: 'Priya Sharma'),
      name: 'Weekly 1:1s with Priya',
      agenda: 'Technical Discussions',
      availableMinutes: 600,
      log: MeetingLog(),
      advertise: false,
    );
    final errors = LoadErrors()..start();
    final frames = FrameStats();
    final violations = <String>{};
    void watch() => violations.addAll(invariants(host.state));
    host.addListener(watch);
    final bots = [
      for (var i = 0; i < 19; i++) Bot(Member(id: 'bot-$i', name: names[i]), RoomTransport.wifi, host.port),
    ];
    try {
      errors.phase = 'bots arrive';
      for (final b in bots) {
        b.open();
      }
      await pumpUntil(t, () => bots.every((b) => b.live), what: '19 bots connected', timeout: const Duration(seconds: 30));
      final r = Random(9);
      for (final b in bots) {
        b.send('join', {'minutes': 5 + r.nextInt(16), 'note': notes[r.nextInt(notes.length)]});
      }
      await pumpUntil(t, () => host.state.waiting.length == 19, what: '19 in line');
      host.send('start', {'id': host.state.upNext!.id});

      // The app joins by address and lines up.
      errors.phase = 'join';
      await t.ensureVisible(find.text('Join by address'));
      await pumpFor(t, const Duration(milliseconds: 400));
      await t.tap(find.text('Join by address'));
      await pumpFor(t, const Duration(milliseconds: 900));
      await t.enterText(find.byType(EditableText).first, '127.0.0.1:${host.port}');
      FocusManager.instance.primaryFocus?.unfocus();
      await pumpFor(t, const Duration(milliseconds: 500));
      await t.tap(find.text('Connect'));
      await pumpUntil(t, () => controllerOf(t).session?.state != null, what: 'app in the room', timeout: const Duration(seconds: 30));
      await pumpFor(t, const Duration(milliseconds: 2000));
      final me = controllerOf(t).session!.selfId;
      await t.tap(find.textContaining('Join queue ·'));
      await pumpFor(t, const Duration(milliseconds: 1200));
      await t.tap(find.text('20'));
      await pumpFor(t, const Duration(milliseconds: 400));
      await t.tap(find.text('Join queue · 20 min'));
      await pumpUntil(t, () => host.state.entryOf(me) != null, what: 'app in line');
      await pumpFor(t, const Duration(milliseconds: 2500));
      await snap(t, 'guest20_01_in_line');

      // Chaos around the app.
      errors.phase = 'churn';
      frames.start();
      final end = DateTime.now().add(const Duration(seconds: _seconds));
      final churn = churnBots(bots, end, target: me);
      final answered = <String, int>{};
      var round = 0, calledIn = 0, swapSnap = false, upSnap = false;
      final adminRng = Random(21);
      Future<void> adminLoop() async {
        while (DateTime.now().isBefore(end)) {
          await Future<void>.delayed(Duration(milliseconds: 3000 + adminRng.nextInt(3000)));
          final mine = host.state.entryOf(me);
          if (mine != null && mine.isWaiting && adminRng.nextInt(4) == 0) {
            // The admin moves the app's guest to the front, so they're called
            // in as soon as the meeting in progress ends.
            host.send('move', {'id': mine.id, 'delta': -40});
            await Future<void>.delayed(const Duration(milliseconds: 1500));
          }
          final st = host.state;
          final next = st.waiting.firstOrNull;
          if (st.active != null) {
            // Ends it; the next person goes straight in.
            host.send('finish', {'id': st.active!.id});
            if (next?.member.id == me) calledIn++;
          } else if (next != null) {
            host.send('start', {'id': next.id});
            if (next.member.id == me) calledIn++;
          }
        }
      }

      final admin = adminLoop();
      while (DateTime.now().isBefore(end)) {
        round++;
        await pumpFor(t, Duration(milliseconds: 1200 + r.nextInt(1200)));
        // Capture prompts the first time they show, then answer them.
        if (!swapSnap && find.text('Decline').hitTestable().evaluate().isNotEmpty) {
          swapSnap = true;
          await snap(t, 'guest20_02_swap_prompt');
        }
        if (!upSnap && find.text('On my way').hitTestable().evaluate().isNotEmpty) {
          upSnap = true;
          await snap(t, 'guest20_03_youre_up');
        }
        final a = await answerPrompts(t, r);
        if (a != null) answered.update(a, (n) => n + 1, ifAbsent: () => 1);
        // Back in line after a meeting.
        if (host.state.entryOf(me) == null) {
          final join = find.textContaining('Join queue ·').hitTestable();
          if (join.evaluate().isNotEmpty) {
            await t.tap(join.first, warnIfMissed: false);
            await pumpFor(t, const Duration(milliseconds: 1000));
            final confirm = find.textContaining(RegExp(r'^Join queue · \d+ min$')).hitTestable();
            if (confirm.evaluate().isNotEmpty) await t.tap(confirm.first, warnIfMissed: false);
          }
        }
        if (round % 4 == 0) {
          final list = find.byType(Scrollable).first;
          await t.drag(list, const Offset(0, -700), warnIfMissed: false);
          await pumpFor(t, const Duration(milliseconds: 500));
          await t.drag(list, const Offset(0, 900), warnIfMissed: false);
        }
        if (round == 10) await snap(t, 'guest20_04_mid_churn');
      }
      final counts = await churn;
      await admin;
      frames.stop();
      await pumpFor(t, const Duration(seconds: 2));
      await answerPrompts(t, r);
      await snap(t, 'guest20_05_after_churn');

      errors.phase = 'converge';
      await pumpUntil(t, () => converged(host, bots) && controllerOf(t).session?.state?.revision == host.state.revision,
          what: 'everyone converged', timeout: const Duration(seconds: 30));

      errors.phase = 'text 200%';
      t.binding.platformDispatcher.textScaleFactorTestValue = 2.0;
      await pumpFor(t, const Duration(milliseconds: 1500));
      await snap(t, 'guest20_06_text200_top');
      await t.drag(find.byType(Scrollable).first, const Offset(0, -900), warnIfMissed: false);
      await pumpFor(t, const Duration(milliseconds: 800));
      await snap(t, 'guest20_07_text200_queue');
      t.binding.platformDispatcher.clearTextScaleFactorTestValue();
      await pumpFor(t, const Duration(milliseconds: 800));

      final guestErrors = <String, int>{};
      for (final b in bots) {
        for (final e in b.events.where((e) => e.isError)) {
          guestErrors.update(e.title, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      say('churn ${_seconds}s: bots $counts; app answered $answered; app called in $calledIn×');
      say('host: revision ${host.state.revision}, ${host.state.queue.length} in queue, '
          '${host.state.completed.length} completed, ${host.state.online.length} online');
      say('frames during churn: ${frames.summary()}');
      say('rule violations: ${violations.isEmpty ? 'none' : violations.join('; ')}');
      say('unexpected guest errors: ${guestErrors.keys.where(unexpectedErrors.contains).toList()}');
    } finally {
      host.removeListener(watch);
      errors.stop();
      for (final b in bots) {
        await b.close();
      }
      unawaited(host.close());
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
