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
import '../widgets/liquid_orb.dart';
import '../widgets/pressable.dart';
import '../widgets/ripples.dart';
import '../widgets/rolling_text.dart';
import '../widgets/swipe_to_complete.dart';

String meetingLabel(RoomState st) => st.meetingWith.trim().isEmpty ? st.host.firstName : st.meetingWith.trim();

bool _use24h(BuildContext context) => MediaQuery.alwaysUse24HourFormatOf(context);

/// "3:00 – 5:00 PM" in this device's clock.
String windowLabel(BuildContext context, RoomState st, RoomSession s) =>
    fmtTimeRange(s.toLocal(st.availableFrom), s.toLocal(st.availableUntil), use24h: _use24h(context));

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
    required this.onHistory,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onBack;
  final VoidCallback onMenu;
  final VoidCallback onPeople;
  final VoidCallback onHistory;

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
    final history = GlassIconButton(icon: CupertinoIcons.clock, onTap: onHistory);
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
              history,
              const SizedBox(width: 8),
              GlassIconButton(icon: CupertinoIcons.ellipsis, onTap: onMenu),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const RoomBadge(size: 46),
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
          const RoomBadge(size: 46),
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
          history,
          const SizedBox(width: 8),
          GlassIconButton(icon: CupertinoIcons.ellipsis, onTap: onMenu),
        ],
      );
    }
    return header.animate().fadeIn(duration: 450.ms).moveY(begin: -10, end: 0, curve: Curves.easeOutCubic);
  }
}

class _LinkBadge extends StatelessWidget {
  const _LinkBadge({required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final (label, live) = switch (session.status) {
      LinkStatus.live => (session.isHost ? 'ADMIN' : 'LIVE', true),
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
          if (!live) ...[
            CupertinoActivityIndicator(radius: 5, color: Palette.sage),
            const SizedBox(width: 5),
          ],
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
                      CupertinoActivityIndicator(color: Palette.mint, radius: 8),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text('Lost the admin’s device — reconnecting…', style: T.callout),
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
    required this.activeKey,
    required this.onComplete,
  });

  final RoomState st;
  final RoomSession session;
  final double orbSize;

  /// Marks where the person in the meeting is drawn, so completing them can
  /// fly from there into the completed list.
  final GlobalKey activeKey;

  /// The admin swiped the meeting away; [rect] is where its card was.
  final void Function(QueueEntry entry, Rect rect) onComplete;

  @override
  Widget build(BuildContext context) {
    final a = st.active;
    final next = st.upNext;
    final String key;
    final Widget child;
    if (a != null) {
      key = 'active-${a.id}';
      child = session.isHost
          ? _AdminActiveView(st: st, a: a, session: session, tileKey: activeKey, onComplete: onComplete)
          : _ActiveView(st: st, a: a, session: session, orbSize: orbSize, heroKey: activeKey);
    } else if (next != null) {
      key = 'next-${next.id}';
      child = _UpNextView(st: st, next: next, session: session, orbSize: orbSize);
    } else {
      key = 'available';
      child = _AvailableView(st: st, session: session, orbSize: orbSize);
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

class _InMeetingTag extends StatelessWidget {
  const _InMeetingTag({required this.a, required this.session});
  final QueueEntry a;
  final RoomSession session;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          const Tag('IN A MEETING', filled: true, icon: CupertinoIcons.circle_fill),
          const Spacer(),
          Text('Since ${fmtTime(session.toLocal(a.startedAt!), use24h: _use24h(context))}', style: T.caption),
        ],
      );
}

/// What the admin sees during a meeting: the guest's card, ready to be
/// swiped right into "Completed".
class _AdminActiveView extends StatelessWidget {
  const _AdminActiveView({
    required this.st,
    required this.a,
    required this.session,
    required this.tileKey,
    required this.onComplete,
  });

  final RoomState st;
  final QueueEntry a;
  final RoomSession session;
  final GlobalKey tileKey;
  final void Function(QueueEntry entry, Rect rect) onComplete;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InMeetingTag(a: a, session: session),
          const SizedBox(height: 18),
          SwipeToComplete(
            label: 'Complete',
            radius: 30,
            onCompleted: (rect) => onComplete(a, rect),
            child: KeyedSubtree(key: tileKey, child: MeetingTile(entry: a, swipeable: true)),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('Swipe right when the meeting is done', style: T.caption),
              const SizedBox(width: 6),
              Icon(CupertinoIcons.arrow_right, size: 14, color: Palette.sage)
                  .animate(onPlay: (c) => c.repeat(reverse: true))
                  .moveX(begin: -2, end: 4, duration: 700.ms, curve: Curves.easeInOut),
            ],
          ),
        ],
      );
}

/// The person in a meeting, as a solid card (what the admin swipes, and what
/// flies into the completed list).
class MeetingTile extends StatelessWidget {
  const MeetingTile({super.key, required this.entry, this.swipeable = false, this.completed = false});
  final QueueEntry entry;
  final bool swipeable;
  final bool completed;

  @override
  Widget build(BuildContext context) => Container(
        height: 92,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(30),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Palette.pine, Palette.forest],
          ),
          border: Border.all(color: Palette.mint.withValues(alpha: completed ? 0.7 : 0.22), width: completed ? 1.4 : 1),
          boxShadow: [
            BoxShadow(color: Palette.shadow(0.55), blurRadius: 18, offset: const Offset(0, 8)),
            if (completed) BoxShadow(color: Palette.sage.withValues(alpha: 0.5), blurRadius: 24),
          ],
        ),
        child: Row(
          children: [
            Avatar(member: entry.member, size: 56, ring: true),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.member.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline.copyWith(fontSize: 19)),
                  const SizedBox(height: 3),
                  Text(
                    [if (entry.note.isNotEmpty) '“${entry.note}”', '${entry.minutes} min requested'].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
            if (completed)
              Icon(CupertinoIcons.checkmark_seal_fill, color: Palette.mint, size: 26)
            else if (swipeable)
              const _Chevrons(),
          ],
        ),
      );
}

class _Chevrons extends StatelessWidget {
  const _Chevrons();

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Icon(CupertinoIcons.chevron_right, size: 16, color: Palette.mint)
                .animate(onPlay: (c) => c.repeat(), delay: (i * 160).ms)
                .fade(begin: 0.15, end: 0.9, duration: 600.ms)
                .then()
                .fade(begin: 0.9, end: 0.15, duration: 600.ms),
        ],
      );
}

/// What guests see during a meeting. No timer: just who's in.
class _ActiveView extends StatelessWidget {
  const _ActiveView({
    required this.st,
    required this.a,
    required this.session,
    required this.orbSize,
    required this.heroKey,
  });

  final RoomState st;
  final QueueEntry a;
  final RoomSession session;
  final double orbSize;
  final GlobalKey heroKey;

  @override
  Widget build(BuildContext context) {
    final isMe = a.member.id == session.selfId;
    final myPos = st.positionOf(session.selfId);
    return Column(
      children: [
        _InMeetingTag(a: a, session: session),
        const SizedBox(height: 4),
        Ripples(
          size: orbSize,
          intensity: isMe ? 1.5 : 1,
          child: KeyedSubtree(
            key: heroKey,
            child: Avatar(member: a.member, size: orbSize * 0.36, ring: true)
                .animate(onPlay: (c) => c.repeat(reverse: true))
                .scaleXY(begin: 0.96, end: 1.04, duration: 1600.ms, curve: Curves.easeInOut),
          ),
        ),
        Text(
          isMe ? 'You’re meeting ${meetingLabel(st)}' : '${a.member.name} is in',
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: T.title.copyWith(fontSize: 24),
        ),
        const SizedBox(height: 6),
        Text(
          [if (a.note.isNotEmpty) '“${a.note}”', '${a.minutes} min requested'].join(' · '),
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 16),
        if (isMe)
          _Hint(icon: CupertinoIcons.checkmark_shield, text: '${meetingLabel(st)} will mark it complete')
        else if (myPos == 1)
          const _Hint(icon: CupertinoIcons.sparkles, text: 'You’re next — get ready')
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
            Flexible(child: Text(text, style: T.callout.copyWith(fontWeight: FontWeight.w600))),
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
    final early = !st.hasStarted(session.now());
    final with_ = meetingLabel(st);
    return Column(
      children: [
        Tag(
          early ? 'AVAILABLE FROM ${fmtTime(session.toLocal(st.availableFrom), use24h: _use24h(context))}' : 'AVAILABLE NOW',
          icon: CupertinoIcons.sparkles,
        ),
        const SizedBox(height: 4),
        Ripples(
          size: orbSize,
          intensity: isMe ? 1.5 : 1,
          child: Avatar(member: next.member, size: orbSize * 0.36, ring: true)
              .animate(onPlay: (c) => c.repeat(reverse: true))
              .scaleXY(begin: 0.95, end: 1.05, duration: 1400.ms, curve: Curves.easeInOut),
        ),
        Text(
          isMe ? 'You’re next!' : (session.isHost ? 'Up next: ${next.member.firstName}' : '${next.member.firstName} is next'),
          textAlign: TextAlign.center,
          style: T.title.copyWith(fontSize: 26),
        ),
        const SizedBox(height: 6),
        Text(
          isMe
              ? '$with_ will call you in shortly. You’ll get a heads-up the moment it starts.'
              : session.isHost
                  ? [if (next.note.isNotEmpty) '“${next.note}”', '${next.minutes} min requested'].join(' · ')
                  : '${next.minutes} min requested · $with_ will call them in',
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 20),
        if (session.isHost)
          Row(
            children: [
              if (st.waiting.length > 1) ...[
                GlassButton(
                  label: 'Skip',
                  icon: CupertinoIcons.forward_fill,
                  onTap: () => session.send('move', {'id': next.id, 'delta': 1}),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: PrimaryButton(
                  label: 'Start meeting',
                  icon: CupertinoIcons.play_fill,
                  height: 52,
                  shimmer: false,
                  onTap: () => session.send('start', {'id': next.id}),
                ),
              ),
            ],
          )
        else if (isMe && st.waiting.length > 1)
          GlassButton(
            label: 'Let the next person go first',
            icon: CupertinoIcons.arrow_down_circle,
            onTap: () => session.send('move', {'id': next.id, 'delta': 1}),
          ),
      ],
    );
  }
}

class _AvailableView extends StatelessWidget {
  const _AvailableView({required this.st, required this.session, required this.orbSize});
  final RoomState st;
  final RoomSession session;
  final double orbSize;

  @override
  Widget build(BuildContext context) {
    final now = session.now();
    final with_ = meetingLabel(st);
    final ended = st.hasEnded(now);
    final early = !st.hasStarted(now);
    final range = windowLabel(context, st, session);
    final (tag, title, body) = ended
        ? ('AVAILABILITY ENDED', '$with_ is done for now', 'The available time ($range) is over.')
        : early
            ? ('UPCOMING', '$with_ is available from ${fmtTime(session.toLocal(st.availableFrom), use24h: _use24h(context))}',
                session.isHost ? 'Guests can already line up for $range.' : 'Line up now to grab a slot in $range.')
            : (
                'AVAILABLE NOW',
                session.isHost ? 'You’re available for meetings' : '$with_ is available for meetings',
                session.isHost ? 'No one is waiting yet. Guests join from their phones.' : 'No one is waiting. Join the queue to go next.',
              );
    return Column(
      children: [
        Tag(tag, icon: ended ? CupertinoIcons.moon_fill : CupertinoIcons.leaf_arrow_circlepath),
        const SizedBox(height: 12),
        LiquidOrb(
          size: orbSize,
          progress: 0,
          idle: true,
          child: Icon(CupertinoIcons.person_2_fill, size: orbSize * 0.2, color: Palette.mint),
        ),
        const SizedBox(height: 14),
        Text(title, textAlign: TextAlign.center, style: T.title.copyWith(fontSize: 24)),
        const SizedBox(height: 6),
        Text(body, textAlign: TextAlign.center, style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7))),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Availability

/// The admin's available time and how much of it is spoken for.
class AvailabilityCard extends StatelessWidget {
  const AvailabilityCard({super.key, required this.st, required this.session, this.onEdit});
  final RoomState st;
  final RoomSession session;

  /// Admin only: change the window.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) => TickBuilder(
        interval: const Duration(seconds: 15),
        builder: (context) {
          final now = session.now();
          final sched = st.schedule(now);
          final left = st.minutesLeft(now);
          final total = st.availableMinutes * 60.0;
          final elapsed = now.difference(st.availableFrom).inSeconds.clamp(0, total).toDouble();
          final bookedTo = sched.freeAt.difference(st.availableFrom).inSeconds.clamp(elapsed, total).toDouble();
          final queuedFrom = now.isAfter(st.availableFrom) ? now : st.availableFrom;
          final queued = max(0, (sched.freeAt.difference(queuedFrom).inSeconds / 60).round());
          final spent = (elapsed / 60).round();
          final ended = st.hasEnded(now);
          final (tag, filled) = ended
              ? ('ENDED', false)
              : left < 1
                  ? ('FULL', true)
                  : !st.hasStarted(now)
                      ? ('UPCOMING', false)
                      : ('OPEN', true);
          return Pressable(
            onTap: onEdit,
            pressedScale: 0.98,
            haptic: onEdit != null,
            dimWhenDisabled: false,
            child: Glass(
              radius: 28,
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(CupertinoIcons.calendar_badge_plus, size: 14, color: Palette.sage),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('AVAILABLE FOR MEETINGS', maxLines: 1, overflow: TextOverflow.ellipsis, style: T.overline),
                      ),
                      Tag(tag, filled: filled),
                      if (onEdit != null) ...[
                        const SizedBox(width: 6),
                        Icon(CupertinoIcons.pencil, size: 15, color: Palette.sage.withValues(alpha: 0.8)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(windowLabel(context, st, session), style: T.title.copyWith(fontSize: 22)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(fmtMinutes(st.availableMinutes), style: T.caption),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _WindowBar(elapsed: elapsed / total, bookedTo: bookedTo / total),
                  const SizedBox(height: 12),
                  // The coloured dots double as the bar's legend.
                  Row(
                    children: [
                      Expanded(child: _MiniStat(label: 'SPENT', value: fmtMinutes(spent), dot: Palette.spent)),
                      Expanded(child: _MiniStat(label: 'BOOKED', value: fmtMinutes(queued), dot: Palette.sage)),
                      Expanded(
                        child: _MiniStat(
                          label: 'REMAINING',
                          value: fmtMinutes(left),
                          dot: Palette.mint.withValues(alpha: 0.22),
                        ),
                      ),
                      Expanded(child: _MiniStat(label: 'IN LINE', value: '${st.waiting.length}')),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
}

/// The window as a bar: time already spent, time booked by the queue, and
/// the time remaining that nobody has asked for yet.
class _WindowBar extends StatelessWidget {
  const _WindowBar({required this.elapsed, required this.bookedTo});
  final double elapsed;
  final double bookedTo;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 10,
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          return Stack(
            children: [
              Container(
                decoration: BoxDecoration(
                  color: Palette.mint.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
                ),
              ),
              TweenAnimationBuilder<double>(
                tween: Tween(end: bookedTo),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeOutCubic,
                builder: (context, v, _) => Container(
                  width: w * v,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(5),
                    gradient: LinearGradient(colors: [Palette.sage, Palette.mint]),
                    boxShadow: [BoxShadow(color: Palette.sage.withValues(alpha: 0.5), blurRadius: 8)],
                  ),
                ),
              ),
              // Warm, so it doesn't sink into the green page behind it.
              Container(
                width: w * elapsed,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5),
                  gradient: LinearGradient(
                    colors: [Palette.spent.withValues(alpha: 0.85), Palette.spent],
                  ),
                  boxShadow: [BoxShadow(color: Palette.spent.withValues(alpha: 0.35), blurRadius: 6)],
                ),
              ),
            ],
          );
        }),
      );
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value, this.dot});
  final String label;
  final String value;

  /// The colour this stat has in the bar above.
  final Color? dot;

  // The right gap keeps neighbouring labels ("REMAINING", "IN LINE") apart.
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (dot != null) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(label, style: T.overline.copyWith(fontSize: 9.5, letterSpacing: 1.1)),
                ],
              ),
            ),
            const SizedBox(height: 4),
            RollingText(value, style: T.number.copyWith(fontSize: 19)),
          ],
        ),
      );
}

// -----------------------------------------------------------------------------
// Swap requests

/// Someone asked to trade places with me.
class SwapRequestCard extends StatelessWidget {
  const SwapRequestCard({super.key, required this.st, required this.session, required this.request});
  final RoomState st;
  final RoomSession session;
  final SwapRequest request;

  @override
  Widget build(BuildContext context) {
    final from = st.entryById(request.fromEntryId);
    final mine = st.entryById(request.toEntryId);
    if (from == null || mine == null) return const SizedBox.shrink();
    final w = st.waiting;
    final theirs = w.indexWhere((e) => e.id == from.id) + 1;
    final my = w.indexWhere((e) => e.id == mine.id) + 1;
    return Glass(
      radius: 26,
      highlight: true,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Avatar(member: from.member, size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${from.member.firstName} wants to swap', style: T.headline),
                    Text(
                      'You’d move from #$my to #$theirs',
                      style: T.caption,
                    ),
                  ],
                ),
              ),
              Icon(CupertinoIcons.arrow_2_squarepath, color: Palette.mint, size: 22)
                  .animate(onPlay: (c) => c.repeat())
                  .rotate(begin: 0, end: 0.5, duration: 900.ms, curve: Curves.easeInOutBack)
                  .then(delay: 1500.ms),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: GlassButton(
                  label: 'Decline',
                  expand: true,
                  height: 46,
                  onTap: () => session.send('swap_respond', {'id': request.id, 'accept': false}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: PrimaryButton(
                  label: 'Swap',
                  icon: CupertinoIcons.arrow_up_arrow_down,
                  height: 46,
                  shimmer: false,
                  onTap: () => session.send('swap_respond', {'id': request.id, 'accept': true}),
                ),
              ),
            ],
          ),
        ],
      ),
    ).animate().fadeIn(duration: 350.ms).moveY(begin: -10, end: 0, curve: Curves.easeOutCubic);
  }
}

// -----------------------------------------------------------------------------
// Queue tile

const double kQueueTileExtent = 78;

enum SwapMark { none, iAsked, theyAsked }

class QueueTile extends StatelessWidget {
  const QueueTile({
    super.key,
    required this.entry,
    required this.position,
    required this.eta,
    required this.session,
    required this.roomBusy,
    required this.online,
    this.canSwap = false,
    this.swap = SwapMark.none,
    this.onTap,
  });

  final QueueEntry entry;
  final int position;
  final DateTime? eta;
  final RoomSession session;
  final bool roomBusy;
  final bool online;

  /// I'm a guest in line too, so I can ask this person to swap.
  final bool canSwap;
  final SwapMark swap;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isMe = entry.member.id == session.selfId;
    final interactive = isMe || session.isHost || canSwap;
    final upNow = position == 1 && !roomBusy;
    final etaText = eta == null ? '' : '~${fmtTime(session.toLocal(eta!), use24h: _use24h(context))}';
    final subtitle = switch (swap) {
      SwapMark.iAsked => 'Swap requested — waiting for them',
      SwapMark.theyAsked => 'Wants to swap with you',
      SwapMark.none => entry.note.isNotEmpty ? entry.note : (upNow ? 'Up next' : etaText),
    };

    return Pressable(
      onTap: interactive ? onTap : null,
      onLongPress: interactive ? onTap : null,
      pressedScale: 0.97,
      haptic: interactive,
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
            color: isMe || swap != SwapMark.none
                ? Palette.sage.withValues(alpha: 0.8)
                : Palette.mint.withValues(alpha: 0.09),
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
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption),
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
                if (swap != SwapMark.none || entry.note.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    upNow ? 'Up next' : etaText,
                    style: T.caption.copyWith(fontSize: 11.5, fontFeatures: T.tabular),
                  ),
                ],
              ],
            ),
            if (interactive) ...[
              const SizedBox(width: 4),
              Icon(
                canSwap && !isMe && !session.isHost ? CupertinoIcons.arrow_2_squarepath : CupertinoIcons.ellipsis_vertical,
                size: 16,
                color: Palette.sage.withValues(alpha: swap == SwapMark.none ? 0.7 : 1),
              ),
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
          gradient: highlight ? LinearGradient(colors: [Palette.mint, Palette.sage]) : null,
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
  const EmptyQueueHint({super.key, required this.isHost});
  final bool isHost;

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
            Text(
              isHost ? 'Guests on this Wi-Fi can join from their phones.' : 'Join the queue to grab the next slot.',
              style: T.caption,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
}

// -----------------------------------------------------------------------------
// Completed

/// Meetings finished in this room, newest first. The newest one can arrive
/// with a flourish (it's where a swiped-away meeting lands). Tapping the
/// header folds the list away, leaving the count and average.
class CompletedCard extends StatelessWidget {
  const CompletedCard({
    super.key,
    required this.st,
    required this.session,
    required this.anchorKey,
    this.landingId,
    this.onTapEntry,
    this.collapsed = false,
    this.onToggle,
  });

  /// Only the header is showing.
  final bool collapsed;
  final VoidCallback? onToggle;

  final RoomState st;
  final RoomSession session;

  /// Sits right where the newest row goes: the target of the completing flight.
  final GlobalKey anchorKey;

  /// A meeting still flying in: its row waits for it, then appears.
  final String? landingId;

  /// Admin only: plan the next meeting for this person.
  final void Function(QueueEntry entry)? onTapEntry;

  static const double rowHeight = 64;

  @override
  Widget build(BuildContext context) {
    final done = st.completed.where((e) => e.actual != null).toList();
    final avg = done.isEmpty
        ? Duration.zero
        : Duration(seconds: done.map((e) => e.actual!.inSeconds).reduce((a, b) => a + b) ~/ done.length);
    return Glass(
      radius: 30,
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            onTap: onToggle,
            pressedScale: 0.98,
            child: Container(
              // Hit target for the whole header, not just its text.
              color: const Color(0x00000000),
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  Text('Completed', style: T.headline.copyWith(fontSize: 18)),
                  const SizedBox(width: 8),
                  if (done.isNotEmpty)
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 400),
                      transitionBuilder: (child, a) => ScaleTransition(
                        scale: CurvedAnimation(parent: a, curve: Curves.elasticOut),
                        child: child,
                      ),
                      child: Container(
                        key: ValueKey(done.length),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Palette.mint.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text('${done.length}',
                            style: T.caption.copyWith(color: Palette.mint, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  const Spacer(),
                  if (done.isNotEmpty) Text('avg ${fmtElapsed(avg)}', style: T.caption),
                  if (onToggle != null) ...[
                    const SizedBox(width: 10),
                    AnimatedRotation(
                      turns: collapsed ? 0 : 0.25,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                      child: Icon(CupertinoIcons.chevron_right, size: 16, color: Palette.sage),
                    ),
                  ],
                ],
              ),
            ),
          ),
          SizedBox(key: anchorKey, height: 0, width: double.infinity),
          AnimatedSize(
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: collapsed
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (done.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              session.isHost
                                  ? 'Swipe a meeting right to complete it — it’ll land here.'
                                  : 'Finished meetings show up here.',
                              style: T.caption,
                            ),
                          ),
                        for (final e in done.take(8)) _row(context, e),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, QueueEntry e) {
    final isMe = e.member.id == session.selfId;
    final row = Pressable(
      onTap: onTapEntry == null ? null : () => onTapEntry!(e),
      pressedScale: 0.97,
      haptic: onTapEntry != null,
      dimWhenDisabled: false,
      child: SizedBox(
        height: rowHeight,
        child: Row(
          children: [
            Avatar(member: e.member, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(isMe ? 'You' : e.member.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.callout),
                  const SizedBox(height: 2),
                  if (e.next.isNotEmpty)
                    Row(
                      children: [
                        Icon(CupertinoIcons.calendar, size: 12, color: Palette.mint),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text('Next: ${e.next}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: T.caption.copyWith(fontSize: 12, color: Palette.mint)),
                        ),
                      ],
                    )
                  else
                    Text(
                      'Took ${fmtElapsed(e.actual!)} · asked ${fmtMinutes(e.minutes)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(fontSize: 12),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (onTapEntry != null && e.next.isEmpty)
              const Tag('PLAN NEXT', icon: CupertinoIcons.calendar_badge_plus)
            else ...[
              // The planned next meeting needs the room more than the bar does.
              if (e.next.isEmpty) ...[
                _RatioBar(ratio: e.actual!.inSeconds / max(1, e.planned.inSeconds)),
                const SizedBox(width: 10),
              ],
              Text(fmtTime(session.toLocal(e.endedAt!), use24h: _use24h(context)),
                  style: T.caption.copyWith(fontSize: 12, fontFeatures: T.tabular)),
            ],
          ],
        ),
      ),
    );
    if (e.id != landingId) return KeyedSubtree(key: ValueKey(e.id), child: row);
    // Appears as the flying card touches down, then glows for a moment.
    return KeyedSubtree(
      key: ValueKey(e.id),
      child: row
          .animate()
          .fadeIn(delay: 720.ms, duration: 260.ms)
          .scaleXY(begin: 0.92, end: 1, delay: 720.ms, duration: 420.ms, curve: Curves.easeOutBack)
          .then(delay: 120.ms)
          .shimmer(duration: 900.ms, color: Palette.mint),
    );
  }
}

/// Small card that flies from the meeting into "Completed".
class CompletedGhost extends StatelessWidget {
  const CompletedGhost({super.key, required this.entry});
  final QueueEntry entry;

  @override
  Widget build(BuildContext context) => FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: 340,
          height: 92,
          child: MeetingTile(entry: entry, completed: true),
        ),
      );
}

/// Actual vs. asked-for time: fills past the marker when someone ran over.
class _RatioBar extends StatelessWidget {
  const _RatioBar({required this.ratio});
  final double ratio;

  @override
  Widget build(BuildContext context) {
    const w = 48.0;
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
                  colors: [Palette.spent.withValues(alpha: ratio > 1 ? 0.8 : 0.55), Palette.spent],
                ),
              ),
            ),
          ),
          // Marker at 100% of what was asked for.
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
    required this.onInvite,
    this.inline = false,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onJoin;
  final void Function(QueueEntry mine) onEditMine;
  final VoidCallback onInvite;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final (key, content) = session.isHost ? _admin(context) : _guest(context);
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

  (String, Widget) _admin(BuildContext context) {
    final a = st.active;
    final Widget status;
    final String key;
    if (a != null) {
      key = 'admin-active';
      status = _DockStatus(
        icon: CupertinoIcons.hand_draw_fill,
        title: 'Meeting with ${a.member.firstName}',
        subtitle: 'Swipe their card right when done',
      );
    } else if (st.waiting.isNotEmpty) {
      key = 'admin-waiting';
      status = TickBuilder(
        interval: const Duration(seconds: 15),
        builder: (context) {
          final left = st.minutesLeft(session.now());
          final until = fmtTime(session.toLocal(st.availableUntil), use24h: _use24h(context));
          return _DockStatus(
            icon: CupertinoIcons.person_2_fill,
            title: '${st.waiting.length} in line',
            subtitle: left < 1 ? 'Queue is full · until $until' : '${fmtMinutes(left)} remaining · until $until',
          );
        },
      );
    } else {
      key = 'admin-empty';
      status = _DockStatus(
        icon: CupertinoIcons.calendar,
        title: 'No one in line yet',
        subtitle: 'Available ${windowLabel(context, st, session)}',
      );
    }
    return (
      key,
      Row(
        children: [
          Expanded(child: status),
          const SizedBox(width: 8),
          GlassButton(label: 'Invite', icon: CupertinoIcons.person_badge_plus, onTap: onInvite),
        ],
      ),
    );
  }

  (String, Widget) _guest(BuildContext context) {
    final mine = st.entryOf(session.selfId);
    final with_ = meetingLabel(st);
    if (mine == null) {
      return (
        'join',
        TickBuilder(
          interval: const Duration(seconds: 15),
          builder: (context) {
            final now = session.now();
            if (st.hasEnded(now)) {
              return _DockStatus(
                icon: CupertinoIcons.moon_fill,
                title: 'Availability has ended',
                subtitle: '$with_ isn’t taking more meetings for now',
              );
            }
            final left = st.minutesLeft(now);
            if (left < 1) {
              return _DockStatus(
                icon: CupertinoIcons.hourglass_tophalf_fill,
                title: 'The queue is full',
                subtitle: '$with_’s available time is booked up',
              );
            }
            return PrimaryButton(
              label: 'Join queue · ${fmtMinutes(left)} remaining',
              icon: CupertinoIcons.add,
              onTap: onJoin,
            );
          },
        ),
      );
    }
    if (mine.isActive) {
      return (
        'active',
        _DockStatus(
          icon: CupertinoIcons.person_crop_circle_fill_badge_checkmark,
          title: 'You’re in your meeting',
          subtitle: '$with_ will mark it complete',
        ),
      );
    }
    return (
      'waiting',
      TickBuilder(
        interval: const Duration(seconds: 15),
        builder: (context) {
          final pos = st.positionOf(session.selfId) ?? 0;
          final up = pos == 1 && st.active == null;
          final eta = st.schedule(session.now()).etas[mine.id];
          return Row(
            children: [
              Expanded(
                child: _DockStatus(
                  icon: up ? CupertinoIcons.sparkles : CupertinoIcons.person_crop_circle_badge_checkmark,
                  title: up ? 'You’re next!' : 'You’re #$pos in line',
                  subtitle: up
                      ? '$with_ will call you in'
                      : eta == null
                          ? ''
                          : 'Around ${fmtTime(session.toLocal(eta), use24h: _use24h(context))}',
                ),
              ),
              const SizedBox(width: 8),
              GlassButton(label: 'Edit', icon: CupertinoIcons.slider_horizontal_3, onTap: () => onEditMine(mine)),
            ],
          );
        },
      ),
    );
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
              decoration: BoxDecoration(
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
