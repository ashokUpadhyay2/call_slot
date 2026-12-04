import 'dart:async';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show BluetoothLowEnergyState;
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart';
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../models/meeting_record.dart';
import '../../models/member.dart';
import '../../models/room_state.dart';
import '../../models/saved_room.dart';
import '../../net/client_session.dart';
import '../../net/discovery.dart';
import '../../net/host_session.dart';
import '../../net/net_utils.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../sheets/sheets.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/island.dart';
import '../widgets/pressable.dart';
import '../widgets/ripples.dart';
import '../widgets/transitions.dart';
import 'history_screen.dart';
import 'onboarding_screen.dart';
import 'room_screen.dart';
import 'room_widgets.dart' show agendaLine;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<String> _ips = const [];
  Timer? _ipTimer;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    final app = AppScope.read(context);
    app.discovery.start();
    // Rooms opening nearby are announced even with the app closed, which
    // needs notifications (asked after the Bluetooth prompt).
    unawaited(app.notifier.requestPermission());
    _loadIps();
    _ipTimer = Timer.periodic(const Duration(seconds: 8), (_) => _loadIps());
  }

  @override
  void dispose() {
    _ipTimer?.cancel();
    super.dispose();
  }

  /// Wi-Fi/Ethernet/hotspot addresses only: mobile data isn't a network
  /// anyone nearby can reach.
  Future<void> _loadIps() async {
    final ips = await lanIPv4Addresses();
    if (mounted && !listEquals(ips, _ips)) setState(() => _ips = ips);
  }

  Offset _centerOf(BuildContext c) {
    final box = c.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      return MediaQuery.sizeOf(context).center(Offset.zero);
    }
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Offset get _dockOrigin {
    final mq = MediaQuery.of(context);
    return Offset(mq.size.width / 2, mq.size.height - mq.padding.bottom - 50);
  }

  void _pushRoom(RoomSession s, Offset origin) => Navigator.of(context).push(
    DropRevealRoute(
      origin: origin,
      builder: (_) => RoomScreen(session: s),
    ),
  );

  Future<void> _openDiscovered(
    BuildContext cardContext,
    DiscoveredRoom room,
  ) async {
    final app = AppScope.read(context);
    final origin = _centerOf(cardContext);
    final current = app.session;
    if (current != null &&
        current.roomId == room.id &&
        current.status != LinkStatus.ended) {
      // Still cut off? This card knows where the host is now.
      if (current is ClientSession) {
        current.updateCandidates(room.wsCandidates, bluetooth: room.nearby ? room.bluetooth : null);
      }
      _pushRoom(current, origin);
      return;
    }
    if (current is HostSession) {
      final ok = await confirmGlass(
        context,
        title: 'End your room?',
        message:
            'You’re hosting “${current.state.name}”. Joining another room closes it for everyone.',
        confirmLabel: 'End & join',
      );
      if (!ok || !mounted) return;
    }
    final s = app.joinRoom(
      candidates: room.wsCandidates,
      name: room.name,
      emoji: room.emoji,
      roomId: room.id,
      bluetooth: room.nearby ? room.bluetooth : null,
    );
    _pushRoom(s, origin);
  }

  Future<void> _create([SavedRoom? again]) async {
    final app = AppScope.read(context);
    if (!app.isAdmin) return;
    final current = app.session;
    if (current is HostSession) {
      _pushRoom(current, _dockOrigin);
      return;
    }
    final r = await showGlassSheet<CreateRoomResult>(
      context,
      builder: (_) => CreateRoomSheet(initial: again),
    );
    if (r == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final s = await app.hostRoom(
        name: r.name,
        agenda: r.agenda,
        availableFrom: r.availableFrom,
        availableMinutes: r.availableMinutes,
      );
      if (mounted) _pushRoom(s, _dockOrigin);
    } catch (e) {
      Island.show(
        rootOverlay,
        title: 'Couldn’t start the room',
        subtitle: '$e',
        icon: CupertinoIcons.exclamationmark_circle_fill,
      );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _resume(BuildContext cardContext, RoomState room) async {
    final origin = _centerOf(cardContext);
    try {
      final s = await AppScope.read(context).hostRoom(restore: room);
      if (mounted) _pushRoom(s, origin);
    } catch (e) {
      Island.show(
        rootOverlay,
        title: 'Couldn’t resume',
        subtitle: '$e',
        icon: CupertinoIcons.exclamationmark_circle_fill,
      );
    }
  }

  void _history([String? room]) =>
      Navigator.of(context).push(LiquidPageRoute(builder: (_) => HistoryScreen(room: room)));

  Future<void> _forget(SavedRoom room) async {
    final ok = await confirmGlass(
      context,
      title: 'Remove “${room.name}”?',
      message: 'It won’t be offered under “Your rooms” any more. Meeting history stays.',
      confirmLabel: 'Remove',
      icon: CupertinoIcons.trash,
    );
    if (ok && mounted) await AppScope.read(context).forgetRoom(room);
  }

  Future<void> _profile() async {
    final app = AppScope.read(context);
    final action = await showGlassSheet<String>(context, builder: (_) => const ProfileSheet());
    if (!mounted) return;
    switch (action) {
      case 'admin':
        await Navigator.of(context).push(
          LiquidPageRoute(builder: (_) => const OnboardingScreen(startAsAdmin: true, canGoBack: true)),
        );
      case 'logout':
        if (app.session is HostSession) {
          final ok = await confirmGlass(
            context,
            title: 'Log out and end your room?',
            message: 'Everyone in it will be disconnected. Your meeting history stays on this device.',
            confirmLabel: 'Log out',
            icon: CupertinoIcons.square_arrow_left,
          );
          if (!ok || !mounted) return;
        }
        await app.logout();
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          LiquidPageRoute(builder: (_) => const OnboardingScreen()),
          (_) => false,
        );
    }
  }

  Future<void> _joinByAddress() async {
    final r = await showGlassSheet<JoinAddressResult>(
      context,
      builder: (_) => const JoinAddressSheet(),
    );
    if (r == null || !mounted) return;
    final app = AppScope.read(context);
    if (app.session is HostSession) {
      final ok = await confirmGlass(
        context,
        title: 'End your room?',
        message: 'Joining another room closes the one you’re hosting.',
        confirmLabel: 'End & join',
      );
      if (!ok || !mounted) return;
    }
    final s = app.joinRoom(
      candidates: [wsUri(r.host, r.port)],
      name: r.host,
      emoji: '📡',
    );
    _pushRoom(s, _dockOrigin);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final hPad = wide ? 36.0 : 20.0;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          // Cards share one backdrop capture; the floating dock takes its own
          // so it bends the cards scrolling under it.
          BackdropGroup(child: CustomScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(top: mq.padding.top),
                sliver: CupertinoSliverRefreshControl(
                  onRefresh: () async {
                    await app.discovery.restart();
                    await Future<void>.delayed(
                      const Duration(milliseconds: 900),
                    );
                  },
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 0),
                sliver: SliverToBoxAdapter(
                  child: ListenableBuilder(
                    listenable: app.discovery,
                    builder: (context, _) => _Header(
                      ips: _ips,
                      wide: wide,
                      onProfile: _profile,
                      bluetooth: app.discovery.bluetoothOn,
                    ),
                  ),
                ),
              ),
              if (app.session != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 22, hPad, 0),
                  sliver: SliverToBoxAdapter(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 940),
                        child: _CurrentRoomCard(
                          key: ValueKey(app.session),
                          session: app.session!,
                          onOpen: (c) => _pushRoom(app.session!, _centerOf(c)),
                        ),
                      ),
                    ),
                  ),
                )
              else if (app.resumableRoom != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 22, hPad, 0),
                  sliver: SliverToBoxAdapter(
                    child: _ResumeCard(
                      room: app.resumableRoom!,
                      onResume: (c) => _resume(c, app.resumableRoom!),
                      onDiscard: app.discardResumable,
                    ),
                  ),
                ),
              if (app.isAdmin && app.session == null && app.savedRooms.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 30, hPad, 0),
                  sliver: SliverToBoxAdapter(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 940),
                        child: _YourRooms(
                          rooms: app.savedRooms,
                          onOpen: _create,
                          onForget: _forget,
                        ),
                      ),
                    ),
                  ),
                ),
              ListenableBuilder(
                listenable: app.discovery,
                builder: (context, _) {
                  final rooms = app.discovery.rooms;
                  return SliverMainAxisGroup(
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad + 2, 30, hPad, 14),
                        sliver: SliverToBoxAdapter(
                          child: SectionHeader(
                            title: 'Rooms nearby',
                            count: rooms.length,
                            trailing: const _ScanningPill(),
                          ),
                        ),
                      ),
                      if (rooms.isEmpty)
                        SliverToBoxAdapter(
                          child: _EmptyNearby(discovery: app.discovery),
                        )
                      else if (!app.discovery.bluetoothOn)
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                          sliver: SliverToBoxAdapter(child: _BluetoothHint(discovery: app.discovery, compact: true)),
                        ),
                      if (rooms.isNotEmpty)
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: hPad),
                          sliver: SliverGrid(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 470,
                                  mainAxisExtent: 200,
                                  crossAxisSpacing: 16,
                                  mainAxisSpacing: 16,
                                ),
                            delegate: SliverChildBuilderDelegate(
                              childCount: rooms.length,
                              (context, i) => _RoomCard(
                                key: ValueKey(rooms[i].id),
                                room: rooms[i],
                                index: i,
                                isMine:
                                    app.session?.isHost == true &&
                                    app.session?.roomId == rooms[i].id,
                                isJoined: app.session?.roomId == rooms[i].id,
                                onTap: (c) => _openDiscovered(c, rooms[i]),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              ListenableBuilder(
                listenable: app.localHistory,
                builder: (context, _) {
                  final records = app.localHistory.records;
                  if (records.isEmpty) return const SliverToBoxAdapter();
                  return SliverPadding(
                    padding: EdgeInsets.fromLTRB(hPad, 34, hPad, 0),
                    sliver: SliverToBoxAdapter(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 940),
                          child: _RoomHistory(
                            records: records,
                            ownMeetings: !app.isAdmin,
                            onOpen: _history,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              SliverToBoxAdapter(
                child: SizedBox(height: 150 + mq.padding.bottom),
              ),
            ],
          )),
          // Floating glass dock.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, mq.padding.bottom + 14),
              child:
                  Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Glass(
                            radius: 37,
                            blur: 30,
                            floating: true, // rooms scroll underneath
                            padding: const EdgeInsets.all(8),
                            child: app.isAdmin
                                ? Row(
                                    children: [
                                      Expanded(
                                        child: PrimaryButton(
                                          label: app.session is HostSession
                                              ? 'Open my room'
                                              : 'Create a room',
                                          icon: app.session is HostSession
                                              ? CupertinoIcons.arrow_up_right
                                              : CupertinoIcons.add,
                                          busy: _creating,
                                          onTap: _create,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      GlassIconButton(
                                        icon: CupertinoIcons.clock,
                                        size: 58,
                                        onTap: _history,
                                      ),
                                      const SizedBox(width: 8),
                                      GlassIconButton(
                                        icon: CupertinoIcons.link,
                                        size: 58,
                                        onTap: _joinByAddress,
                                      ),
                                    ],
                                  )
                                : Row(
                                    children: [
                                      const SizedBox(width: 14),
                                      Icon(
                                        CupertinoIcons.hand_point_right_fill,
                                        size: 20,
                                        color: Palette.sage,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          'Tap a room to join its queue',
                                          style: T.callout,
                                        ),
                                      ),
                                      GlassIconButton(
                                        icon: CupertinoIcons.clock,
                                        size: 58,
                                        onTap: _history,
                                      ),
                                      const SizedBox(width: 8),
                                      GlassIconButton(
                                        icon: CupertinoIcons.link,
                                        size: 58,
                                        onTap: _joinByAddress,
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      )
                      .animate(delay: 350.ms)
                      .moveY(
                        begin: 140,
                        end: 0,
                        duration: 850.ms,
                        curve: Curves.easeOutBack,
                      )
                      .fadeIn(duration: 400.ms),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({required this.ips, required this.wide, required this.onProfile, required this.bluetooth});
  final List<String> ips;
  final bool wide;
  final VoidCallback onProfile;

  /// Rooms nearby can be found over Bluetooth.
  final bool bluetooth;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final profile = app.profile!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child:
              Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        greetingFor(DateTime.now()).toUpperCase(),
                        style: T.overline,
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              profile.firstName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: T.largeTitle.copyWith(fontSize: wide ? 44 : 36),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Tag(
                            app.isAdmin ? 'ADMIN' : 'GUEST',
                            filled: app.isAdmin,
                            icon: app.isAdmin ? CupertinoIcons.star_fill : CupertinoIcons.person_fill,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        [
                          ips.isEmpty ? 'Not on a local network' : 'On local network · ${ips.first}',
                          bluetooth ? 'Bluetooth on' : 'Bluetooth off',
                        ].join(' · '),
                        style: T.caption,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  )
                  .animate()
                  .fadeIn(duration: 600.ms)
                  .moveX(begin: -14, end: 0, curve: Curves.easeOutCubic),
        ),
        const SizedBox(width: 12),
        Pressable(
          onTap: onProfile,
          pressedScale: 0.88,
          child: Avatar(member: profile, size: 52, ring: true),
        ).animate().scaleXY(
          begin: 0.5,
          end: 1,
          duration: 900.ms,
          curve: Curves.elasticOut,
        ),
      ],
    );
  }
}

class _ScanningPill extends StatelessWidget {
  const _ScanningPill();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox.square(
        dimension: 18,
        child: Ripples(
          size: 18,
          count: 2,
          period: const Duration(milliseconds: 1800),
          intensity: 1.6,
        ),
      ),
      const SizedBox(width: 6),
      Text('Scanning', style: T.caption),
    ],
  );
}

class _EmptyNearby extends StatelessWidget {
  const _EmptyNearby({required this.discovery});
  final DiscoveryService discovery;

  @override
  Widget build(BuildContext context) =>
      Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              children: [
                Ripples(
                  size: 240,
                  child: Glass(
                    radius: 46,
                    width: 92,
                    height: 92,
                    highlight: true,
                    child: Icon(
                      discovery.bluetoothOn ? CupertinoIcons.dot_radiowaves_left_right : CupertinoIcons.wifi,
                      size: 38,
                      color: Palette.mint,
                    ),
                  ),
                ),
                Text('Looking for rooms…', style: T.headline),
                const SizedBox(height: 6),
                Text(
                  discovery.bluetoothOn
                      ? 'Rooms show up here as soon as you’re near\nan admin’s device, or on the same Wi-Fi.'
                      : discovery.error ?? 'Rooms that admins create on this Wi-Fi\nshow up here automatically.',
                  textAlign: TextAlign.center,
                  style: T.body.copyWith(
                    color: Palette.mint.withValues(alpha: 0.6),
                  ),
                ),
                if (!discovery.bluetoothOn) ...[
                  const SizedBox(height: 16),
                  _BluetoothHint(discovery: discovery),
                ],
              ],
            ),
          )
          .animate()
          .fadeIn(duration: 700.ms)
          .scaleXY(begin: 0.94, end: 1, curve: Curves.easeOutCubic);
}

/// Bluetooth is off or not allowed, so rooms nearby can't be seen unless
/// they're on the same Wi-Fi.
class _BluetoothHint extends StatelessWidget {
  const _BluetoothHint({required this.discovery, this.compact = false});
  final DiscoveryService discovery;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (text, action) = switch (discovery.bluetoothState) {
      BluetoothLowEnergyState.unauthorized => ('Allow Bluetooth to see rooms nearby, even off this Wi-Fi.', 'Allow'),
      BluetoothLowEnergyState.poweredOff => ('Turn on Bluetooth to see rooms nearby, even off this Wi-Fi.', null),
      _ => (null, null),
    };
    if (text == null) return const SizedBox.shrink();
    return Glass(
      radius: 20,
      elevated: false,
      padding: EdgeInsets.fromLTRB(14, compact ? 8 : 10, action == null ? 14 : 8, compact ? 8 : 10),
      child: Row(
        children: [
          Icon(CupertinoIcons.bluetooth, size: 18, color: Palette.sage),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: T.callout)),
          if (action != null) ...[
            const SizedBox(width: 8),
            GlassButton(
              label: action,
              height: 40,
              onTap: () async {
                await discovery.openBluetoothSettings();
                await discovery.retryBluetooth();
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _RoomCard extends StatelessWidget {
  const _RoomCard({
    super.key,
    required this.room,
    required this.index,
    required this.isMine,
    required this.isJoined,
    required this.onTap,
  });

  final DiscoveredRoom room;
  final int index;
  final bool isMine;
  final bool isJoined;
  final void Function(BuildContext context) onTap;

  @override
  Widget build(BuildContext context) {
    final info = room.info;
    // On a narrow phone the distance moves under the name, which would
    // otherwise be cut down to a few letters.
    final proximity = isMine || isJoined ? null : room.proximity;
    final proximityBelow = proximity != null && MediaQuery.sizeOf(context).width < 360;
    return Builder(
          builder: (cardContext) => Pressable(
            onTap: () => onTap(cardContext),
            pressedScale: 0.97,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 400),
              opacity: room.reachable ? 1 : 0.55,
              child: Glass(
                radius: 30,
                highlight: isJoined,
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const RoomBadge(),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                room.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: T.headline.copyWith(fontSize: 18),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                agendaLine(
                                  room.agenda,
                                  room.meetingWith.isEmpty ? room.hostName : room.meetingWith,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: T.caption,
                              ),
                              if (proximityBelow) ...[
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Icon(CupertinoIcons.bluetooth, size: 13, color: Palette.sage),
                                    const SizedBox(width: 3),
                                    Text(proximity, style: T.caption.copyWith(color: Palette.sage)),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (isMine)
                          const Tag('YOURS', filled: true)
                        else if (isJoined)
                          const Tag('JOINED', filled: true)
                        else if (proximity != null && !proximityBelow)
                          Tag(proximity.toUpperCase(), icon: CupertinoIcons.bluetooth)
                        else
                          Icon(
                            CupertinoIcons.chevron_right,
                            color: Palette.sage.withValues(alpha: 0.8),
                            size: 18,
                          ),
                      ],
                    ),
                    const Spacer(),
                    _LiveStatus(room: room),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        AvatarStack(
                          members: info?.online ?? const [],
                          size: 28,
                        ),
                        const Spacer(),
                        if (info != null)
                          Text(
                            [
                              info.waiting == 0
                                  ? 'No one waiting'
                                  : '${info.waiting} waiting',
                              if (info.minutesLeft != null)
                                info.full
                                    ? 'queue full'
                                    : '${fmtMinutes(info.minutesLeft!)} remaining',
                            ].join(' · '),
                            style: T.caption,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        )
        .animate(delay: (60 * index).ms)
        .fadeIn(duration: 350.ms)
        .moveY(begin: 12, end: 0, duration: 350.ms, curve: Curves.easeOutCubic);
  }
}

class _LiveStatus extends StatelessWidget {
  const _LiveStatus({required this.room});
  final DiscoveredRoom room;

  @override
  Widget build(BuildContext context) {
    final info = room.info;
    if (!room.reachable) {
      return Row(
        children: [
          LiveDot(size: 7, color: Palette.pine),
          const SizedBox(width: 8),
          Text('Host unreachable', style: T.caption),
        ],
      );
    }
    if (info == null) {
      return Row(
        children: [
          CupertinoActivityIndicator(radius: 7, color: Palette.sage),
          const SizedBox(width: 8),
          Text('Checking…', style: T.caption),
        ],
      );
    }
    final hostNow = DateTime.now().add(info.offset);
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    String local(DateTime hostTime) => fmtTime(hostTime.subtract(info.offset), use24h: use24h);
    if (info.busy) {
      return Row(
        children: [
          Avatar(
            member: Member(id: info.activeId ?? info.activeName!, name: info.activeName!),
            size: 22,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${info.activeName!.split(' ').first} is in a meeting',
              overflow: TextOverflow.ellipsis,
              style: T.callout.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    }
    final from = info.availableFrom;
    final until = info.availableUntil;
    final String text;
    var available = true;
    if (until != null && !hostNow.isBefore(until)) {
      text = 'Availability has ended';
      available = false;
    } else if (from != null && hostNow.isBefore(from)) {
      text = 'Available from ${local(from)}';
      available = false;
    } else {
      text = [
        until == null ? 'Available now' : 'Available until ${local(until)}',
        if (info.nextName != null) '${info.nextName!.split(' ').first} is next',
      ].join(' · ');
    }
    return Row(
      children: [
        LiveDot(size: 8, color: available ? Palette.mint : Palette.sage),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            overflow: TextOverflow.ellipsis,
            style: T.callout.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

/// The admin's earlier rooms: open one again with a tap, only choosing when
/// they're available this time.
class _YourRooms extends StatelessWidget {
  const _YourRooms({required this.rooms, required this.onOpen, required this.onForget});
  final List<SavedRoom> rooms;
  final void Function(SavedRoom room) onOpen;
  final void Function(SavedRoom room) onForget;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final narrow = MediaQuery.sizeOf(context).width < 360;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 14),
          child: SectionHeader(title: 'Your rooms', count: rooms.length),
        ),
        Glass(
          radius: 28,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Column(
            children: [
              for (var i = 0; i < rooms.length && i < 4; i++) ...[
                if (i > 0) Divider(height: 1, color: Palette.mint.withValues(alpha: 0.08)),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      const RoomBadge(size: 40),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(rooms[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                            Text(
                              'Last opened ${fmtRelativeDay(rooms[i].usedAt, now).toLowerCase()} · '
                              '${fmtMinutes(rooms[i].minutes)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: T.caption,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // A narrow phone keeps the room's name readable.
                      if (narrow)
                        GlassIconButton(
                          icon: CupertinoIcons.arrow_right,
                          size: 42,
                          onTap: () => onOpen(rooms[i]),
                        )
                      else
                        GlassButton(
                          label: 'Open',
                          icon: CupertinoIcons.arrow_right,
                          height: 42,
                          onTap: () => onOpen(rooms[i]),
                        ),
                      const SizedBox(width: 4),
                      GlassIconButton(
                        icon: CupertinoIcons.xmark,
                        size: 36,
                        onTap: () => onForget(rooms[i]),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ).animate().fadeIn(duration: 350.ms);
  }
}

/// Rooms this device has had meetings in, most recent first: who met there
/// and when. Each opens that room's timeline.
class _RoomHistory extends StatelessWidget {
  const _RoomHistory({required this.records, required this.ownMeetings, required this.onOpen});
  final List<MeetingRecord> records;

  /// A guest's own meetings (count who they met, not guests).
  final bool ownMeetings;
  final void Function([String? room]) onOpen;

  static const _shown = 4;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final rooms = <String, ({String name, List<MeetingRecord> meetings})>{};
    for (final r in records) {
      final name = r.roomName.trim().isEmpty ? 'Untitled room' : r.roomName.trim();
      (rooms[name.toLowerCase()] ??= (name: name, meetings: [])).meetings.add(r);
    }
    final list = rooms.values.toList()
      ..sort((a, b) => b.meetings.first.endedAt.compareTo(a.meetings.first.endedAt));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 14),
          child: SectionHeader(
            title: 'Room history',
            count: list.length,
            trailing: Pressable(
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('See all', style: T.callout.copyWith(color: Palette.sage, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 4),
                    Icon(CupertinoIcons.chevron_right, size: 13, color: Palette.sage),
                  ],
                ),
              ),
            ),
          ),
        ),
        Glass(
          radius: 28,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: [
              for (var i = 0; i < list.length && i < _shown; i++) ...[
                if (i > 0) Divider(height: 1, color: Palette.mint.withValues(alpha: 0.08)),
                _roomRow(list[i].name, list[i].meetings, now),
              ],
            ],
          ),
        ),
      ],
    ).animate().fadeIn(duration: 350.ms);
  }

  Widget _roomRow(String name, List<MeetingRecord> meetings, DateTime now) {
    String who(MeetingRecord r) => (ownMeetings ? r.meetingWith : r.guestName).trim();
    final people = <String, String>{};
    for (final r in meetings) {
      if (who(r).isNotEmpty) people.putIfAbsent(who(r).toLowerCase(), () => who(r));
    }
    final latest = meetings.first;
    final names = people.values.take(3).map((n) => n.split(' ').first).join(', ');
    final more = people.length > 3 ? ' +${people.length - 3}' : '';
    return Pressable(
      onTap: () => onOpen(name),
      pressedScale: 0.98,
      child: Container(
        color: const Color(0x00000000),
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            AvatarStack(
              members: [for (final e in people.entries.take(3)) Member(id: e.key, name: e.value)],
              size: 30,
              max: 3,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.headline),
                  Text(
                    '${meetings.length} meeting${meetings.length == 1 ? '' : 's'}'
                    '${names.isEmpty ? '' : ' · ${ownMeetings ? 'with ' : ''}$names$more'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              fmtRelativeDay(latest.endedAt, now),
              style: T.caption.copyWith(fontSize: 12),
            ),
            const SizedBox(width: 6),
            Icon(CupertinoIcons.chevron_right, size: 14, color: Palette.sage.withValues(alpha: 0.7)),
          ],
        ),
      ),
    );
  }
}

class _CurrentRoomCard extends StatelessWidget {
  const _CurrentRoomCard({
    super.key,
    required this.session,
    required this.onOpen,
  });
  final RoomSession session;
  final void Function(BuildContext context) onOpen;

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(
            listenable: session,
            builder: (context, _) {
              final st = session.state;
              final mine = st?.entryOf(session.selfId);
              final pos = st?.positionOf(session.selfId);
              final String subtitle;
              final s = session;
              if (s is ClientSession && s.lostRoom) {
                // Its last known queue is out of date: don't show it as news.
                subtitle = 'Not nearby any more — open to rejoin or leave';
              } else if (st == null) {
                subtitle = session.status == LinkStatus.failed
                    ? 'Couldn’t connect — tap to retry'
                    : 'Connecting…';
              } else if (mine?.isActive == true) {
                subtitle = 'You’re in your meeting now';
              } else if (pos != null) {
                subtitle = pos == 1 && st.active == null
                    ? 'You’re next!'
                    : 'You’re #$pos in line';
              } else if (session.isHost && st.active != null) {
                subtitle =
                    'Meeting with ${st.active!.member.firstName} · ${st.waiting.length} waiting';
              } else {
                subtitle =
                    '${st.online.length} here · ${st.waiting.length} waiting';
              }
              return Builder(
                builder: (c) => Pressable(
                  onTap: () => onOpen(c),
                  pressedScale: 0.97,
                  child: Glass(
                    radius: 30,
                    highlight: true,
                    padding: const EdgeInsets.fromLTRB(14, 14, 18, 14),
                    child: Row(
                      children: [
                        Ripples(
                          size: 64,
                          count: 3,
                          child: const RoomBadge(size: 44),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Tag(
                                    session.isHost ? 'YOUR ROOM' : 'YOU’RE IN',
                                    filled: true,
                                  ),
                                  if (session.status ==
                                      LinkStatus.reconnecting) ...[
                                    const SizedBox(width: 8),
                                    Text('Reconnecting…', style: T.caption),
                                  ] else if (session is ClientSession &&
                                      (session as ClientSession).lostRoom) ...[
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        'May have ended',
                                        overflow: TextOverflow.ellipsis,
                                        style: T.caption,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                session.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: T.headline.copyWith(fontSize: 18),
                              ),
                              Text(subtitle, style: T.caption),
                            ],
                          ),
                        ),
                        Icon(
                          CupertinoIcons.chevron_right,
                          color: Palette.mint,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          )
          .animate()
          .fadeIn(duration: 500.ms)
          .moveY(begin: -12, end: 0, curve: Curves.easeOutCubic);
}

class _ResumeCard extends StatelessWidget {
  const _ResumeCard({
    required this.room,
    required this.onResume,
    required this.onDiscard,
  });
  final RoomState room;
  final void Function(BuildContext context) onResume;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 940),
      child: Glass(
        radius: 30,
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            Row(
              children: [
                const RoomBadge(),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'PICK UP WHERE YOU LEFT OFF',
                        style: T.overline,
                      ),
                      const SizedBox(height: 4),
                      Text(room.name, style: T.headline.copyWith(fontSize: 18)),
                      Text(
                        room.queue.isEmpty
                            ? 'Queue was empty'
                            : '${room.queue.length} in the queue when you left',
                        style: T.caption,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: GlassButton(
                    label: 'Discard',
                    expand: true,
                    onTap: onDiscard,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Builder(
                    builder: (c) => PrimaryButton(
                      label: 'Resume room',
                      height: 52,
                      icon: CupertinoIcons.play_fill,
                      onTap: () => onResume(c),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  ).animate().fadeIn(duration: 500.ms).moveY(begin: -12, end: 0);
}
