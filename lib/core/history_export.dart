import '../models/meeting_record.dart';

/// Which part of the history to show.
enum HistoryPeriod {
  all('All time'),
  today('Today'),
  week('Last 7 days'),
  month('Last 30 days'),
  custom('Pick dates');

  const HistoryPeriod(this.label);
  final String label;
}

/// How a meeting went against the time asked for.
enum HistoryLength {
  any('Any length'),
  over('Ran over'),
  early('Finished early');

  const HistoryLength(this.label);
  final String label;
}

/// The history screen's extra filters (room and person have their own chips).
class HistoryFilter {
  const HistoryFilter({
    this.period = HistoryPeriod.all,
    this.from,
    this.to,
    this.length = HistoryLength.any,
    this.plannedOnly = false,
    this.oldestFirst = false,
  });

  final HistoryPeriod period;

  /// [HistoryPeriod.custom]: first and last day, both included.
  final DateTime? from;
  final DateTime? to;
  final HistoryLength length;

  /// Only meetings with a next meeting planned.
  final bool plannedOnly;
  final bool oldestFirst;

  /// How many filters narrow the list (the sort order doesn't count).
  int get active =>
      (period == HistoryPeriod.all ? 0 : 1) + (length == HistoryLength.any ? 0 : 1) + (plannedOnly ? 1 : 0);

  bool get isDefault => active == 0 && !oldestFirst;

  HistoryFilter copyWith({
    HistoryPeriod? period,
    DateTime? from,
    DateTime? to,
    HistoryLength? length,
    bool? plannedOnly,
    bool? oldestFirst,
  }) =>
      HistoryFilter(
        period: period ?? this.period,
        from: from ?? this.from,
        to: to ?? this.to,
        length: length ?? this.length,
        plannedOnly: plannedOnly ?? this.plannedOnly,
        oldestFirst: oldestFirst ?? this.oldestFirst,
      );

  /// The first moment shown, and the moment after the last; null for no limit.
  ({DateTime? start, DateTime? end}) range(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    DateTime day(DateTime t) => DateTime(t.year, t.month, t.day);
    return switch (period) {
      HistoryPeriod.all => (start: null, end: null),
      HistoryPeriod.today => (start: today, end: null),
      HistoryPeriod.week => (start: DateTime(today.year, today.month, today.day - 6), end: null),
      HistoryPeriod.month => (start: DateTime(today.year, today.month, today.day - 29), end: null),
      HistoryPeriod.custom => (
          start: from == null ? null : day(from!),
          end: to == null ? null : DateTime(to!.year, to!.month, to!.day + 1),
        ),
    };
  }

  /// [r] passes, with its start in this device's time as [start].
  bool matches(MeetingRecord r, DateTime start, DateTime now) {
    final (start: s0, :end) = range(now);
    if (s0 != null && start.isBefore(s0)) return false;
    if (end != null && !start.isBefore(end)) return false;
    if (plannedOnly && r.next.trim().isEmpty) return false;
    final asked = Duration(minutes: r.minutes);
    return switch (length) {
      HistoryLength.any => true,
      HistoryLength.over => r.actual > asked,
      HistoryLength.early => r.actual < asked,
    };
  }
}

String _two(int v) => v.toString().padLeft(2, '0');

/// [records] as CSV that opens cleanly in Excel, Numbers and Google Sheets:
/// UTF-8 with a byte-order mark, CRLF line ends, quoted where needed, and
/// text that a spreadsheet would run as a formula defused. [localTime] turns
/// the stored times into this device's.
String meetingsCsv(Iterable<MeetingRecord> records, {DateTime Function(DateTime t)? localTime}) {
  final local = localTime ?? (DateTime t) => t;
  String date(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)}';
  String time(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
  String minutes(Duration d) => (d.inSeconds / 60).toStringAsFixed(1);

  final rows = <List<String>>[
    [
      'Date',
      'Start',
      'End',
      'Duration (min)',
      'Asked for (min)',
      'Over (+) / under (-) (min)',
      'Guest',
      'Meeting with',
      'Room',
      'Agenda',
      'Topic',
      'Next meeting',
    ],
    for (final r in records)
      [
        date(local(r.startedAt)),
        time(local(r.startedAt)),
        time(local(r.endedAt)),
        minutes(r.actual),
        '${r.minutes}',
        minutes(r.actual - Duration(minutes: r.minutes)),
        r.guestName,
        r.meetingWith,
        r.roomName,
        r.agenda,
        r.note,
        r.next,
      ],
  ];
  return '﻿${rows.map((row) => row.map(_cell).join(',')).join('\r\n')}\r\n';
}

String _cell(String v) {
  var s = v;
  // A name like "=HYPERLINK(...)" must stay text in a spreadsheet.
  if (s.isNotEmpty && '=+-@\t\r'.contains(s[0]) && double.tryParse(s) == null) s = "'$s";
  if (s.contains(RegExp(r'[",\r\n]'))) s = '"${s.replaceAll('"', '""')}"';
  return s;
}
