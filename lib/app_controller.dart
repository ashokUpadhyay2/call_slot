import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/ids.dart';
import 'models/member.dart';
import 'models/room_event.dart';
import 'models/room_state.dart';
import 'net/client_session.dart';
import 'net/discovery.dart';
import 'net/host_session.dart';
import 'net/room_session.dart';

/// App-wide state: who I am, which room I'm in, and what's nearby.
class AppController extends ChangeNotifier {
  late final SharedPreferences _prefs;
  late final String _memberId;

  Member? profile;
  RoomSession? _session;
  RoomSession? get session => _session;

  /// A room this device was hosting when the app last closed.
  RoomState? resumableRoom;

  final DiscoveryService discovery = DiscoveryService();

  final StreamController<RoomEvent> _events = StreamController.broadcast();
  final StreamController<QueueEntry> _turnCalls = StreamController.broadcast();
  final StreamController<QueueEntry> _timeUp = StreamController.broadcast();

  /// Toast-worthy events from the current room.
  Stream<RoomEvent> get events => _events.stream;

  /// Fires when it becomes my turn after waiting behind someone.
  Stream<QueueEntry> get turnCalls => _turnCalls.stream;

  /// Fires once when my own session runs past its estimate.
  Stream<QueueEntry> get timeUp => _timeUp.stream;

  StreamSubscription<RoomEvent>? _sessionEvents;
  Timer? _watch;
  bool _wasMyTurn = false;
  bool _wasBehind = false;
  String? _timeUpNotified;
  LinkStatus? _lastLinkStatus;
  bool _wasBackgrounded = false;

  static const _kId = 'member_id';
  static const _kName = 'member_name';
  static const _kHosted = 'hosted_room_v1';

  Future<void> init() async {
    discovery.addListener(_followRoom);
    _prefs = await SharedPreferences.getInstance();
    _memberId = _prefs.getString(_kId) ?? newId(12);
    await _prefs.setString(_kId, _memberId);
    final name = _prefs.getString(_kName);
    if (name != null && name.trim().isNotEmpty) {
      profile = Member(id: _memberId, name: name);
    }
    final saved = _prefs.getString(_kHosted);
    if (saved != null) {
      try {
        final j = Map<String, dynamic>.from(jsonDecode(saved) as Map);
        final savedAt = DateTime.fromMillisecondsSinceEpoch((j['savedAt'] as num).toInt());
        if (DateTime.now().difference(savedAt) < const Duration(hours: 18)) {
          resumableRoom = RoomState.fromJson(Map<String, dynamic>.from(j['room'] as Map));
        } else {
          await _prefs.remove(_kHosted);
        }
      } catch (_) {
        await _prefs.remove(_kHosted);
      }
    }
  }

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

  // ---------------------------------------------------------------------------
  // Sessions

  Future<HostSession> hostRoom({
    String name = '',
    String emoji = '💬',
    String meetingWith = '',
    RoomState? restore,
  }) async {
    await leaveSession();
    final session = await HostSession.create(
      self: profile!,
      name: name,
      emoji: emoji,
      meetingWith: meetingWith,
      restore: restore,
      onPersist: _persistHosted,
    );
    resumableRoom = null;
    _attach(session);
    return session;
  }

  ClientSession joinRoom({
    required List<Uri> candidates,
    required String name,
    required String emoji,
    String? roomId,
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
    _watch?.cancel();
    _wasMyTurn = false;
    _wasBehind = false;
    _timeUpNotified = null;
    _lastLinkStatus = null;
    notifyListeners();
    await s.close(end: end);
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
  /// networks), hand it to the connection so it can reconnect there.
  void _followRoom() {
    final s = _session;
    if (s is! ClientSession) return;
    final id = s.roomId;
    if (id == null) return;
    final room = discovery.roomById(id);
    if (room == null || room.lastGoodHost == null || room.port <= 0) return;
    s.updateCandidates(room.wsCandidates);
  }

  Future<void> discardResumable() async {
    resumableRoom = null;
    await _prefs.remove(_kHosted);
    notifyListeners();
  }

  void _attach(RoomSession s) {
    _session = s;
    s.addListener(_onSessionChanged);
    _sessionEvents = s.events.listen(_events.add);
    _watch = Timer.periodic(const Duration(seconds: 1), (_) => _checkTimeUp());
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
    final mine = st.entryOf(s.selfId);
    final myTurn = mine != null && st.upNext?.id == mine.id;
    if (myTurn && !_wasMyTurn && _wasBehind) _turnCalls.add(mine);
    _wasMyTurn = myTurn;
    _wasBehind = mine != null && mine.isWaiting && !myTurn;
  }

  void _checkTimeUp() {
    final s = _session;
    final a = s?.state?.active;
    if (s == null || a == null || a.member.id != s.selfId) return;
    if (_timeUpNotified == a.id) return;
    final end = a.plannedEnd;
    if (end != null && s.now().isAfter(end)) {
      _timeUpNotified = a.id;
      _timeUp.add(a);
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
