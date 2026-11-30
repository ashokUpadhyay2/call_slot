// Drives the HOST side of a full office scenario on a real device/simulator.
// Run alongside guest_tour_test.dart on a second device on the same network.
import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tour_helpers.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('host tour', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    resetSnaps();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'host_01_onboarding');

    await t.enterText(find.byType(EditableText), 'Priya Sharma');
    await t.tap(find.text('🦉'));
    await pumpFor(t, const Duration(milliseconds: 900));
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await snap(t, 'host_02_onboarding_filled');

    await t.tap(find.text('Get started'));
    await pumpFor(t, const Duration(milliseconds: 2500));
    await snap(t, 'host_03_home');

    await t.tap(find.text('Create a room'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(0), '1:1s with Priya');
    await t.enterText(fields.at(1), 'Priya · Eng Manager');
    await t.tap(find.text('🎯'));
    await pumpFor(t, const Duration(milliseconds: 800));
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 700));
    await snap(t, 'host_04_create_sheet');

    await t.tap(find.text('Create room'));
    await pumpFor(t, const Duration(milliseconds: 2400));
    await snap(t, 'host_05_room_empty');

    // Two teammates join from "their phones" — real WebSocket clients.
    final host = controllerOf(t).session! as HostSession;
    final bots = [
      for (final m in const [
        Member(id: 'bot-ana', name: 'Ana Lopez'),
        Member(id: 'bot-ben', name: 'Ben Okafor'),
      ])
        ClientSession(
          self: m,
          candidates: [wsUri('127.0.0.1', host.port)],
          displayName: '',
          displayEmoji: '',
        ),
    ];
    for (final b in bots) {
      b.connect();
    }
    await pumpUntil(t, () => bots.every((b) => b.status == LinkStatus.live), what: 'bots connected');
    await pumpFor(t, const Duration(milliseconds: 1200));
    bots[0].send('join', {'minutes': 10, 'note': 'Q4 roadmap'});
    await pumpFor(t, const Duration(milliseconds: 1500));
    bots[1].send('join', {'minutes': 20});
    await pumpFor(t, const Duration(milliseconds: 1500));

    // Wait for the guest on the other device to join through discovery.
    await pumpUntil(t, () => host.state.waiting.length >= 3,
        timeout: const Duration(minutes: 5), what: 'guest joined the queue');
    await pumpFor(t, const Duration(milliseconds: 1500));
    await snap(t, 'host_06_room_queue');

    await t.tap(find.text('Start for Ana'));
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'host_07_room_active');

    await pumpFor(t, const Duration(seconds: 6));
    bots[0].send('finish', {'id': host.state.active!.id});
    await pumpFor(t, const Duration(milliseconds: 2200));
    await snap(t, 'host_08_ben_up');

    bots[1].send('start', {'id': host.state.upNext!.id});
    await pumpFor(t, const Duration(seconds: 4));
    bots[1].send('finish', {'id': host.state.active!.id});

    // Guest gets "You're up!" and heads in.
    await pumpUntil(t, () => host.state.active?.member.firstName == 'Ashok',
        timeout: const Duration(minutes: 2), what: 'guest started');
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'host_09_guest_in_session');

    await pumpUntil(t, () => host.state.active == null && host.state.history.length >= 3,
        timeout: const Duration(minutes: 2), what: 'guest finished');
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'host_10_after');

    // Bring the room to a full, lively state for a final look.
    bots[0].send('join', {'minutes': 5, 'note': 'Quick follow-up'});
    await pumpFor(t, const Duration(seconds: 1));
    bots[1].send('join', {'minutes': 30, 'note': 'Design review'});
    await pumpFor(t, const Duration(seconds: 2));
    await t.tap(find.text('Start for Ana'));
    await pumpFor(t, const Duration(seconds: 25));
    await snap(t, 'host_11_final');
    await pumpFor(t, const Duration(seconds: 20));

    for (final b in bots) {
      await b.close();
    }
  }, timeout: const Timeout(Duration(minutes: 12)));
}
