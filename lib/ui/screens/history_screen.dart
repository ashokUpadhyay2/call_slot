import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:share_plus/share_plus.dart';

import '../../app.dart' show rootOverlay;
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../core/history_export.dart';
import '../../core/room_log.dart';
import '../../models/meeting_record.dart';
import '../../models/member.dart';
import '../../models/room_record.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/island.dart';
import '../widgets/pressable.dart';
import '../widgets/time_chart.dart';
import '../widgets/transitions.dart';

/// Past meetings as a timeline, newest first and grouped by day, that can be
/// narrowed to one person or one room, filtered by period and how meetings
/// went, and exported as CSV. Each day shows as a list or as a Gantt chart
/// (who met when, and for how long), like the room's live timeline.
///
/// Always this device's own history. The admin sees every meeting they ran
/// (every room, every day), and the rooms they opened that no one met in;
/// a guest sees only the meetings they had. A room's history is never sent to
/// guests, so they only reach this from the lobby.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.session, this.room});

  /// The room the admin opened this from, for its clock.
  final RoomSession? session;

  /// Start narrowed to this room (by name).
  final String? room;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

/// Someone meetings can be filtered by.
typedef _Person = ({String key, String name, String avatarId, int count, bool isMe});

/// What a filter would show: meetings, and rooms no one met in.
typedef _Preview = ({int meetings, int rooms}) Function(HistoryFilter f);

class _HistoryScreenState extends State<HistoryScreen> {
  final _search = TextEditingController();

  /// Filters, by lower-cased name. Null means everyone / every room.
  String? _person;
  late String? _room = widget.room?.trim().toLowerCase();

  /// Period, length and order (the filter sheet).
  HistoryFilter _filter = const HistoryFilter();

  /// Each day as a Gantt chart rather than a list. Kept while the app runs,
  /// so it opens the way it was last left.
  static bool _lastGantt = false;
  bool _gantt = _lastGantt;

  /// Where the share sheet points from on iPad.
  final GlobalKey _exportKey = GlobalKey();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  DateTime _localTime(DateTime t) => widget.session?.toLocal(t) ?? t;

  /// Opens the filter sheet; [preview] counts what a filter would show.
  Future<void> _openFilters(_Preview preview) async {
    final f = await showGlassSheet<HistoryFilter>(
      context,
      builder: (_) => _FilterSheet(initial: _filter, preview: preview),
    );
    if (f != null && mounted) setState(() => _filter = f);
  }

  /// Shares [records] (what's on screen) as a CSV file.
  Future<void> _export(List<MeetingRecord> records, String title) async {
    if (records.isEmpty) {
      Island.show(rootOverlay, title: 'Nothing to export', subtitle: 'No meetings match these filters.');
      return;
    }
    HapticFeedback.lightImpact();
    final now = DateTime.now();
    final stamp = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    final name = 'call-slot-${slug.isEmpty ? 'history' : slug}-$stamp.csv';
    final bytes = utf8.encode(meetingsCsv(records, localTime: _localTime));
    final box = _exportKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
    try {
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(bytes, mimeType: 'text/csv', name: name)],
        fileNameOverrides: [name],
        subject: '$title · ${records.length} meeting${records.length == 1 ? '' : 's'}',
        sharePositionOrigin: origin,
      ));
    } catch (e) {
      Island.show(
        rootOverlay,
        title: 'Couldn’t export',
        subtitle: '$e',
        icon: CupertinoIcons.exclamationmark_circle_fill,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListenableBuilder(
        listenable: Listenable.merge([app.localHistory, app.roomLog]),
        builder: (context, _) => _page(context, app.localHistory.records, app.emptyRooms),
      ),
    );
  }

  /// [emptyRooms]: the admin's rooms that had no meetings, shown on the day
  /// they were open.
  Widget _page(BuildContext context, List<MeetingRecord> records, List<RoomRecord> emptyRooms) {
    final app = AppScope.read(context);
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final hPad = wide ? 36.0 : 16.0;
    final selfId = widget.session?.selfId ?? app.profile?.id;

    // A guest looking at their own meetings: "who" is who they met, not them.
    final own = !app.isAdmin;
    String personName(MeetingRecord r) {
      final n = (own ? r.meetingWith : r.guestName).trim();
      return n.isEmpty ? (own ? 'Admin' : 'Guest') : n;
    }

    String personKey(MeetingRecord r) => personName(r).toLowerCase();
    String roomKey(MeetingRecord r) => r.roomName.trim().toLowerCase();

    // Rooms, most recently used first: a room no one met in by when it was open.
    final used = [
      for (final r in records)
        if (r.roomName.trim().isNotEmpty) (key: roomKey(r), name: r.roomName.trim(), at: r.endedAt),
      for (final r in emptyRooms)
        if (r.name.isNotEmpty) (key: r.nameKey, name: r.name, at: r.end),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final rooms = <String, String>{};
    for (final u in used) {
      rooms.putIfAbsent(u.key, () => u.name);
    }
    if (_room != null && !rooms.containsKey(_room)) rooms[_room!] = widget.room?.trim() ?? _room!;
    final inRoom = _room == null ? records : [for (final r in records) if (roomKey(r) == _room) r];
    final emptyInRoom = _room == null ? emptyRooms : [for (final r in emptyRooms) if (r.nameKey == _room) r];

    // People in the chosen room, most recently met first.
    final people = <String, _Person>{};
    for (final r in inRoom) {
      final k = personKey(r);
      final p = people[k];
      people[k] = (
        key: k,
        name: p?.name ?? personName(r),
        avatarId: p?.avatarId ?? (own || r.guestId.isEmpty ? personName(r) : r.guestId),
        count: (p?.count ?? 0) + 1,
        isMe: (p?.isMe ?? false) || (!own && r.guestId == selfId),
      );
    }
    final personList = people.values.toList();
    if (_person != null && !people.containsKey(_person)) _person = null;
    final person = _person == null ? null : people[_person];

    final q = _search.text.trim().toLowerCase();
    final now = DateTime.now();
    bool passes(MeetingRecord r, HistoryFilter f) =>
        (_person == null || personKey(r) == _person) &&
        f.matches(r, _localTime(r.startedAt), now) &&
        (q.isEmpty ||
            personKey(r).contains(q) ||
            roomKey(r).contains(q) ||
            r.note.toLowerCase().contains(q) ||
            r.agenda.toLowerCase().contains(q) ||
            r.meetingWith.toLowerCase().contains(q));
    final shown = [for (final r in inRoom) if (passes(r, _filter)) r]
      ..sort((a, b) => _filter.oldestFirst ? a.startedAt.compareTo(b.startedAt) : b.startedAt.compareTo(a.startedAt));

    // A room no one met in has no one to pick and no length: it shows for
    // its period, and when searched for by name or topic. The admin's own
    // device kept it, so its times are already this device's.
    bool roomPasses(RoomRecord r, HistoryFilter f) =>
        _person == null &&
        f.length == HistoryLength.any &&
        f.inPeriod(r.start, now) &&
        (q.isEmpty || r.nameKey.contains(q) || r.agenda.toLowerCase().contains(q));
    final shownRooms = [for (final r in emptyInRoom) if (roomPasses(r, _filter)) r];
    ({int meetings, int rooms}) preview(HistoryFilter f) => (
          meetings: inRoom.where((r) => passes(r, f)).length,
          rooms: emptyInRoom.where((r) => roomPasses(r, f)).length,
        );

    // Group by the day each meeting started, or each room was open.
    DateTime dayOf(DateTime t) => DateTime(t.year, t.month, t.day);
    final byDay = <DateTime, ({List<MeetingRecord> meetings, List<RoomRecord> rooms})>{};
    for (final r in shown) {
      (byDay[dayOf(_localTime(r.startedAt))] ??= (meetings: [], rooms: [])).meetings.add(r);
    }
    for (final r in shownRooms) {
      (byDay[dayOf(r.start)] ??= (meetings: [], rooms: [])).rooms.add(r);
    }
    final days = [for (final e in byDay.entries) (day: e.key, meetings: e.value.meetings, rooms: e.value.rooms)]
      ..sort((a, b) => _filter.oldestFirst ? a.day.compareTo(b.day) : b.day.compareTo(a.day));

    final roomTitle = _room == null ? null : rooms[_room];
    final total = inRoom.length;
    final narrowed = shown.length != total;
    final opened = emptyInRoom.length;
    final String summary;
    if (records.isEmpty && emptyRooms.isEmpty) {
      summary = own ? 'Meetings you have show up here.' : 'Meetings you complete show up here.';
    } else if (total == 0 && opened > 0) {
      summary = _room != null
          ? 'No meetings · opened ${opened == 1 ? 'once' : '$opened times'}'
          : 'No meetings yet · ${rooms.length} room${rooms.length == 1 ? '' : 's'}';
    } else if (narrowed) {
      summary = '${shown.length} of $total meeting${total == 1 ? '' : 's'} shown';
    } else {
      summary = '$total meeting${total == 1 ? '' : 's'} · ${people.length} ${own ? 'admin' : 'guest'}'
          '${people.length == 1 ? '' : 's'}'
          '${roomTitle == null && rooms.length > 1 ? ' · ${rooms.length} rooms' : ''}';
    }

    Widget constrained(Widget child) => Center(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: child),
        );

    // Cards share one backdrop capture.
    return BackdropGroup(
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, mq.padding.top + 8, hPad, 0),
            sliver: SliverToBoxAdapter(
              child: constrained(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: () => Navigator.of(context).pop()),
                        const Spacer(),
                        _BadgeButton(
                          icon: CupertinoIcons.line_horizontal_3_decrease,
                          label: 'Filter',
                          badge: _filter.active,
                          onTap: records.isEmpty && emptyRooms.isEmpty ? null : () => _openFilters(preview),
                        ),
                        const SizedBox(width: 8),
                        KeyedSubtree(
                          key: _exportKey,
                          child: _BadgeButton(
                            icon: CupertinoIcons.square_arrow_up,
                            label: 'Export CSV',
                            onTap: records.isEmpty ? null : () => _export(shown, roomTitle ?? 'Meeting history'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      roomTitle ?? 'Meeting history',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.largeTitle.copyWith(fontSize: 32),
                    ),
                    const SizedBox(height: 4),
                    Text(roomTitle == null ? summary : 'Room history · $summary', style: T.caption),
                    const SizedBox(height: 16),
                    GlassField(
                      controller: _search,
                      hint: own ? 'Search admins, rooms or topics' : 'Search people, rooms or topics',
                      icon: CupertinoIcons.search,
                      textCapitalization: TextCapitalization.words,
                      onChanged: (_) => setState(() {}),
                    ),
                    if (records.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _ViewSwitch(gantt: _gantt, onChanged: (g) => setState(() => _gantt = _lastGantt = g)),
                    ],
                    if (!_filter.isDefault) ...[
                      const SizedBox(height: 10),
                      _ActiveFilters(
                        filter: _filter,
                        onChanged: (f) => setState(() => _filter = f),
                        onEdit: () => _openFilters(preview),
                      ),
                    ],
                  ],
                ),
              ).animate().fadeIn(duration: 400.ms).moveY(begin: -8, end: 0),
            ),
          ),
          if (rooms.length > 1)
            SliverToBoxAdapter(
              child: _FilterRow(
                label: 'ROOM',
                hPad: hPad,
                children: [
                  ChipButton(
                    label: 'All rooms',
                    selected: _room == null,
                    onTap: () => setState(() => _room = null),
                  ),
                  for (final e in rooms.entries)
                    ChipButton(
                      label: e.value,
                      icon: CupertinoIcons.person_2_fill,
                      selected: _room == e.key,
                      onTap: () => setState(() => _room = _room == e.key ? null : e.key),
                    ),
                ],
              ),
            ),
          if (personList.length > 1 || person != null)
            SliverToBoxAdapter(
              child: _FilterRow(
                label: own ? 'WHO YOU MET' : 'PERSON',
                hPad: hPad,
                children: [
                  ChipButton(
                    label: own ? 'Everyone' : 'All people',
                    selected: _person == null,
                    onTap: () => setState(() => _person = null),
                  ),
                  for (final p in personList)
                    _PersonChip(
                      person: p,
                      selected: _person == p.key,
                      onTap: () => setState(() => _person = _person == p.key ? null : p.key),
                    ),
                ],
              ),
            ),
          if (person != null)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: constrained(
                  _PersonSummary(
                    person: person,
                    meetings: [for (final r in inRoom) if (personKey(r) == person.key) r],
                    localTime: _localTime,
                    onClear: () => setState(() => _person = null),
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 8)),
          if (days.isEmpty)
            SliverToBoxAdapter(
              child: _Empty(
                icon: CupertinoIcons.clock,
                text: q.isNotEmpty
                    ? 'Nothing matches “${_search.text.trim()}”.'
                    : records.isEmpty && emptyRooms.isEmpty
                        ? 'No completed meetings yet.'
                        : _filter.active > 0
                            ? 'No meetings match these filters.'
                            : 'No meetings here yet.',
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: SliverList.builder(
                itemCount: days.length,
                itemBuilder: (context, i) => constrained(
                  _DayCard(
                    day: days[i].day,
                    meetings: days[i].meetings,
                    emptyRooms: days[i].rooms,
                    nameEmptyRooms: _room == null,
                    own: own,
                    selfId: selfId,
                    showPerson: _person == null,
                    showRoom: _room == null && rooms.length > 1,
                    oldestFirst: _filter.oldestFirst,
                    localTime: _localTime,
                    gantt: _gantt,
                    clockOffset: widget.session?.clockOffset ?? Duration.zero,
                  ),
                ).animate(delay: (40 * i.clamp(0, 10)).ms).fadeIn(duration: 350.ms).moveY(begin: 14, end: 0),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: 40 + mq.padding.bottom)),
        ],
      ),
    );
  }
}

/// A glass pill button with a label, and a count of what it has switched on.
class _BadgeButton extends StatelessWidget {
  const _BadgeButton({required this.icon, required this.label, this.badge = 0, this.onTap});
  final IconData icon;
  final String label;
  final int badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: badge > 0 ? '$label, $badge on' : label,
        child: Pressable(
          onTap: onTap,
          pressedScale: 0.94,
          child: Glass(
            radius: 22,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: Palette.mint),
                const SizedBox(width: 7),
                Text(label, style: T.callout.copyWith(fontWeight: FontWeight.w600)),
                if (badge > 0) ...[
                  const SizedBox(width: 7),
                  Container(
                    constraints: const BoxConstraints(minWidth: 20),
                    height: 20,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(color: Palette.mint, borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      '$badge',
                      style: T.caption.copyWith(color: Palette.ink, fontWeight: FontWeight.w800, fontSize: 12),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
}

/// How each day's meetings are shown: as a list, or as a Gantt chart.
class _ViewSwitch extends StatelessWidget {
  const _ViewSwitch({required this.gantt, required this.onChanged});
  final bool gantt;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Glass(
        radius: 24,
        blur: 18,
        elevated: false,
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            Expanded(child: _segment('List view', CupertinoIcons.list_bullet, selected: !gantt, value: false)),
            const SizedBox(width: 4),
            Expanded(child: _segment('Gantt view', CupertinoIcons.chart_bar_alt_fill, selected: gantt, value: true)),
          ],
        ),
      );

  Widget _segment(String label, IconData icon, {required bool selected, required bool value}) {
    final color = selected ? Palette.ink : Palette.mint;
    return Semantics(
      button: true,
      selected: selected,
      child: Pressable(
        onTap: () {
          if (selected) return;
          HapticFeedback.selectionClick();
          onChanged(value);
        },
        pressedScale: 0.96,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          constraints: const BoxConstraints(minHeight: 38),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: selected ? Palette.mint : const Color(0x00000000),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              // Large text shrinks to fit rather than being cut short.
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: T.callout.copyWith(color: color, fontWeight: FontWeight.w600),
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

/// What the filter sheet has switched on, each removable with a tap.
class _ActiveFilters extends StatelessWidget {
  const _ActiveFilters({required this.filter, required this.onChanged, required this.onEdit});
  final HistoryFilter filter;
  final ValueChanged<HistoryFilter> onChanged;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final f = filter;
    String period() {
      if (f.period != HistoryPeriod.custom) return f.period.label;
      final from = f.from == null ? '…' : fmtDay(f.from!);
      final to = f.to == null ? '…' : fmtDay(f.to!);
      return '$from – $to';
    }

    Widget chip(String label, HistoryFilter cleared) => _RemovableChip(label: label, onRemove: () => onChanged(cleared));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (f.period != HistoryPeriod.all)
          chip(period(), HistoryFilter(length: f.length, oldestFirst: f.oldestFirst)),
        if (f.length != HistoryLength.any) chip(f.length.label, f.copyWith(length: HistoryLength.any)),
        if (f.oldestFirst) chip('Oldest first', f.copyWith(oldestFirst: false)),
      ],
    );
  }
}

class _RemovableChip extends StatelessWidget {
  const _RemovableChip({required this.label, required this.onRemove});
  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Remove filter: $label',
        child: Pressable(
          onTap: onRemove,
          pressedScale: 0.92,
          child: Container(
            height: 32,
            padding: const EdgeInsets.only(left: 12, right: 8),
            decoration: BoxDecoration(
              color: Palette.mint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Palette.sage.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: T.callout.copyWith(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(width: 6),
                Icon(CupertinoIcons.xmark_circle_fill, size: 16, color: Palette.sage),
              ],
            ),
          ),
        ),
      );
}

/// Period, length and order, with a live count of what
/// would be shown.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.initial, required this.preview});
  final HistoryFilter initial;
  final _Preview preview;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

enum _DateEnd { from, to }

class _FilterSheetState extends State<_FilterSheet> {
  late HistoryFilter _f = widget.initial;
  _DateEnd? _editing;

  DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  void _set(HistoryFilter f) {
    HapticFeedback.selectionClick();
    setState(() => _f = f);
  }

  void _period(HistoryPeriod p) {
    if (p == HistoryPeriod.custom) {
      final to = _f.to ?? _today;
      final from = _f.from ?? DateTime(to.year, to.month, to.day - 6);
      _set(_f.copyWith(period: p, from: from, to: to));
      setState(() => _editing = _DateEnd.from);
    } else {
      _set(_f.copyWith(period: p));
      setState(() => _editing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:meetings, :rooms) = widget.preview(_f);
    final custom = _f.period == HistoryPeriod.custom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Filter meetings', style: T.title.copyWith(fontSize: 24)),
        const SizedBox(height: 18),
        Text('WHEN', style: T.overline),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in HistoryPeriod.values)
              ChipButton(
                label: p.label,
                icon: p == HistoryPeriod.custom ? CupertinoIcons.calendar : null,
                selected: _f.period == p,
                onTap: () => _period(p),
              ),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: custom ? _dates() : const SizedBox(width: double.infinity),
        ),
        const SizedBox(height: 18),
        Text('HOW IT WENT', style: T.overline),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final l in HistoryLength.values)
              ChipButton(label: l.label, selected: _f.length == l, onTap: () => _set(_f.copyWith(length: l))),
          ],
        ),
        const SizedBox(height: 18),
        Text('ORDER', style: T.overline),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            ChipButton(label: 'Newest first', selected: !_f.oldestFirst, onTap: () => _set(_f.copyWith(oldestFirst: false))),
            ChipButton(label: 'Oldest first', selected: _f.oldestFirst, onTap: () => _set(_f.copyWith(oldestFirst: true))),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: GlassButton(
                label: 'Reset',
                expand: true,
                onTap: _f.isDefault ? null : () => _set(const HistoryFilter()),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: PrimaryButton(
                label: meetings > 0
                    ? 'Show $meetings meeting${meetings == 1 ? '' : 's'}'
                    : rooms > 0
                        ? 'Show $rooms room${rooms == 1 ? '' : 's'}'
                        : 'No matches',
                height: 52,
                shimmer: false,
                onTap: () => Navigator.of(context).pop(_f),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// From and to days, each opening a date wheel.
  Widget _dates() {
    final from = _f.from ?? _today;
    final to = _f.to ?? _today;
    final editing = _editing;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ChipButton(
                  label: 'From ${fmtDay(from)}',
                  selected: editing == _DateEnd.from,
                  onTap: () => setState(() => _editing = editing == _DateEnd.from ? null : _DateEnd.from),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChipButton(
                  label: 'To ${fmtDay(to)}',
                  selected: editing == _DateEnd.to,
                  onTap: () => setState(() => _editing = editing == _DateEnd.to ? null : _DateEnd.to),
                ),
              ),
            ],
          ),
          if (editing != null)
            SizedBox(
              height: 150,
              child: CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: Palette.brightness,
                  textTheme: CupertinoTextThemeData(dateTimePickerTextStyle: TextStyle(color: Palette.mint, fontSize: 20)),
                ),
                child: CupertinoDatePicker(
                  key: ValueKey(editing),
                  mode: CupertinoDatePickerMode.date,
                  initialDateTime: editing == _DateEnd.from ? from : to,
                  minimumDate: editing == _DateEnd.to ? from : null,
                  maximumDate: editing == _DateEnd.from ? to : _today,
                  onDateTimeChanged: (d) {
                    final day = DateTime(d.year, d.month, d.day);
                    setState(() => _f = editing == _DateEnd.from ? _f.copyWith(from: day) : _f.copyWith(to: day));
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(32, 40, 32, 0),
        child: Column(
          children: [
            Icon(icon, size: 36, color: Palette.sage),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7))),
          ],
        ),
      );
}

/// A labelled, sideways-scrolling row of filter chips.
class _FilterRow extends StatelessWidget {
  const _FilterRow({required this.label, required this.hPad, required this.children});
  final String label;
  final double hPad;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(left: hPad + 4, bottom: 8),
              child: Text(label, style: T.overline),
            ),
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.symmetric(horizontal: hPad),
                itemCount: children.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => children[i],
              ),
            ),
          ],
        ),
      );
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({required this.person, required this.selected, required this.onTap});
  final _Person person;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        pressedScale: 0.92,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          height: 36,
          padding: const EdgeInsets.only(left: 4, right: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: selected ? Palette.mint : Palette.mint.withValues(alpha: 0.08),
            border: Border.all(color: Palette.mint.withValues(alpha: selected ? 0 : 0.14)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Avatar(member: Member(id: person.avatarId, name: person.name), size: 28),
              const SizedBox(width: 8),
              Text(
                person.name,
                style: T.callout.copyWith(
                  color: selected ? Palette.ink : Palette.mint,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                person.isMe ? 'you · ${person.count}' : '${person.count}',
                style: T.caption.copyWith(
                  fontSize: 12,
                  color: selected ? Palette.ink.withValues(alpha: 0.7) : Palette.sage,
                  fontFeatures: T.tabular,
                ),
              ),
            ],
          ),
        ),
      );
}

/// What the timeline adds up to for one person.
class _PersonSummary extends StatelessWidget {
  const _PersonSummary({
    required this.person,
    required this.meetings,
    required this.localTime,
    required this.onClear,
  });

  final _Person person;
  final List<MeetingRecord> meetings;
  final DateTime Function(DateTime) localTime;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final latest = meetings.first;
    final total = meetings.fold<Duration>(Duration.zero, (sum, m) => sum + m.actual);
    return Glass(
      radius: 26,
      highlight: person.isMe,
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Avatar(member: Member(id: person.avatarId, name: person.name), size: 46, ring: person.isMe),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                        ),
                        if (person.isMe) ...[const SizedBox(width: 6), const Tag('YOU', filled: true)],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${meetings.length} meeting${meetings.length == 1 ? '' : 's'} · '
                      '${fmtElapsed(total)} total · last ${fmtRelativeDay(localTime(latest.endedAt), DateTime.now()).toLowerCase()}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                ),
              ),
              GlassIconButton(icon: CupertinoIcons.xmark, size: 36, onTap: onClear),
            ],
          ),
        ],
      ),
    ).animate().fadeIn(duration: 300.ms).moveY(begin: -6, end: 0);
  }
}

/// One day of the timeline.
class _DayCard extends StatelessWidget {
  const _DayCard({
    required this.day,
    required this.meetings,
    this.emptyRooms = const [],
    this.nameEmptyRooms = true,
    required this.own,
    required this.selfId,
    required this.showPerson,
    required this.showRoom,
    this.oldestFirst = false,
    required this.localTime,
    required this.gantt,
    required this.clockOffset,
  });

  final DateTime day;
  final List<MeetingRecord> meetings;

  /// Rooms open this day that no one met in.
  final List<RoomRecord> emptyRooms;

  /// Not narrowed to one room, so name the rooms no one met in.
  final bool nameEmptyRooms;
  final bool own;
  final String? selfId;
  final bool showPerson;
  final bool showRoom;
  final bool oldestFirst;
  final DateTime Function(DateTime) localTime;

  /// As a Gantt chart rather than a list.
  final bool gantt;

  /// Host clock minus this device's, for the chart's clock times.
  final Duration clockOffset;

  /// The day's meetings as a Gantt chart: a row per person (who they met,
  /// for a guest), each meeting a bar. Only over the time they took: from
  /// the start of the first to the end of the last, leaving out any long
  /// stretch no one met in between ([GanttChart.busyStretches]).
  Widget _chart() {
    final sorted = [...meetings]..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final byPerson = <String, ({Member member, List<MeetingSpan> spans})>{};
    for (final r in sorted) {
      final who = own ? (r.meetingWith.isEmpty ? 'Admin' : r.meetingWith) : r.guestName;
      final row = byPerson.putIfAbsent(
        who.trim().toLowerCase(),
        () => (member: Member(id: own || r.guestId.isEmpty ? who : r.guestId, name: who), spans: []),
      );
      row.spans.add(MeetingSpan(
        id: r.id,
        start: r.startedAt,
        end: r.endedAt.isBefore(r.startedAt) ? r.startedAt : r.endedAt,
        asked: Duration(minutes: r.minutes),
      ));
    }
    final busy = GanttChart.busyStretches([for (final r in byPerson.values) ...r.spans]);
    return GanttChart(
      rows: [for (final r in byPerson.values) GuestTimeline(member: r.member, meetings: r.spans)],
      from: busy.first.from,
      until: busy.last.until,
      skip: [for (var i = 1; i < busy.length; i++) (from: busy[i - 1].until, until: busy[i].from)],
      clockOffset: clockOffset,
      selfId: own ? null : selfId,
      visibleRows: 6,
      followNewest: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = meetings.fold<Duration>(Duration.zero, (sum, m) => sum + m.actual);
    final chart = gantt && meetings.isNotEmpty;
    // One list in time order: the meetings (unless charted) and the rooms
    // no one met in.
    final rows = <({DateTime at, Widget row})>[
      if (!chart)
        for (final m in meetings)
          (
            at: localTime(m.startedAt),
            row: _TimelineRow(
              record: m,
              own: own,
              isMe: !own && m.guestId == selfId,
              showPerson: showPerson,
              showRoom: showRoom,
              localTime: localTime,
            ),
          ),
      for (final r in emptyRooms) (at: r.start, row: _EmptyRoomRow(room: r, showRoom: nameEmptyRooms)),
    ]..sort((a, b) => oldestFirst ? a.at.compareTo(b.at) : b.at.compareTo(a.at));
    final heading = meetings.isNotEmpty
        ? '${meetings.length} meeting${meetings.length == 1 ? '' : 's'} · ${fmtElapsed(total)}'
        : emptyRooms.length == 1
            ? 'No meetings'
            : '${emptyRooms.length} rooms · no meetings';
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(fmtRelativeDay(day, DateTime.now()), style: T.headline.copyWith(fontSize: 18)),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: T.caption,
                  ),
                ),
              ],
            ),
          ),
          if (chart)
            Glass(
              radius: 24,
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
              child: _chart(),
            ),
          if (chart && rows.isNotEmpty) const SizedBox(height: 10),
          if (rows.isNotEmpty)
            Glass(
              radius: 24,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Column(
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: Palette.mint.withValues(alpha: 0.08)),
                    rows[i].row,
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.record,
    required this.own,
    required this.isMe,
    required this.showPerson,
    required this.showRoom,
    required this.localTime,
  });

  final MeetingRecord record;

  /// A guest's own meeting: name who they met, not themselves.
  final bool own;
  final bool isMe;

  /// The person filter isn't set, so say who each meeting was with.
  final bool showPerson;
  final bool showRoom;
  final DateTime Function(DateTime) localTime;

  @override
  Widget build(BuildContext context) {
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final r = record;
    final start = localTime(r.startedAt);
    final who = own ? (r.meetingWith.isEmpty ? 'Admin' : r.meetingWith) : r.guestName;
    final meta = [
      if (!own && r.meetingWith.isNotEmpty) 'with ${r.meetingWith}',
      if (showRoom || own) r.roomName,
      r.agenda,
    ].where((x) => x.isNotEmpty).join(' · ');
    return Container(
      color: const Color(0x00000000),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 78,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(fmtTime(start, use24h: use24h), style: T.callout.copyWith(fontFeatures: T.tabular)),
                const SizedBox(height: 2),
                Text(
                  fmtElapsed(r.actual),
                  style: T.caption.copyWith(fontSize: 12, color: Palette.spent, fontFeatures: T.tabular),
                ),
              ],
            ),
          ),
          if (showPerson) ...[
            Avatar(
              member: Member(id: own || r.guestId.isEmpty ? who : r.guestId, name: who),
              size: 34,
              ring: isMe,
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showPerson)
                  Row(
                    children: [
                      Flexible(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline)),
                      if (isMe) ...[const SizedBox(width: 6), const Tag('YOU', filled: true)],
                    ],
                  )
                else
                  Text('Asked for ${fmtMinutes(r.minutes)}', style: T.callout),
                if (r.note.isNotEmpty)
                  Text('“${r.note}”', maxLines: 2, overflow: TextOverflow.ellipsis, style: T.caption),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption.copyWith(fontSize: 12, color: Palette.sage.withValues(alpha: 0.8)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A room the admin opened that no one met in: when it was open, and
/// whether anyone joined its queue.
class _EmptyRoomRow extends StatelessWidget {
  const _EmptyRoomRow({required this.room, required this.showRoom});

  final RoomRecord room;

  /// Not narrowed to this room, so say which room it was.
  final bool showRoom;

  @override
  Widget build(BuildContext context) {
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final r = room;
    final status = emptyRoomStatus(r);
    final meta = [
      if (showRoom) status,
      roomOpenTimes(r, use24h: use24h),
      r.agenda,
    ].where((x) => x.isNotEmpty).join(' · ');
    return Container(
      color: const Color(0x00000000),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 78,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(fmtTime(r.start, use24h: use24h), style: T.callout.copyWith(fontFeatures: T.tabular)),
                const SizedBox(height: 2),
                Text(
                  fmtElapsed(r.end.difference(r.start)),
                  style: T.caption.copyWith(fontSize: 12, color: Palette.spent, fontFeatures: T.tabular),
                ),
              ],
            ),
          ),
          const RoomBadge(size: 34),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  showRoom ? (r.name.isEmpty ? 'Untitled room' : r.name) : status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.headline,
                ),
                Text(
                  meta,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: T.caption.copyWith(fontSize: 12, color: Palette.sage.withValues(alpha: 0.8)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
