import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/background_hosting.dart';
import '../core/ids.dart';
import '../core/meeting_log.dart';
import '../core/room_engine.dart';
import '../core/room_watch.dart';
import '../models/meeting_record.dart';
import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'ble/ble_host.dart';
import 'discovery.dart' show fetchRoomInfo;
import 'net_utils.dart';
import 'room_link.dart';
import 'room_session.dart';

/// Runs the room: a small HTTP + WebSocket server on the local network,
/// advertised over Bonjour / mDNS so teammates on the same Wi-Fi find it,
/// and the same room over Bluetooth for anyone nearby (see [BleRoomHost]).
///
/// Only connections from private/local addresses are accepted. The device
/// hosting a room is the admin's: it alone can start and complete meetings.
class HostSession extends RoomSession {
  HostSession._(
    this._engine,
    this._self,
    this._onPersist,
    this._advertise,
    this._log,
    this._wifiTopics,
    this._onWifiTopics,
  ) {
    // Meetings already in a restored room were logged when they happened.
    for (final e in _engine.state.history) {
      _logged[e.id] = e;
    }
  }

  final RoomEngine _engine;
  Member _self;
  final void Function(RoomState? state)? _onPersist;
  final bool _advertise;

  /// Where completed meetings are kept across rooms (the admin's history).
  final MeetingLog? _log;

  /// Last version of each finished entry written to [_log].
  final Map<String, QueueEntry> _logged = {};

  /// This phone's room-alert topics (see [WifiTopics]), handed to guests on
  /// the same Wi-Fi in `/info`.
  final WifiTopics? Function()? _wifiTopics;

  /// Topics a guest on the same Wi-Fi passed on when it joined.
  final void Function(WifiTopics topics)? _onWifiTopics;

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  Timer? _netTimer;

  /// Fires when the admin's available time runs out.
  Timer? _timeUpTimer;

  /// The room over Bluetooth, while advertising.
  BleRoomHost? _ble;
  BleRoomHost? get bluetooth => _ble;

  /// `addresses@port` last published in the Bonjour record.
  String? _announced;

  /// Serialises Bonjour re-announcements.
  Future<void> _broadcastOp = Future.value();
  Future<void>? _rebinding;
  final Map<RoomLink, Member?> _clients = {};
  final StreamController<RoomEvent> _events = StreamController.broadcast();
  LinkStatus _status = LinkStatus.connecting;
  bool _closed = false;

  /// Private IPv4 addresses teammates can use to join manually.
  List<String> addresses = const [];

  /// The Wi-Fi this phone is on ([lanKey]), null if none. Kept up to date
  /// while the room is open, like [addresses].
  String? get lan => _lan;
  String? _lan;

  /// On a Wi-Fi (or Ethernet, or this phone's own hotspot) network where
  /// guests can find the room. Mobile data doesn't count: guests can't reach
  /// the room over it.
  bool onLocalNetwork = false;
  /// Kept separately: `HttpServer.port` throws once the socket is gone.
  int get port => _port;
  int _port = 0;

  static Future<HostSession> create({
    required Member self,
    String name = '',
    String emoji = '💬',
    String meetingWith = '',
    String agenda = '',
    DateTime? availableFrom,
    int availableMinutes = 120,
    RoomState? restore,
    MeetingLog? log,
    void Function(RoomState? state)? onPersist,
    WifiTopics? Function()? wifiTopics,
    void Function(WifiTopics topics)? onWifiTopics,
    bool advertise = true,
  }) async {
    final now = DateTime.now();
    if (restore == null && availableFrom != null && availableFrom.isBefore(now.subtract(RoomEngine.startGrace))) {
      throw ArgumentError('That start time has already passed.');
    }
    final initial = restore?.copyWith(host: self) ??
        RoomState(
          id: newId(),
          name: name,
          emoji: emoji,
          meetingWith: meetingWith,
          agenda: agenda.trim(),
          host: self,
          createdAt: now,
          availableFrom: availableFrom ?? now,
          availableMinutes: availableMinutes,
        );
    final session = HostSession._(
      RoomEngine(initial, now: now),
      self,
      onPersist,
      advertise,
      log,
      wifiTopics,
      onWifiTopics,
    );
    await session._start();
    return session;
  }

  @override
  RoomState get state => _engine.state;
  @override
  LinkStatus get status => _status;
  @override
  Member get self => _self;
  @override
  bool get isHost => true;
  @override
  Stream<RoomEvent> get events => _events.stream;
  @override
  String get roomId => state.id;
  @override
  String get displayName => state.name;
  @override
  String get displayEmoji => state.emoji;

  Future<void> _start() async {
    await _bind();
    addresses = await localIPv4Addresses();
    _lan = lanKey(await lanIPv4Addresses());
    onLocalNetwork = _lan != null;
    if (_advertise) {
      await _announce();
      try {
        await WakelockPlus.enable();
      } catch (_) {}
      // So guests can still join with the app in the background.
      await BackgroundHosting.start(state.name);
      // Guests within Bluetooth range find the room even off this network,
      // and those following this admin hear about it with the app closed.
      final ble = BleRoomHost(
        info: _info,
        onLink: _attach,
        tag: RoomWatch.advertisement(adminId: state.host.id, roomId: state.id),
      );
      _ble = ble;
      ble.addListener(notifyListeners);
      unawaited(ble.start());
    }
    // Switching Wi-Fi doesn't restart the room, so keep the addresses we hand
    // out (Invite sheet, Bonjour record) in step with the current network.
    // The same tick backs up the timer that says when time is up.
    _netTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_checkNetwork());
      _checkTime();
    });
    _armTimeUp();
    _status = LinkStatus.live;
    _persist();
    notifyListeners();
  }

  /// Listens on every interface, so the room keeps answering on whatever
  /// network the device moves to. Prefers the [previous] port, then
  /// [kPreferredPort] (the one the subnet scan probes), then any free port.
  Future<void> _bind({int previous = 0}) async {
    for (final p in <int>{if (previous > 0) previous, kPreferredPort, 0}) {
      try {
        final server = await HttpServer.bind(InternetAddress.anyIPv4, p);
        _server = server;
        _port = server.port;
        server.listen(
          _onRequest,
          onError: (Object e) => debugPrint('CallSlot server error: $e'),
          onDone: () {
            // Stopped without us asking, e.g. iOS reclaimed the socket.
            if (!_closed && identical(_server, server)) unawaited(_rebind());
          },
        );
        return;
      } on SocketException {
        if (p == 0) rethrow;
      }
    }
  }

  /// Replaces the listening socket, keeping the port when possible. Guests'
  /// WebSockets are detached from it, so live connections aren't affected.
  Future<void> _rebind() => _rebinding ??= () async {
        final old = _server;
        final oldPort = port;
        _server = null;
        try {
          await old?.close().timeout(const Duration(seconds: 1));
        } catch (_) {}
        try {
          await _bind(previous: oldPort);
        } catch (e) {
          debugPrint('CallSlot: could not reopen the room server ($e)');
        }
        if (_closed) await _server?.close(force: true);
      }()
          .whenComplete(() => _rebinding = null);

  /// Call when the app returns to the foreground. iOS can reclaim a suspended
  /// app's listening socket and Bonjour registration, so make sure the room
  /// still answers, and re-announce it when [reannounce] is set.
  Future<void> recover({bool reannounce = false}) async {
    if (_closed) return;
    final p = port;
    final info = p > 0
        ? await fetchRoomInfo(infoUri('127.0.0.1', p), timeout: const Duration(seconds: 1))
        : null;
    if (info?['id'] != state.id && !_closed) await _rebind();
    await _checkNetwork(reannounce: reannounce);
  }

  String get _announceKey => '${addresses.join(',')}@$port';

  /// Picks up a new network (or port): refreshes [addresses] and re-announces.
  Future<void> _checkNetwork({bool reannounce = false}) async {
    if (_closed) return;
    final now = await localIPv4Addresses();
    final lan = lanKey(await lanIPv4Addresses());
    if (_closed) return;
    _lan = lan;
    if (!listEquals(now, addresses) || (lan != null) != onLocalNetwork) {
      addresses = now;
      onLocalNetwork = lan != null;
      notifyListeners();
    }
    if (_advertise && (reannounce || _announced != _announceKey)) {
      await _announce(force: reannounce);
    }
  }

  /// (Re)publishes the Bonjour record with the current addresses and port.
  Future<void> _announce({bool force = false}) => _broadcastOp = _broadcastOp.then((_) async {
        if (_closed || port == 0) return;
        if (!force && _broadcast != null && _announced == _announceKey) return;
        final old = _broadcast;
        _broadcast = null;
        if (old != null) {
          try {
            await old.stop();
          } catch (_) {}
          // Let the OS withdraw the old record so the name is free again.
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (_closed) return;
        }
        _announced = _announceKey;
        try {
          final st = state;
          final broadcast = BonsoirBroadcast(
            service: BonsoirService(
              name: 'CallSlot ${st.id}',
              type: kServiceType,
              port: port,
              attributes: {
                'id': st.id,
                'n': st.name,
                'e': st.emoji,
                'w': st.meetingWith,
                'ag': st.agenda,
                'h': st.host.name,
                // Whose room it is, before its details can be read: an
                // admin's own phone mustn't take it for someone else's.
                'hid': st.host.id,
                'ip': addresses.join(','),
                'v': '$kProtocolVersion',
              },
            ),
          );
          await broadcast.initialize();
          await broadcast.start();
          if (_closed) {
            await broadcast.stop();
            return;
          }
          _broadcast = broadcast;
        } catch (e) {
          debugPrint('CallSlot: Bonjour broadcast unavailable ($e). Manual join still works.');
        }
      });

  /// Connects a guest the way Bluetooth does (tests only).
  @visibleForTesting
  void debugAttach(RoomLink link) => _attach(link);

  /// Simulates the OS taking the listening socket away (tests only).
  @visibleForTesting
  Future<void> debugDropListener() async => _server?.close();

  /// Update the host's own profile (name) everywhere.
  void updateSelf(Member member) {
    _self = member;
    _engine.setOnline([member, ..._clients.values.whereType<Member>()]);
    _changed();
  }

  // ---------------------------------------------------------------------------
  // HTTP / WebSocket

  Future<void> _onRequest(HttpRequest req) async {
    final remote = req.connectionInfo?.remoteAddress;
    if (remote == null || !isPrivateAddress(remote)) {
      req.response.statusCode = HttpStatus.forbidden;
      await req.response.close();
      return;
    }
    try {
      switch (req.uri.path) {
        case '/ws' when WebSocketTransformer.isUpgradeRequest(req):
          _attach(WebSocketLink(await WebSocketTransformer.upgrade(req)));
        case '/info':
          req.response.headers.contentType = ContentType.json;
          // Only over the network: Bluetooth reaches people who may not be
          // on this Wi-Fi.
          req.response.write(jsonEncode({..._info(), 'wifi': ?_wifiForGuests()}));
          await req.response.close();
        default:
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
      }
    } catch (e) {
      debugPrint('CallSlot request error: $e');
    }
  }

  void _attach(RoomLink link) {
    if (_closed) {
      unawaited(link.close());
      return;
    }
    _clients[link] = null;
    link.listen((data) => _onClientMessage(link, data), onDone: () => _drop(link));
  }

  void _onClientMessage(RoomLink ws, String data) {
    final Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      return;
    }
    if (msg['t'] == 'hello') {
      final Member member;
      try {
        member = Member.fromJson(Map<String, dynamic>.from(msg['member'] as Map));
      } catch (_) {
        return;
      }
      final version = (msg['v'] as num?)?.toInt() ?? 1;
      if (version < kProtocolVersion) {
        _reject(ws, 'Update Call Slot to join this room');
        return;
      }
      if (member.id == _self.id) {
        // Admin powers come from the host's own id: never let a guest claim it.
        _reject(ws, 'You can’t join your own room from another device');
        return;
      }
      final wanted = msg['room'];
      if (wanted is String && wanted.isNotEmpty && wanted != state.id) {
        // A guest still trying to get back into a room this device ended
        // (it was cut off at the time, so it never heard). Tell it so,
        // rather than quietly letting it into this one.
        _reject(ws, 'That room has ended');
        return;
      }
      if (ws.transport == RoomTransport.wifi) _takeWifiTopics(msg['wifi']);
      final wasOnline = _engine.isOnline(member.id);
      _clients[ws] = member;
      _refreshOnline();
      _changed();
      if (!wasOnline) {
        _emit(RoomEvent(
          kind: 'presence',
          title: '${member.firstName} entered the room',
          actorId: member.id,
        ));
      }
      return;
    }
    final member = _clients[ws];
    if (member == null) return; // Must say hello first.
    if (msg['t'] == 'get_history') {
      // Meeting history is the admin's alone; no guest is ever sent it.
      _safeAdd(ws, jsonEncode({'t': 'error', 'message': 'Only the admin can see meeting history.'}));
      return;
    }
    _handle(member.id, msg, replyTo: ws);
  }

  /// This phone's room-alert topics, if they're for the Wi-Fi it's on.
  Map<String, Object>? _wifiForGuests() {
    final w = _wifiTopics?.call();
    return w != null && sameLan(w.lan, _lan) ? wifiTopicsJson(w) : null;
  }

  /// Topics a guest passed on in its hello, if they're for this Wi-Fi.
  void _takeWifiTopics(Object? json) {
    final w = wifiTopicsFrom(json);
    if (w != null && sameLan(w.lan, _lan)) _onWifiTopics?.call(w);
  }

  void _reject(RoomLink ws, String message) {
    _safeAdd(ws, jsonEncode({'t': 'error', 'message': message}));
    _safeAdd(ws, jsonEncode({'t': 'closed'}));
    _clients.remove(ws);
    unawaited(ws.close());
  }

  /// Copies finished meetings (and later edits, like a guest's name) into
  /// the admin's long-term history.
  void _syncLog() {
    final log = _log;
    if (log == null) return;
    final st = state;
    for (final e in st.history) {
      if (!e.isDone || e.startedAt == null || e.endedAt == null) continue;
      final prev = _logged[e.id];
      if (prev != null && prev.note == e.note && prev.member.name == e.member.name) continue;
      _logged[e.id] = e;
      log.upsert(MeetingRecord.fromEntry(e, st));
    }
  }

  void _drop(RoomLink ws) {
    final member = _clients.remove(ws);
    if (member == null || _closed) return;
    _refreshOnline();
    _changed();
  }

  void _refreshOnline() {
    final members = <String, Member>{_self.id: _self};
    for (final m in _clients.values) {
      if (m != null) members[m.id] = m;
    }
    _engine.setOnline(members.values);
  }

  // ---------------------------------------------------------------------------
  // Actions

  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) =>
      _handle(_self.id, {...payload, 't': type});

  void _handle(String actorId, Map<String, dynamic> msg, {RoomLink? replyTo}) {
    if (_closed) return;
    final result = _engine.apply(actorId, msg, DateTime.now());
    if (result.error != null) {
      if (replyTo != null) {
        _safeAdd(replyTo, jsonEncode({'t': 'error', 'message': result.error}));
      } else if (!_events.isClosed) {
        _events.add(RoomEvent(kind: 'error', title: result.error!));
      }
    }
    if (result.changed) _changed();
    for (final e in result.events) {
      _emit(e);
    }
  }

  /// Announces the end of the admin's available time (see
  /// [RoomEngine.checkTime]) to everyone, the admin included.
  void _checkTime() {
    if (_closed) return;
    for (final e in _engine.checkTime(DateTime.now()).events) {
      _emit(e);
    }
  }

  /// Times [_checkTime] for the next moment something is due: the next
  /// over-time reminder for the meeting in progress, or the window ending.
  /// Anything already due is announced now (each only once).
  void _armTimeUp() {
    _timeUpTimer?.cancel();
    _timeUpTimer = null;
    if (_closed) return;
    _checkTime();
    final now = DateTime.now();
    DateTime? next;
    for (final t in [state.availableUntil, ?_engine.nextOverTimeAt]) {
      if (t.isAfter(now) && (next == null || t.isBefore(next))) next = t;
    }
    if (next == null) return;
    _timeUpTimer = Timer(next.difference(now) + const Duration(milliseconds: 50), _armTimeUp);
  }

  void _changed() {
    final payload = jsonEncode({
      't': 'state',
      'now': DateTime.now().millisecondsSinceEpoch,
      'room': _engine.state.toJson(),
    });
    _clients.forEach((ws, member) {
      if (member != null) _safeAdd(ws, payload);
    });
    _syncLog();
    _persist();
    _armTimeUp();
    notifyListeners();
  }

  void _emit(RoomEvent e) {
    final payload = jsonEncode({'t': 'event', ...e.toJson()});
    _clients.forEach((ws, member) {
      if (member != null) _safeAdd(ws, payload);
    });
    if (!_events.isClosed) _events.add(e);
  }

  void _safeAdd(RoomLink ws, String payload) => ws.send(payload);

  void _persist() {
    if (!_closed) _onPersist?.call(_engine.state);
  }

  Map<String, dynamic> _info() {
    final st = state;
    final a = st.active;
    final next = st.waiting.firstOrNull;
    final now = DateTime.now();
    return {
      'id': st.id,
      'name': st.name,
      'emoji': st.emoji,
      'with': st.meetingWith,
      'agenda': st.agenda,
      'host': st.host.toJson(),
      'online': [for (final m in st.online) m.toJson()],
      'active': a == null
          ? null
          : {
              'name': a.member.name,
              'id': a.member.id,
              'startedAt': a.startedAt!.millisecondsSinceEpoch,
            },
      'next': next?.member.name,
      'waiting': st.waiting.length,
      'from': st.availableFrom.millisecondsSinceEpoch,
      'until': st.availableUntil.millisecondsSinceEpoch,
      'left': st.minutesLeft(now),
      'now': now.millisecondsSinceEpoch,
      // Where a guest that found the room over Bluetooth can try Wi-Fi.
      'ips': addresses,
      'port': port,
    };
  }

  @override
  Future<void> close({bool end = true}) async {
    if (_closed) return;
    if (!end) _persist();
    _closed = true;
    final bye = jsonEncode({'t': 'closed'});
    for (final ws in _clients.keys.toList()) {
      _safeAdd(ws, bye);
      unawaited(ws.close());
    }
    _clients.clear();
    _netTimer?.cancel();
    _timeUpTimer?.cancel();
    final ble = _ble;
    _ble = null;
    if (ble != null) {
      ble.removeListener(notifyListeners);
      try {
        await ble.stop().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    try {
      await _broadcastOp.timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await _broadcast?.stop();
    } catch (_) {}
    try {
      await _rebinding?.timeout(const Duration(seconds: 2));
    } catch (_) {}
    await _server?.close(force: true);
    if (_advertise) {
      try {
        await WakelockPlus.disable();
      } catch (_) {}
      await BackgroundHosting.stop();
    }
    _status = LinkStatus.ended;
    if (end) _onPersist?.call(null);
    await _events.close();
  }
}
