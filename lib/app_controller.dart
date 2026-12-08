import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/admin_auth.dart';
import 'core/background_hosting.dart';
import 'core/ids.dart';
import 'core/meeting_log.dart';
import 'core/notifications.dart';
import 'core/permission_gate.dart';
import 'core/push.dart';
import 'core/room_log.dart';
import 'core/room_watch.dart';
import 'core/sounds.dart';
import 'models/meeting_record.dart';
import 'models/member.dart';
import 'models/room_event.dart';
import 'models/room_record.dart';
import 'models/room_state.dart';
import 'models/saved_room.dart';
import 'net/client_session.dart';
import 'net/discovery.dart';
import 'net/host_session.dart';
import 'net/net_utils.dart' show WifiTopics, lanIPv4Addresses, lanKey, sameLan;
import 'net/room_session.dart';
import 'theme/app_theme.dart';

/// Guests just give a name. Admins sign in, create rooms and run meetings.
enum UserRole { guest, admin }

/// App-wide state: who I am, which room I'm in, and what's nearby.
class AppController extends ChangeNotifier {
  late final SharedPreferences _prefs;
  late final String _memberId;

  Member? profile;
  UserRole? role;

  /// Every meeting this device has run as admin.
  final MeetingLog meetingLog = MeetingLog();

  /// Meetings this device had as a guest, kept so guests have a history too.
  final MeetingLog myMeetings = MeetingLog();

  /// The history shown from the lobby: meetings I ran, or meetings I had.
  MeetingLog get localHistory => isAdmin ? meetingLog : myMeetings;

  /// Every room this device has opened as admin, so a room shows in history
  /// even when no one joined it.
  final RoomLog roomLog = RoomLog();

  /// The admin's rooms that had no meetings, so the meeting history doesn't
  /// show them, once they're over: not the room open now, nor the one left
  /// open when the app closed. None for a guest.
  List<RoomRecord> get emptyRooms {
    if (!isAdmin) return const [];
    final open = {_session?.roomId, _resumableRoom?.id};
    return [for (final r in roomLog.records) if (r.meetings == 0 && !open.contains(r.id)) r];
  }

  /// Rooms the admin has opened before, most recent first.
  List<SavedRoom> savedRooms = const [];

  /// Admins whose rooms opening nearby this person doesn't want to hear
  /// about. Everyone else's are announced, even with the app closed (see
  /// [RoomWatch]).
  List<Member> mutedAdmins = const [];

  RoomSession? _session;
  RoomSession? get session => _session;

  /// A room this device was hosting when the app last closed.
  RoomState? _resumableRoom;
  RoomState? get resumableRoom => isAdmin ? _resumableRoom : null;

  final DiscoveryService discovery = DiscoveryService();

  final StreamController<RoomEvent> _events = StreamController.broadcast();
  final StreamController<QueueEntry> _turnCalls = StreamController.broadcast();
  final StreamController<SwapRequest> _swapPrompts = StreamController.broadcast();

  /// Toast-worthy events from the current room.
  Stream<RoomEvent> get events => _events.stream;

  /// Fires when the admin starts my meeting.
  Stream<QueueEntry> get turnCalls => _turnCalls.stream;

  /// Fires once for each swap request another guest sends me, as soon as it
  /// shows up in the room (also after reconnecting), wherever I am in the app.
  Stream<SwapRequest> get swapPrompts => _swapPrompts.stream;
  final Set<String> _promptedSwaps = {};

  /// Another admin opened a room nearby or on this Wi-Fi, seen while the app
  /// is on screen. (With the app in the background or closed, Android's
  /// alert covers it; see [RoomWatch] and [Push].) Once per room; not for
  /// muted admins.
  Stream<({Member admin, String roomName})> get roomOpenedNearby => _roomOpenedNearby.stream;
  final StreamController<({Member admin, String roomName})> _roomOpenedNearby = StreamController.broadcast();
  final Set<String> _announcedRooms = {};

  /// Admins whose names the watch already knows (see [RoomWatch.learn]).
  final Set<String> _learnedAdmins = {};
  bool _onScreen = true;

  StreamSubscription<RoomEvent>? _sessionEvents;
  String? _lastActiveId;
  bool _seenState = false;
  LinkStatus? _lastLinkStatus;
  bool _wasBackgrounded = false;
  String? _roomMarkedSeen;

  int _failedLogins = 0;
  DateTime? _lockedUntil;

  static const _kId = 'member_id';
  static const _kName = 'member_name';
  static const _kRole = 'role';

  /// Per-device admin accounts from an earlier build; no longer used.
  static const _kOldAdminAccount = 'admin_account_v1';
  static const _kHosted = 'hosted_room_v1';
  static const _kLog = 'meeting_log_v1';
  static const _kMyMeetings = 'my_meetings_v1';
  static const _kRoomLog = 'room_log_v1';
  static const _kSavedRooms = 'saved_rooms_v1';
  static const _kMutedAdmins = 'muted_admins_v1';
  static const _kRoomAlerts = 'room_alerts_on';

  /// From the first build of room alerts, which went to followers only.
  static const _kOldFollowing = 'following_v1';
  static const _kCompletedCollapsed = 'completed_collapsed';
  static const _kSounds = 'sounds_on';
  static const _kAppearance = 'appearance';
  static const _maxSavedRooms = 8;

  /// Chimes for joining a queue and meetings starting or ending. Loaded by
  /// [loadSounds] at startup.
  final SoundEffects sounds = SoundEffects();

  bool get soundsOn => _prefs.getBool(_kSounds) ?? true;

  Future<void> setSoundsOn(bool on) async {
    sounds.enabled = on;
    await _prefs.setBool(_kSounds, on);
    notifyListeners();
  }

  /// System notifications for room events while the app is in the background.
  final Notifier notifier = Notifier();

  Future<void> loadNotifications() => notifier.init();

  /// Starts push notifications over the internet (see [Push]): room alerts
  /// from admins on the same Wi-Fi.
  Future<void> startPush() async {
    await Push.start();
    if (!Push.ready) return;
    Push.roomOpened.listen(_onRoomPushed);
    // Firebase gave this install its ID (on the first launch, a moment after
    // starting): the server can now send room alerts straight to it.
    Push.registered.listen((_) => unawaited(_syncWifiAlerts(force: true)));
    unawaited(_syncWifiAlerts());
    // Notices a move to another Wi-Fi while the app is open, and the
    // network's other internet addresses (cheap: it only asks the server
    // when this phone's Wi-Fi changes, or every 10 minutes).
    Timer.periodic(const Duration(minutes: 1), (_) {
      if (_onScreen) unawaited(_syncWifiAlerts());
    });
  }

  static const _kWifi = 'push_wifi_v1';

  /// Topics kept for one Wi-Fi: a network with more than one internet line
  /// reaches the server from each of them in turn.
  static const _maxWifiTopics = 4;

  String? _wifiCheckedOn;
  DateTime? _wifiCheckedAt;
  bool _syncingWifi = false;

  /// Asked to sync while a sync was running: once more after it, forced if
  /// any of those asks was.
  bool? _syncWifiAgain;

  /// Whether the server sends room alerts straight to this phone, as far as
  /// this run of the app knows (null: not known yet).
  bool? _sentStraightHere;

  /// Changes to the saved Wi-Fi, one at a time.
  Future<void> _wifiChanges = Future.value();

  Future<R> _changeWifi<R>(Future<R> Function() change) {
    final done = _wifiChanges.then((_) => change());
    _wifiChanges = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  /// The Wi-Fi this phone was last on ([Push.wifiTopic]): which one (its
  /// addresses' networks, e.g. "10.11.6"), the topics seen on it, most
  /// recent last, and whether this phone listens to them.
  ({String lan, List<String> topics, bool listening})? get _savedWifi {
    final raw = _prefs.getString(_kWifi);
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return (
        lan: j['lan'] as String,
        topics: [for (final t in j['topics'] as List) t as String],
        listening: j['listening'] as bool,
      );
    } catch (_) {
      return null;
    }
  }

  /// Saves the Wi-Fi's topics, listening to exactly those (when [listening])
  /// and leaving the rest. False if a topic couldn't be listened to: nothing
  /// is saved, so it's tried again next time.
  Future<bool> _saveWifi(String lan, List<String> topics, {required bool listening}) async {
    final old = _savedWifi;
    final had = old != null && old.listening ? old.topics.toSet() : <String>{};
    final want = listening ? topics.toSet() : <String>{};
    for (final t in want.difference(had)) {
      if (!await Push.listen(t)) return false;
    }
    for (final t in had.difference(want)) {
      await Push.stopListening(t);
    }
    await _prefs.setString(_kWifi, jsonEncode({'lan': lan, 'topics': topics, 'listening': listening}));
    return true;
  }

  /// This phone's Wi-Fi as it sees it: the /24 networks of its addresses
  /// (e.g. "10.11.6"), only to tell when it moves to another one. Null off
  /// Wi-Fi.
  Future<String?> _currentLan() async => lanKey(await lanIPv4Addresses());

  /// [topic] is how the Wi-Fi at [lan] reaches the server right now: kept
  /// with the others seen there (the oldest dropped past [_maxWifiTopics]),
  /// or starting afresh on a different Wi-Fi.
  Future<void> _learnWifiTopic(String lan, String topic) => _changeWifi(() async {
        final old = _savedWifi;
        final same = old != null && old.lan == lan;
        final all = [if (same) ...old.topics.where((t) => t != topic), topic];
        await _keepWifiTopics(lan, all, old: same ? old.topics : const []);
      });

  /// [shared] are the topics another phone on this Wi-Fi has seen (see
  /// [WifiTopics]). They only fill free places: what this phone saw itself
  /// comes first. Whether any were new.
  Future<bool> _learnSharedWifiTopics(WifiTopics shared) => _changeWifi(() async {
        final lan = await _currentLan();
        if (lan == null || !sameLan(lan, shared.lan)) return false;
        final old = _savedWifi;
        final had = old != null && old.lan == lan ? old.topics : const <String>[];
        final room = _maxWifiTopics - had.length;
        final extra = shared.topics.where((t) => !had.contains(t)).take(room < 0 ? 0 : room).toList();
        if (extra.isEmpty) return false;
        await _keepWifiTopics(lan, [...extra, ...had], old: had);
        return true;
      });

  /// Whether [shared] has nothing this phone could still take in.
  bool _knowsAll(WifiTopics shared) {
    final saved = _savedWifi;
    if (saved == null || !sameLan(saved.lan, shared.lan)) return false;
    return saved.topics.length >= _maxWifiTopics || shared.topics.every(saved.topics.contains);
  }

  /// What this phone passes on to others on its Wi-Fi.
  WifiTopics? get _wifiToShare {
    final saved = _savedWifi;
    return saved == null ? null : (lan: saved.lan, topics: saved.topics);
  }

  Future<void> _keepWifiTopics(String lan, List<String> all, {required List<String> old}) async {
    final topics = all.length > _maxWifiTopics ? all.sublist(all.length - _maxWifiTopics) : all;
    final saved = _savedWifi;
    final listening = signedIn && roomAlertsOn;
    if (saved != null && saved.lan == lan && saved.listening == listening && listEquals(saved.topics, topics)) {
      return;
    }
    if (await _saveWifi(lan, topics, listening: listening) && topics.any((t) => !old.contains(t))) {
      debugPrint('CallSlot: room alerts on this Wi-Fi now come through ${topics.length} address(es)');
    }
  }

  /// Keeps this phone listening for rooms opening on the Wi-Fi it's on (see
  /// [Push.wifiTopic]). On mobile data it keeps the last Wi-Fi's: that's
  /// where the rooms are. Stops listening when room alerts are off or no one
  /// is signed in.
  Future<void> _syncWifiAlerts({bool force = false}) async {
    if (!Push.ready) return;
    if (_syncingWifi) {
      // Something changed mid-sync (e.g. Firebase gave this install its ID):
      // sync again once this one's done, rather than miss it.
      _syncWifiAgain = force || (_syncWifiAgain ?? false);
      return;
    }
    _syncingWifi = true;
    try {
      var forced = force;
      while (true) {
        await _syncWifiOnce(force: forced);
        final again = _syncWifiAgain;
        if (again == null) break;
        _syncWifiAgain = null;
        forced = again;
      }
    } finally {
      _syncingWifi = false;
    }
  }

  Future<void> _syncWifiOnce({required bool force}) async {
    final listening = signedIn && roomAlertsOn;
    await _changeWifi(() async {
      final saved = _savedWifi;
      if (saved != null && saved.listening != listening) {
        await _saveWifi(saved.lan, saved.topics, listening: listening);
      }
    });
    if (!listening) {
      _wifiCheckedAt = null;
      // Nothing straight to this phone any more either.
      if (_sentStraightHere != false && await Push.forget()) _sentStraightHere = false;
      return;
    }
    final lan = await _currentLan();
    if (lan == null) return;
    final checked = _wifiCheckedAt;
    final fresh = checked != null && DateTime.now().difference(checked) < const Duration(minutes: 10);
    if (!force && fresh && lan == _wifiCheckedOn) return;
    final saved = _savedWifi;
    // The server remembers this phone on every topic of this Wi-Fi.
    final topic = await Push.wifiTopic(known: saved != null && saved.lan == lan ? saved.topics : const []);
    if (topic == null) return;
    _sentStraightHere = Push.installationId != null;
    await _learnWifiTopic(lan, topic);
    _wifiCheckedOn = lan;
    _wifiCheckedAt = DateTime.now();
  }

  /// A room opened on this Wi-Fi while the app is on screen: the same
  /// heads-up as one found nearby, unless that already happened.
  void _onRoomPushed(PushedRoom r) {
    if (r.admin.id == _memberId || r.roomId == _session?.roomId) return;
    _learn(r.admin);
    if (!alertsFor(r.admin.id) || !_announcedRooms.add(r.roomId)) return;
    unawaited(RoomWatch.markSeen(adminId: r.admin.id, roomId: r.roomId));
    _roomOpenedNearby.add((admin: r.admin, roomName: r.roomName));
  }

  /// The hosted room and the Wi-Fi it was last announced on, "room@lan".
  String? _announcedOn;

  /// The admin's room is open on a Wi-Fi it hasn't been announced on yet:
  /// just opened, or the phone joined a Wi-Fi (or moved to another) later.
  /// Hosting over Bluetooth only, people nearby hear about it that way.
  void _announceOnThisWifi(HostSession s) {
    final lan = s.lan;
    if (!Push.ready || lan == null || _announcedOn == '${s.roomId}@$lan') return;
    _announcedOn = '${s.roomId}@$lan';
    unawaited(_announceRoom(s, lan));
  }

  /// Tells phones on the Wi-Fi at [lan] that [s] opened (see
  /// [Push.announceRoom]), through every internet address this phone has
  /// seen the Wi-Fi use. Tries again for a few minutes if there's no
  /// internet yet, as long as the room is still open on that Wi-Fi.
  Future<void> _announceRoom(HostSession s, String lan) async {
    for (final wait in const [Duration.zero, Duration(seconds: 20), Duration(minutes: 1), Duration(minutes: 3)]) {
      await Future<void>.delayed(wait);
      if (!identical(_session, s) || s.lan != lan) return;
      final st = s.state;
      final saved = _savedWifi;
      final topic = await Push.announceRoom(
        admin: st.host,
        roomId: st.id,
        roomName: st.name,
        topics: saved != null && sameLan(saved.lan, lan) ? saved.topics : const [],
      );
      if (topic != null) {
        await _learnWifiTopic(lan, topic);
        return;
      }
    }
  }

  Future<void> loadSounds() async {
    sounds.enabled = soundsOn;
    await sounds.init();
  }

  /// Light, dark, or following the phone (the default).
  Appearance get appearance =>
      Appearance.values.asNameMap()[_prefs.getString(_kAppearance)] ?? Appearance.system;

  Future<void> setAppearance(Appearance a) async {
    if (a == appearance) return;
    await _prefs.setString(_kAppearance, a.name);
    notifyListeners();
  }

  /// The room's "Completed" list is folded away (remembered across rooms).
  bool get completedCollapsed => _prefs.getBool(_kCompletedCollapsed) ?? false;

  void toggleCompletedCollapsed() {
    _prefs.setBool(_kCompletedCollapsed, !completedCollapsed);
    notifyListeners();
  }

  bool get isAdmin => role == UserRole.admin;
  bool get signedIn => profile != null && role != null;

  Future<void> init() async {
    discovery.addListener(_followRoom);
    discovery.addListener(_onRoomsNearby);
    _prefs = await SharedPreferences.getInstance();
    _memberId = _prefs.getString(_kId) ?? newId(12);
    await _prefs.setString(_kId, _memberId);

    await _prefs.remove(_kOldAdminAccount);
    final name = _prefs.getString(_kName);
    if (name != null && name.trim().isNotEmpty) {
      profile = Member(id: _memberId, name: name);
      // Installs from before admin login simply carry on as guests.
      role = UserRole.values.asNameMap()[_prefs.getString(_kRole)] ?? UserRole.guest;
    }

    final log = _prefs.getString(_kLog);
    if (log != null) {
      try {
        meetingLog.load(MeetingLog.fromJson(jsonDecode(log) as List).records);
      } catch (_) {
        await _prefs.remove(_kLog);
      }
    }
    meetingLog.addListener(() => _prefs.setString(_kLog, jsonEncode(meetingLog.toJson())));

    final mine = _prefs.getString(_kMyMeetings);
    if (mine != null) {
      try {
        myMeetings.load(MeetingLog.fromJson(jsonDecode(mine) as List).records);
      } catch (_) {
        await _prefs.remove(_kMyMeetings);
      }
    }
    myMeetings.addListener(() => _prefs.setString(_kMyMeetings, jsonEncode(myMeetings.toJson())));

    final opened = _prefs.getString(_kRoomLog);
    if (opened != null) {
      try {
        roomLog.load(RoomLog.fromJson(jsonDecode(opened) as List).records);
      } catch (_) {
        await _prefs.remove(_kRoomLog);
      }
    }
    roomLog.addListener(() => _prefs.setString(_kRoomLog, jsonEncode(roomLog.toJson())));

    final rooms = _prefs.getString(_kSavedRooms);
    if (rooms != null) {
      try {
        savedRooms = [
          for (final r in jsonDecode(rooms) as List)
            if (r is Map) SavedRoom.fromJson(Map<String, dynamic>.from(r)),
        ];
      } catch (_) {
        await _prefs.remove(_kSavedRooms);
      }
    }

    await _prefs.remove(_kOldFollowing);
    final muted = _prefs.getString(_kMutedAdmins);
    if (muted != null) {
      try {
        mutedAdmins = [
          for (final m in jsonDecode(muted) as List)
            if (m is Map) Member.fromJson(Map<String, dynamic>.from(m)),
        ];
      } catch (_) {
        await _prefs.remove(_kMutedAdmins);
      }
    }
    // Also restarts the watch on every launch, in case Android dropped it.
    _syncWatch();

    final saved = _prefs.getString(_kHosted);
    if (saved != null) {
      try {
        final j = Map<String, dynamic>.from(jsonDecode(saved) as Map);
        final savedAt = DateTime.fromMillisecondsSinceEpoch((j['savedAt'] as num).toInt());
        if (DateTime.now().difference(savedAt) < const Duration(hours: 18)) {
          _resumableRoom = RoomState.fromJson(Map<String, dynamic>.from(j['room'] as Map));
        } else {
          await _prefs.remove(_kHosted);
        }
      } catch (_) {
        await _prefs.remove(_kHosted);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Who I am

  Future<void> saveProfile(String name) async {
    final member = Member(id: _memberId, name: name.trim());
    profile = member;
    await _prefs.setString(_kName, member.name);
    switch (_session) {
      case final HostSession s:
        s.updateSelf(member);
      case final ClientSession s:
        s.updateSelf(member);
    }
    notifyListeners();
    // Set up (or renamed): room alerts can run.
    _syncWatch();
    unawaited(_syncWifiAlerts(force: true));
  }

  Future<void> continueAsGuest(String name) async {
    await _setRole(UserRole.guest);
    await saveProfile(name);
  }

  /// Signs in as the admin, shown to guests as [name]. Returns an error to
  /// show, or null.
  Future<String?> loginAdmin({required String name, required String username, required String password}) async {
    final locked = _lockedUntil;
    if (locked != null && DateTime.now().isBefore(locked)) {
      final s = locked.difference(DateTime.now()).inSeconds + 1;
      return 'Too many attempts. Try again in $s s.';
    }
    if (!checkAdminCredentials(username, password)) {
      _failedLogins++;
      if (_failedLogins >= 5) {
        _failedLogins = 0;
        _lockedUntil = DateTime.now().add(const Duration(seconds: 30));
        return 'Too many attempts. Try again in 30 s.';
      }
      return 'Wrong username or password.';
    }
    _failedLogins = 0;
    _lockedUntil = null;
    await _setRole(UserRole.admin);
    await saveProfile(name);
    return null;
  }

  /// Signs out. An admin's room is closed for everyone.
  Future<void> logout() async {
    await leaveSession();
    role = null;
    await _prefs.remove(_kRole);
    notifyListeners();
    _syncWatch();
    unawaited(_syncWifiAlerts());
  }

  Future<void> _setRole(UserRole r) async {
    role = r;
    await _prefs.setString(_kRole, r.name);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Sessions

  Future<HostSession> hostRoom({
    String name = '',
    String emoji = '💬',
    String agenda = '',
    DateTime? availableFrom,
    int availableMinutes = 120,
    RoomState? restore,
  }) async {
    if (!isAdmin) throw StateError('Only admins can create rooms.');
    await leaveSession();
    final session = await HostSession.create(
      self: profile!,
      name: name,
      emoji: emoji,
      agenda: agenda,
      availableFrom: availableFrom,
      availableMinutes: availableMinutes,
      restore: restore,
      log: meetingLog,
      onPersist: _persistHosted,
      wifiTopics: () => _wifiToShare,
      onWifiTopics: _onSharedWifiTopics,
    );
    // A room left open when the app closed, given up for this one: it ends now.
    final left = _resumableRoom;
    if (left != null && left.id != session.state.id) roomLog.close(left.id, DateTime.now());
    _resumableRoom = null;
    if (restore == null && name.trim().isNotEmpty) {
      await _rememberRoom(SavedRoom(
        name: name.trim(),
        agenda: agenda.trim(),
        minutes: availableMinutes,
        usedAt: DateTime.now(),
      ));
    }
    _attach(session);
    unawaited(_askToRunUnrestrictedOnce());
    return session;
  }

  static const _kAskedBattery = 'asked_battery_v1';

  /// The first time this device hosts (or follows an admin), asks Android to
  /// let the app run without battery limits: phones like OnePlus close
  /// background apps even with the hosting service running, which would cut
  /// guests off, and Samsung's "sleeping apps" never get the room alert.
  /// Queued behind the notification and Bluetooth prompts.
  Future<void> _askToRunUnrestrictedOnce() async {
    if (!Platform.isAndroid || (_prefs.getBool(_kAskedBattery) ?? false)) return;
    if (!await BackgroundHosting.batteryRestricted()) return;
    await _prefs.setBool(_kAskedBattery, true);
    await PermissionGate.run(BackgroundHosting.askToRunUnrestricted);
  }

  /// Keeps [room] at the top of [savedRooms], replacing one of the same name.
  Future<void> _rememberRoom(SavedRoom room) async {
    savedRooms = [room, ...savedRooms.where((r) => r.key != room.key)].take(_maxSavedRooms).toList();
    await _prefs.setString(_kSavedRooms, jsonEncode([for (final r in savedRooms) r.toJson()]));
    notifyListeners();
  }

  /// Alerts when someone opens a room nearby, even with the app closed. On
  /// unless turned off in the profile.
  bool get roomAlertsOn => _prefs.getBool(_kRoomAlerts) ?? true;

  bool isMuted(String adminId) => mutedAdmins.any((m) => m.id == adminId);

  /// Whether this person hears when [adminId] opens a room.
  bool alertsFor(String adminId) => roomAlertsOn && !isMuted(adminId);

  Future<void> setRoomAlertsOn(bool on) async {
    await _prefs.setBool(_kRoomAlerts, on);
    notifyListeners();
    _syncWatch();
    unawaited(_syncWifiAlerts(force: true));
  }

  /// Stops (or restores) alerts for when [admin] opens a room nearby.
  Future<void> setMuted(Member admin, bool muted) async {
    if (admin.id == _memberId || muted == isMuted(admin.id)) return;
    mutedAdmins = [
      for (final m in mutedAdmins) if (m.id != admin.id) m,
      if (muted) admin,
    ];
    await _prefs.setString(_kMutedAdmins, jsonEncode([for (final m in mutedAdmins) m.toJson()]));
    notifyListeners();
    _syncWatch();
  }

  /// Tells the watch whether to run and whom to skip. Runs once someone has
  /// set up the app, unless they turned alerts off.
  void _syncWatch() => unawaited(RoomWatch.configure(
        enabled: signedIn && roomAlertsOn,
        selfId: _memberId,
        muted: [for (final m in mutedAdmins) m.id],
      ));

  /// So alerts about [admin]'s rooms can name them.
  void _learn(Member admin) {
    if (admin.id == _memberId || admin.name.trim().isEmpty) return;
    if (_learnedAdmins.add('${admin.id}|${admin.name}')) unawaited(RoomWatch.learn(admin));
  }

  Future<void> forgetRoom(SavedRoom room) async {
    savedRooms = [for (final r in savedRooms) if (r.key != room.key) r];
    await _prefs.setString(_kSavedRooms, jsonEncode([for (final r in savedRooms) r.toJson()]));
    notifyListeners();
  }

  ClientSession joinRoom({
    required List<Uri> candidates,
    required String name,
    required String emoji,
    String? roomId,
    Peripheral? bluetooth,
  }) {
    final current = _session;
    if (current is ClientSession &&
        roomId != null &&
        current.roomId == roomId &&
        current.status != LinkStatus.ended &&
        current.status != LinkStatus.failed) {
      return current;
    }
    unawaited(leaveSession());
    final session = ClientSession(
      self: profile!,
      candidates: candidates,
      displayName: name,
      displayEmoji: emoji,
      roomId: roomId,
      bluetooth: bluetooth,
      wifiTopics: () => _wifiToShare,
    );
    _attach(session);
    session.connect();
    // Room alerts (and staying in touch with the room) need the app to be
    // allowed to run in the background on some phones.
    unawaited(_askToRunUnrestrictedOnce());
    return session;
  }

  /// Leave the current room. A host closes the room for everyone unless
  /// [end] is false (used when the app is shutting down).
  Future<void> leaveSession({bool end = true}) async {
    final s = _session;
    if (s == null) return;
    _session = null;
    _lostRoomCheck?.cancel();
    _lostRoomCheck = null;
    s.removeListener(_onSessionChanged);
    await _sessionEvents?.cancel();
    _sessionEvents = null;
    _lastActiveId = null;
    _seenState = false;
    _lastLinkStatus = null;
    _promptedSwaps.clear();
    // Ended for everyone: history shows it closing now.
    if (end && s is HostSession) roomLog.close(s.state.id, DateTime.now());
    notifyListeners();
    await s.close(end: end);
  }

  /// Forwarded from the app's lifecycle observer.
  void appLifecycleChanged(AppLifecycleState state) {
    // "Inactive" alone (the notification shade, a permission prompt, the app
    // switcher) isn't leaving the app. Stopping and restarting the Bluetooth
    // scan for each of those gets the app throttled: Android silently stops
    // delivering scan results after 5 starts in 30 s.
    if (state == AppLifecycleState.resumed) {
      discovery.setForeground(true);
      _onScreen = true;
      _onRoomsNearby();
      unawaited(_syncWifiAlerts());
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      discovery.setForeground(false);
      _onScreen = false;
    }
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _wasBackgrounded = true;
      case AppLifecycleState.resumed:
        final s = _session;
        if (_wasBackgrounded && s is HostSession) {
          // iOS may have reclaimed the server socket / Bonjour record while
          // suspended; Apple's guidance is to re-register on return.
          unawaited(s.recover(reannounce: Platform.isIOS));
        }
        _wasBackgrounded = false;
      default:
        break;
    }
  }

  /// When the room we're in shows up at a new address (the host changed
  /// networks) or nearby over Bluetooth, hand that to the connection so it
  /// can reconnect there.
  void _followRoom() {
    final s = _session;
    if (s is! ClientSession) return;
    final id = s.roomId;
    if (id == null) return;
    final room = discovery.roomById(id);
    if (room == null || room.port <= 0) return;
    if (!room.onNetwork && !room.nearby) return;
    s.updateCandidates(room.onNetwork ? room.wsCandidates : const [], bluetooth: room.nearby ? room.bluetooth : null);
    // Gave up on it as gone, but here it is again: rejoin on our own.
    if (s.status == LinkStatus.failed && s.lostRoom) s.retry();
  }

  /// Rooms nearby changed. Learns their admins' names (for alerts with the
  /// app closed), and while the app is on screen says once per room that
  /// its admin is available, telling the watch it's been seen so Android
  /// doesn't alert about it again later.
  void _onRoomsNearby() {
    final current = _session?.roomId;
    for (final room in discovery.rooms) {
      if (room.hostId.isEmpty || room.hostId == _memberId) continue;
      final admin = Member(id: room.hostId, name: room.hostName);
      _learn(admin);
      final wifi = room.wifi;
      if (wifi != null && room.onNetwork) _onSharedWifiTopics(wifi);
      if (!_onScreen || !alertsFor(admin.id) || room.id == current || !_announcedRooms.add(room.id)) continue;
      unawaited(RoomWatch.markSeen(adminId: admin.id, roomId: room.id));
      _roomOpenedNearby.add((admin: admin, roomName: room.name));
    }
  }

  /// Room-alert topics from another phone on this Wi-Fi: an admin's room
  /// this phone can see, or a guest in this phone's room.
  void _onSharedWifiTopics(WifiTopics shared) {
    if (!Push.ready || _knowsAll(shared)) return;
    unawaited(_learnSharedWifiTopics(shared).then((added) {
      // For the server too, so rooms are sent straight here through them.
      if (added) unawaited(_syncWifiAlerts(force: true));
    }));
  }

  /// Whether [room] is this admin's own: the one being hosted, or the one
  /// left open when the app closed (see [resumableRoom]), which can still
  /// be advertised for a while though no one answers. Never someone else's
  /// room to join as a guest.
  bool isOwnRoom(DiscoveredRoom room) =>
      room.hostId == _memberId ||
      (_resumableRoom != null && room.id == _resumableRoom!.id) ||
      (_session is HostSession && room.id == _session!.roomId);

  Future<void> discardResumable() async {
    final left = _resumableRoom;
    if (left != null) roomLog.close(left.id, DateTime.now());
    _resumableRoom = null;
    await _prefs.remove(_kHosted);
    notifyListeners();
  }

  void _attach(RoomSession s) {
    // Opening or joining a room is when notifications start to matter.
    unawaited(notifier.requestPermission());
    _session = s;
    s.addListener(_onSessionChanged);
    _sessionEvents = s.events.listen(_events.add);
    _lostRoomCheck?.cancel();
    if (s is ClientSession) {
      _lostRoomCheck = Timer.periodic(const Duration(seconds: 10), (_) => _checkLostRoom());
    }
    _onSessionChanged();
    notifyListeners();
  }

  Timer? _lostRoomCheck;

  /// A guest cut off for this long while the room is nowhere to be seen
  /// (not on the network, not nearby over Bluetooth) stops reconnecting.
  static const Duration _giveUpAfter = Duration(seconds: 90);

  /// A room that ends can only tell the guests connected at that moment. One
  /// that was cut off (the admin switched networks, walked out of range…)
  /// would otherwise show "Reconnecting…" forever. If the room has vanished
  /// from both Wi-Fi and Bluetooth for a while, say it may have ended;
  /// [_followRoom] picks it up again if it reappears.
  void _checkLostRoom() {
    final s = _session;
    if (s is! ClientSession || s.status != LinkStatus.reconnecting) return;
    if (s.cutOffFor < _giveUpAfter || _roomInSight(s)) return;
    s.giveUp();
  }

  bool _roomInSight(ClientSession s) {
    final id = s.roomId;
    final room = id == null ? null : discovery.roomById(id);
    return room != null && (room.onNetwork || room.nearby);
  }

  void _persistHosted(RoomState? state) {
    if (state == null) {
      _prefs.remove(_kHosted);
    } else {
      _prefs.setString(
        _kHosted,
        jsonEncode({'savedAt': DateTime.now().millisecondsSinceEpoch, 'room': state.toJson()}),
      );
    }
  }

  void _onSessionChanged() {
    final s = _session;
    final link = s?.status;
    if (s is ClientSession && link == LinkStatus.reconnecting && _lastLinkStatus != link) {
      // Dropped: the host may have moved networks. Look for it now, and use
      // anything already known about its whereabouts.
      discovery.searchNow();
      _followRoom();
    }
    _lastLinkStatus = link;
    if (s is ClientSession && s.status == LinkStatus.ended) {
      // Host closed the room. The room screen keeps its own reference to show
      // the "room ended" card; the app-level session can go.
      scheduleMicrotask(leaveSession);
      return;
    }
    final st = s?.state;
    if (s == null || st == null) return;
    if (s is HostSession) {
      _announceOnThisWifi(s);
      _recordRoom(st);
    }
    if (s is ClientSession) {
      _recordMine(s, st);
      // In the room already: no "they opened a room" alert for it later.
      if (_roomMarkedSeen != st.id) {
        _roomMarkedSeen = st.id;
        _announcedRooms.add(st.id);
        _learn(st.host);
        unawaited(RoomWatch.markSeen(adminId: st.host.id, roomId: st.id));
      }
      for (final r in st.swapsTo(s.selfId)) {
        if (_promptedSwaps.add(r.id)) _swapPrompts.add(r);
      }
    }
    final a = st.active;
    final mineNow = a != null && a.member.id == s.selfId ? a : null;
    // The admin just called me in. Not on the first sync: rejoining a room
    // where I'm already in a meeting shouldn't announce it again.
    if (mineNow != null && _seenState && _lastActiveId != mineNow.id) _turnCalls.add(mineNow);
    _lastActiveId = a?.id;
    _seenState = true;
  }
}

extension on AppController {
  /// Keeps the room being hosted in [roomLog] from the moment it opens, so
  /// it's in history even if no one joins.
  void _recordRoom(RoomState st) => roomLog.upsert(RoomRecord.fromState(st, before: roomLog.byId(st.id)));

  /// Keeps a guest's own finished meetings (and later edits to them) in
  /// [myMeetings], in this device's clock.
  void _recordMine(ClientSession s, RoomState st) {
    for (final e in st.history) {
      if (!e.isDone || e.member.id != s.selfId || e.startedAt == null || e.endedAt == null) continue;
      final prev = myMeetings.byId(e.id);
      if (prev != null && prev.note == e.note) continue;
      myMeetings.upsert(MeetingRecord.fromEntry(e, st, clockOffset: s.clockOffset));
    }
  }
}

/// Makes the [AppController] available to the widget tree.
class AppScope extends InheritedNotifier<AppController> {
  const AppScope({super.key, required AppController controller, required super.child})
      : super(notifier: controller);

  static AppController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  static AppController read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
