import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/ui/screens/room_widgets.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A room opened with Wi-Fi and Bluetooth both off can't be found by
  // anyone; the admin is told, and the note goes once either comes on.
  testWidgets('admins are told when nobody can see their room', (tester) async {
    final host = (await tester.runAsync(
      () => HostSession.create(self: const Member(id: 'host', name: 'Priya'), name: 'Standup', advertise: false),
    ))!;
    try {
      // No Bluetooth here (advertise: false), and no Wi-Fi either.
      host.onLocalNetwork = false;
      await tester.pumpWidget(CupertinoApp(home: HiddenRoomBanner(session: host)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Nobody can see this room yet'), findsOneWidget);
      expect(find.text('Wi-Fi'), findsOneWidget);

      // Back on Wi-Fi: guests can find it again.
      host.onLocalNetwork = true;
      await tester.pumpWidget(CupertinoApp(home: HiddenRoomBanner(key: UniqueKey(), session: host)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Nobody can see this room yet'), findsNothing);
    } finally {
      await tester.runAsync(() => host.close());
    }
  });
}
