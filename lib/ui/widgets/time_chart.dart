import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/format.dart';
import '../../models/member.dart';
import '../../models/room_state.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import 'avatar.dart';
import 'common.dart';
import 'glass.dart';
import 'pressable.dart';

/// One meeting on the timeline (host clock).
class MeetingSpan {
  const MeetingSpan({required this.id, required this.start, required this.end, required this.asked, this.live = false});

  final String id;
  final DateTime start;

  /// When it ended, or now while it's still going on ([live]).
  final DateTime end;

  /// What the guest asked for.
  final Duration asked;
  final bool live;

  Duration get taken => end.difference(start);
}

/// A stretch of time on a [GanttChart] (host clock).
typedef TimeStretch = ({DateTime from, DateTime until});

/// One guest's row: their meetings with the admin in this room so far.
class GuestTimeline {
  const GuestTimeline({required this.member, required this.meetings});

  final Member member;

  /// In the order they happened.
  final List<MeetingSpan> meetings;

  Duration get taken => meetings.fold(Duration.zero, (sum, m) => sum + m.taken);
  Duration get asked => meetings.fold(Duration.zero, (sum, m) => sum + m.asked);
  bool get live => meetings.any((m) => m.live);

  /// Everyone who has met the admin in [st], in the order they first did,
  /// with the meeting in progress (if any) running up to [now].
  static List<GuestTimeline> of(RoomState st, DateTime now) {
    final byId = <String, ({Member member, List<MeetingSpan> spans})>{};
    void add(QueueEntry e, DateTime end, {bool live = false}) {
      final start = e.startedAt!;
      final row = byId.putIfAbsent(e.member.id, () => (member: e.member, spans: []));
      row.spans.add(MeetingSpan(
        id: e.id,
        start: start,
        end: end.isBefore(start) ? start : end,
        asked: e.planned,
        live: live,
      ));
    }

    for (final e in st.completed) {
      if (e.startedAt != null && e.endedAt != null) add(e, e.endedAt!);
    }
    final a = st.active;
    if (a != null && a.startedAt != null) add(a, now, live: true);
    final rows = [
      for (final r in byId.values)
        GuestTimeline(member: r.member, meetings: r.spans..sort((x, y) => x.start.compareTo(y.start))),
    ]..sort((x, y) => x.meetings.first.start.compareTo(y.meetings.first.start));
    return rows;
  }
}

/// The admin's available time as a timeline (a [GanttChart]): each guest
/// who has met the admin gets a row, the meeting in progress grows live,
/// and a line marks now.
/// Admin only: it's meeting history, which guests don't see.
class GuestTimeChart extends StatelessWidget {
  const GuestTimeChart({super.key, required this.st, required this.session});
  final RoomState st;
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final startedAt = st.active?.startedAt;
    return TickBuilder(
        // During a meeting, every second — lined up with the moment it
        // started, so its running time counts up second by second, in step
        // with the clock. Otherwise only the "now" line moves; slowly is fine.
        interval: Duration(seconds: startedAt == null ? 30 : 1),
        alignTo: startedAt == null ? null : session.toLocal(startedAt),
        builder: (context) {
          final now = session.now();
          final rows = GuestTimeline.of(st, now);
          final total = rows.fold<Duration>(Duration.zero, (sum, g) => sum + g.taken);
          return Glass(
            radius: 28,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(CupertinoIcons.chart_bar_alt_fill, size: 14, color: Palette.sage),
                    const SizedBox(width: 6),
                    Expanded(child: Text('TIMELINE', style: T.overline)),
                    if (rows.isNotEmpty)
                      Text(
                        '${fmtElapsed(total)} with ${rows.length} ${rows.length == 1 ? 'guest' : 'guests'}',
                        style: T.caption,
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                if (rows.isEmpty) _empty() else _chart(rows, now),
              ],
            ),
          );
        },
      );
  }

  Widget _chart(List<GuestTimeline> rows, DateTime now) {
    // The window, stretched to fit a meeting that started early or ran over.
    final windowEnd = st.availableUntil;
    var start = st.availableFrom;
    var end = windowEnd;
    for (final r in rows) {
      for (final m in r.meetings) {
        if (m.start.isBefore(start)) start = m.start;
        if (m.end.isAfter(end)) end = m.end;
      }
    }
    final showNow = !now.isBefore(start) && !now.isAfter(end) && !st.hasEnded(now) || st.active != null;
    return GanttChart(
      rows: rows,
      from: start,
      until: end,
      windowEnd: end.isAfter(windowEnd) ? windowEnd : null,
      now: showNow ? now : null,
      clockOffset: session.clockOffset,
      selfId: session.selfId,
    );
  }

  Widget _empty() => SizedBox(
        height: 96,
        child: Stack(
          children: [
            // Ghost rows, so the card reads as a timeline.
            for (final (i, (from, width)) in const [(0.04, 0.22), (0.30, 0.34), (0.68, 0.18)].indexed)
              Positioned.fill(
                top: 6.0 + i * 20,
                bottom: null,
                child: FractionallySizedBox(
                  alignment: Alignment(-1 + 2 * from / (1 - width), 0),
                  widthFactor: width,
                  child: Container(
                    height: GanttChart.barHeight,
                    decoration: BoxDecoration(
                      color: Palette.mint.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 26,
              child: Container(height: 1, color: Palette.mint.withValues(alpha: 0.14)),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Text(
                'Each guest’s meetings show up here as you meet them.',
                textAlign: TextAlign.center,
                style: T.caption,
              ),
            ),
          ],
        ),
      );
}

/// Meetings as a Gantt chart: time runs left to right with clock times
/// beneath, each person gets a row, and each meeting is a bar from when it
/// started to when it ended. Time past what was asked for is warm; time
/// asked for but not used is a faint ghost. Tap a row for its numbers.
///
/// Used live in the room ([GuestTimeChart]) and for past days in the
/// meeting history.
class GanttChart extends StatefulWidget {
  const GanttChart({
    super.key,
    required this.rows,
    required this.from,
    required this.until,
    this.skip = const [],
    this.windowEnd,
    this.now,
    this.clockOffset = Duration.zero,
    this.selfId,
    this.visibleRows = 4,
    this.followNewest = true,
  });

  /// One per person, in the order they're drawn; at least one.
  final List<GuestTimeline> rows;

  /// The time shown, left to right (host clock).
  final DateTime from;
  final DateTime until;

  /// Stretches between [from] and [until] that are left out, in order:
  /// when no one met. A break marks each, so meetings either side of a
  /// long gap don't crowd into the corners.
  final List<TimeStretch> skip;

  /// Where the admin's available time ended, when meetings ran past it.
  final DateTime? windowEnd;

  /// Marks now with a line, when given.
  final DateTime? now;

  /// Host clock minus this device's: times are labelled in this device's.
  final Duration clockOffset;

  /// This device's member id: their row reads "You".
  final String? selfId;

  /// More rows than this scroll within the chart, keeping it short.
  final int visibleRows;

  /// Keep the newest (bottom) row in view as rows are added, unless scrolled
  /// up to look at earlier ones. Otherwise the chart starts at the top.
  final bool followNewest;

  static const double barHeight = 12;

  /// When [meetings] happened: from the first one's start to the last one's
  /// end, in stretches split where no one met for a while (more than
  /// [gap], and more than a sixth of the whole). A stretch of under a
  /// minute runs on to a minute past its start, for its meetings to show
  /// against; none starts before its first meeting.
  static List<TimeStretch> busyStretches(Iterable<MeetingSpan> meetings, {Duration gap = const Duration(minutes: 10)}) {
    final sorted = [...meetings]..sort((a, b) => a.start.compareTo(b.start));
    if (sorted.isEmpty) return const [];
    DateTime endOf(MeetingSpan m) => m.end.isBefore(m.start) ? m.start : m.end;
    var last = sorted.first.start;
    for (final m in sorted) {
      if (endOf(m).isAfter(last)) last = endOf(m);
    }
    final span = last.difference(sorted.first.start);
    final apart = span ~/ 6 > gap ? span ~/ 6 : gap;
    final busy = <TimeStretch>[];
    for (final m in sorted) {
      final end = endOf(m);
      final prev = busy.lastOrNull;
      if (prev != null && m.start.difference(prev.until) <= apart) {
        if (end.isAfter(prev.until)) busy.last = (from: prev.from, until: end);
      } else {
        busy.add((from: m.start, until: end));
      }
    }
    const least = Duration(minutes: 1);
    final out = <TimeStretch>[];
    for (final s in busy) {
      final until = s.until.difference(s.from) < least ? s.from.add(least) : s.until;
      final prev = out.lastOrNull;
      if (prev != null && !s.from.isAfter(prev.until)) {
        out.last = (from: prev.from, until: until.isAfter(prev.until) ? until : prev.until);
      } else {
        out.add((from: s.from, until: until));
      }
    }
    return out;
  }

  @override
  State<GanttChart> createState() => _GanttChartState();
}

/// A stretch of the chart's time and where it's drawn.
typedef _Part = ({DateTime from, DateTime until, double left, double width});

class _GanttChartState extends State<GanttChart> {
  /// The row whose numbers are shown, by member id.
  String? _picked;

  static const double _rowHeight = 30;
  static const double _labelWidth = 72;
  static const double _axisHeight = 22;

  /// The gap a left-out stretch of time takes up.
  static const double _breakWidth = 16;

  /// The least a stretch of time between breaks gets, to be readable.
  static const double _minPartWidth = 60;

  /// Closest two clock times beneath the chart get, centre to centre.
  static const double _tickSpacing = 52;

  /// The rows, when they scroll.
  final ScrollController _rows = ScrollController();
  late bool _followNewest = widget.followNewest;
  double _rowsHeight = 0;

  @override
  void initState() {
    super.initState();
    _rows.addListener(() {
      if (!_rows.hasClients || !widget.followNewest) return;
      final p = _rows.position;
      _followNewest = p.pixels >= p.maxScrollExtent - 2;
    });
  }

  @override
  void dispose() {
    _rows.dispose();
    super.dispose();
  }

  DateTime _toLocal(DateTime hostTime) => hostTime.subtract(widget.clockOffset);

  /// After a row is added (or on first show), scroll to the newest row.
  void _keepNewestInView(double rowsHeight) {
    if (rowsHeight == _rowsHeight) return;
    _rowsHeight = rowsHeight;
    if (!_followNewest) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _rows.hasClients) _rows.jumpTo(_rows.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    final start = widget.from;
    final end = widget.until;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    // The time shown, without what's skipped.
    final kept = <TimeStretch>[];
    var at = start;
    for (final g in widget.skip) {
      if (!g.from.isAfter(at) || !g.until.isAfter(g.from) || !g.until.isBefore(end)) continue;
      kept.add((from: at, until: g.from));
      at = g.until;
    }
    kept.add((from: at, until: end));

    final picked = rows.where((g) => g.member.id == _picked).firstOrNull ??
        rows.where((g) => g.live).firstOrNull ??
        rows.last;
    final longest = rows.reduce((a, b) => b.taken > a.taken ? b : a);
    final visible = widget.visibleRows;
    final rowsHeight = rows.length * _rowHeight;
    final scrolls = rows.length > visible;
    // The visible part: up to [visible] rows; the rest scroll within it.
    final plotHeight = scrolls ? visible * _rowHeight : rowsHeight;
    if (scrolls) _keepNewestInView(rowsHeight);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: plotHeight + _axisHeight,
          child: LayoutBuilder(builder: (context, box) {
            final plotWidth = max(1.0, box.maxWidth - _labelWidth);
            // Each kept stretch gets its share of the width, with a break
            // between; a short one at least enough to read (at the others'
            // expense).
            final room = max(1.0, plotWidth - _breakWidth * (kept.length - 1));
            int ms(TimeStretch s) => max(1, s.until.difference(s.from).inMilliseconds);
            final narrow = <int>{};
            List<double> share() {
              final restTotal = [for (final (i, s) in kept.indexed) if (!narrow.contains(i)) ms(s)].fold(0, (a, b) => a + b);
              final restRoom = room - _minPartWidth * narrow.length;
              return [
                for (final (i, s) in kept.indexed)
                  narrow.contains(i) ? _minPartWidth : restRoom * ms(s) / max(1, restTotal),
              ];
            }

            var widths = share();
            while (kept.length > 1 && room > _minPartWidth * kept.length) {
              final more = [for (final (i, w) in widths.indexed) if (w < _minPartWidth && !narrow.contains(i)) i];
              if (more.isEmpty) break;
              narrow.addAll(more);
              widths = share();
            }
            final parts = <_Part>[];
            var left = _labelWidth;
            for (final (i, s) in kept.indexed) {
              parts.add((from: s.from, until: s.until, left: left, width: widths[i]));
              left += widths[i] + _breakWidth;
            }
            double x(DateTime t) {
              for (final (i, p) in parts.indexed) {
                // In a skipped stretch: the middle of its break.
                if (i > 0 && t.isBefore(p.from)) return p.left - _breakWidth / 2;
                if (!t.isAfter(p.until) || i == parts.length - 1) {
                  return p.left + p.width * t.difference(p.from).inMilliseconds / max(1, p.until.difference(p.from).inMilliseconds);
                }
              }
              return _labelWidth;
            }

            // Where the stretch [t] is in is drawn: a bar's ghost or label
            // stays inside it.
            ({double left, double right}) partAt(DateTime t) {
              final p = parts.firstWhere((p) => !t.isAfter(p.until), orElse: () => parts.last);
              return (left: p.left, right: p.left + p.width);
            }

            // Clock times: where each stretch starts, then whole times in it.
            final ticks = <DateTime>[];
            for (final p in parts) {
              final whole = _ticks(p.from, p.until, widget.clockOffset, maxTicks: max(1, (p.width / 58).floor()));
              for (final t in [p.from, ...whole]) {
                if (ticks.isEmpty || x(t) - x(ticks.last) >= _tickSpacing) ticks.add(t);
              }
            }
            final now = widget.now;
            final windowEnd = widget.windowEnd;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                // Gridlines, the end of the window and now, behind the bars.
                Positioned.fill(
                  child: CustomPaint(
                    painter: _GridPainter(
                      ticks: [for (final t in ticks) x(t)],
                      breaks: [for (final p in parts.skip(1)) p.left - _breakWidth / 2],
                      breakWidth: _breakWidth,
                      plotLeft: _labelWidth,
                      plotHeight: plotHeight,
                      windowEnd: windowEnd == null ? null : x(windowEnd),
                      now: now == null ? null : x(now),
                      grid: Palette.mint,
                      over: Palette.spent,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: plotHeight,
                  child: _scrollable(
                    scrolls,
                    SizedBox(
                      height: rowsHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                            for (final (i, row) in rows.indexed)
                              Positioned(
                                left: 0,
                                right: 0,
                                top: i * _rowHeight,
                                height: _rowHeight,
                                child: _Row(
                                  key: ValueKey(row.member.id),
                                  row: row,
                                  // Rows draw in one after another (a long list soon catches up).
                                  index: min(i, visible + 2),
                                  x: x,
                                  partAt: partAt,
                                  plotLeft: _labelWidth,
                                  plotRight: box.maxWidth,
                                  barHeight: GanttChart.barHeight,
                                  isMe: row.member.id == widget.selfId,
                                  picked: identical(row, picked) && rows.length > 1,
                                  // Direct labels only where the story is: the live bar and the longest.
                                  label: row.live || identical(row, longest),
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() => _picked = row.member.id);
                                  },
                                ),
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Clock times along the bottom, in this device's clock.
                for (final (i, t) in ticks.indexed)
                  Positioned(
                    // Centred under its gridline, but kept inside the card.
                    left: (x(t) - 30).clamp(0.0, max(0.0, box.maxWidth - 60)),
                    width: 60,
                    top: plotHeight + 5,
                    child: Text(
                      _tickLabel(_toLocal(t), first: i == 0, previous: i == 0 ? null : _toLocal(ticks[i - 1]), use24h: use24h),
                      textAlign: x(t) + 30 > box.maxWidth ? TextAlign.right : TextAlign.center,
                      style: T.caption.copyWith(fontSize: 10.5, fontFeatures: T.tabular),
                    ),
                  ),
              ],
            );
          }),
        ),
        const SizedBox(height: 10),
        _Detail(row: picked, toLocal: _toLocal, use24h: use24h, isMe: picked.member.id == widget.selfId),
      ],
    );
  }

  /// [rows] as they are, or (when there are more than fit) in a scroll with
  /// a thin scrollbar, fading at its edges so it's clear there's more.
  Widget _scrollable(bool scrolls, Widget rows) {
    if (!scrolls) return rows;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
        stops: [0, 8 / r.height, 1 - 8 / r.height, 1],
      ).createShader(r),
      child: RawScrollbar(
        controller: _rows,
        thumbVisibility: true,
        thickness: 3,
        radius: const Radius.circular(2),
        thumbColor: Palette.mint.withValues(alpha: 0.3),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: SingleChildScrollView(
          controller: _rows,
          physics: const ClampingScrollPhysics(),
          child: rows,
        ),
      ),
    );
  }

  /// Round clock times between [start] and [end] (host clock), no more than
  /// [maxTicks] of them: on the hour, half hour, quarter hour… whichever fits.
  static List<DateTime> _ticks(DateTime start, DateTime end, Duration clockOffset, {required int maxTicks}) {
    final minutes = end.difference(start).inMinutes;
    const steps = [5, 10, 15, 20, 30, 60, 120, 180, 240, 360, 720];
    final step = steps.firstWhere((s) => minutes / s <= maxTicks, orElse: () => 720);
    // Round in the device's clock, so ticks land on its whole times.
    final local = start.subtract(clockOffset);
    final midnight = DateTime(local.year, local.month, local.day);
    final fromMidnight = local.difference(midnight).inSeconds / 60;
    var m = (fromMidnight / step).ceil() * step;
    final ticks = <DateTime>[];
    while (true) {
      final t = midnight.add(Duration(minutes: m)).add(clockOffset);
      if (t.isAfter(end)) break;
      ticks.add(t);
      m += step;
    }
    return ticks;
  }

  /// "21:30" / "9:30", with AM or PM on the first and where it changes.
  static String _tickLabel(DateTime t, {required bool first, DateTime? previous, required bool use24h}) {
    final full = fmtTime(t, use24h: use24h);
    if (use24h) return full;
    final changed = previous == null || (previous.hour < 12) != (t.hour < 12);
    return first || changed ? full : full.substring(0, full.length - 3);
  }
}

/// Vertical gridlines at the clock ticks, a baseline, the end of the window
/// when a meeting ran past it (with the overrun tinted), and now.
class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.ticks,
    required this.breaks,
    required this.breakWidth,
    required this.plotLeft,
    required this.plotHeight,
    required this.windowEnd,
    required this.now,
    required this.grid,
    required this.over,
  });

  final List<double> ticks;

  /// The middle of each break, where time is skipped.
  final List<double> breaks;
  final double breakWidth;
  final double plotLeft;
  final double plotHeight;
  final double? windowEnd;
  final double? now;
  final Color grid;
  final Color over;

  @override
  void paint(Canvas canvas, Size size) {
    final hair = Paint()
      ..color = grid.withValues(alpha: 0.07)
      ..strokeWidth = 1;
    for (final x in ticks) {
      canvas.drawLine(Offset(x, 0), Offset(x, plotHeight + 3), hair);
    }
    // The baseline, cut at each break, with a pair of slashes there.
    final base = Paint()
      ..color = grid.withValues(alpha: 0.18)
      ..strokeWidth = 1;
    final slash = Paint()
      ..color = grid.withValues(alpha: 0.4)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    var from = plotLeft;
    for (final b in breaks) {
      canvas.drawLine(Offset(from, plotHeight), Offset(b - breakWidth / 2 + 2, plotHeight), base);
      from = b + breakWidth / 2 - 2;
      canvas.drawRect(
        Rect.fromLTRB(b - breakWidth / 2 + 3, 0, b + breakWidth / 2 - 3, plotHeight),
        Paint()..color = grid.withValues(alpha: 0.035),
      );
      for (final dx in const [-2.5, 2.5]) {
        canvas.drawLine(Offset(b + dx - 2, plotHeight + 4), Offset(b + dx + 2, plotHeight - 4), slash);
      }
    }
    canvas.drawLine(Offset(from, plotHeight), Offset(size.width, plotHeight), base);
    final e = windowEnd;
    if (e != null) {
      canvas.drawRect(Rect.fromLTRB(e, 0, size.width, plotHeight), Paint()..color = over.withValues(alpha: 0.07));
      final dash = Paint()
        ..color = over.withValues(alpha: 0.7)
        ..strokeWidth = 1.2;
      for (var y = 0.0; y < plotHeight; y += 6) {
        canvas.drawLine(Offset(e, y), Offset(e, min(y + 3, plotHeight)), dash);
      }
    }
    final n = now;
    if (n != null) {
      final line = Paint()
        ..color = grid.withValues(alpha: 0.75)
        ..strokeWidth = 1.2;
      canvas.drawLine(Offset(n, 2), Offset(n, plotHeight), line);
      canvas.drawCircle(Offset(n, 2), 2.5, Paint()..color = grid);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      !_listEquals(old.ticks, ticks) ||
      !_listEquals(old.breaks, breaks) ||
      old.breakWidth != breakWidth ||
      old.plotLeft != plotLeft ||
      old.plotHeight != plotHeight ||
      old.windowEnd != windowEnd ||
      old.now != now ||
      old.grid != grid ||
      old.over != over;
}

bool _listEquals(List<double> a, List<double> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One guest: their avatar and name, and a bar per meeting.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.row,
    required this.index,
    required this.x,
    required this.partAt,
    required this.plotLeft,
    required this.plotRight,
    required this.barHeight,
    required this.isMe,
    required this.picked,
    required this.label,
    required this.onTap,
  });

  final GuestTimeline row;
  final int index;
  final double Function(DateTime t) x;

  /// Where the stretch of time holding [t] is drawn.
  final ({double left, double right}) Function(DateTime t) partAt;
  final double plotLeft;
  final double plotRight;
  final double barHeight;
  final bool isMe;
  final bool picked;
  final bool label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final g = row;
    final last = g.meetings.last;
    // The meeting in progress counts up in full ("2m 4s"); finished ones are
    // summed up shorter ("12m").
    final labelText = g.live ? fmtElapsed(g.taken) : _short(g.taken);
    // On the right of the last bar if it fits, else to the left of it, in
    // the same stretch of time.
    final labelWidth = labelText.length * 7.4 + 6;
    final lastEnd = max(x(last.end), x(last.start) + 3);
    final part = partAt(last.start);
    final onRight = lastEnd + 5 + labelWidth <= part.right;
    final onLeft = !onRight && x(last.start) - 5 - labelWidth >= part.left;

    return Semantics(
      button: true,
      label: '${isMe ? 'You' : g.member.name}: ${g.meetings.length == 1 ? 'one meeting' : '${g.meetings.length} meetings'}, '
          'took ${fmtElapsed(g.taken)}, asked for ${fmtElapsed(g.asked)}${g.live ? ', meeting in progress' : ''}',
      child: Pressable(
        onTap: onTap,
        pressedScale: 0.98,
        child: Container(
          // The whole row is the hit target, not just the thin bars.
          color: const Color(0x00000000),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (picked)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Palette.mint.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                width: plotLeft - 8,
                top: 0,
                bottom: 0,
                child: Row(
                  children: [
                    Avatar(member: g.member, size: 20, ring: isMe),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        isMe ? 'You' : g.member.firstName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption.copyWith(fontSize: 11.5, color: picked ? Palette.mint : Palette.sage),
                      ),
                    ),
                  ],
                ),
              ),
              for (final m in g.meetings)
                _Bar(
                  key: ValueKey(m.id),
                  meeting: m,
                  index: index,
                  left: x(m.start),
                  width: x(m.end) - x(m.start),
                  // Not past the end of its stretch of time.
                  askedWidth: min(x(m.start.add(m.asked)), partAt(m.start).right) - x(m.start),
                  height: barHeight,
                ),
              if (label && (onRight || onLeft))
                Positioned(
                  left: onRight ? lastEnd + 5 : null,
                  right: onLeft ? plotRight - x(last.start) + 5 : null,
                  top: 0,
                  bottom: 0,
                  child: Align(
                    alignment: onRight ? Alignment.centerLeft : Alignment.centerRight,
                    child: Text(
                      labelText,
                      maxLines: 1,
                      style: T.caption.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Palette.mint,
                        fontFeatures: T.tabular,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One meeting: a bar from its start to its end, warm past what was asked
/// for, with a faint ghost for time asked for but not used.
class _Bar extends StatelessWidget {
  const _Bar({
    super.key,
    required this.meeting,
    required this.index,
    required this.left,
    required this.width,
    required this.askedWidth,
    required this.height,
  });

  final MeetingSpan meeting;
  final int index;
  final double left;
  final double width;
  final double askedWidth;
  final double height;

  @override
  Widget build(BuildContext context) {
    final m = meeting;
    final color = m.live ? Palette.mint : Palette.sage;
    // A very short meeting still shows as a sliver.
    final w = max(width, 3.0);
    final over = w > askedWidth + 0.5;
    final split = over ? (askedWidth / w).clamp(0.0, 1.0) : 1.0;

    Widget bar = TweenAnimationBuilder<double>(
      tween: Tween(end: w),
      // The live bar grows smoothly from one second's tick to the next.
      duration: Duration(milliseconds: m.live ? 1000 : 900),
      curve: m.live ? Curves.linear : Curves.easeOutCubic,
      builder: (context, v, _) => Container(
        width: v,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          gradient: LinearGradient(
            colors: [color.withValues(alpha: 0.82), color, if (over) ...[Palette.spent, Palette.spent]],
            stops: [0, if (over) split else 1, if (over) ...[split, 1]],
          ),
          boxShadow: m.live ? [BoxShadow(color: Palette.mint.withValues(alpha: 0.35), blurRadius: 10)] : null,
        ),
      ),
    );
    if (m.live) {
      bar = bar
          .animate(onPlay: (c) => c.repeat(reverse: true))
          .custom(
            duration: 1100.ms,
            curve: Curves.easeInOut,
            builder: (context, t, child) => Opacity(opacity: 0.78 + 0.22 * t, child: child),
          );
    }
    // Bars draw in from their start, row after row.
    bar = bar
        .animate()
        .scaleX(
          begin: 0,
          end: 1,
          alignment: Alignment.centerLeft,
          delay: (70 * index).ms,
          duration: 650.ms,
          curve: Curves.easeOutCubic,
        )
        .fadeIn(delay: (70 * index).ms, duration: 250.ms);

    return Positioned(
      left: left,
      top: 0,
      bottom: 0,
      child: Stack(
        alignment: Alignment.centerLeft,
        clipBehavior: Clip.none,
        children: [
          // Asked for but not used (finished early, or still to come).
          if (askedWidth > w + 1)
            Container(
              width: askedWidth,
              height: height,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                color: Palette.mint.withValues(alpha: 0.05),
                border: Border.all(color: Palette.mint.withValues(alpha: 0.22)),
              ),
            ).animate().fadeIn(delay: (70 * index + 300).ms, duration: 400.ms),
          bar,
        ],
      ),
    );
  }
}

/// "3s", "45s", "12m", "1h 5m": seconds only while under a minute.
String _short(Duration d) => d.inSeconds < 60 ? fmtElapsed(d) : fmtMinutes((d.inSeconds / 60).round());

/// The picked row's numbers, under the chart, with the key to the colours.
class _Detail extends StatelessWidget {
  const _Detail({required this.row, required this.toLocal, required this.use24h, required this.isMe});
  final GuestTimeline row;
  final DateTime Function(DateTime hostTime) toLocal;
  final bool use24h;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    final g = row;
    final diff = g.taken - g.asked;
    final over = diff.inSeconds > 30;
    final under = diff.inSeconds < -30;
    final one = g.meetings.length == 1 ? g.meetings.single : null;
    final text = [
      if (one != null && one.live) 'Since ${fmtTime(toLocal(one.start), use24h: use24h)}'
      else if (one != null) fmtTimeRange(toLocal(one.start), toLocal(one.end), use24h: use24h)
      else '${g.meetings.length} meetings',
      g.live ? '${fmtElapsed(g.taken)} so far' : 'took ${fmtElapsed(g.taken)}',
      'asked ${fmtElapsed(g.asked)}',
      if (!g.live && over) '${fmtElapsed(diff)} over',
      if (!g.live && under) '${fmtElapsed(-diff)} early',
    ].join(' · ');
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Column(
        key: ValueKey('${g.member.id}-${g.live}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: g.live ? Palette.mint : Palette.sage),
                ),
              ),
              const SizedBox(width: 8),
              Text(isMe ? 'You' : g.member.firstName, style: T.callout.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: T.caption)),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _Key(color: Palette.sage, label: 'taken'),
              _Key(color: Palette.spent, label: 'over'),
              _Key(color: Palette.mint.withValues(alpha: 0.05), border: Palette.mint.withValues(alpha: 0.22), label: 'asked, unused'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.color, required this.label, this.border});
  final Color color;
  final Color? border;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 14,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
              border: border == null ? null : Border.all(color: border!),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: T.caption.copyWith(fontSize: 11)),
        ],
      );
}
