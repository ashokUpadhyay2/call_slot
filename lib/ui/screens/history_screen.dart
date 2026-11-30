import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../core/format.dart';
import '../../core/meeting_log.dart';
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

/// Past meetings, listed against each guest's name.
///
/// The admin sees their own device's full history (every room, every day)
/// and can plan anyone's next meeting from here. Guests need no sign-in: they
/// see the history of the room they're in, fetched from the admin's device,
/// with other people's topics left out.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.session});

  /// The room this was opened from. Null (or a room I host) means this
  /// device's own history.
  final RoomSession? session;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _search = TextEditingController();
  final Set<String> _open = {};
  Future<List<MeetingRecord>>? _remote;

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
              listenable: app.meetingLog,
              builder: (context, _) => _page(context, app.meetingLog.records, null, loading: false),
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
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final hPad = wide ? 36.0 : 16.0;
    final selfId = widget.session?.selfId ?? AppScope.read(context).profile?.id;
    final q = _search.text.trim().toLowerCase();
    final groups = groupByGuest(q.isEmpty ? records : records.where((r) => r.nameKey.contains(q)));
    // A guest's own meetings come first.
    if (!_local) {
      final mine = groups.indexWhere((g) => g.meetings.any((m) => m.guestId == selfId));
      if (mine > 0) groups.insert(0, groups.removeAt(mine));
    }
    final guests = groupByGuest(records).length;

    // Cards share one backdrop capture.
    return BackdropGroup(child: CustomScrollView(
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
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(height: 16),
                    Text('Meeting history', style: T.largeTitle.copyWith(fontSize: 32)),
                    const SizedBox(height: 4),
                    Text(
                      records.isEmpty
                          ? (_local ? 'Meetings you complete show up here.' : 'Meetings with this admin show up here.')
                          : '${records.length} meeting${records.length == 1 ? '' : 's'} · $guests guest${guests == 1 ? '' : 's'}',
                      style: T.caption,
                    ),
                    const SizedBox(height: 16),
                    GlassField(
                      controller: _search,
                      hint: 'Search guest names',
                      icon: CupertinoIcons.search,
                      textCapitalization: TextCapitalization.words,
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ).animate().fadeIn(duration: 400.ms).moveY(begin: -8, end: 0),
          ),
        ),
        if (loading && records.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: 40),
              child: CupertinoActivityIndicator(color: Palette.mint, radius: 12),
            ),
          )
        else if (error != null && records.isEmpty)
          SliverToBoxAdapter(child: _Empty(icon: CupertinoIcons.wifi_exclamationmark, text: error))
        else if (groups.isEmpty)
          SliverToBoxAdapter(
            child: _Empty(
              icon: CupertinoIcons.clock,
              text: q.isNotEmpty ? 'No guest named “${_search.text.trim()}”.' : 'No completed meetings yet.',
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverList.builder(
              itemCount: groups.length,
              itemBuilder: (context, i) {
                final g = groups[i];
                final key = g.meetings.first.nameKey;
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _GuestCard(
                        name: g.name,
                        meetings: g.meetings,
                        isMe: g.meetings.any((m) => m.guestId == selfId),
                        expanded: _open.contains(key) || (q.isNotEmpty && groups.length == 1),
                        localTime: _localTime,
                        onToggle: () => setState(() => _open.contains(key) ? _open.remove(key) : _open.add(key)),
                        onPlanNext: _local ? _planNext : null,
                      ),
                    ),
                  ),
                ).animate(delay: (40 * i.clamp(0, 10)).ms).fadeIn(duration: 350.ms).moveY(begin: 14, end: 0);
              },
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 40 + mq.padding.bottom)),
      ],
    ));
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

class _GuestCard extends StatelessWidget {
  const _GuestCard({
    required this.name,
    required this.meetings,
    required this.isMe,
    required this.expanded,
    required this.localTime,
    required this.onToggle,
    this.onPlanNext,
  });

  final String name;
  final List<MeetingRecord> meetings;
  final bool isMe;
  final bool expanded;
  final DateTime Function(DateTime) localTime;
  final VoidCallback onToggle;
  final void Function(MeetingRecord)? onPlanNext;

  @override
  Widget build(BuildContext context) {
    final latest = meetings.first;
    final now = DateTime.now();
    final total = meetings.fold<Duration>(Duration.zero, (sum, m) => sum + m.actual);
    final upcoming = meetings.firstWhere((m) => m.next.isNotEmpty, orElse: () => latest);
    return Glass(
      radius: 26,
      highlight: isMe,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Pressable(
            onTap: onToggle,
            pressedScale: 0.98,
            child: Row(
              children: [
                Avatar(member: Member(id: latest.guestId.isEmpty ? name : latest.guestId, name: name), size: 46, ring: isMe),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                          ),
                          if (isMe) ...[const SizedBox(width: 6), const Tag('YOU', filled: true)],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${meetings.length} meeting${meetings.length == 1 ? '' : 's'} · '
                        '${fmtElapsed(total)} total · last ${fmtRelativeDay(localTime(latest.endedAt), now).toLowerCase()}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption,
                      ),
                    ],
                  ),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.25 : 0,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  child: const Icon(CupertinoIcons.chevron_right, size: 16, color: Palette.sage),
                ),
              ],
            ),
          ),
          if (upcoming.next.isNotEmpty) ...[
            const SizedBox(height: 10),
            _NextChip(text: upcoming.next),
          ],
          AnimatedSize(
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: expanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      children: [
                        for (final m in meetings)
                          _MeetingRow(record: m, localTime: localTime, onPlanNext: onPlanNext),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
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
            const Icon(CupertinoIcons.calendar_badge_plus, size: 15, color: Palette.mint),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Next meeting: $text',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: T.callout.copyWith(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
}

class _MeetingRow extends StatelessWidget {
  const _MeetingRow({required this.record, required this.localTime, this.onPlanNext});
  final MeetingRecord record;
  final DateTime Function(DateTime) localTime;
  final void Function(MeetingRecord)? onPlanNext;

  @override
  Widget build(BuildContext context) {
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final start = localTime(record.startedAt);
    return Pressable(
      onTap: onPlanNext == null ? null : () => onPlanNext!(record),
      pressedScale: 0.98,
      haptic: onPlanNext != null,
      dimWhenDisabled: false,
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: Palette.mint.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Palette.mint.withValues(alpha: 0.07)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 84,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(fmtRelativeDay(start, DateTime.now()), style: T.callout),
                  Text(fmtTime(start, use24h: use24h), style: T.caption.copyWith(fontSize: 12, fontFeatures: T.tabular)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Took ${fmtElapsed(record.actual)} · asked ${fmtMinutes(record.minutes)}', style: T.callout),
                  if (record.note.isNotEmpty)
                    Text('“${record.note}”', maxLines: 2, overflow: TextOverflow.ellipsis, style: T.caption),
                  Text(
                    [if (record.meetingWith.isNotEmpty) 'with ${record.meetingWith}', record.roomName]
                        .where((x) => x.isNotEmpty)
                        .join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption.copyWith(fontSize: 12, color: Palette.sage.withValues(alpha: 0.75)),
                  ),
                  if (record.next.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('Next: ${record.next}', style: T.caption.copyWith(color: Palette.mint, fontSize: 12.5)),
                  ],
                ],
              ),
            ),
            if (onPlanNext != null)
              Padding(
                padding: const EdgeInsets.only(left: 6, top: 2),
                child: Icon(
                  record.next.isEmpty ? CupertinoIcons.calendar_badge_plus : CupertinoIcons.pencil,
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
