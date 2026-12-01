import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../core/format.dart';
import '../../models/meeting_record.dart';
import '../../models/member.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../sheets/sheets.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/pressable.dart';
import '../widgets/transitions.dart';

/// Past meetings as a timeline, newest first and grouped by day, that can be
/// narrowed to one person or one room.
///
/// The admin sees their own device's full history (every room, every day)
/// and can plan anyone's next meeting from here. In a room, guests see the
/// admin's history fetched from the admin's device, with other people's
/// topics left out. From the lobby, guests see the meetings they had.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.session, this.room});

  /// The room this was opened from. Null (or a room I host) means this
  /// device's own history.
  final RoomSession? session;

  /// Start narrowed to this room (by name).
  final String? room;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

/// Someone meetings can be filtered by.
typedef _Person = ({String key, String name, String avatarId, int count, bool isMe});

class _HistoryScreenState extends State<HistoryScreen> {
  final _search = TextEditingController();
  Future<List<MeetingRecord>>? _remote;

  /// Filters, by lower-cased name. Null means everyone / every room.
  String? _person;
  late String? _room = widget.room?.trim().toLowerCase();

  bool get _local => widget.session == null || widget.session!.isHost;

  @override
  void initState() {
    super.initState();
    if (!_local) _remote = widget.session!.fetchHistory();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final f = widget.session!.fetchHistory();
    setState(() => _remote = f);
    try {
      await f;
    } catch (_) {}
  }

  DateTime _localTime(DateTime t) => widget.session?.toLocal(t) ?? t;

  Future<void> _planNext(MeetingRecord r) async {
    final app = AppScope.read(context);
    final text = await showGlassSheet<String>(
      context,
      builder: (_) => NextMeetingSheet(name: r.guestName.split(' ').first, initial: r.next),
    );
    if (text == null || !mounted) return;
    app.setNextMeeting(r, text);
    if (!_local) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _local
          ? ListenableBuilder(
              listenable: app.localHistory,
              builder: (context, _) => _page(context, app.localHistory.records, null, loading: false),
            )
          : FutureBuilder<List<MeetingRecord>>(
              future: _remote,
              builder: (context, snap) => _page(
                context,
                snap.data ?? const [],
                snap.hasError ? 'Couldn’t load history from the admin’s device.' : null,
                loading: snap.connectionState == ConnectionState.waiting,
              ),
            ),
    );
  }

  Widget _page(BuildContext context, List<MeetingRecord> records, String? error, {required bool loading}) {
    final app = AppScope.read(context);
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final hPad = wide ? 36.0 : 16.0;
    final selfId = widget.session?.selfId ?? app.profile?.id;

    // A guest looking at their own meetings: "who" is who they met, not them.
    final own = _local && !app.isAdmin;
    String personName(MeetingRecord r) {
      final n = (own ? r.meetingWith : r.guestName).trim();
      return n.isEmpty ? (own ? 'Admin' : 'Guest') : n;
    }

    String personKey(MeetingRecord r) => personName(r).toLowerCase();
    String roomKey(MeetingRecord r) => r.roomName.trim().toLowerCase();

    // Rooms, most recently used first.
    final rooms = <String, String>{};
    for (final r in records) {
      if (r.roomName.trim().isNotEmpty) rooms.putIfAbsent(roomKey(r), () => r.roomName.trim());
    }
    if (_room != null && !rooms.containsKey(_room)) rooms[_room!] = widget.room?.trim() ?? _room!;
    final inRoom = _room == null ? records : [for (final r in records) if (roomKey(r) == _room) r];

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
    // In a room, a guest's own name comes first.
    if (!_local) {
      final i = personList.indexWhere((p) => p.isMe);
      if (i > 0) personList.insert(0, personList.removeAt(i));
    }
    if (_person != null && !people.containsKey(_person)) _person = null;
    final person = _person == null ? null : people[_person];

    final q = _search.text.trim().toLowerCase();
    final shown = [
      for (final r in inRoom)
        if ((_person == null || personKey(r) == _person) &&
            (q.isEmpty ||
                personKey(r).contains(q) ||
                roomKey(r).contains(q) ||
                r.note.toLowerCase().contains(q) ||
                r.meetingWith.toLowerCase().contains(q)))
          r,
    ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));

    // Group by the day each meeting started.
    final days = <({DateTime day, List<MeetingRecord> meetings})>[];
    for (final r in shown) {
      final t = _localTime(r.startedAt);
      final day = DateTime(t.year, t.month, t.day);
      if (days.isEmpty || days.last.day != day) days.add((day: day, meetings: []));
      days.last.meetings.add(r);
    }

    final roomTitle = _room == null ? null : rooms[_room];
    final total = inRoom.length;
    final summary = records.isEmpty
        ? (_local
            ? (own ? 'Meetings you have show up here.' : 'Meetings you complete show up here.')
            : 'Meetings with this admin show up here.')
        : '$total meeting${total == 1 ? '' : 's'} · ${people.length} ${own ? 'admin' : 'guest'}${people.length == 1 ? '' : 's'}'
            '${roomTitle == null && rooms.length > 1 ? ' · ${rooms.length} rooms' : ''}';

    Widget constrained(Widget child) => Center(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: child),
        );

    // Cards share one backdrop capture.
    return BackdropGroup(
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (!_local)
            SliverPadding(
              padding: EdgeInsets.only(top: mq.padding.top),
              sliver: CupertinoSliverRefreshControl(onRefresh: _refresh),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, (_local ? mq.padding.top : 0) + 8, hPad, 0),
            sliver: SliverToBoxAdapter(
              child: constrained(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: () => Navigator.of(context).pop()),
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
          if (loading && records.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 40),
                child: CupertinoActivityIndicator(color: Palette.mint, radius: 12),
              ),
            )
          else if (error != null && records.isEmpty)
            SliverToBoxAdapter(child: _Empty(icon: CupertinoIcons.wifi_exclamationmark, text: error))
          else if (days.isEmpty)
            SliverToBoxAdapter(
              child: _Empty(
                icon: CupertinoIcons.clock,
                text: q.isNotEmpty
                    ? 'Nothing matches “${_search.text.trim()}”.'
                    : records.isEmpty
                        ? 'No completed meetings yet.'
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
                    own: own,
                    selfId: selfId,
                    showPerson: _person == null,
                    showRoom: _room == null && rooms.length > 1,
                    localTime: _localTime,
                    onPlanNext: _local && app.isAdmin ? _planNext : null,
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
    final upcoming = meetings.where((m) => m.next.isNotEmpty).firstOrNull;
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
          if (upcoming != null) ...[
            const SizedBox(height: 10),
            _NextChip(text: upcoming.next),
          ],
        ],
      ),
    ).animate().fadeIn(duration: 300.ms).moveY(begin: -6, end: 0);
  }
}

class _NextChip extends StatelessWidget {
  const _NextChip({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Palette.mint.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Palette.sage.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Icon(CupertinoIcons.calendar_badge_plus, size: 15, color: Palette.mint),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Next meeting: $text',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: T.callout.copyWith(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
}

/// One day of the timeline.
class _DayCard extends StatelessWidget {
  const _DayCard({
    required this.day,
    required this.meetings,
    required this.own,
    required this.selfId,
    required this.showPerson,
    required this.showRoom,
    required this.localTime,
    this.onPlanNext,
  });

  final DateTime day;
  final List<MeetingRecord> meetings;
  final bool own;
  final String? selfId;
  final bool showPerson;
  final bool showRoom;
  final DateTime Function(DateTime) localTime;
  final void Function(MeetingRecord)? onPlanNext;

  @override
  Widget build(BuildContext context) {
    final total = meetings.fold<Duration>(Duration.zero, (sum, m) => sum + m.actual);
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
                const Spacer(),
                Text(
                  '${meetings.length} meeting${meetings.length == 1 ? '' : 's'} · ${fmtElapsed(total)}',
                  style: T.caption,
                ),
              ],
            ),
          ),
          Glass(
            radius: 24,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Column(
              children: [
                for (var i = 0; i < meetings.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: Palette.mint.withValues(alpha: 0.08)),
                  _TimelineRow(
                    record: meetings[i],
                    own: own,
                    isMe: !own && meetings[i].guestId == selfId,
                    showPerson: showPerson,
                    showRoom: showRoom,
                    localTime: localTime,
                    onPlanNext: onPlanNext,
                  ),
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
    this.onPlanNext,
  });

  final MeetingRecord record;

  /// A guest's own meeting: name who they met, not themselves.
  final bool own;
  final bool isMe;

  /// The person filter isn't set, so say who each meeting was with.
  final bool showPerson;
  final bool showRoom;
  final DateTime Function(DateTime) localTime;
  final void Function(MeetingRecord)? onPlanNext;

  @override
  Widget build(BuildContext context) {
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final r = record;
    final start = localTime(r.startedAt);
    final who = own ? (r.meetingWith.isEmpty ? 'Admin' : r.meetingWith) : r.guestName;
    final meta = [
      if (!own && r.meetingWith.isNotEmpty) 'with ${r.meetingWith}',
      if (showRoom || own) r.roomName,
    ].where((x) => x.isNotEmpty).join(' · ');
    return Pressable(
      onTap: onPlanNext == null ? null : () => onPlanNext!(r),
      pressedScale: 0.98,
      haptic: onPlanNext != null,
      dimWhenDisabled: false,
      child: Container(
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
                  if (r.next.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(CupertinoIcons.calendar, size: 12, color: Palette.mint),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text('Next: ${r.next}',
                              maxLines: 2, style: T.caption.copyWith(color: Palette.mint, fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (onPlanNext != null)
              Padding(
                padding: const EdgeInsets.only(left: 6, top: 2),
                child: Icon(
                  r.next.isEmpty ? CupertinoIcons.calendar_badge_plus : CupertinoIcons.pencil,
                  size: 17,
                  color: Palette.sage,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
