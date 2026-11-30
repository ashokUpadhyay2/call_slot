import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/ids.dart';
import '../core/room_engine.dart';
import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'discovery.dart' show fetchRoomInfo;
import 'net_utils.dart';
import 'room_session.dart';

/// Runs the room: a small HTTP + WebSocket server on the local network,
/// advertised over Bonjour / mDNS so teammates on the same Wi-Fi find it.
///
/// Only connections from private/local addresses are accepted.
class HostSession extends RoomSession {
  HostSession._(this._engine, this._self, this._onPersist, this._advertise);

  final RoomEngine _engine;
  Member _self;
  final void Function(RoomState? state)? _onPersist;
  final bool _advertise;

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  Timer? _netTimer;

  /// `addresses@port` last published in the Bonjour record.
  String? _announced;

  /// Serialises Bonjour re-announcements.
  Future<void> _broadcastOp = Future.value();
  Future<void>? _rebinding;
  final Map<WebSocket, Member?> _clients = {};
  final StreamController<RoomEvent> _events = StreamController.broadcast();
  LinkStatus _status = LinkStatus.connecting;
  bool _closed = false;

  /// Private IPv4 addresses teammates can use to join manually.
  List<String> addresses = const [];
  /// Kept separately: `HttpServer.port` throws once the socket is gone.
  int get port => _port;
  int _port = 0;

  static Future<HostSession> create({
    required Member self,
    String name = '',
    String emoji = '💬',
    String meetingWith = '',
    RoomState? restore,
    void Function(RoomState? state)? onPersist,
    bool advertise = true,
  }) async {
    final initial = restore?.copyWith(host: self) ??
        RoomState(
          id: newId(),
          name: name,
          emoji: emoji,
          meetingWith: meetingWith,
          host: self,
          createdAt: DateTime.now(),
        );
    final session = HostSession._(RoomEngine(initial), self, onPersist, advertise);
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
    if (_advertise) {
      await _announce();
      try {
        await WakelockPlus.enable();
      } catch (_) {}
    }
    // Switching Wi-Fi doesn't restart the room, so keep the addresses we hand
    // out (Invite sheet, Bonjour record) in step with the current network.
    _netTimer = Timer.periodic(const Duration(seconds: 4), (_) => _checkNetwork());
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
    if (_closed) return;
    if (!listEquals(now, addresses)) {
      addresses = now;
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
                'h': st.host.name,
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
          _attach(await WebSocketTransformer.upgrade(req));
        case '/info':
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(_info()));
          await req.response.close();
        default:
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
      }
    } catch (e) {
      debugPrint('CallSlot request error: $e');
    }
  }

  void _attach(WebSocket ws) {
    if (_closed) {
      ws.close();
      return;
    }
    ws.pingInterval = const Duration(seconds: 4);
    _clients[ws] = null;
    ws.listen(
      (data) => _onClientMessage(ws, data),
      onDone: () => _drop(ws),
      onError: (_) => _drop(ws),
      cancelOnError: true,
    );
  }

  void _onClientMessage(WebSocket ws, dynamic data) {
    if (data is! String) return;
    final Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      return;
    }
    if (msg['t'] == 'hello') {
      final member = Member.fromJson(Map<String, dynamic>.from(msg['member'] as Map));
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
    _handle(member.id, msg, replyTo: ws);
  }

  void _drop(WebSocket ws) {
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

  void _handle(String actorId, Map<String, dynamic> msg, {WebSocket? replyTo}) {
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

  void _changed() {
    final payload = jsonEncode({
      't': 'state',
      'now': DateTime.now().millisecondsSinceEpoch,
      'room': _engine.state.toJson(),
    });
    _clients.forEach((ws, member) {
      if (member != null) _safeAdd(ws, payload);
    });
    _persist();
    notifyListeners();
  }

  void _emit(RoomEvent e) {
    final payload = jsonEncode({'t': 'event', ...e.toJson()});
    _clients.forEach((ws, member) {
      if (member != null) _safeAdd(ws, payload);
    });
    if (!_events.isClosed) _events.add(e);
  }

  void _safeAdd(WebSocket ws, String payload) {
    try {
      ws.add(payload);
    } catch (_) {}
  }

  void _persist() {
    if (!_closed) _onPersist?.call(_engine.state);
  }

  Map<String, dynamic> _info() {
    final st = state;
    final a = st.active;
    final next = st.waiting.firstOrNull;
    return {
      'id': st.id,
      'name': st.name,
      'emoji': st.emoji,
      'with': st.meetingWith,
      'host': st.host.toJson(),
      'online': [for (final m in st.online) m.toJson()],
      'active': a == null
          ? null
          : {
              'name': a.member.name,
              'id': a.member.id,
              'startedAt': a.startedAt!.millisecondsSinceEpoch,
              'minutes': a.minutes,
            },
      'next': next?.member.name,
      'waiting': st.waiting.length,
      'freeAt': st.schedule(DateTime.now()).freeAt.millisecondsSinceEpoch,
      'now': DateTime.now().millisecondsSinceEpoch,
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
      unawaited(ws.close().catchError((_) {}));
    }
    _clients.clear();
    _netTimer?.cancel();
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
    }
    _status = LinkStatus.ended;
    if (end) _onPersist?.call(null);
    await _events.close();
  }
}
