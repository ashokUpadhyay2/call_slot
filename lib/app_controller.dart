import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/admin_auth.dart';
import 'core/ids.dart';
import 'core/meeting_log.dart';
import 'core/notifications.dart';
import 'core/sounds.dart';
import 'models/meeting_record.dart';
import 'models/member.dart';
import 'models/room_event.dart';
import 'models/room_state.dart';
import 'models/saved_room.dart';
import 'net/client_session.dart';
import 'net/discovery.dart';
import 'net/host_session.dart';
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

  /// Rooms the admin has opened before, most recent first.
  List<SavedRoom> savedRooms = const [];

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

  StreamSubscription<RoomEvent>? _sessionEvents;
  String? _lastActiveId;
  bool _seenState = false;
  LinkStatus? _lastLinkStatus;
  bool _wasBackgrounded = false;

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
  static const _kSavedRooms = 'saved_rooms_v1';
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
    String meetingWith = '',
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
      meetingWith: meetingWith,
      availableFrom: availableFrom,
      availableMinutes: availableMinutes,
      restore: restore,
      log: meetingLog,
      onPersist: _persistHosted,
    );
    _resumableRoom = null;
    if (restore == null && name.trim().isNotEmpty) {
      await _rememberRoom(SavedRoom(
        name: name.trim(),
        meetingWith: meetingWith.trim(),
        minutes: availableMinutes,
        usedAt: DateTime.now(),
      ));
    }
    _attach(session);
    return session;
  }

  /// Keeps [room] at the top of [savedRooms], replacing one of the same name.
  Future<void> _rememberRoom(SavedRoom room) async {
    savedRooms = [room, ...savedRooms.where((r) => r.key != room.key)].take(_maxSavedRooms).toList();
    await _prefs.setString(_kSavedRooms, jsonEncode([for (final r in savedRooms) r.toJson()]));
    notifyListeners();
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
    );
    _attach(session);
    session.connect();
    return session;
  }

  /// Leave the current room. A host closes the room for everyone unless
  /// [end] is false (used when the app is shutting down).
  Future<void> leaveSession({bool end = true}) async {
    final s = _session;
    if (s == null) return;
    _session = null;
    s.removeListener(_onSessionChanged);
    await _sessionEvents?.cancel();
    _sessionEvents = null;
    _lastActiveId = null;
    _seenState = false;
    _lastLinkStatus = null;
    _promptedSwaps.clear();
    notifyListeners();
    await s.close(end: end);
  }

  /// Plans the next meeting for someone already met. Goes through the room
  /// when the meeting is still in it, so the guest hears about it.
  void setNextMeeting(MeetingRecord record, String text) {
    final s = _session;
    if (s is HostSession && s.state.history.any((e) => e.id == record.id)) {
      s.send('set_next', {'id': record.id, 'text': text});
    } else {
      meetingLog.setNext(record.id, text.trim());
    }
  }

  /// Forwarded from the app's lifecycle observer.
  void appLifecycleChanged(AppLifecycleState state) {
    discovery.setForeground(state == AppLifecycleState.resumed);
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
  }

  Future<void> discardResumable() async {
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
    _onSessionChanged();
    notifyListeners();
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
    if (s is ClientSession) {
      _recordMine(s, st);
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
  /// Keeps a guest's own finished meetings (and the next meeting the admin
  /// plans for them later) in [myMeetings], in this device's clock.
  void _recordMine(ClientSession s, RoomState st) {
    for (final e in st.history) {
      if (!e.isDone || e.member.id != s.selfId || e.startedAt == null || e.endedAt == null) continue;
      final prev = myMeetings.byId(e.id);
      if (prev != null && prev.next == e.next && prev.note == e.note) continue;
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
