import 'dart:math';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../models/member.dart';
import '../../models/room_state.dart';
import '../../net/client_session.dart';
import '../../net/host_session.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../sheets/sheets.dart';
import '../widgets/animated_queue.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/droplets.dart';
import '../widgets/flight.dart';
import '../widgets/glass.dart';
import '../widgets/ripples.dart';
import '../widgets/time_chart.dart';
import '../widgets/transitions.dart';
import 'history_screen.dart';
import 'room_widgets.dart';

class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key, required this.session});
  final RoomSession session;

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  RoomSession get s => widget.session;
  int _celebrate = 0;

  /// Where the person in the meeting is drawn (flight source): the admin's
  /// dock card, or the "in a meeting" row for guests. One key per meeting:
  /// when one ends and the next starts straight away, both cards are on
  /// screen for a moment while the dock fades from one to the other.
  final Map<String, GlobalKey> _activeKeys = {};

  GlobalKey _activeKey(String entryId) =>
      _activeKeys.putIfAbsent(entryId, () => GlobalKey(debugLabel: 'meeting $entryId'));

  /// Where the newest completed row goes (flight target).
  final GlobalKey _completedAnchor = GlobalKey();

  /// The meeting in progress as of the last update, to notice it completing.
  QueueEntry? _lastActive;

  /// Set by the swipe: exactly where the card was let go.
  Rect? _swipedFrom;

  /// A completed meeting whose row is waiting for its card to land.
  String? _landingId;

  static const _flightDuration = Duration(milliseconds: 900);

  @override
  void initState() {
    super.initState();
    _lastActive = s.state?.active;
    s.addListener(_watchCompletion);
  }

  @override
  void dispose() {
    s.removeListener(_watchCompletion);
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // "Move to completed" animation, on every device in the room.

  Rect? _rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// Runs before the screen rebuilds for the new state, so the old meeting
  /// card is still on screen to fly from.
  void _watchCompletion() {
    final st = s.state;
    if (st == null) return;
    final prev = _lastActive;
    _lastActive = st.active;
    if (prev == null || st.active?.id == prev.id) return;
    final done = st.completed.where((e) => e.id == prev.id).firstOrNull;
    final from = _swipedFrom ?? _rectOf(_activeKeys[prev.id]);
    _swipedFrom = null;
    // Only the meeting in progress needs its key from now on.
    _activeKeys.removeWhere((id, _) => id != st.active?.id);
    if (done == null || from == null || !mounted) return;
    setState(() => _landingId = done.id);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fly(done, from));
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && _landingId == done.id) setState(() => _landingId = null);
    });
  }

  void _fly(QueueEntry done, Rect from) {
    final overlay = Overlay.maybeOf(context);
    final anchor = _rectOf(_completedAnchor);
    if (!mounted || overlay == null || anchor == null) return;
    final screen = MediaQuery.sizeOf(context);
    // Folded away: land on the header instead of the (hidden) first row.
    var to = AppScope.read(context).completedCollapsed
        ? Rect.fromLTWH(anchor.left, anchor.top - 48, anchor.width, 48)
        : Rect.fromLTWH(anchor.left, anchor.top, anchor.width, CompletedCard.rowHeight);
    // Below the fold: sail off the bottom edge toward it.
    if (to.top > screen.height - 40) {
      to = Rect.fromCenter(center: Offset(to.center.dx, screen.height + 60), width: to.width, height: to.height);
    } else if (to.bottom < 0) {
      to = Rect.fromCenter(center: Offset(to.center.dx, -60), width: to.width, height: to.height);
    }
    // Keep the card's proportions while it flies.
    final start = Rect.fromCenter(center: from.center, width: min(from.width, to.width + 40), height: MeetingTile.height);
    flyBetween(
      overlay,
      from: start,
      to: to,
      duration: _flightDuration,
      child: CompletedGhost(entry: done),
      onArrive: () {
        if (mounted) HapticFeedback.lightImpact();
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Actions

  Future<void> _join() async {
    if (s.state == null || s.isHost) return;
    final r = await showGlassSheet<JoinResult>(context, builder: (_) => JoinQueueSheet(session: s));
    if (r == null) return;
    HapticFeedback.mediumImpact();
    s.send('join', {'minutes': r.minutes, 'note': r.note});
  }

  Future<void> _edit(QueueEntry e) async {
    final isMe = e.member.id == s.selfId;
    final r = await showGlassSheet<JoinResult>(
      context,
      builder: (_) => JoinQueueSheet(
        session: s,
        editing: true,
        initialMinutes: e.minutes,
        initialNote: e.note,
        forName: isMe ? null : e.member.firstName,
      ),
    );
    if (r == null) return;
    s.send('edit', {'id': e.id, 'minutes': r.minutes, 'note': r.note});
  }

  Future<void> _entryActions(QueueEntry e) async {
    final action = await showGlassSheet<String>(context, builder: (_) => EntryActionsSheet(entry: e, session: s));
    if (!mounted || action == null) return;
    final st = s.state;
    switch (action) {
      case 'edit':
        await _edit(e);
      case 'later' || 'down':
        s.send('move', {'id': e.id, 'delta': 1});
      case 'up':
        s.send('move', {'id': e.id, 'delta': -1});
      case 'start':
        s.send('start', {'id': e.id});
      case 'swap':
        HapticFeedback.mediumImpact();
        s.send('swap_request', {'id': e.id});
      case 'takeover':
        await _takeover(e);
      case 'cancel_swap':
        final req = st?.swapFrom(s.selfId);
        if (req != null) s.send('swap_cancel', {'id': req.id});
      case 'accept_swap' || 'decline_swap':
        final req = st?.swapsTo(s.selfId).where((r) => r.fromEntryId == e.id).firstOrNull;
        if (req != null) s.send('swap_respond', {'id': req.id, 'accept': action == 'accept_swap'});
      case 'leave':
        final ok = await confirmGlass(
          context,
          title: 'Leave the queue?',
          message: 'You’ll lose your spot. You can always join again later.',
          confirmLabel: 'Leave',
        );
        if (ok) s.send('leave', {'id': e.id});
      case 'remove':
        final ok = await confirmGlass(
          context,
          title: 'Remove ${e.member.firstName}?',
          message: 'They’ll be taken out of the queue and notified.',
          confirmLabel: 'Remove',
        );
        if (ok) s.send('leave', {'id': e.id});
    }
  }

  /// A guest outside a full queue picks whose slot to ask for.
  Future<void> _askForSlot() async {
    if (s.state == null || s.isHost) return;
    final e = await showGlassSheet<QueueEntry>(context, builder: (_) => PickSlotSheet(session: s));
    if (e != null && mounted) await _takeover(e);
  }

  /// Ask [e] for their slot, with the time this guest needs.
  Future<void> _takeover(QueueEntry e) async {
    final r = await showGlassSheet<JoinResult>(
      context,
      builder: (_) => JoinQueueSheet(session: s, takeover: e),
    );
    if (r == null || !mounted) return;
    HapticFeedback.mediumImpact();
    if (r.join) {
      // Enough time freed up meanwhile: no need to bother anyone.
      s.send('join', {'minutes': r.minutes, 'note': r.note});
    } else {
      s.send('swap_request', {'id': e.id, 'minutes': r.minutes, 'note': r.note});
    }
  }

  /// The admin swiped the meeting card away. The next person in line, if
  /// any, is called in straight away (see [RoomEngine]).
  void _complete(QueueEntry e, Rect rect) {
    _swipedFrom = rect;
    s.send('finish', {'id': e.id});
    setState(() => _celebrate++);
  }

  Future<void> _people() async {
    final m = await showGlassSheet<Member>(context, builder: (_) => PeopleSheet(session: s));
    if (m != null && mounted) await _someone(m);
  }

  /// The admin tapped someone: their spot's actions if they're waiting in
  /// line, otherwise calling them in.
  Future<void> _someone(Member m, {QueueEntry? met}) async {
    if (!s.isHost) return;
    final waiting = s.state?.entryOf(m.id);
    if (waiting != null && waiting.isWaiting) return _entryActions(waiting);
    final action = await showGlassSheet<String>(
      context,
      builder: (_) => MemberActionsSheet(member: m, session: s, met: met),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'pull':
        HapticFeedback.mediumImpact();
        s.send('pull', {'member': m.id});
      case 'availability':
        _availability();
    }
  }

  void _history() {
    // Meeting history is the admin's alone.
    if (!s.isHost) return;
    Navigator.of(context).push(LiquidPageRoute(builder: (_) => HistoryScreen(session: s)));
  }

  void _invite() {
    if (s case final HostSession host) showGlassSheet(context, builder: (_) => InviteSheet(session: host));
  }

  void _availability() {
    if (s.isHost) showGlassSheet(context, builder: (_) => AvailabilitySheet(session: s));
  }

  Future<void> _menu() async {
    final action = await showGlassSheet<String>(context, builder: (_) => RoomMenuSheet(session: s));
    if (!mounted || action == null) return;
    final app = AppScope.read(context);
    switch (action) {
      case 'invite':
        _invite();
      case 'availability':
        _availability();
      case 'history':
        _history();
      case 'people':
        _people();
      case 'alerts':
        final host = s.state?.host;
        if (host != null) await toggleRoomAlerts(context, host);
      case 'clear':
        s.send('clear_history');
      case 'end':
        final ok = await confirmGlass(
          context,
          title: 'End this room?',
          message: 'Everyone will be disconnected and the queue will be cleared. Completed meetings stay in your history.',
          confirmLabel: 'End room',
          icon: CupertinoIcons.power,
        );
        if (!ok || !mounted) return;
        await app.leaveSession();
        if (mounted) Navigator.of(context).pop();
      case 'leave':
        final mine = s.state?.entryOf(s.selfId);
        final ok = await confirmGlass(
          context,
          title: 'Leave this room?',
          message: mine == null
              ? 'You can rejoin any time from the lobby.'
              : mine.isActive
                  ? 'Your meeting stays open until ${meetingLabel(s.state!)} marks it complete.'
                  : 'You’ll also give up your spot in line.',
          confirmLabel: 'Leave',
        );
        if (!ok || !mounted) return;
        if (mine != null && mine.isWaiting) s.send('leave', {'id': mine.id});
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await app.leaveSession();
        if (mounted) Navigator.of(context).pop();
    }
  }

  /// Leaving a room that seems to have ended: there's no one to tell.
  Future<void> _leaveLostRoom() async {
    await AppScope.read(context).leaveSession();
    if (mounted) Navigator.of(context).pop();
  }

  // ---------------------------------------------------------------------------
  // Build

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListenableBuilder(
        listenable: s,
        builder: (context, _) {
          final st = s.state;
          final Widget body = st == null
              ? _ConnectingView(
                  session: s,
                  onBack: () => Navigator.of(context).pop(),
                  onLeave: () {
                    // Never got in: nothing to leave behind on the home screen.
                    AppScope.read(context).leaveSession();
                    Navigator.of(context).pop();
                  },
                )
              : LayoutBuilder(
                  builder: (context, box) => box.maxWidth >= 860 ? _wide(st, box) : _narrow(st, box),
                );
          return Stack(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 700),
                switchInCurve: Curves.easeOutCubic,
                child: KeyedSubtree(key: ValueKey(st == null), child: body),
              ),
              Positioned.fill(child: DropletBurst(trigger: _celebrate == 0 ? null : _celebrate, spread: 2.2, count: 30)),
              if (s.status == LinkStatus.ended)
                _EndedOverlay(onBack: () {
                  AppScope.read(context).leaveSession();
                  Navigator.of(context).pop();
                }),
            ],
          );
        },
      ),
    );
  }

  Widget _header(RoomState st) => RoomHeader(
        st: st,
        session: s,
        onBack: () => Navigator.of(context).pop(),
        onMenu: _menu,
        onPeople: _people,
        onHistory: s.isHost ? _history : null,
      );

  Widget _availabilityCard(RoomState st) =>
      AvailabilityCard(st: st, session: s, onEdit: s.isHost ? _availability : null);

  Widget _chart(RoomState st) => GuestTimeChart(st: st, session: s);

  /// Who's in with the admin, for guests (the admin's card is in the dock).
  Widget _inMeeting(RoomState st) {
    final a = st.active;
    return AnimatedSize(
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: a == null || s.isHost
          ? const SizedBox(width: double.infinity)
          : Padding(
              key: ValueKey(a.id),
              padding: const EdgeInsets.only(bottom: 16),
              child: NowMeetingRow(st: st, session: s, entry: a, tileKey: _activeKey(a.id)),
            ).animate().fadeIn(duration: 400.ms).moveY(begin: -8, end: 0),
    );
  }

  Widget _dock(RoomState st, {bool inline = false}) => RoomDock(
        st: st,
        session: s,
        onJoin: _join,
        onEditMine: _edit,
        onInvite: _invite,
        onComplete: _complete,
        onAskForSlot: _askForSlot,
        activeKeyFor: s.isHost ? _activeKey : null,
        inline: inline,
      );

  Widget _completed(RoomState st) {
    final app = AppScope.of(context);
    return CompletedCard(
      st: st,
      session: s,
      anchorKey: _completedAnchor,
      landingId: _landingId,
      collapsed: app.completedCollapsed,
      onToggle: app.toggleCompletedCollapsed,
      onTapEntry: s.isHost ? (e) => _someone(e.member, met: e) : null,
    );
  }

  /// Swap requests waiting on my answer. On phones they sit right under the
  /// header ([leading]) so they're seen without scrolling past the dock.
  Widget _swapRequests(RoomState st, {bool leading = false}) {
    final incoming = s.isHost ? const <SwapRequest>[] : st.swapsTo(s.selfId);
    return AnimatedSize(
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Column(
        children: [
          for (final r in incoming)
            Padding(
              key: ValueKey(r.id),
              padding: leading ? const EdgeInsets.only(top: 14) : const EdgeInsets.only(bottom: 12),
              child: SwapRequestCard(st: st, session: s, request: r),
            ),
        ],
      ),
    );
  }

  Widget _queue(RoomState st) {
    final online = {for (final m in st.online) m.id};
    final mine = st.entryOf(s.selfId);
    final iCanSwap = !s.isHost && mine != null && mine.isWaiting;
    final outgoing = st.swapFrom(s.selfId);
    final incomingFrom = {for (final r in st.swapsTo(s.selfId)) r.fromEntryId};
    return TickBuilder(
      interval: const Duration(seconds: 15),
      builder: (context) {
        final now = s.now();
        final sched = st.schedule(now);
        final waiting = st.waiting;
        // Outside a full queue: anyone in line can be asked for their slot.
        final iCanTakeOver = !s.isHost && mine == null && st.isFull(now) && !st.hasEnded(now);
        return Column(
          children: [
            AnimatedQueue<QueueEntry>(
              items: waiting,
              idOf: (e) => e.id,
              itemExtent: kQueueTileExtent,
              itemBuilder: (context, e, i) => QueueTile(
                entry: e,
                position: i + 1,
                eta: sched.etas[e.id],
                session: s,
                roomBusy: st.active != null,
                online: online.contains(e.member.id),
                canSwap: (iCanSwap && e.id != mine.id) || iCanTakeOver,
                swap: outgoing?.toEntryId == e.id
                    ? SwapMark.iAsked
                    : incomingFrom.contains(e.id)
                        ? SwapMark.theyAsked
                        : SwapMark.none,
                onTap: () => _entryActions(e),
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 450),
              child: waiting.isEmpty ? EmptyQueueHint(isHost: s.isHost) : const SizedBox(width: double.infinity),
            ),
            if (((iCanSwap && waiting.length > 1) || (iCanTakeOver && waiting.isNotEmpty)) && outgoing == null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(CupertinoIcons.arrow_2_squarepath, size: 13, color: Palette.sage),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        iCanTakeOver
                            ? 'The queue is full — tap someone to ask for their slot'
                            : 'Tap someone to ask them to swap slots',
                        style: T.caption.copyWith(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _narrow(RoomState st, BoxConstraints box) {
    final mq = MediaQuery.of(context);
    return Stack(
      children: [
        // Scrolling glass shares one backdrop capture; the floating dock stays
        // outside the group so it still frosts the content scrolling under it.
        BackdropGroup(
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, mq.padding.top + 8, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    children: [
                      _header(st),
                      ReconnectBanner(session: s, onLeave: _leaveLostRoom),
                      HiddenRoomBanner(session: s),
                      _swapRequests(st, leading: true),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: _availabilityCard(st)
                      .animate()
                      .fadeIn(duration: 500.ms, delay: 100.ms)
                      .moveY(begin: 24, end: 0, curve: Curves.easeOutCubic),
                ),
              ),
              // Each guest's time is meeting history: the admin's alone.
              if (s.isHost)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: _chart(st)
                        .animate()
                        .fadeIn(duration: 500.ms, delay: 200.ms)
                        .moveY(begin: 20, end: 0, curve: Curves.easeOutCubic),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 28, 20, 12),
                sliver: SliverToBoxAdapter(child: SectionHeader(title: 'Up next', count: st.waiting.length)),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverToBoxAdapter(child: Column(children: [_inMeeting(st), _queue(st)])),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                sliver: SliverToBoxAdapter(child: _completed(st)),
              ),
              SliverToBoxAdapter(child: SizedBox(height: 120 + mq.padding.bottom)),
            ],
          ),
        ),
        Positioned(left: 0, right: 0, bottom: 0, child: _dock(st)),
      ],
    );
  }

  Widget _wide(RoomState st, BoxConstraints box) {
    final mq = MediaQuery.of(context);
    // No floating glass here (the dock sits inside the "Up next" card), so all of
    // it can share one backdrop capture.
    return BackdropGroup(
      child: Padding(
        padding: EdgeInsets.fromLTRB(28, mq.padding.top + 12, 28, mq.padding.bottom + 20),
        child: Column(
          children: [
            _header(st),
            ReconnectBanner(session: s, onLeave: _leaveLostRoom),
            HiddenRoomBanner(session: s),
            const SizedBox(height: 20),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 11,
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _availabilityCard(st),
                          const SizedBox(height: 14),
                          if (s.isHost) ...[_chart(st), const SizedBox(height: 14)],
                          _completed(st),
                        ],
                      ),
                    ).animate().fadeIn(duration: 500.ms).moveX(begin: -24, end: 0, curve: Curves.easeOutCubic),
                  ),
                  const SizedBox(width: 22),
                  Expanded(
                    flex: 9,
                    child: Glass(
                      radius: 36,
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 14),
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: SectionHeader(title: 'Up next', count: st.waiting.length),
                          ),
                          const SizedBox(height: 14),
                          Expanded(
                            child: SingleChildScrollView(
                              physics: const BouncingScrollPhysics(),
                              clipBehavior: Clip.none,
                              child: Column(children: [_swapRequests(st), _inMeeting(st), _queue(st)]),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _dock(st, inline: true),
                        ],
                      ),
                    ).animate().fadeIn(duration: 500.ms, delay: 120.ms).moveX(begin: 24, end: 0, curve: Curves.easeOutCubic),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------

class _ConnectingView extends StatelessWidget {
  const _ConnectingView({required this.session, required this.onBack, required this.onLeave});
  final RoomSession session;

  /// Back to the home screen, still trying to join.
  final VoidCallback onBack;

  /// Gives up on joining.
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final failed = session.status == LinkStatus.failed;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Ripples(
                size: 230,
                intensity: failed ? 0.4 : 1.2,
                child: Glass(
                  radius: 50,
                  width: 100,
                  height: 100,
                  highlight: !failed,
                  child: Center(child: Icon(CupertinoIcons.person_2_fill, size: 40, color: Palette.mint)),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                failed ? 'Couldn’t reach ${session.displayName}' : 'Joining ${session.displayName}…',
                textAlign: TextAlign.center,
                style: T.title,
              ),
              const SizedBox(height: 8),
              Text(
                failed
                    ? 'Make sure you’re on the same Wi-Fi as the admin and their app is open.'
                    : 'Connecting over your local network',
                textAlign: TextAlign.center,
                style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.65)),
              ),
              const SizedBox(height: 26),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (failed)
                    GlassButton(label: 'Leave', icon: CupertinoIcons.xmark, onTap: onLeave)
                  else
                    GlassButton(label: 'Back', icon: CupertinoIcons.chevron_back, onTap: onBack),
                  if (failed && session is ClientSession) ...[
                    const SizedBox(width: 10),
                    PrimaryButton(
                      label: 'Try again',
                      icon: CupertinoIcons.arrow_clockwise,
                      height: 52,
                      expand: false,
                      onTap: (session as ClientSession).retry,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    ).animate().fadeIn(duration: 500.ms);
  }
}

class _EndedOverlay extends StatelessWidget {
  const _EndedOverlay({required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Positioned.fill(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: ColoredBox(
            color: Palette.scrim(0.55),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  // The overlay already blurs the room; the card only tints it.
                  child: NoGlassBlur(
                    child: Glass(
                      radius: 36,
                      padding: const EdgeInsets.all(26),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('👋', style: TextStyle(fontSize: 46)),
                          const SizedBox(height: 10),
                          Text('This room has ended', style: T.title, textAlign: TextAlign.center),
                          const SizedBox(height: 6),
                          Text('The admin closed the room.',
                              style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7))),
                          const SizedBox(height: 22),
                          PrimaryButton(label: 'Back to lobby', icon: CupertinoIcons.house_fill, onTap: onBack),
                        ],
                      ),
                    ).animate().scaleXY(begin: 0.85, end: 1, curve: Curves.easeOutBack, duration: 600.ms).fadeIn(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ).animate().fadeIn(duration: 400.ms);
}
