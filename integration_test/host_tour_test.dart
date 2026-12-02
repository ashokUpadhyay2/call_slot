// Drives the ADMIN side on one device/simulator: signs in as the admin,
// creates a room with an availability window, lets three bot guests (real
// WebSocket clients) fill it up, swap slots and take over a slot from outside
// the full queue, starts a meeting from the dock, swipes it into "Completed"
// (the time chart grows meanwhile), plans the next meeting and filters the
// history.
//
//   flutter test integration_test/host_tour_test.dart -d <device-id>
//
// Frames are captured to tmp/caps/ in the app container (see capture()).
import 'package:call_slot/core/admin_auth.dart';
import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/screens/room_widgets.dart';
import 'package:call_slot/ui/widgets/avatar.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tour_helpers.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('admin tour', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    resetSnaps();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));
    await capture(t, 'admin_01_welcome');

    // Sign in with the built-in admin credentials.
    await t.tap(find.text('Admin'));
    await pumpFor(t, const Duration(milliseconds: 900));
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(0), 'Priya Sharma');
    await t.enterText(fields.at(1), kAdminUsername);
    await t.enterText(fields.at(2), 'not-the-password');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 500));
    await t.tap(find.text('Log in'));
    await pumpUntilFound(t, find.text('Wrong username or password.'));
    expect(controllerOf(t).isAdmin, isFalse);
    // Tap back into the (now cleared) password field, as a person would.
    await t.tap(find.byType(EditableText).at(2));
    await t.pump(const Duration(milliseconds: 300));
    await t.enterText(find.byType(EditableText).at(2), kAdminPassword);
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 700));
    await capture(t, 'admin_02_login');
    await t.tap(find.text('Log in'));
    await pumpUntilFound(t, find.text('Create a room'), timeout: const Duration(seconds: 20));
    await pumpFor(t, const Duration(milliseconds: 2000));
    await capture(t, 'admin_03_home');

    // Appearance: the phone's setting by default, or always light or dark.
    await t.tap(find.byType(Avatar).first);
    await pumpFor(t, const Duration(milliseconds: 1000));
    expect(controllerOf(t).appearance, Appearance.system);
    await t.ensureVisible(find.text('Light'));
    await t.tap(find.text('Light'));
    await pumpFor(t, const Duration(milliseconds: 900));
    expect(Palette.isLight, isTrue);
    await capture(t, 'admin_03b_appearance_light');
    await t.tap(find.text('Dark'));
    await pumpFor(t, const Duration(milliseconds: 900));
    expect(Palette.isLight, isFalse);
    await capture(t, 'admin_03c_appearance_dark');
    await t.tap(find.text('System'));
    await pumpFor(t, const Duration(milliseconds: 900));
    expect(controllerOf(t).appearance, Appearance.system);
    await t.tapAt(const Offset(30, 120)); // close the sheet
    await pumpFor(t, const Duration(milliseconds: 900));

    // Create a room: available from now for one hour.
    await t.tap(find.text('Create a room'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await t.enterText(find.byType(EditableText).at(0), '1:1s with Priya');
    await t.enterText(find.byType(EditableText).at(1), 'Priya · Eng Manager');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.ensureVisible(find.text('1h'));
    await t.tap(find.text('1h'));
    await pumpFor(t, const Duration(milliseconds: 900));
    // A later start: the wheel has the day in it and nothing before now.
    await t.tap(find.text('Pick a time'));
    await pumpFor(t, const Duration(milliseconds: 900));
    expect(find.byType(CupertinoDatePicker), findsOneWidget);
    final picker = t.widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker));
    expect(picker.minimumDate!.isAfter(DateTime.now()), isTrue);
    await capture(t, 'admin_04a_pick_time');
    await t.tap(find.text('From now'));
    await pumpFor(t, const Duration(milliseconds: 900));
    await capture(t, 'admin_04_create_sheet');
    await t.ensureVisible(find.text('Create room'));
    await t.tap(find.text('Create room'));
    await pumpFor(t, const Duration(milliseconds: 2400));
    await capture(t, 'admin_05_room_empty');

    // Three guests join from "their phones".
    final host = controllerOf(t).session! as HostSession;
    expect(host.state.availableMinutes, 60);
    final bots = [
      for (final m in const [
        Member(id: 'bot-ana', name: 'Ana Lopez'),
        Member(id: 'bot-ben', name: 'Ben Okafor'),
        Member(id: 'bot-cat', name: 'Cat Nguyen'),
        Member(id: 'bot-dan', name: 'Dan Ross'),
      ])
        ClientSession(self: m, candidates: [wsUri('127.0.0.1', host.port)], displayName: '', displayEmoji: ''),
    ];
    final danEvents = <RoomEvent>[];
    bots[3].events.listen(danEvents.add);
    for (final b in bots) {
      b.connect();
    }
    await pumpUntil(t, () => bots.every((b) => b.status == LinkStatus.live), what: 'bots connected');
    bots[0].send('join', {'minutes': 20, 'note': 'Q4 roadmap'});
    await pumpFor(t, const Duration(milliseconds: 900));
    bots[1].send('join', {'minutes': 15});
    await pumpFor(t, const Duration(milliseconds: 900));
    bots[2].send('join', {'minutes': 25, 'note': 'Promo case'});
    await pumpUntil(t, () => host.state.waiting.length == 3, what: 'three in line');

    // The hour is booked: a fourth guest is turned away.
    bots[3].send('join', {'minutes': 10});
    await pumpUntil(t, () => danEvents.any((e) => e.isError), what: 'full queue refused Dan');
    expect(host.state.waiting.length, 3);

    // Cat asks Ben to swap; Ben agrees.
    bots[2].send('swap_request', {'id': host.state.entryOf('bot-ben')!.id});
    await pumpUntil(t, () => bots[1].state?.swaps.isNotEmpty ?? false, what: 'swap request');
    bots[1].send('swap_respond', {'id': bots[1].state!.swaps.single.id, 'accept': true});
    await pumpUntil(t, () => host.state.waiting[1].member.id == 'bot-cat', what: 'swap applied');
    await pumpFor(t, const Duration(milliseconds: 1500));
    await capture(t, 'admin_06_full_queue');

    // Dan, outside the full queue, asks Ben for his slot; Ben gives it up.
    bots[3].send('swap_request', {'id': host.state.entryOf('bot-ben')!.id, 'minutes': 10, 'note': 'Laptop'});
    await pumpUntil(t, () => bots[1].state?.swaps.any((r) => r.takeover) ?? false, what: 'takeover request');
    bots[1].send('swap_respond', {'id': bots[1].state!.swaps.single.id, 'accept': true});
    await pumpUntil(t, () => host.state.entryOf('bot-dan') != null, what: 'takeover applied');
    expect(host.state.entryOf('bot-ben'), isNull);
    expect(host.state.waiting.map((e) => e.member.id), ['bot-ana', 'bot-cat', 'bot-dan']);
    await pumpFor(t, const Duration(milliseconds: 1500));
    await capture(t, 'admin_06b_taken_over');

    // Only the admin starts meetings: from the dock.
    await t.tap(find.text('Start with Ana'));
    await pumpFor(t, const Duration(milliseconds: 2500));
    expect(host.state.active?.member.id, 'bot-ana');
    await capture(t, 'admin_07_in_meeting');

    // Swipe the meeting right: it flies into "Completed".
    final tile = find.byType(MeetingTile);
    final g = await t.startGesture(t.getCenter(tile));
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(22, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await pumpFor(t, const Duration(milliseconds: 120));
    await capture(t, 'admin_08_swiping');
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(22, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await pumpFor(t, const Duration(milliseconds: 380));
    await capture(t, 'admin_09_flying');
    expect(host.state.active, isNull);
    expect(host.state.completed.single.member.id, 'bot-ana');
    await pumpFor(t, const Duration(milliseconds: 520));
    await capture(t, 'admin_10_landed');

    // Then it offers to plan the next meeting.
    await pumpUntilFound(t, find.text('Next meeting with Ana?'), timeout: const Duration(seconds: 5));
    await pumpFor(t, const Duration(milliseconds: 700));
    await capture(t, 'admin_11_next_sheet');
    await t.tap(find.textContaining('Tomorrow evening'));
    await pumpFor(t, const Duration(milliseconds: 1500));
    expect(host.state.completed.single.next, startsWith('Tomorrow evening'));
    expect(controllerOf(t).meetingLog.records.single.next, startsWith('Tomorrow evening'));
    await t.scrollUntilVisible(find.textContaining('Next: Tomorrow evening'), 200,
        scrollable: find.byType(Scrollable).first);
    await pumpFor(t, const Duration(milliseconds: 800));
    await capture(t, 'admin_12_completed');

    // The completed list folds away to its header, and back.
    await t.tap(find.text('Completed'));
    await pumpFor(t, const Duration(milliseconds: 800));
    await capture(t, 'admin_12b_completed_folded');
    await t.tap(find.text('Completed'));
    await pumpFor(t, const Duration(milliseconds: 800));

    // History, listed against guest names (the button is in the header).
    for (var i = 0; i < 3; i++) {
      await t.drag(find.byType(Scrollable).first, const Offset(0, 900));
      await pumpFor(t, const Duration(milliseconds: 400));
    }
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.tap(find.byIcon(CupertinoIcons.clock).first);
    await pumpFor(t, const Duration(milliseconds: 1500));
    // A timeline by day; one guest so far, so no person filter yet.
    expect(find.text('Ana Lopez'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Export CSV'), findsOneWidget);
    await capture(t, 'admin_13_history');

    // Filters: this week, only meetings that finished early (Ana did).
    await t.tap(find.text('Filter'));
    await pumpFor(t, const Duration(milliseconds: 1000));
    await t.tap(find.text('Last 7 days'));
    await t.tap(find.text('Finished early'));
    await pumpFor(t, const Duration(milliseconds: 600));
    await capture(t, 'admin_13a_filter_sheet');
    await t.tap(find.textContaining('Show 1 meeting'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    expect(find.text('Finished early'), findsOneWidget); // removable chip
    await capture(t, 'admin_13b_filtered');
    await t.tap(find.text('Finished early'));
    await pumpFor(t, const Duration(milliseconds: 600));

    for (final b in bots) {
      await b.close();
    }

    // End the room; next time it's one tap away under "Your rooms".
    await t.tap(find.byIcon(CupertinoIcons.chevron_back).first);
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.tap(find.byIcon(CupertinoIcons.ellipsis).first);
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.tap(find.text('End room for everyone'));
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.tap(find.text('End room'));
    await pumpUntilFound(t, find.text('Your rooms'), timeout: const Duration(seconds: 10));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await capture(t, 'admin_14_your_rooms');

    // Room history on the home screen; a room opens its own timeline.
    // The room just ended can stay listed nearby for a moment; once it goes
    // the page shifts, so let the lobby settle before aiming at a row.
    await pumpUntilFound(t, find.text('Looking for rooms…'), timeout: const Duration(seconds: 30));
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.scrollUntilVisible(find.text('Room history'), 300, scrollable: find.byType(Scrollable).first);
    // Further up by the heading itself, so the room's row clears the floating dock.
    await t.drag(find.text('Room history'), const Offset(0, -320));
    await pumpFor(t, const Duration(milliseconds: 1000));
    await capture(t, 'admin_14b_room_history');
    await t.tap(find.text('1:1s with Priya').last);
    await pumpFor(t, const Duration(milliseconds: 1500));
    await capture(t, 'admin_14c_room_timeline');
    await t.tap(find.byIcon(CupertinoIcons.chevron_back).first);
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.scrollUntilVisible(find.text('Open'), -300, scrollable: find.byType(Scrollable).first);
    await pumpFor(t, const Duration(milliseconds: 900));

    await t.tap(find.text('Open'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    expect(find.text('Open room'), findsWidgets);
    final fields2 = find.byType(EditableText);
    expect(t.widget<EditableText>(fields2.at(0)).controller.text, '1:1s with Priya');
    expect(t.widget<EditableText>(fields2.at(1)).controller.text, 'Priya · Eng Manager');
    await capture(t, 'admin_15_reopen_sheet');
    await t.ensureVisible(find.text('Open room').last);
    await t.tap(find.text('Open room').last);
    await pumpUntil(t, () => controllerOf(t).session is HostSession, what: 'room reopened');
    expect((controllerOf(t).session! as HostSession).state.name, '1:1s with Priya');
    await pumpFor(t, const Duration(milliseconds: 1500));
  }, timeout: const Timeout(Duration(minutes: 6)));
}
