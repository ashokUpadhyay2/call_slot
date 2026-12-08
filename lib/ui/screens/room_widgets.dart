import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart' show rootOverlay;
import '../../app_controller.dart';
import '../../core/background_hosting.dart';
import '../../core/format.dart';
import '../../core/push.dart';
import '../../core/room_watch.dart';
import '../../models/member.dart';
import '../../models/room_state.dart';
import '../../net/ble/ble_central.dart';
import '../../net/ble/ble_host.dart';
import '../../net/client_session.dart';
import '../../net/host_session.dart';
import '../../net/room_link.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/island.dart';
import '../widgets/pressable.dart';
import '../widgets/rolling_text.dart';
import '../widgets/swipe_to_complete.dart';

String meetingLabel(RoomState st) => st.meetingWith.trim().isEmpty ? st.host.firstName : st.meetingWith.trim();

/// "Technical Discussions · with Priya", or just "with Priya" without an agenda.
String agendaLine(String agenda, String withWhom) =>
    [if (agenda.trim().isNotEmpty) agenda.trim(), 'with $withWhom'].join(' · ');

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
    this.onHistory,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onBack;
  final VoidCallback onMenu;
  final VoidCallback onPeople;

  /// Admin only: meeting history is never shown to guests.
  final VoidCallback? onHistory;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final subtitle = Row(
      children: [
        _LinkBadge(session: session),
        const SizedBox(width: 8),
        Flexible(
          child: Text(agendaLine(st.agenda, meetingLabel(st)),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption),
        ),
      ],
    );
    final people = _PeopleCount(count: st.online.length, onTap: onPeople);
    final history = onHistory == null ? null : GlassIconButton(icon: CupertinoIcons.clock, onTap: onHistory);
    // Guests: hear when this admin opens a room again.
    final bell = session.isHost || !roomAlertsSupported ? null : RoomAlertsBell(admin: st.host);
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
              if (history != null) ...[history, const SizedBox(width: 8)],
              if (bell != null) ...[bell, const SizedBox(width: 8)],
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
          if (history != null) ...[history, const SizedBox(width: 8)],
          if (bell != null) ...[bell, const SizedBox(width: 8)],
          GlassIconButton(icon: CupertinoIcons.ellipsis, onTap: onMenu),
        ],
      );
    }
    return header.animate().fadeIn(duration: 450.ms).moveY(begin: -10, end: 0, curve: Curves.easeOutCubic);
  }
}

/// How many people are in the room, beside a person icon, in a pill the
/// height of the header's buttons. Tapping it lists them by name.
class _PeopleCount extends StatelessWidget {
  const _PeopleCount({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '$count ${count == 1 ? 'person' : 'people'} in the room',
        excludeSemantics: true,
        child: Pressable(
          onTap: onTap,
          pressedScale: 0.9,
          child: Glass(
            radius: 22,
            blur: 18,
            elevated: false,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            // Large text still grows the number, but not past the pill.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.5,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.person_fill, size: 18, color: Palette.mint),
                  const SizedBox(width: 6),
                  RollingText('$count', style: T.headline.copyWith(color: Palette.mint, height: 1)),
                ],
              ),
            ),
          ),
        ),
      );
}

class _LinkBadge extends StatelessWidget {
  const _LinkBadge({required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final ble = session.transport == RoomTransport.bluetooth;
    final (label, live) = switch (session.status) {
      LinkStatus.live => (session.isHost ? 'ADMIN' : (ble ? 'LIVE · BLUETOOTH' : 'LIVE'), true),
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
          // A spinner only while it's actually trying.
          if (session.status == LinkStatus.connecting || session.status == LinkStatus.reconnecting) ...[
            CupertinoActivityIndicator(radius: 5, color: Palette.sage),
            const SizedBox(width: 5),
          ] else if (live && ble) ...[
            Icon(CupertinoIcons.bluetooth, size: 11, color: Palette.mint),
            const SizedBox(width: 3),
          ],
          Text(label, style: T.overline.copyWith(fontSize: 10, color: live ? Palette.mint : Palette.sage)),
        ],
      ),
    );
  }
}

class ReconnectBanner extends StatelessWidget {
  const ReconnectBanner({super.key, required this.session, this.onLeave});
  final RoomSession session;

  /// Leaves the room (offered once it looks like the room has ended).
  final VoidCallback? onLeave;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final status = s.status;
    if (s is ClientSession && status == LinkStatus.failed && s.lostRoom) {
      // Gave up reconnecting: the room vanished, most likely ended while we
      // were cut off.
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Glass(
          radius: 18,
          elevated: false,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('This room may have ended', style: T.callout.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                'It’s no longer on this Wi-Fi or nearby over Bluetooth. If it comes back, you’ll rejoin on your own.',
                style: T.caption,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: GlassButton(label: 'Try again', icon: CupertinoIcons.arrow_clockwise, onTap: s.retry)),
                  if (onLeave != null) ...[
                    const SizedBox(width: 10),
                    Expanded(child: GlassButton(label: 'Leave', icon: CupertinoIcons.xmark, onTap: onLeave!)),
                  ],
                ],
              ),
            ],
          ),
        ).animate().fadeIn().moveY(begin: -8, end: 0),
      );
    }
    return AnimatedSize(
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
}

/// Tells the admin nobody can find their room: no Wi-Fi (or hotspot) and no
/// Bluetooth. A room can be opened like that (e.g. before stepping into the
/// office); it shows up for guests once either is turned on.
class HiddenRoomBanner extends StatelessWidget {
  const HiddenRoomBanner({super.key, required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final ble = s is HostSession ? s.bluetooth?.status : null;
    final hidden = s is HostSession &&
        s.status == LinkStatus.live &&
        !s.onLocalNetwork &&
        ble != BleHostStatus.on &&
        ble != BleHostStatus.starting;
    final bluetoothAction = switch (ble) {
      BleHostStatus.off => ('Turn on Bluetooth', BackgroundHosting.turnOnBluetooth),
      BleHostStatus.unauthorized => ('Allow Bluetooth', BleCentral.instance.showSettings),
      _ => null,
    };
    return AnimatedSize(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      child: !hidden
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Glass(
                radius: 18,
                elevated: false,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(CupertinoIcons.eye_slash_fill, size: 16, color: Palette.spent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Nobody can see this room yet',
                            style: T.callout.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      ble == BleHostStatus.unauthorized
                          ? 'Connect to Wi-Fi, or allow Bluetooth for Call Slot, so guests can find it and join. '
                              'It shows up for them as soon as you do.'
                          : 'Turn on Wi-Fi or Bluetooth so guests can find it and join. '
                              'It shows up for them as soon as you do.',
                      style: T.caption,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: GlassButton(
                            label: 'Wi-Fi',
                            icon: CupertinoIcons.wifi,
                            onTap: BackgroundHosting.openWifiSettings,
                          ),
                        ),
                        if (bluetoothAction case (final label, final open)) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: GlassButton(label: label, icon: CupertinoIcons.bluetooth, onTap: open),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ).animate().fadeIn().moveY(begin: -8, end: 0),
            ),
    );
  }
}

// -----------------------------------------------------------------------------
// Room alerts

/// Mutes or unmutes alerts for when [admin] opens a room (they're on for
/// everyone by default), and says what it means (and what could keep the
/// alert from arriving).
Future<void> toggleRoomAlerts(BuildContext context, Member admin) async {
  final app = AppScope.read(context);
  final on = !app.alertsFor(admin.id);
  unawaited(HapticFeedback.selectionClick());
  if (on && !app.roomAlertsOn) await app.setRoomAlertsOn(true);
  await app.setMuted(admin, !on);
  if (!on) {
    Island.show(
      rootOverlay,
      title: 'Muted ${admin.firstName}’s rooms',
      subtitle: 'No alert when they open one. Tap the bell to undo.',
      icon: CupertinoIcons.bell_slash_fill,
    );
    return;
  }
  final blocker = await RoomWatch.blocker();
  // With push, rooms on the same Wi-Fi reach this phone without Bluetooth.
  final wifi = Push.ready;
  Island.show(
    rootOverlay,
    title: 'You’ll hear when ${admin.firstName} opens a room',
    subtitle: switch (blocker) {
      WatchBlocker.bluetoothOff when wifi => 'On your Wi-Fi. Turn on Bluetooth to hear about it nearby too',
      WatchBlocker.bluetoothDenied when wifi => 'On your Wi-Fi. Allow Bluetooth to hear about it nearby too',
      WatchBlocker.bluetoothOff => 'Keep Bluetooth on so the alert can reach you',
      WatchBlocker.bluetoothDenied => 'Allow Bluetooth for Call Slot so the alert can reach you',
      WatchBlocker.notificationsOff => 'Turn on Call Slot’s notifications to see it',
      null when wifi => 'On your Wi-Fi or nearby, even with Call Slot closed',
      null => 'Nearby, over Bluetooth, even with Call Slot closed',
    },
    icon: CupertinoIcons.bell_fill,
    hold: const Duration(milliseconds: 3600),
  );
}

/// Guests' bell in the room header: whether they hear when this room's
/// admin opens a room again (on unless muted).
class RoomAlertsBell extends StatelessWidget {
  const RoomAlertsBell({super.key, required this.admin});
  final Member admin;

  @override
  Widget build(BuildContext context) {
    final on = AppScope.of(context).alertsFor(admin.id);
    return GlassIconButton(
      icon: on ? CupertinoIcons.bell_fill : CupertinoIcons.bell_slash,
      onTap: () => toggleRoomAlerts(context, admin),
    );
  }
}

// -----------------------------------------------------------------------------
// In a meeting

/// Who is in with the admin right now, for guests (the admin has the
/// swipe-to-complete card in the dock instead).
class NowMeetingRow extends StatelessWidget {
  const NowMeetingRow({super.key, required this.st, required this.session, required this.entry, this.tileKey});
  final RoomState st;
  final RoomSession session;
  final QueueEntry entry;

  /// Marks the card, so completing it can fly from here into the list.
  final GlobalKey? tileKey;

  @override
  Widget build(BuildContext context) {
    final isMe = entry.member.id == session.selfId;
    final since = fmtTime(session.toLocal(entry.startedAt!), use24h: _use24h(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Tag('IN A MEETING', filled: true, icon: CupertinoIcons.circle_fill),
            const Spacer(),
            Text('Since $since', style: T.caption),
          ],
        ),
        const SizedBox(height: 10),
        KeyedSubtree(key: tileKey, child: MeetingTile(entry: entry, compact: true, isMe: isMe)),
      ],
    );
  }
}

/// The person in a meeting, as a solid card (what the admin swipes, and what
/// flies into the completed list).
class MeetingTile extends StatelessWidget {
  const MeetingTile({
    super.key,
    required this.entry,
    this.swipeable = false,
    this.completed = false,
    this.compact = false,
    this.isMe = false,
    this.subtitle,
  });
  final QueueEntry entry;
  final bool swipeable;
  final bool completed;

  /// Dock / list height instead of the full card.
  final bool compact;
  final bool isMe;

  /// Replaces the topic and time asked for.
  final String? subtitle;

  static const double height = 92;
  static const double compactHeight = 62;

  @override
  Widget build(BuildContext context) => Container(
        height: compact ? compactHeight : height,
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(compact ? 29 : 30),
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
            Avatar(member: entry.member, size: compact ? 42 : 56, ring: true),
            SizedBox(width: compact ? 12 : 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMe ? 'You' : entry.member.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.headline.copyWith(fontSize: compact ? 17 : 19),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle ??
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
            // "1h 47m" doesn't fit a quarter of a narrow phone at full size.
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: RollingText(value, style: T.number.copyWith(fontSize: 19)),
            ),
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
    final mine = st.entryById(request.toEntryId);
    final from = request.takeover ? null : st.entryById(request.fromEntryId!);
    if (mine == null || (!request.takeover && from == null)) return const SizedBox.shrink();
    final w = st.waiting;
    final my = w.indexWhere((e) => e.id == mine.id) + 1;
    final theirs = from == null ? 0 : w.indexWhere((e) => e.id == from.id) + 1;
    final asker = from?.member ?? Member(id: request.fromMemberId, name: request.fromName);
    // A takeover of part of my slot: I keep the rest, right after them.
    final keeps = request.takeover ? request.keptFrom(mine) : 0;
    return Glass(
      radius: 26,
      highlight: true,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Avatar(member: asker, size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      !request.takeover
                          ? '${asker.firstName} wants to swap'
                          : keeps > 0
                              ? '${asker.firstName} asks for ${fmtMinutes(request.minutes)} of your slot'
                              : '${asker.firstName} wants your slot',
                      style: T.headline,
                    ),
                    Text(
                      !request.takeover
                          ? 'You’d move from #$my to #$theirs'
                          : (keeps > 0
                                  ? 'They’d take #$my · you’d go right after with ${fmtMinutes(keeps)}'
                                  : 'The queue is full. You’d leave it and they’d take #$my') +
                              (request.note.isEmpty ? '' : ' · “${request.note}”'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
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
                  label: !request.takeover
                      ? 'Swap'
                      : keeps > 0
                          ? 'Give ${fmtMinutes(request.minutes)}'
                          : 'Give it up',
                  icon: request.takeover && keeps == 0
                      ? CupertinoIcons.person_badge_minus
                      : CupertinoIcons.arrow_up_arrow_down,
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
              isHost
                  ? 'Guests nearby or on this Wi-Fi can join from their phones.'
                  : 'Join the queue to grab the next slot.',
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
    this.collapsed = false,
    this.onToggle,
    this.onTapEntry,
  });

  /// The admin tapped someone's finished meeting (to call them back in).
  final void Function(QueueEntry entry)? onTapEntry;

  /// Only the header is showing.
  final bool collapsed;
  final VoidCallback? onToggle;

  final RoomState st;
  final RoomSession session;

  /// Sits right where the newest row goes: the target of the completing flight.
  final GlobalKey anchorKey;

  /// A meeting still flying in: its row waits for it, then appears.
  final String? landingId;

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
    final row = SizedBox(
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
          _RatioBar(ratio: e.actual!.inSeconds / max(1, e.planned.inSeconds)),
          const SizedBox(width: 10),
          Text(fmtTime(session.toLocal(e.endedAt!), use24h: _use24h(context)),
              style: T.caption.copyWith(fontSize: 12, fontFeatures: T.tabular)),
        ],
      ),
    );
    final tap = onTapEntry;
    final tappable = tap == null
        ? row
        : Pressable(
            onTap: () => tap(e),
            pressedScale: 0.97,
            // Hit target for the whole row, not just its text.
            child: ColoredBox(color: const Color(0x00000000), child: row),
          );
    if (e.id != landingId) return KeyedSubtree(key: ValueKey(e.id), child: tappable);
    // Appears as the flying card touches down, then glows for a moment.
    return KeyedSubtree(
      key: ValueKey(e.id),
      child: tappable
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
    required this.onComplete,
    required this.onAskForSlot,
    this.activeKeyFor,
    this.inline = false,
  });

  final RoomState st;
  final RoomSession session;
  final VoidCallback onJoin;
  final void Function(QueueEntry mine) onEditMine;
  final VoidCallback onInvite;

  /// The admin swiped the meeting card away; [rect] is where it was.
  final void Function(QueueEntry entry, Rect rect) onComplete;

  /// A guest outside a full queue wants someone's slot.
  final VoidCallback onAskForSlot;

  /// Marks the admin's card for a meeting, so completing it can fly into the
  /// list. A key per meeting (see the switcher in [build]).
  final GlobalKey Function(String entryId)? activeKeyFor;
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
    if (a != null) {
      // The meeting itself: swipe it right when it's done.
      return (
        'admin-active-${a.id}',
        SwipeToComplete(
          label: 'Complete',
          radius: 29,
          onCompleted: (rect) => onComplete(a, rect),
          child: KeyedSubtree(
            // Not one key for every meeting: as the next one starts right
            // after, the switcher still shows this card on its way out.
            key: activeKeyFor?.call(a.id),
            child: TickBuilder(
              // Counts up second by second, in step with the timeline above.
              interval: const Duration(seconds: 1),
              alignTo: session.toLocal(a.startedAt!),
              builder: (context) {
                final took = session.now().difference(a.startedAt!);
                return MeetingTile(
                  entry: a,
                  compact: true,
                  swipeable: true,
                  subtitle: '${fmtElapsed(took.isNegative ? Duration.zero : took)} of ${fmtMinutes(a.minutes)} · swipe when done',
                );
              },
            ),
          ),
        ),
      );
    }
    final next = st.waiting.firstOrNull;
    if (next != null) {
      return (
        'admin-next-${next.id}',
        Row(
          children: [
            Expanded(
              child: PrimaryButton(
                label: 'Start with ${next.member.firstName}',
                icon: CupertinoIcons.play_fill,
                shimmer: false,
                onTap: () => session.send('start', {'id': next.id}),
              ),
            ),
            // No skipping ahead from here: the order is the guests' to
            // change, by swapping slots among themselves.
            const SizedBox(width: 8),
            Semantics(
              label: 'Invite guests',
              child: GlassIconButton(icon: CupertinoIcons.person_badge_plus, size: 58, onTap: onInvite),
            ),
          ],
        ),
      );
    }
    return (
      'admin-empty',
      Row(
        children: [
          Expanded(
            child: TickBuilder(
              interval: const Duration(seconds: 15),
              builder: (context) => _DockStatus(
                icon: st.hasEnded(session.now()) ? CupertinoIcons.moon_fill : CupertinoIcons.calendar,
                title: 'No one in line yet',
                subtitle: 'Available ${windowLabel(context, st, session)}',
              ),
            ),
          ),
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
      final asked = st.swapFrom(session.selfId);
      if (asked != null && asked.takeover) {
        final holder = st.entryById(asked.toEntryId);
        return (
          'asked-${asked.id}',
          Row(
            children: [
              Expanded(
                child: _DockStatus(
                  icon: CupertinoIcons.arrow_2_squarepath,
                  title: 'Asked ${holder?.member.firstName ?? 'them'} for their slot',
                  subtitle: 'Waiting for them to answer',
                ),
              ),
              const SizedBox(width: 8),
              GlassButton(
                label: 'Cancel',
                icon: CupertinoIcons.xmark,
                onTap: () => session.send('swap_cancel', {'id': asked.id}),
              ),
            ],
          ),
        );
      }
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
              return Row(
                children: [
                  Expanded(
                    child: _DockStatus(
                      icon: CupertinoIcons.hourglass_tophalf_fill,
                      title: 'The queue is full',
                      subtitle: st.waiting.isEmpty
                          ? '$with_’s available time is booked up'
                          : 'Someone in line may give you their slot',
                    ),
                  ),
                  if (st.waiting.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    GlassButton(label: 'Ask', icon: CupertinoIcons.arrow_2_squarepath, onTap: onAskForSlot),
                  ],
                ],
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
