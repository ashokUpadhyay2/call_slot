// Drives the GUEST side on one device/simulator. The admin is a bot hosting
// a real room in the same process (with two more bot guests); the app finds
// it on the network, joins the queue, accepts a swap, gets called in, sees
// the meeting completed and checks the history — all without signing in.
//
//   flutter test integration_test/guest_tour_test.dart -d <device-id>
//
// Frames are captured to tmp/caps/ in the app container (see capture()).
import 'package:call_slot/core/meeting_log.dart';
import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tour_helpers.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('guest tour', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    resetSnaps();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));

    // Guests only give a name.
    await t.enterText(find.byType(EditableText), 'Ashok');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 700));
    await capture(t, 'guest_01_welcome');
    await t.tap(find.text('Continue as guest'));
    await pumpFor(t, const Duration(milliseconds: 2500));
    expect(controllerOf(t).isAdmin, isFalse);
    expect(find.text('Create a room'), findsNothing);

    // The admin's room, hosted by a bot in this process.
    final admin = await HostSession.create(
      self: const Member(id: 'bot-priya', name: 'Priya Sharma'),
      name: '1:1s with Priya',
      emoji: '🎯',
      meetingWith: 'Priya',
      availableMinutes: 60,
      log: MeetingLog(),
      advertise: false,
    );
    final bots = [
      for (final m in const [
        Member(id: 'bot-ana', name: 'Ana Lopez'),
        Member(id: 'bot-ben', name: 'Ben Okafor'),
        Member(id: 'bot-cat', name: 'Cat Nguyen'),
      ])
        ClientSession(self: m, candidates: [wsUri('127.0.0.1', admin.port)], displayName: '', displayEmoji: ''),
    ];
    for (final b in bots) {
      b.connect();
    }
    await pumpUntil(t, () => bots.every((b) => b.status == LinkStatus.live), what: 'bots connected');
    bots[0].send('join', {'minutes': 20, 'note': 'Q4 roadmap'});
    bots[1].send('join', {'minutes': 15});
    await pumpUntil(t, () => admin.state.waiting.length == 2, what: 'bots queued');

    // Found by the subnet sweep, or joined by address if the network hides it.
    var found = true;
    try {
      await pumpUntilFound(t, find.text('1:1s with Priya'), timeout: const Duration(seconds: 40));
    } on TestFailure {
      found = false;
    }
    if (found) {
      await pumpFor(t, const Duration(seconds: 2));
      await capture(t, 'guest_02_home');
      await t.tap(find.text('1:1s with Priya'));
    } else {
      await t.tap(find.byIcon(CupertinoIcons.link));
      await pumpFor(t, const Duration(milliseconds: 900));
      await t.enterText(find.byType(EditableText).first, '127.0.0.1:${admin.port}');
      FocusManager.instance.primaryFocus?.unfocus();
      await pumpFor(t, const Duration(milliseconds: 500));
      await t.tap(find.text('Connect'));
    }
    await pumpUntilFound(t, find.text('Ben Okafor'), timeout: const Duration(seconds: 30));
    await pumpFor(t, const Duration(milliseconds: 1500));
    await capture(t, 'guest_03_room');

    // The app follows the system's light/dark setting live, mid-room.
    final dispatcher = t.binding.platformDispatcher;
    dispatcher.platformBrightnessTestValue =
        dispatcher.platformBrightness == Brightness.dark ? Brightness.light : Brightness.dark;
    await pumpFor(t, const Duration(milliseconds: 900));
    await capture(t, 'guest_03b_room_other_appearance');
    dispatcher.clearPlatformBrightnessTestValue();
    await pumpFor(t, const Duration(milliseconds: 900));

    // 25 minutes are left in Priya's hour: the sheet only offers what fits.
    await t.tap(find.textContaining('Join queue ·'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    expect(find.text('30'), findsNothing);
    await t.tap(find.text('20'));
    await t.enterText(find.byType(EditableText).last, 'Promo discussion');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 900));
    await capture(t, 'guest_04_join_sheet');
    await t.tap(find.text('Join queue · 20 min'));
    await pumpFor(t, const Duration(milliseconds: 1500));
    final c = controllerOf(t);
    final me = c.session!.selfId;
    await pumpUntil(t, () => admin.state.entryOf(me) != null, what: 'guest queued');

    // Ben asks to trade places: the prompt pops up on its own; the guest accepts.
    bots[1].send('swap_request', {'id': admin.state.entryOf(me)!.id});
    await pumpUntilFound(t, find.text('Ben wants to swap slots'), timeout: const Duration(seconds: 10));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await capture(t, 'guest_05_swap_request');
    await t.tap(find.text('Swap').last);
    await pumpUntil(t, () => admin.state.positionOf(me) == 2, what: 'swap accepted');
    await pumpFor(t, const Duration(milliseconds: 1500));
    await capture(t, 'guest_06_swapped');

    // The queue is full; Cat, outside it, asks for the guest's slot. The
    // guest keeps it.
    bots[2].send('swap_request', {'id': admin.state.entryOf(me)!.id, 'minutes': 15, 'note': 'Visa letter'});
    await pumpUntilFound(t, find.text('Cat wants your slot'), timeout: const Duration(seconds: 10));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await capture(t, 'guest_06b_slot_request');
    await t.tap(find.text('Keep my slot'));
    await pumpUntil(t, () => admin.state.swaps.isEmpty, what: 'takeover declined');
    expect(admin.state.positionOf(me), 2);
    await pumpFor(t, const Duration(milliseconds: 900));

    // The admin meets Ana: no timer anywhere.
    admin.send('start', {'id': admin.state.entryOf('bot-ana')!.id});
    await pumpFor(t, const Duration(milliseconds: 2500));
    await capture(t, 'guest_07_ana_in_meeting');

    // The admin completes Ana's meeting: it flies into "Completed" here too.
    admin.send('finish', {'id': admin.state.active!.id});
    await pumpFor(t, const Duration(milliseconds: 420));
    await capture(t, 'guest_08_flying');
    await pumpFor(t, const Duration(milliseconds: 1600));
    await capture(t, 'guest_09_youre_next');

    // The admin calls the guest in.
    admin.send('start', {'id': admin.state.entryOf(me)!.id});
    await pumpUntilFound(t, find.text('You’re up!'), timeout: const Duration(seconds: 10));
    await pumpFor(t, const Duration(milliseconds: 1600));
    await capture(t, 'guest_10_youre_up');
    await t.tap(find.text('On my way'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await capture(t, 'guest_11_in_meeting');

    // Guests can't end their own meeting.
    expect(find.textContaining('will mark it complete'), findsWidgets);
    admin.send('finish', {'id': admin.state.active!.id});
    await pumpFor(t, const Duration(milliseconds: 1500));
    admin.send('set_next', {'id': admin.state.completed.first.id, 'text': 'Next week · w/c Mon 7 Dec'});
    await pumpFor(t, const Duration(milliseconds: 1200));
    await capture(t, 'guest_12_next_toast');

    // Meeting history is the admin's alone: in the room a guest gets no
    // history button, no meetings timeline, and nothing in the menu.
    expect(find.byIcon(CupertinoIcons.clock), findsNothing);
    expect(find.text('TIMELINE'), findsNothing);
    await t.tap(find.byIcon(CupertinoIcons.ellipsis).first);
    await pumpFor(t, const Duration(milliseconds: 900));
    expect(find.text('People in the room'), findsOneWidget);
    expect(find.text('Meeting history'), findsNothing);
    await capture(t, 'guest_13_menu');
    await t.tapAt(const Offset(200, 80)); // dismiss the menu
    await pumpFor(t, const Duration(milliseconds: 700));

    // From the lobby a guest still has their own meetings, and only theirs.
    await t.tap(find.byIcon(CupertinoIcons.chevron_back).first);
    await pumpFor(t, const Duration(milliseconds: 1200));
    await t.tap(find.byIcon(CupertinoIcons.clock).last);
    await pumpFor(t, const Duration(milliseconds: 1500));
    expect(find.textContaining('Promo discussion'), findsOneWidget);
    expect(find.textContaining('Q4 roadmap'), findsNothing);
    expect(find.text('Ana'), findsNothing);
    await capture(t, 'guest_14_own_history');

    for (final b in bots) {
      await b.close();
    }
    await admin.close();
  }, timeout: const Timeout(Duration(minutes: 6)));
}
