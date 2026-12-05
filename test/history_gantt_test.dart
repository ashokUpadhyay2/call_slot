import 'package:call_slot/app_controller.dart';
import 'package:call_slot/models/meeting_record.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/screens/history_screen.dart';
import 'package:call_slot/ui/widgets/time_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

MeetingRecord _meeting(String id, String guest, DateTime start, {required int took, required int asked}) =>
    MeetingRecord(
      id: id,
      guestId: 'g-${guest.toLowerCase()}',
      guestName: guest,
      roomName: 'Weekly 1:1s',
      meetingWith: 'Priya Sharma',
      agenda: 'Technical Discussions',
      minutes: asked,
      startedAt: start,
      endedAt: start.add(Duration(minutes: took)),
      note: '',
    );

void main() {
  testWidgets('meeting history can show each day as a Gantt chart: a row per person, a bar per meeting',
      (t) async {
    SharedPreferences.setMockInitialValues({'member_id': 'priya', 'member_name': 'Priya Sharma', 'role': 'admin'});
    final app = AppController();
    await t.runAsync(app.init);
    // Wide enough for the test font, which draws every letter as a full square.
    t.view.physicalSize = const Size(1440, 2560);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);

    final day = DateTime(2026, 12, 3);
    DateTime at(int h, int m) => day.add(Duration(hours: h, minutes: m));
    app.meetingLog.load([
      _meeting('1', 'Ana Lopez', at(10, 0), took: 22, asked: 20),
      _meeting('2', 'Ben Okafor', at(10, 25), took: 15, asked: 15),
      _meeting('3', 'Ana Lopez', at(11, 0), took: 8, asked: 10),
      _meeting('4', 'Cat Nguyen', at(-8, 0), took: 30, asked: 30), // the day before
    ]);
    await t.pumpWidget(AppScope(controller: app, child: MaterialApp(theme: buildTheme(), home: const HistoryScreen())));
    await t.pump(const Duration(seconds: 1));

    // A list to start with: a line per meeting, by its start time.
    expect(find.byType(GanttChart), findsNothing);
    expect(find.text('10:25 AM'), findsOneWidget);

    await t.tap(find.text('Gantt view'));
    await t.pump(const Duration(seconds: 2));
    expect(find.text('10:25 AM'), findsNothing);
    final latest = t.widget<GanttChart>(find.byType(GanttChart).first);
    // Ana's two meetings share her row; rows go in the order people first met.
    expect([for (final r in latest.rows) r.member.name], ['Ana Lopez', 'Ben Okafor']);
    expect(latest.rows.first.meetings, hasLength(2));
    expect(latest.rows.first.taken, const Duration(minutes: 30));
    expect(latest.rows.first.asked, const Duration(minutes: 30));
    // 10:00 to 11:08, out to whole half hours.
    expect(latest.from, at(10, 0));
    expect(latest.until, at(11, 30));
    expect(latest.now, isNull); // nothing live in history
    // The last row's numbers are shown to start with.
    expect(find.textContaining('took 15m'), findsOneWidget);

    // A tap on a row shows that person's numbers.
    await t.tap(find.text('Ana').first);
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('2 meetings · took 30m · asked 30m'), findsOneWidget);

    // The day before has its own chart.
    await t.scrollUntilVisible(find.text('Cat').first, 300, scrollable: find.byType(Scrollable).first);
    expect(find.byType(GanttChart), findsNWidgets(2));

    // And back to the list.
    await t.scrollUntilVisible(find.text('List view'), -300, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('List view'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(GanttChart), findsNothing);
    expect(find.text('10:25 AM'), findsOneWidget);
  });
}
