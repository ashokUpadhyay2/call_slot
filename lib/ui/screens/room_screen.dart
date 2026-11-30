import 'dart:math';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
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
import '../widgets/glass.dart';
import '../widgets/ripples.dart';
import '../widgets/transitions.dart';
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

  // ---------------------------------------------------------------------------
  // Actions

  Future<void> _join() async {
    if (s.state == null) return;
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
    switch (action) {
      case 'edit':
        await _edit(e);
      case 'later' || 'down':
        s.send('move', {'id': e.id, 'delta': 1});
      case 'up':
        s.send('move', {'id': e.id, 'delta': -1});
      case 'start':
        s.send('start', {'id': e.id});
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

  Future<void> _finish(QueueEntry e) async {
    if (e.member.id != s.selfId) {
      final ok = await confirmGlass(
        context,
        title: 'End ${e.member.firstName}’s session?',
        message: 'The next person in line will be called in.',
        confirmLabel: 'End session',
        icon: CupertinoIcons.stop_circle,
      );
      if (!ok) return;
    }
    s.send('finish', {'id': e.id});
    if (mounted) setState(() => _celebrate++);
  }

  void _people() => showGlassSheet(context, builder: (_) => PeopleSheet(session: s));

  Future<void> _menu() async {
    final action = await showGlassSheet<String>(context, builder: (_) => RoomMenuSheet(session: s));
    if (!mounted || action == null) return;
    final app = AppScope.read(context);
    switch (action) {
      case 'invite':
        if (s case final HostSession host) showGlassSheet(context, builder: (_) => InviteSheet(session: host));
      case 'people':
        _people();
      case 'clear':
        s.send('clear_history');
      case 'end':
        final ok = await confirmGlass(
          context,
          title: 'End this room?',
          message: 'Everyone will be disconnected and the queue will be cleared.',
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
              : 'You’ll also give up your spot in line.',
          confirmLabel: 'Leave',
        );
        if (!ok || !mounted) return;
        if (mine != null) s.send('leave', {'id': mine.id});
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await app.leaveSession();
        if (mounted) Navigator.of(context).pop();
    }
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
              ? _ConnectingView(session: s, onBack: () => Navigator.of(context).pop())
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
      );

  Widget _queue(RoomState st) {
    final online = {for (final m in st.online) m.id};
    return TickBuilder(
      interval: const Duration(seconds: 10),
      builder: (context) {
        final sched = st.schedule(s.now());
        final waiting = st.waiting;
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
                onTap: () => _entryActions(e),
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 450),
              child: waiting.isEmpty ? const EmptyQueueHint() : const SizedBox(width: double.infinity),
            ),
          ],
        );
      },
    );
  }

  Widget _narrow(RoomState st, BoxConstraints box) {
    final mq = MediaQuery.of(context);
    final orbSize = min(box.maxWidth - 130, 250.0);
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
                  child: Column(children: [_header(st), ReconnectBanner(status: s.status)]),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: NowCard(st: st, session: s, orbSize: orbSize, onFinish: _finish)
                      .animate()
                      .fadeIn(duration: 500.ms, delay: 100.ms)
                      .moveY(begin: 24, end: 0, curve: Curves.easeOutCubic),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: StatsRow(st: st, session: s)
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
                sliver: SliverToBoxAdapter(child: _queue(st)),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                sliver: SliverToBoxAdapter(child: HistoryCard(st: st, session: s)),
              ),
              SliverToBoxAdapter(child: SizedBox(height: 120 + mq.padding.bottom)),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: RoomDock(st: st, session: s, onJoin: _join, onEditMine: _edit),
        ),
      ],
    );
  }

  Widget _wide(RoomState st, BoxConstraints box) {
    final mq = MediaQuery.of(context);
    final leftColumn = (box.maxWidth - 56 - 22) * 11 / 20;
    final orbSize = min(leftColumn * 0.62, min(box.maxHeight * 0.36, 360.0));
    // No floating glass here (the dock sits inside the "Up next" card), so all of
    // it can share one backdrop capture.
    return BackdropGroup(
      child: Padding(
        padding: EdgeInsets.fromLTRB(28, mq.padding.top + 12, 28, mq.padding.bottom + 20),
        child: Column(
          children: [
            _header(st),
            ReconnectBanner(status: s.status),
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
                          NowCard(st: st, session: s, orbSize: orbSize, onFinish: _finish),
                          const SizedBox(height: 14),
                          StatsRow(st: st, session: s),
                          const SizedBox(height: 14),
                          HistoryCard(st: st, session: s),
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
                              child: _queue(st),
                            ),
                          ),
                          const SizedBox(height: 12),
                          RoomDock(st: st, session: s, onJoin: _join, onEditMine: _edit, inline: true),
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
  const _ConnectingView({required this.session, required this.onBack});
  final RoomSession session;
  final VoidCallback onBack;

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
                  child: Center(child: Text(session.displayEmoji, style: const TextStyle(fontSize: 44))),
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
                    ? 'Make sure you’re on the same Wi-Fi as the host and their app is open.'
                    : 'Connecting over your local network',
                textAlign: TextAlign.center,
                style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.65)),
              ),
              const SizedBox(height: 26),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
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
            color: Palette.ink.withValues(alpha: 0.55),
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
                          Text('The host closed the room.',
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
