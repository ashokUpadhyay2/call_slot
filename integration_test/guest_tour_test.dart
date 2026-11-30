// Drives the GUEST side: discovers the host's room over Bonjour, joins the
// queue, gets called, runs a session and finishes it with hold-to-confirm.
import 'package:call_slot/main.dart' as app;
import 'package:flutter/widgets.dart';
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

    await t.enterText(find.byType(EditableText), 'Ashok');
    await t.tap(find.text('🐨'));
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.tap(find.text('Get started'));
    await pumpFor(t, const Duration(milliseconds: 3000));
    await snap(t, 'guest_01_home_scanning');

    // Real mDNS discovery of the room hosted on the other device.
    await pumpUntilFound(t, find.text('1:1s with Priya'), timeout: const Duration(minutes: 5));
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'guest_02_home_found');

    await t.tap(find.text('1:1s with Priya'));
    await pumpFor(t, const Duration(milliseconds: 2500));
    await pumpUntilFound(t, find.text('Ben Okafor'), timeout: const Duration(minutes: 3));
    await pumpFor(t, const Duration(milliseconds: 1500));
    await snap(t, 'guest_03_room');

    await t.tap(find.text('Join the queue'));
    await pumpFor(t, const Duration(milliseconds: 1200));
    await t.tap(find.text('30'));
    await pumpFor(t, const Duration(milliseconds: 500));
    await t.tap(find.text('15'));
    await pumpFor(t, const Duration(milliseconds: 900));
    await t.enterText(find.byType(EditableText).last, 'Promo discussion');
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 800));
    await snap(t, 'guest_04_join_sheet');

    await t.tap(find.textContaining('Join queue ·'));
    await pumpFor(t, const Duration(milliseconds: 2500));
    await snap(t, 'guest_05_in_queue');

    await pumpUntilFound(t, find.text('You’re up!'), timeout: const Duration(minutes: 4));
    await pumpFor(t, const Duration(milliseconds: 1600));
    await capture(t, 'cap_01_your_turn');
    await pumpFor(t, const Duration(milliseconds: 600));
    await snap(t, 'guest_06_your_turn');

    await t.tap(find.text('I’m heading in'));
    await pumpFor(t, const Duration(seconds: 4));
    await capture(t, 'cap_02_in_session');
    await snap(t, 'guest_07_in_session');

    await pumpFor(t, const Duration(seconds: 3));
    final g = await t.startGesture(t.getCenter(find.text('Hold when you’re done').first));
    await pumpFor(t, const Duration(milliseconds: 550));
    await capture(t, 'cap_03_holding');
    mark('guest_08_holding');
    await pumpFor(t, const Duration(milliseconds: 700));
    await g.up();
    await pumpFor(t, const Duration(milliseconds: 180));
    await capture(t, 'cap_04_burst');
    mark('guest_09_burst');
    await pumpFor(t, const Duration(seconds: 3));
    await snap(t, 'guest_10_after');
    await pumpFor(t, const Duration(seconds: 40));
    await snap(t, 'guest_11_final');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
