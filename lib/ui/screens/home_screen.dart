import 'dart:async';
import 'dart:math' show pi;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show BluetoothLowEnergyState;
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart';
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../core/room_log.dart';
import '../../models/meeting_record.dart';
import '../../models/member.dart';
import '../../models/room_record.dart';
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
    // Often enough that the Wi-Fi icon follows the phone's Wi-Fi quickly.
    _ipTimer = Timer.periodic(const Duration(seconds: 3), (_) => _loadIps());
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

  /// The buttons under the rooms.
  final GlobalKey _actionsKey = GlobalKey();

  /// Where a room opened from those buttons grows from: their middle, or the
  /// screen's when they're scrolled away.
  Offset get _actionsOrigin {
    final screen = MediaQuery.sizeOf(context);
    final c = _actionsKey.currentContext;
    final at = c == null ? null : _centerOf(c);
    return at == null || at.dy < 0 || at.dy > screen.height ? screen.center(Offset.zero) : at;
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
    // The admin's own room, left open when the app closed: theirs to
    // resume, not to join as a guest.
    final resumable = app.resumableRoom;
    if (app.isAdmin && current == null && resumable != null && app.isOwnRoom(room)) {
      await _resume(cardContext, resumable);
      return;
    }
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
      _pushRoom(current, _actionsOrigin);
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
      if (mounted) _pushRoom(s, _actionsOrigin);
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
          LiquidPageRoute(builder: (_) => const OnboardingScreen(adminLogin: true, canGoBack: true)),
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
    _pushRoom(s, _actionsOrigin);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 700;
    final hPad = wide ? 36.0 : 20.0;

    Widget constrained(Widget child) => Center(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 940), child: child),
        );

    return Scaffold(
      backgroundColor: Colors.transparent,
      // Cards share one backdrop capture.
      body: BackdropGroup(
        child: CustomScrollView(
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
                  child: constrained(
                    _CurrentRoomCard(
                      key: ValueKey(app.session),
                      session: app.session!,
                      onOpen: (c) => _pushRoom(app.session!, _centerOf(c)),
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
            // An admin's rooms: the ones to open again, or where to start.
            if (app.isAdmin && app.session == null && (app.savedRooms.isNotEmpty || app.resumableRoom == null))
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 30, hPad, 0),
                sliver: SliverToBoxAdapter(
                  child: constrained(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (app.savedRooms.isNotEmpty)
                          _YourRooms(
                            rooms: app.savedRooms,
                            onOpen: _create,
                            onForget: _forget,
                          )
                        else
                          _FirstRoom(
                            again: app.localHistory.records.isNotEmpty || app.roomLog.records.isNotEmpty,
                            onCreate: _create,
                          ),
                        ListenableBuilder(
                          listenable: app.discovery,
                          builder: (context, _) => !_BluetoothHint.shows(app.discovery)
                              ? const SizedBox.shrink()
                              : Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: _BluetoothHint(discovery: app.discovery, isAdmin: true, compact: true),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ListenableBuilder(
              listenable: app.discovery,
              builder: (context, _) {
                final admin = app.isAdmin;
                // An admin's own room is in the card at the top (also one
                // left open when the app closed, still advertised for a
                // moment); the list is other admins' rooms, and only when
                // there are some.
                final rooms = [
                  for (final r in app.discovery.rooms)
                    if (!admin || (!app.isOwnRoom(r) && r.id != app.session?.roomId)) r,
                ];
                if (admin && rooms.isEmpty) return const SliverToBoxAdapter();
                // Side by side where there's space (tablets); each card only
                // as tall as what's in it.
                final columns = ((mq.size.width - 2 * hPad) / (470 + 16)).ceil().clamp(1, 6);
                final rowCount = (rooms.length / columns).ceil();
                Widget card(int i) => _RoomCard(
                      key: ValueKey(rooms[i].id),
                      room: rooms[i],
                      index: i,
                      isMine: app.session?.isHost == true && app.session?.roomId == rooms[i].id,
                      isJoined: app.session?.roomId == rooms[i].id,
                      onTap: (c) => _openDiscovered(c, rooms[i]),
                    );
                return SliverMainAxisGroup(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(hPad + 2, 30, hPad, 14),
                      sliver: SliverToBoxAdapter(
                        child: SectionHeader(title: admin ? 'Other rooms nearby' : 'Rooms nearby', count: rooms.length),
                      ),
                    ),
                    if (rooms.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        sliver: SliverToBoxAdapter(
                          child: constrained(_EmptyNearby(discovery: app.discovery)),
                        ),
                      )
                    else if (_BluetoothHint.shows(app.discovery) && !admin)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                        sliver: SliverToBoxAdapter(child: _BluetoothHint(discovery: app.discovery, compact: true)),
                      ),
                    if (rooms.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        sliver: SliverList.builder(
                          itemCount: rowCount,
                          itemBuilder: (context, r) => Padding(
                            padding: EdgeInsets.only(bottom: r == rowCount - 1 ? 0 : 16),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var c = 0; c < columns; c++) ...[
                                  if (c > 0) const SizedBox(width: 16),
                                  Expanded(
                                    child: r * columns + c < rooms.length
                                        ? card(r * columns + c)
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 30, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: constrained(
                  KeyedSubtree(
                    key: _actionsKey,
                    child: _Actions(
                      isAdmin: app.isAdmin,
                      hosting: app.session is HostSession,
                      creating: _creating,
                      wide: wide,
                      onCreate: _create,
                      onHistory: _history,
                      onJoinByAddress: _joinByAddress,
                    ),
                  ),
                ),
              ),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([app.localHistory, app.roomLog]),
              builder: (context, _) {
                final records = app.localHistory.records;
                final emptyRooms = app.emptyRooms;
                if (records.isEmpty && emptyRooms.isEmpty) return const SliverToBoxAdapter();
                return SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 34, hPad, 0),
                  sliver: SliverToBoxAdapter(
                    child: constrained(
                      RoomHistory(
                        records: records,
                        emptyRooms: emptyRooms,
                        ownMeetings: !app.isAdmin,
                        onOpen: _history,
                      ),
                    ),
                  ),
                );
              },
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: 40 + mq.padding.bottom),
            ),
          ],
        ),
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
                          const SizedBox(width: 12),
                          _NetworkStatus(ips: ips, bluetooth: bluetooth, isAdmin: app.isAdmin),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Tag(
                        app.isAdmin ? 'ADMIN' : 'GUEST',
                        filled: app.isAdmin,
                        icon: app.isAdmin ? CupertinoIcons.star_fill : CupertinoIcons.person_fill,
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

/// Wi-Fi and Bluetooth, next to the name: lit while on, struck through
/// while off, and amber when both are off (no room can be found, or found
/// by anyone, without one of them). A tap says more.
class _NetworkStatus extends StatelessWidget {
  const _NetworkStatus({required this.ips, required this.bluetooth, required this.isAdmin});
  final List<String> ips;
  final bool bluetooth;

  /// An admin's rooms are found through these; a guest finds rooms with them.
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final wifi = ips.isNotEmpty;
    final neither = !wifi && !bluetooth;
    final bothOff = isAdmin
        ? 'With both off, no one can find your room. Turn on Wi-Fi or Bluetooth.'
        : 'With both off, you can’t find any rooms. Turn on Wi-Fi or Bluetooth.';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _StatusIcon(
          icon: CupertinoIcons.wifi,
          on: wifi,
          warn: neither,
          label: wifi ? 'On Wi-Fi' : 'Not on Wi-Fi',
          detail: neither
              ? bothOff
              : switch ((wifi, isAdmin)) {
                  (true, true) => 'People on this Wi-Fi can find your room. This device is at ${ips.first}.',
                  (true, false) => 'Rooms on this Wi-Fi show up here. This device is at ${ips.first}.',
                  (false, true) => 'Join a Wi-Fi so people on it can find your room.',
                  (false, false) => 'Join a Wi-Fi to see the rooms on it.',
                },
        ),
        const SizedBox(width: 6),
        _StatusIcon(
          icon: CupertinoIcons.bluetooth,
          on: bluetooth,
          warn: neither,
          label: bluetooth ? 'Bluetooth on' : 'Bluetooth off',
          detail: neither
              ? bothOff
              : switch ((bluetooth, isAdmin)) {
                  (true, true) => 'People nearby can find your room, even off this Wi-Fi.',
                  (true, false) => 'Rooms nearby show up even off this Wi-Fi.',
                  (false, true) => 'Turn it on so people nearby can find your room, even off this Wi-Fi.',
                  (false, false) => 'Turn it on to see rooms nearby, even off this Wi-Fi.',
                },
        ),
      ],
    );
  }
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({
    required this.icon,
    required this.on,
    required this.warn,
    required this.label,
    required this.detail,
  });
  final IconData icon;
  final bool on;

  /// Off, and so is the other one.
  final bool warn;
  final String label;
  final String detail;

  static const double _size = 30;

  @override
  Widget build(BuildContext context) {
    final off = warn ? Palette.spent : Palette.sage;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: () => Island.show(rootOverlay, title: label, subtitle: detail, icon: icon),
        pressedScale: 0.88,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          width: _size,
          height: _size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on ? Palette.mint : off.withValues(alpha: warn ? 0.14 : 0),
            border: Border.all(color: on ? Palette.mint : off.withValues(alpha: warn ? 0.7 : 0.35)),
            boxShadow: [
              if (on) BoxShadow(color: Palette.mint.withValues(alpha: Palette.isLight ? 0.25 : 0.45), blurRadius: 12),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: 15, color: on ? Palette.ink : off.withValues(alpha: warn ? 1 : 0.6)),
              if (!on)
                Transform.rotate(
                  angle: -pi / 4,
                  child: Container(
                    width: 19,
                    height: 1.6,
                    decoration: BoxDecoration(
                      color: off.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(1),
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

/// An admin with no rooms yet: where to start, instead of looking for rooms.
class _FirstRoom extends StatelessWidget {
  const _FirstRoom({required this.again, required this.onCreate});

  /// Has had rooms before (and since cleared them from the list).
  final bool again;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 2, bottom: 14),
            child: SectionHeader(title: 'Your rooms'),
          ),
          Pressable(
            onTap: onCreate,
            pressedScale: 0.97,
            child: Glass(
              radius: 24,
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Row(
                children: [
                  const RoomBadge(size: 40),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(again ? 'Create a room' : 'Start by creating your first room', style: T.headline),
                        const SizedBox(height: 4),
                        Text(
                          again
                              ? 'Rooms you create stay here, ready to open again with a tap.'
                              : 'Name it and say how long you’re free. People on your Wi-Fi or nearby '
                                  'can then join the queue to meet you.',
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(CupertinoIcons.add, size: 20, color: Palette.sage),
                ],
              ),
            ),
          ),
        ],
      ).animate().fadeIn(duration: 500.ms);
}

/// No rooms found yet: what to expect, in a card no taller than it needs.
class _EmptyNearby extends StatelessWidget {
  const _EmptyNearby({required this.discovery});
  final DiscoveryService discovery;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Glass(
            radius: 24,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Looking for rooms…', style: T.headline),
                const SizedBox(height: 4),
                Text(
                  discovery.bluetoothOn
                      ? 'Rooms show up here as soon as you’re near an admin’s device, or on the same Wi-Fi.'
                      : discovery.error ?? 'Rooms that admins create on this Wi-Fi show up here automatically.',
                  style: T.caption,
                ),
              ],
            ),
          ),
          if (_BluetoothHint.shows(discovery)) ...[
            const SizedBox(height: 12),
            _BluetoothHint(discovery: discovery),
          ],
        ],
      ).animate().fadeIn(duration: 500.ms);
}

/// What there is to do from here, under the rooms nearby: create a room (the
/// admin) or join one by its address (a guest), and look back over meetings.
class _Actions extends StatelessWidget {
  const _Actions({
    required this.isAdmin,
    required this.hosting,
    required this.creating,
    required this.wide,
    required this.onCreate,
    required this.onHistory,
    required this.onJoinByAddress,
  });

  final bool isAdmin;

  /// This admin's room is already open: the main button goes back to it.
  final bool hosting;
  final bool creating;
  final bool wide;
  final VoidCallback onCreate;
  final VoidCallback onHistory;
  final VoidCallback onJoinByAddress;

  static const double _height = 56;
  static const double _gap = 10;
  static const double _padding = 12;

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[
      if (isAdmin)
        PrimaryButton(
          label: hosting ? 'Open my room' : 'Create a room',
          icon: hosting ? CupertinoIcons.arrow_up_right : CupertinoIcons.add,
          height: _height,
          busy: creating,
          onTap: onCreate,
        ),
      GlassButton(
        label: 'Your meeting history',
        icon: CupertinoIcons.clock,
        height: _height,
        expand: true,
        onTap: onHistory,
      ),
      // Admins host rooms; only guests join one by its address.
      if (!isAdmin)
        GlassButton(
          label: 'Join by address',
          icon: CupertinoIcons.link,
          height: _height,
          expand: true,
          onTap: onJoinByAddress,
        ),
    ];
    return Glass(
      // Rounded to match the buttons inside it.
      radius: _height / 2 + _padding,
      padding: const EdgeInsets.all(_padding),
      child: wide
          ? Row(
              children: [
                for (final (i, b) in buttons.indexed) ...[
                  if (i > 0) const SizedBox(width: _gap),
                  Expanded(child: b),
                ],
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, b) in buttons.indexed) ...[
                  if (i > 0) const SizedBox(height: _gap),
                  b,
                ],
              ],
            ),
    ).animate().fadeIn(duration: 450.ms).moveY(begin: 10, end: 0, curve: Curves.easeOutCubic);
  }
}

/// Bluetooth is off or not allowed, so rooms nearby can't be seen unless
/// they're on the same Wi-Fi.
class _BluetoothHint extends StatelessWidget {
  const _BluetoothHint({required this.discovery, this.isAdmin = false, this.compact = false});
  final DiscoveryService discovery;

  /// For an admin, Bluetooth is how people nearby find their room.
  final bool isAdmin;
  final bool compact;

  /// Whether there's anything to say: Bluetooth is off or not allowed.
  static bool shows(DiscoveryService d) =>
      d.bluetoothState == BluetoothLowEnergyState.unauthorized || d.bluetoothState == BluetoothLowEnergyState.poweredOff;

  @override
  Widget build(BuildContext context) {
    final why = isAdmin ? 'so people nearby can find your room' : 'to see rooms nearby';
    final (text, action) = switch (discovery.bluetoothState) {
      BluetoothLowEnergyState.unauthorized => ('Allow Bluetooth $why, even off this Wi-Fi.', 'Allow'),
      BluetoothLowEnergyState.poweredOff => ('Turn on Bluetooth $why, even off this Wi-Fi.', null),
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
                    const SizedBox(height: 16),
                    _LiveStatus(room: room),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        AvatarStack(
                          members: info?.online ?? const [],
                          size: 28,
                        ),
                        const SizedBox(width: 10),
                        if (info != null)
                          Expanded(
                            child: Text(
                              [
                                info.waiting == 0
                                    ? 'No one waiting'
                                    : '${info.waiting} waiting',
                                if (info.minutesLeft != null)
                                  info.full
                                      ? 'queue full'
                                      : '${fmtMinutes(info.minutesLeft!)} remaining',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: T.caption,
                            ),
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

/// Rooms this device has had meetings in, and the admin's rooms no one met
/// in, most recently used first: who met there and when. Each opens that
/// room's timeline.
class RoomHistory extends StatelessWidget {
  const RoomHistory({
    super.key,
    required this.records,
    this.emptyRooms = const [],
    required this.ownMeetings,
    required this.onOpen,
  });
  final List<MeetingRecord> records;

  /// Rooms the admin opened that had no meetings (see [AppController.emptyRooms]).
  final List<RoomRecord> emptyRooms;

  /// A guest's own meetings (count who they met, not guests).
  final bool ownMeetings;
  final void Function([String? room]) onOpen;

  static const _shown = 4;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    String label(String name) => name.trim().isEmpty ? 'Untitled room' : name.trim();
    final rooms = <String, ({String name, List<MeetingRecord> meetings, List<RoomRecord> empty})>{};
    for (final r in records) {
      final name = label(r.roomName);
      (rooms[name.toLowerCase()] ??= (name: name, meetings: [], empty: [])).meetings.add(r);
    }
    for (final r in emptyRooms) {
      final name = label(r.name);
      (rooms[name.toLowerCase()] ??= (name: name, meetings: [], empty: [])).empty.add(r);
    }
    // Last used: its latest meeting, or the latest time it was open.
    DateTime lastUsed(({String name, List<MeetingRecord> meetings, List<RoomRecord> empty}) g) => [
          if (g.meetings.isNotEmpty) g.meetings.first.endedAt,
          for (final r in g.empty) r.end,
        ].reduce((a, b) => a.isAfter(b) ? a : b);
    final list = rooms.values.map((g) => (group: g, at: lastUsed(g))).toList()
      ..sort((a, b) => b.at.compareTo(a.at));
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
                _roomRow(list[i].group.name, list[i].group.meetings, list[i].group.empty, list[i].at, now, use24h),
              ],
            ],
          ),
        ),
      ],
    ).animate().fadeIn(duration: 350.ms);
  }

  Widget _roomRow(
    String name,
    List<MeetingRecord> meetings,
    List<RoomRecord> empty,
    DateTime lastUsed,
    DateTime now,
    bool use24h,
  ) {
    String who(MeetingRecord r) => (ownMeetings ? r.meetingWith : r.guestName).trim();
    final people = <String, String>{};
    for (final r in meetings) {
      if (who(r).isNotEmpty) people.putIfAbsent(who(r).toLowerCase(), () => who(r));
    }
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
            if (people.isEmpty)
              const RoomBadge(size: 30)
            else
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
                    meetings.isEmpty
                        ? _emptyRoomLine(empty, use24h: use24h)
                        : '${meetings.length} meeting${meetings.length == 1 ? '' : 's'}'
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
              fmtRelativeDay(lastUsed, now),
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

/// A room no one met in: "No one joined · 10:00 – 11:00 AM", or "Opened 3
/// times · no one joined".
String _emptyRoomLine(List<RoomRecord> rooms, {bool use24h = false}) {
  if (rooms.length == 1) {
    return '${emptyRoomStatus(rooms.single)} · ${roomOpenTimes(rooms.single, use24h: use24h)}';
  }
  final joined = rooms.any((r) => r.guests > 0);
  return 'Opened ${rooms.length} times · ${joined ? 'no meetings' : 'no one joined'}';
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
