import 'package:call_slot/core/history_export.dart';
import 'package:call_slot/models/meeting_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 2, 15, 0);
  MeetingRecord rec(String id, DateTime start, int tookMin, {int asked = 15, String name = 'Ana', String next = '', String note = '', String agenda = ''}) =>
      MeetingRecord(
        id: id,
        guestId: 'g-$id',
        guestName: name,
        roomName: '1:1s',
        meetingWith: 'Priya',
        minutes: asked,
        startedAt: start,
        endedAt: start.add(Duration(minutes: tookMin)),
        next: next,
        note: note,
        agenda: agenda,
      );

  test('periods count whole days back from today', () {
    final today = rec('a', DateTime(2026, 12, 2, 9), 10);
    final sixDaysAgo = rec('b', DateTime(2026, 11, 26, 9), 10);
    final weekAgo = rec('c', DateTime(2026, 11, 25, 23, 59), 10);
    bool shows(HistoryFilter f, MeetingRecord r) => f.matches(r, r.startedAt, now);

    const week = HistoryFilter(period: HistoryPeriod.week);
    expect([today, sixDaysAgo, weekAgo].where((r) => shows(week, r)).map((r) => r.id), ['a', 'b']);
    expect(shows(const HistoryFilter(period: HistoryPeriod.today), sixDaysAgo), isFalse);

    // Custom: both ends included.
    final custom = HistoryFilter(period: HistoryPeriod.custom, from: DateTime(2026, 11, 25), to: DateTime(2026, 11, 26));
    expect([today, sixDaysAgo, weekAgo].where((r) => shows(custom, r)).map((r) => r.id), ['b', 'c']);
    expect(custom.active, 1);
  });

  test('length and planned-next filters', () {
    final over = rec('o', now, 20, asked: 15);
    final early = rec('e', now, 10, asked: 15, next: 'Next week');
    const ranOver = HistoryFilter(length: HistoryLength.over);
    expect(ranOver.matches(over, now, now), isTrue);
    expect(ranOver.matches(early, now, now), isFalse);
    const planned = HistoryFilter(plannedOnly: true, length: HistoryLength.early);
    expect(planned.matches(early, now, now), isTrue);
    expect(planned.active, 2);
    expect(const HistoryFilter(oldestFirst: true).active, 0);
  });

  test('CSV quotes what needs it and defuses formulas', () {
    final csv = meetingsCsv([
      rec('1', DateTime(2026, 12, 1, 9, 5), 17, name: '=HYPERLINK("x")', note: 'Promo, "big" one'),
      rec('2', DateTime(2026, 12, 1, 10, 0), 12, name: 'Ben', next: 'Tomorrow evening · Wed 2 Dec', agenda: 'Technical Discussions'),
    ]);
    expect(csv.startsWith('﻿'), isTrue);
    final lines = csv.substring(1).split('\r\n');
    expect(lines.first, 'Date,Start,End,Duration (min),Asked for (min),Over (+) / under (-) (min),Guest,Meeting with,Room,Agenda,Topic,Next meeting');
    expect(lines[1], '2026-12-01,09:05,09:22,17.0,15,2.0,"\'=HYPERLINK(""x"")",Priya,1:1s,,"Promo, ""big"" one",');
    expect(lines[2], '2026-12-01,10:00,10:12,12.0,15,-3.0,Ben,Priya,1:1s,Technical Discussions,,Tomorrow evening · Wed 2 Dec');
    expect(lines.last, ''); // ends with a line break
  });
}
