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
    // From the first meeting's start to the last one's end, nothing either
    // side; the 20 minutes no one met in between are left out.
    expect(latest.from, at(10, 0));
    expect(latest.until, at(11, 8));
    expect(latest.skip, [(from: at(10, 40), until: at(11, 0))]);
    expect(find.text('10:00 AM'), findsOneWidget);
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

  group('the chart covers only the time meetings took', () {
    final day = DateTime(2026, 12, 5);
    DateTime at(int h, int m, [int s = 0]) => day.add(Duration(hours: h, minutes: m, seconds: s));
    MeetingSpan span(String id, DateTime start, Duration took, {int asked = 15}) =>
        MeetingSpan(id: id, start: start, end: start.add(took), asked: Duration(minutes: asked));

    test('one quick meeting long before the rest gets a short stretch of its own', () {
      final busy = GanttChart.busyStretches([
        span('a', at(12, 26), const Duration(seconds: 10)),
        span('b', at(13, 0), const Duration(minutes: 4)),
        span('c', at(13, 5), const Duration(seconds: 20)),
        span('d', at(13, 9), const Duration(minutes: 1)),
      ]);
      expect(busy, hasLength(2));
      // Starting with the meeting, not before it; long enough to see.
      expect(busy[0].from, at(12, 26));
      expect(busy[0].until.difference(busy[0].from), greaterThanOrEqualTo(const Duration(minutes: 1)));
      expect(busy[0].until.isBefore(at(12, 30)), isTrue);
      expect(busy[1], (from: at(13, 0), until: at(13, 10)));
    });

    test('short gaps stay in, a gap long next to the day is left out', () {
      expect(GanttChart.busyStretches([
        span('a', at(9, 0), const Duration(minutes: 30)),
        span('b', at(9, 45), const Duration(minutes: 30)), // 15 minutes later
        span('c', at(16, 0), const Duration(minutes: 30)),
      ]), [(from: at(9, 0), until: at(10, 15)), (from: at(16, 0), until: at(16, 30))]);
      // Over a long day, a 15-minute gap is nothing to leave out.
      expect(GanttChart.busyStretches([
        span('a', at(9, 0), const Duration(hours: 3)),
        span('b', at(12, 15), const Duration(hours: 3)),
      ]), [(from: at(9, 0), until: at(15, 15))]);
      expect(GanttChart.busyStretches(const []), isEmpty);
    });
  });
}
