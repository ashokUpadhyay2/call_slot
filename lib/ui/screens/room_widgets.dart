import 'dart:math';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/format.dart';
import '../../models/room_state.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/hold_button.dart';
import '../widgets/liquid_orb.dart';
import '../widgets/pressable.dart';
import '../widgets/ripples.dart';
import '../widgets/rolling_text.dart';

String meetingLabel(RoomState st) => st.meetingWith.trim().isEmpty ? st.host.firstName : st.meetingWith.trim();

// -----------------------------------------------------------------------------
// Header

class RoomHeader extends StatelessWidget {
  const RoomHeader({
    super.key,
    required this.st,
    required this.session,
    required this.onBack,
    required this.onMenu,
    required this.onPeople,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onBack;
  final VoidCallback onMenu;
  final VoidCallback onPeople;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final subtitle = Row(
      children: [
        _LinkBadge(session: session),
        const SizedBox(width: 8),
        Flexible(
          child: Text('with ${meetingLabel(st)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption),
        ),
      ],
    );
    final people = Pressable(
      onTap: onPeople,
      child: AvatarStack(members: st.online, size: 30, max: narrow ? 3 : 4),
    );
    final Widget header;
    if (narrow) {
      // iOS large-title layout: controls on top, full room name beneath.
      header = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: onBack),
              const Spacer(),
              people,
              const SizedBox(width: 10),
              GlassIconButton(icon: CupertinoIcons.ellipsis, onTap: onMenu),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _EmojiBubble(st.emoji),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(st.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: T.largeTitle.copyWith(fontSize: 28)),
                    const SizedBox(height: 3),
                    subtitle,
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    } else {
      header = Row(
        children: [
          GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: onBack),
          const SizedBox(width: 12),
          _EmojiBubble(st.emoji),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(st.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.title.copyWith(fontSize: 20)),
                const SizedBox(height: 3),
                subtitle,
              ],
            ),
          ),
          const SizedBox(width: 8),
          people,
          const SizedBox(width: 10),
          GlassIconButton(icon: CupertinoIcons.ellipsis, onTap: onMenu),
        ],
      );
    }
    return header.animate().fadeIn(duration: 450.ms).moveY(begin: -10, end: 0, curve: Curves.easeOutCubic);
  }
}

class _EmojiBubble extends StatelessWidget {
  const _EmojiBubble(this.emoji);
  final String emoji;

  @override
  Widget build(BuildContext context) => Container(
        width: 46,
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const LinearGradient(colors: [Palette.pine, Palette.forest]),
          border: Border.all(color: Palette.mint.withValues(alpha: 0.25)),
        ),
        child: Text(emoji, style: const TextStyle(fontSize: 22, height: 1.1)),
      );
}

class _LinkBadge extends StatelessWidget {
  const _LinkBadge({required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final (label, live) = switch (session.status) {
      LinkStatus.live => (session.isHost ? 'HOSTING' : 'LIVE', true),
      LinkStatus.reconnecting => ('RECONNECTING', false),
      LinkStatus.connecting => ('CONNECTING', false),
      LinkStatus.failed => ('OFFLINE', false),
      LinkStatus.ended => ('ENDED', false),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: Row(
        key: ValueKey(label),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (live)
            const LiveDot(size: 6)
          else
            const CupertinoActivityIndicator(radius: 5, color: Palette.sage),
          const SizedBox(width: 5),
          Text(label, style: T.overline.copyWith(fontSize: 10, color: live ? Palette.mint : Palette.sage)),
        ],
      ),
    );
  }
}

class ReconnectBanner extends StatelessWidget {
  const ReconnectBanner({super.key, required this.status});
  final LinkStatus status;

  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
        child: status == LinkStatus.reconnecting
            ? Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Glass(
                  radius: 18,
                  elevated: false,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      const CupertinoActivityIndicator(color: Palette.mint, radius: 8),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text('Lost the host — reconnecting…', style: T.callout),
                      ),
                    ],
                  ),
                ).animate().fadeIn().moveY(begin: -8, end: 0),
              )
            : const SizedBox(width: double.infinity),
      );
}

// -----------------------------------------------------------------------------
// Now card

class NowCard extends StatelessWidget {
  const NowCard({
    super.key,
    required this.st,
    required this.session,
    required this.orbSize,
    required this.onFinish,
  });

  final RoomState st;
  final RoomSession session;
  final double orbSize;
  final void Function(QueueEntry entry) onFinish;

  @override
  Widget build(BuildContext context) {
    final a = st.active;
    final next = st.upNext;
    final String key;
    final Widget child;
    if (a != null) {
      key = 'active-${a.id}';
      child = _ActiveView(st: st, a: a, session: session, orbSize: orbSize, onFinish: onFinish);
    } else if (next != null) {
      key = 'next-${next.id}';
      child = _UpNextView(st: st, next: next, session: session, orbSize: orbSize);
    } else {
      key = 'free';
      child = _FreeView(st: st, orbSize: orbSize);
    }
    return Glass(
      radius: 38,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 550),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 700),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) => _BlurScaleFade(animation: anim, child: child),
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          child: KeyedSubtree(key: ValueKey(key), child: child),
        ),
      ),
    );
  }
}

class _BlurScaleFade extends AnimatedWidget {
  const _BlurScaleFade({required Animation<double> animation, required this.child}) : super(listenable: animation);
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final v = (listenable as Animation<double>).value;
    final blur = (1 - v) * 12;
    return Opacity(
      opacity: v.clamp(0.0, 1.0),
      child: ImageFiltered(
        enabled: blur > 0.2,
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Transform.scale(scale: 0.9 + 0.1 * v, child: child),
      ),
    );
  }
}

class _ActiveView extends StatelessWidget {
  const _ActiveView({
    required this.st,
    required this.a,
    required this.session,
    required this.orbSize,
    required this.onFinish,
  });

  final RoomState st;
  final QueueEntry a;
  final RoomSession session;
  final double orbSize;
  final void Function(QueueEntry entry) onFinish;

  @override
  Widget build(BuildContext context) {
    final isMe = a.member.id == session.selfId;
    final myPos = st.positionOf(session.selfId);
    return Column(
      children: [
        Row(
          children: [
            const Tag('IN SESSION', filled: true, icon: CupertinoIcons.circle_fill),
            const Spacer(),
            Text('Started ${fmtTime(session.toLocal(a.startedAt!))}', style: T.caption),
          ],
        ),
        const SizedBox(height: 14),
        TickBuilder(builder: (context) {
          final elapsed = session.now().difference(a.startedAt!);
          final planned = a.planned;
          final remaining = planned - elapsed;
          final over = remaining.isNegative;
          return LiquidOrb(
            size: orbSize,
            progress: planned.inMilliseconds == 0 ? 1 : elapsed.inMilliseconds / planned.inMilliseconds,
            overtime: over,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(over ? 'OVER BY' : 'TIME LEFT',
                    style: T.overline.copyWith(color: Palette.mint.withValues(alpha: 0.85), fontSize: 10)),
                const SizedBox(height: 6),
                RollingText(
                  fmtCountdown(remaining),
                  style: T.timer.copyWith(fontSize: max(30, orbSize * 0.19)),
                ),
                const SizedBox(height: 6),
                Text('of ${fmtMinutes(a.minutes)}', style: T.caption.copyWith(color: Palette.mint.withValues(alpha: 0.75))),
              ],
            ),
          );
        }),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Avatar(member: a.member, size: 42, ring: isMe),
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMe ? 'You’re in with ${meetingLabel(st)}' : '${a.member.name} is in',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.headline,
                  ),
                  Text(
                    a.note.isNotEmpty
                        ? '“${a.note}”'
                        : 'Planned to end ~${fmtTime(session.toLocal(a.plannedEnd!))}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (isMe) ...[
          HoldToConfirm(label: 'Hold when you’re done', onConfirmed: () => onFinish(a)),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('Need longer?', style: T.caption),
              const SizedBox(width: 10),
              ChipButton(
                label: '+5 min',
                onTap: () => session.send('extend', {'id': a.id, 'minutes': 5}),
              ),
              const SizedBox(width: 8),
              ChipButton(
                label: '+10 min',
                onTap: () => session.send('extend', {'id': a.id, 'minutes': 10}),
              ),
            ],
          ),
        ] else if (session.isHost)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              GlassButton(label: 'End session', icon: CupertinoIcons.stop_fill, onTap: () => onFinish(a)),
              const SizedBox(width: 10),
              ChipButton(label: '+5 min', onTap: () => session.send('extend', {'id': a.id, 'minutes': 5})),
            ],
          )
        else if (myPos == 1)
          _Hint(icon: CupertinoIcons.sparkles, text: 'You’re next — get ready')
        else if (myPos != null)
          _Hint(icon: CupertinoIcons.person_2, text: 'You’re #$myPos in line'),
      ],
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Palette.mint.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Palette.sage.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: Palette.mint),
            const SizedBox(width: 8),
            Text(text, style: T.callout.copyWith(fontWeight: FontWeight.w600)),
          ],
        ),
      ).animate(onPlay: (c) => c.repeat()).shimmer(delay: 2500.ms, duration: 1500.ms, color: Palette.mint);
}

class _UpNextView extends StatelessWidget {
  const _UpNextView({required this.st, required this.next, required this.session, required this.orbSize});
  final RoomState st;
  final QueueEntry next;
  final RoomSession session;
  final double orbSize;

  @override
  Widget build(BuildContext context) {
    final isMe = next.member.id == session.selfId;
    return Column(
      children: [
        const Tag('ROOM IS FREE', icon: CupertinoIcons.sparkles),
        const SizedBox(height: 4),
        Ripples(
          size: orbSize,
          intensity: isMe ? 1.5 : 1,
          child: Avatar(member: next.member, size: orbSize * 0.36, ring: true)
              .animate(onPlay: (c) => c.repeat(reverse: true))
              .scaleXY(begin: 0.95, end: 1.05, duration: 1400.ms, curve: Curves.easeInOut),
        ),
        Text(
          isMe ? 'It’s your turn!' : '${next.member.firstName} is up',
          textAlign: TextAlign.center,
          style: T.title.copyWith(fontSize: 26),
        ),
        const SizedBox(height: 6),
        Text(
          isMe
              ? '${meetingLabel(st)} is free. Head in and tap start so everyone sees the timer.'
              : 'Waiting for them to head in · ${next.minutes} min planned',
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 20),
        if (isMe)
          PrimaryButton(
            label: 'I’m in — start ${next.minutes} min',
            icon: CupertinoIcons.play_fill,
            onTap: () => session.send('start', {'id': next.id}),
          )
        else if (session.isHost)
          Row(
            children: [
              Expanded(
                child: GlassButton(
                  label: 'Skip for now',
                  icon: CupertinoIcons.forward_fill,
                  expand: true,
                  onTap: st.waiting.length > 1 ? () => session.send('move', {'id': next.id, 'delta': 1}) : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: PrimaryButton(
                  label: 'Start for ${next.member.firstName}',
                  height: 52,
                  shimmer: false,
                  onTap: () => session.send('start', {'id': next.id}),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _FreeView extends StatelessWidget {
  const _FreeView({required this.st, required this.orbSize});
  final RoomState st;
  final double orbSize;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          const Tag('FREE RIGHT NOW', icon: CupertinoIcons.leaf_arrow_circlepath),
          const SizedBox(height: 12),
          LiquidOrb(
            size: orbSize,
            progress: 0,
            idle: true,
            child: Text(st.emoji, style: TextStyle(fontSize: orbSize * 0.22)),
          ),
          const SizedBox(height: 14),
          Text('${meetingLabel(st)} is free', textAlign: TextAlign.center, style: T.title.copyWith(fontSize: 26)),
          const SizedBox(height: 6),
          Text(
            'No one is waiting. Join the queue to go next.',
            textAlign: TextAlign.center,
            style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
          ),
        ],
      );
}

// -----------------------------------------------------------------------------
// Stats

class StatsRow extends StatelessWidget {
  const StatsRow({super.key, required this.st, required this.session});
  final RoomState st;
  final RoomSession session;

  @override
  Widget build(BuildContext context) => TickBuilder(builder: (context) {
        final now = session.now();
        final sched = st.schedule(now);
        final waitMin = (sched.freeAt.difference(now).inSeconds / 60).ceil();
        return Row(
          children: [
            Expanded(
              child: _Stat(icon: CupertinoIcons.person_2_fill, label: 'IN LINE', value: '${st.waiting.length}'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Stat(
                icon: CupertinoIcons.hourglass,
                label: 'TOTAL WAIT',
                value: waitMin <= 0 ? '0m' : fmtMinutes(waitMin),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Stat(
                icon: CupertinoIcons.clock_fill,
                label: 'FREE AT',
                value: fmtTime(session.toLocal(sched.freeAt), use24h: MediaQuery.alwaysUse24HourFormatOf(context)),
              ),
            ),
          ],
        );
      });
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Glass(
        radius: 22,
        blur: 18,
        elevated: false,
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 12, color: Palette.sage),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.overline.copyWith(fontSize: 9.5, letterSpacing: 1.1)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: RollingText(value, style: T.number),
            ),
          ],
        ),
      );
}

// -----------------------------------------------------------------------------
// Queue tile

const double kQueueTileExtent = 78;

class QueueTile extends StatelessWidget {
  const QueueTile({
    super.key,
    required this.entry,
    required this.position,
    required this.eta,
    required this.session,
    required this.roomBusy,
    required this.online,
    this.onTap,
  });

  final QueueEntry entry;
  final int position;
  final DateTime? eta;
  final RoomSession session;
  final bool roomBusy;
  final bool online;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isMe = entry.member.id == session.selfId;
    final canManage = isMe || session.isHost;
    final upNow = position == 1 && !roomBusy;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final etaLine = upNow
        ? 'Up now'
        : eta == null
            ? ''
            : '~${fmtTime(session.toLocal(eta!), use24h: use24h)} · ${fmtFromNow(eta!.difference(session.now()))}';

    return Pressable(
      onTap: canManage ? onTap : null,
      onLongPress: canManage ? onTap : null,
      pressedScale: 0.97,
      haptic: canManage,
      dimWhenDisabled: false,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 450),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isMe
                ? [Palette.mint.withValues(alpha: 0.17), Palette.sage.withValues(alpha: 0.07)]
                : [Palette.mint.withValues(alpha: 0.075), Palette.mint.withValues(alpha: 0.025)],
          ),
          border: Border.all(
            color: isMe ? Palette.sage.withValues(alpha: 0.8) : Palette.mint.withValues(alpha: 0.09),
            width: isMe ? 1.4 : 1,
          ),
          boxShadow: isMe
              ? [BoxShadow(color: Palette.sage.withValues(alpha: 0.22), blurRadius: 22, spreadRadius: -6)]
              : null,
        ),
        child: Row(
          children: [
            _PositionBubble(position: position, highlight: position == 1),
            const SizedBox(width: 10),
            Avatar(member: entry.member, size: 42, online: online),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(isMe ? 'You' : entry.member.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                      ),
                      if (isMe) ...[const SizedBox(width: 6), const Tag('YOU', filled: true)],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.note.isNotEmpty ? entry.note : etaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: Palette.pine.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(fmtMinutes(entry.minutes),
                      style: T.caption.copyWith(color: Palette.mint, fontWeight: FontWeight.w700)),
                ),
                if (entry.note.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    upNow ? 'Up now' : (eta == null ? '' : '~${fmtTime(session.toLocal(eta!), use24h: use24h)}'),
                    style: T.caption.copyWith(fontSize: 11.5, fontFeatures: T.tabular),
                  ),
                ],
              ],
            ),
            if (canManage) ...[
              const SizedBox(width: 2),
              Icon(CupertinoIcons.ellipsis_vertical, size: 16, color: Palette.sage.withValues(alpha: 0.7)),
            ],
          ],
        ),
      ),
    );
  }
}

class _PositionBubble extends StatelessWidget {
  const _PositionBubble({required this.position, required this.highlight});
  final int position;
  final bool highlight;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 450),
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: highlight ? const LinearGradient(colors: [Palette.mint, Palette.sage]) : null,
          color: highlight ? null : Palette.mint.withValues(alpha: 0.07),
          border: Border.all(color: Palette.mint.withValues(alpha: highlight ? 0 : 0.14)),
          boxShadow: highlight ? [BoxShadow(color: Palette.sage.withValues(alpha: 0.5), blurRadius: 12)] : null,
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 350),
          transitionBuilder: (child, a) => ScaleTransition(
            scale: CurvedAnimation(parent: a, curve: Curves.easeOutBack),
            child: FadeTransition(opacity: a, child: child),
          ),
          child: Text(
            '$position',
            key: ValueKey(position),
            style: T.callout.copyWith(
              fontWeight: FontWeight.w800,
              color: highlight ? Palette.ink : Palette.mint,
              fontFeatures: T.tabular,
            ),
          ),
        ),
      );
}

class EmptyQueueHint extends StatelessWidget {
  const EmptyQueueHint({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Palette.mint.withValues(alpha: 0.10)),
          color: Palette.mint.withValues(alpha: 0.03),
        ),
        child: Column(
          children: [
            Icon(CupertinoIcons.tray, color: Palette.sage.withValues(alpha: 0.8), size: 28),
            const SizedBox(height: 8),
            Text('No one in line', style: T.headline),
            const SizedBox(height: 2),
            Text('Join the queue to grab the next slot.', style: T.caption, textAlign: TextAlign.center),
          ],
        ),
      );
}

// -----------------------------------------------------------------------------
// History

class HistoryCard extends StatelessWidget {
  const HistoryCard({super.key, required this.st, required this.session});
  final RoomState st;
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final done = st.history.where((e) => e.status == EntryStatus.done && e.actual != null).toList();
    if (st.history.isEmpty) return const SizedBox.shrink();
    final avg = done.isEmpty
        ? Duration.zero
        : Duration(seconds: done.map((e) => e.actual!.inSeconds).reduce((a, b) => a + b) ~/ done.length);
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    return Glass(
      radius: 30,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Recent', style: T.headline.copyWith(fontSize: 18)),
              const Spacer(),
              if (done.isNotEmpty)
                Text('${done.length} done · avg ${fmtElapsed(avg)}', style: T.caption),
            ],
          ),
          const SizedBox(height: 14),
          for (final e in st.history.take(6))
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Opacity(
                    opacity: e.status == EntryStatus.done ? 1 : 0.5,
                    child: Avatar(member: e.member, size: 32),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.member.id == session.selfId ? 'You' : e.member.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: T.callout),
                        Text(
                          switch (e.status) {
                            EntryStatus.done => 'Took ${fmtElapsed(e.actual!)} · planned ${fmtMinutes(e.minutes)}',
                            EntryStatus.left => 'Left the queue',
                            _ => 'Removed by host',
                          },
                          style: T.caption.copyWith(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (e.status == EntryStatus.done) ...[
                    _RatioBar(ratio: e.actual!.inSeconds / max(1, e.planned.inSeconds)),
                    const SizedBox(width: 10),
                  ],
                  if (e.endedAt != null)
                    Text(fmtTime(session.toLocal(e.endedAt!), use24h: use24h),
                        style: T.caption.copyWith(fontSize: 12, fontFeatures: T.tabular)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Actual vs. planned — fills past the marker when someone ran over.
class _RatioBar extends StatelessWidget {
  const _RatioBar({required this.ratio});
  final double ratio;

  @override
  Widget build(BuildContext context) {
    const w = 54.0;
    final fill = (ratio / 1.5).clamp(0.04, 1.0);
    return SizedBox(
      width: w,
      height: 6,
      child: Stack(
        children: [
          Container(
            decoration: BoxDecoration(
              color: Palette.mint.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          FractionallySizedBox(
            widthFactor: fill,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                gradient: LinearGradient(
                  colors: ratio > 1 ? const [Palette.sage, Palette.mint] : const [Palette.pine, Palette.sage],
                ),
              ),
            ),
          ),
          // Marker at 100% of plan.
          Positioned(
            left: w / 1.5 - 1,
            top: -1,
            bottom: -1,
            child: Container(width: 2, color: Palette.mint.withValues(alpha: 0.5)),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Dock

class RoomDock extends StatelessWidget {
  const RoomDock({
    super.key,
    required this.st,
    required this.session,
    required this.onJoin,
    required this.onEditMine,
    this.inline = false,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onJoin;
  final void Function(QueueEntry mine) onEditMine;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final mine = st.entryOf(session.selfId);
    final String key;
    final Widget content;
    if (mine == null) {
      key = 'join';
      content = PrimaryButton(label: 'Join the queue', icon: CupertinoIcons.add, onTap: onJoin);
    } else if (mine.isActive) {
      key = 'active';
      content = const _DockStatus(
        icon: CupertinoIcons.timer,
        title: 'You’re in session',
        subtitle: 'Hold the button above when you’re done',
      );
    } else {
      key = 'waiting';
      content = TickBuilder(
        interval: const Duration(seconds: 5),
        builder: (context) {
          final pos = st.positionOf(session.selfId) ?? 0;
          final up = pos == 1 && st.active == null;
          final eta = st.schedule(session.now()).etas[mine.id];
          return Row(
            children: [
              Expanded(
                child: _DockStatus(
                  icon: up ? CupertinoIcons.sparkles : CupertinoIcons.person_crop_circle_badge_checkmark,
                  title: up ? 'It’s your turn!' : 'You’re #$pos in line',
                  subtitle: up
                      ? 'Tap start above when you head in'
                      : eta == null
                          ? ''
                          : 'Around ${fmtTime(session.toLocal(eta), use24h: MediaQuery.alwaysUse24HourFormatOf(context))} · ${fmtFromNow(eta.difference(session.now()))}',
                ),
              ),
              const SizedBox(width: 8),
              GlassButton(label: 'Edit', icon: CupertinoIcons.slider_horizontal_3, onTap: () => onEditMine(mine)),
            ],
          );
        },
      );
    }

    final switcher = AnimatedSwitcher(
      duration: const Duration(milliseconds: 500),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(begin: const Offset(0, 0.35), end: Offset.zero).animate(a),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(key), child: content),
    );

    if (inline) return switcher;
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, mq.padding.bottom + 14),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          // The room scrolls underneath, so this one blurs for real.
          child: Glass(radius: 37, blur: 30, floating: true, padding: const EdgeInsets.all(8), child: switcher),
        ),
      ),
    ).animate(delay: 300.ms).moveY(begin: 130, end: 0, duration: 800.ms, curve: Curves.easeOutBack).fadeIn();
  }
}

class _DockStatus extends StatelessWidget {
  const _DockStatus({required this.icon, required this.title, required this.subtitle});
  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 58,
        child: Row(
          children: [
            const SizedBox(width: 8),
            Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(colors: [Palette.sage, Palette.mint]),
              ),
              child: Icon(icon, color: Palette.ink, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                  if (subtitle.isNotEmpty)
                    Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption),
                ],
              ),
            ),
          ],
        ),
      );
}
