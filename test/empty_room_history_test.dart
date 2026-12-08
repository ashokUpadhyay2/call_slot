import 'package:call_slot/app_controller.dart';
import 'package:call_slot/models/meeting_record.dart';
import 'package:call_slot/models/room_record.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/screens/history_screen.dart';
import 'package:call_slot/ui/screens/home_screen.dart';
import 'package:call_slot/ui/widgets/time_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _day = DateTime(2026, 12, 3);
DateTime _at(int h, int m) => _day.add(Duration(hours: h, minutes: m));

MeetingRecord _meeting(String id, String guest, DateTime start, {required int took}) => MeetingRecord(
      id: id,
      guestId: 'g-${guest.toLowerCase()}',
      guestName: guest,
      roomName: 'Weekly 1:1s',
      meetingWith: 'Priya Sharma',
      minutes: took,
      startedAt: start,
      endedAt: start.add(Duration(minutes: took)),
    );

/// Design reviews, open 2:00 to 2:45 PM (closed early), and no one came.
final _designReviews = RoomRecord(
  id: 'room-empty',
  name: 'Design reviews',
  agenda: 'Technical Discussions',
  openedAt: _at(14, 0),
  from: _at(14, 0),
  until: _at(15, 0),
  closedAt: _at(14, 45),
);

Future<AppController> _admin(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({'member_id': 'priya', 'member_name': 'Priya Sharma', 'role': 'admin'});
  final app = AppController();
  await t.runAsync(app.init);
  // Wide enough for the test font, which draws every letter as a full square.
  t.view.physicalSize = const Size(1440, 2560);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
  app.meetingLog.load([_meeting('1', 'Ana Lopez', _at(10, 0), took: 20)]);
  app.roomLog.load([_designReviews]);
  return app;
}

Future<void> _show(WidgetTester t, AppController app, Widget screen) async {
  await t.pumpWidget(AppScope(controller: app, child: MaterialApp(theme: buildTheme(), home: screen)));
  await t.pump(const Duration(seconds: 1));
}

double _top(WidgetTester t, Finder f) => t.getTopLeft(f).dy;

void main() {
  testWidgets('a room no one joined shows in the history, on the day it was open', (t) async {
    final app = await _admin(t);
    await _show(t, app, const HistoryScreen());

    // A chip of its own, and a line on the day, with the day's meeting.
    expect(find.text('Design reviews'), findsNWidgets(2));
    expect(find.text('No one joined · 2:00 – 2:45 PM · Technical Discussions'), findsOneWidget);
    expect(find.text('2:00 PM'), findsOneWidget);
    expect(find.text('45m'), findsOneWidget);
    expect(find.text('1 meeting · 20m'), findsOneWidget);
    // Newest first: the room at 2 PM above the meeting at 10 AM.
    expect(_top(t, find.text('2:00 PM')), lessThan(_top(t, find.text('10:00 AM'))));

    // In Gantt view the meetings are charted and the room stays listed.
    await t.tap(find.text('Gantt view'));
    await t.pump(const Duration(seconds: 2));
    expect(find.byType(GanttChart), findsOneWidget);
    expect(find.text('No one joined · 2:00 – 2:45 PM · Technical Discussions'), findsOneWidget);
    await t.tap(find.text('List view'));
    await t.pump(const Duration(seconds: 2));

    // Searching finds it by name, and leaves it out otherwise.
    await t.enterText(find.byType(TextField).first, 'design');
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('No one joined'), findsOneWidget);
    expect(find.text('10:00 AM'), findsNothing);
    await t.enterText(find.byType(TextField).first, 'ana');
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('No one joined'), findsNothing);
    expect(find.text('10:00 AM'), findsOneWidget);
  });

  testWidgets('a room no one joined has a history of its own', (t) async {
    final app = await _admin(t);
    await _show(t, app, const HistoryScreen(room: 'Design reviews'));

    expect(find.text('Design reviews'), findsNWidgets(2)); // the title, and its chip among the rooms
    expect(find.text('Room history · No meetings · opened once'), findsOneWidget);
    expect(find.text('No meetings'), findsOneWidget); // the day
    expect(find.text('No one joined'), findsOneWidget);
    expect(find.text('2:00 – 2:45 PM · Technical Discussions'), findsOneWidget);
    expect(find.text('10:00 AM'), findsNothing);
    expect(find.text('No meetings here yet.'), findsNothing);
  });

  testWidgets('the lobby\'s room history lists a room no one joined, most recently used first', (t) async {
    final app = await _admin(t);
    String? opened;
    await _show(
      t,
      app,
      Scaffold(
        body: BackdropGroup(
          child: RoomHistory(
            records: app.meetingLog.records,
            emptyRooms: [_designReviews],
            ownMeetings: false,
            onOpen: ([room]) => opened = room,
          ),
        ),
      ),
    );

    expect(find.text('Design reviews'), findsOneWidget);
    expect(find.text('No one joined · 2:00 – 2:45 PM'), findsOneWidget);
    expect(find.text('1 meeting · Ana'), findsOneWidget);
    expect(_top(t, find.text('Design reviews')), lessThan(_top(t, find.text('Weekly 1:1s'))));

    await t.tap(find.text('Design reviews'));
    await t.pump(const Duration(milliseconds: 200)); // the press lets go
    expect(opened, 'Design reviews');
  });
}
