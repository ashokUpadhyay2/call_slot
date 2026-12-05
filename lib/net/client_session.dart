import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show Peripheral;
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'ble/ble_central.dart';
import 'net_utils.dart';
import 'room_link.dart';
import 'room_session.dart';

/// A guest's connection to a room hosted on another device, over Wi-Fi or,
/// when the room was found nearby, Bluetooth. Reconnects automatically if
/// the link blips or the host's app is briefly backgrounded.
class ClientSession extends RoomSession {
  ClientSession({
    required Member self,
    required List<Uri> candidates,
    required String displayName,
    required String displayEmoji,
    String? roomId,
    Peripheral? bluetooth,
    WifiTopics? Function()? wifiTopics,
  })  : _self = self,
        _candidates = [...candidates],
        _bluetooth = bluetooth,
        _displayName = displayName,
        _displayEmoji = displayEmoji,
        _roomId = roomId,
        _wifiTopics = wifiTopics;

  Member _self;
  final List<Uri> _candidates;

  /// The host's device over Bluetooth, when the room was seen nearby.
  Peripheral? _bluetooth;
  final String _displayName;
  final String _displayEmoji;
  String? _roomId;

  /// This phone's room-alert topics (see [WifiTopics]), passed on to the
  /// admin's phone when it's on the same Wi-Fi.
  final WifiTopics? Function()? _wifiTopics;

  RoomLink? _link;
  RoomState? _state;
  Duration _offset = Duration.zero;
  LinkStatus _status = LinkStatus.connecting;
  final StreamController<RoomEvent> _events = StreamController.broadcast();
  Timer? _retry;
  bool _closed = false;
  bool _connecting = false;
  bool _everLive = false;
  int _failures = 0;

  /// The last link that worked went over Bluetooth: try it first next time.
  bool _preferBluetooth = false;

  /// New addresses arrived mid-attempt: retry immediately instead of backing off.
  bool _kick = false;

  /// Since when the link has been down after having been live.
  DateTime? _cutOffSince;

  /// How long this guest has been cut off from the room (zero while live).
  Duration get cutOffFor => _cutOffSince == null ? Duration.zero : DateTime.now().difference(_cutOffSince!);

  /// Stopped retrying because the room can't be found any more (it most
  /// likely ended while this guest was cut off and couldn't be told).
  /// [retry] — or the room showing up again — starts over.
  bool get lostRoom => _lostRoom;
  bool _lostRoom = false;
  static const int _maxCandidates = 8;

  /// How long Wi-Fi gets to answer before Bluetooth is tried too.
  static const Duration _wifiHeadStart = Duration(milliseconds: 1500);

  @override
  RoomState? get state => _state;
  @override
  LinkStatus get status => _status;
  @override
  Member get self => _self;
  @override
  bool get isHost => false;
  @override
  Stream<RoomEvent> get events => _events.stream;
  @override
  Duration get clockOffset => _offset;
  @override
  String? get roomId => _roomId;
  @override
  String get displayName => _state?.name ?? _displayName;
  @override
  String get displayEmoji => _state?.emoji ?? _displayEmoji;
  @override
  RoomTransport? get transport => _status == LinkStatus.live ? _link?.transport : null;

  /// The address that worked most recently.
  Uri? get address => _candidates.firstOrNull;

  Future<void> connect() async {
    if (_closed || _connecting) return;
    _connecting = true;
    try {
      final link = await _dial();
      if (_closed) {
        await link?.close();
        return;
      }
      if (link != null) {
        _preferBluetooth = link.transport == RoomTransport.bluetooth;
        _attach(link);
        return;
      }
      _failures++;
      final kicked = _kick;
      _kick = false;
      if (_lostRoom) {
        // Given up while this attempt was out: stay stopped.
        _setStatus(LinkStatus.failed);
        return;
      }
      if (!_everLive && _failures >= 3 && !kicked) {
        _setStatus(LinkStatus.failed);
        return;
      }
      _setStatus(_everLive ? LinkStatus.reconnecting : LinkStatus.connecting);
      _retry = Timer(
        kicked ? Duration.zero : Duration(milliseconds: (700 * _failures).clamp(700, 6000)),
        connect,
      );
    } finally {
      _connecting = false;
    }
  }

  /// Tries Wi-Fi and Bluetooth together, Wi-Fi with a head start (it's
  /// quicker and carries more), and keeps whichever connects first.
  Future<RoomLink?> _dial() {
    final done = Completer<RoomLink?>();
    var pending = 0;
    void offer(Future<RoomLink?> attempt) {
      pending++;
      attempt.then((link) {
        if (link == null) return;
        if (done.isCompleted || _closed) {
          unawaited(link.close());
        } else {
          done.complete(link);
        }
      }, onError: (_) {}).whenComplete(() {
        if (--pending == 0 && !done.isCompleted) done.complete(null);
      });
    }

    final ble = _bluetooth;
    final wifiFirst = !_preferBluetooth || ble == null;
    if (_candidates.isNotEmpty) {
      offer(wifiFirst ? _dialWifi() : _later(_dialWifi, done));
    }
    if (ble != null) {
      offer(wifiFirst && _candidates.isNotEmpty ? _later(() => _dialBluetooth(ble), done) : _dialBluetooth(ble));
    }
    if (pending == 0) done.complete(null);
    return done.future;
  }

  /// Runs [attempt] after the head start, unless something already connected.
  Future<RoomLink?> _later(Future<RoomLink?> Function() attempt, Completer<RoomLink?> done) async {
    await Future<void>.delayed(_wifiHeadStart);
    if (done.isCompleted || _closed) return null;
    return attempt();
  }

  Future<RoomLink?> _dialWifi() async {
    for (final uri in List.of(_candidates)) {
      if (_closed) return null;
      try {
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
        final ws = await WebSocket.connect(uri.toString(), customClient: client)
            .timeout(const Duration(seconds: 5));
        _candidates
          ..remove(uri)
          ..insert(0, uri);
        return WebSocketLink(ws);
      } catch (_) {
        // Try the next address.
      }
    }
    return null;
  }

  /// Stands in for the Bluetooth radio in tests.
  @visibleForTesting
  static Future<RoomLink> Function(Peripheral p)? debugDialBluetooth;

  Future<RoomLink?> _dialBluetooth(Peripheral p) async {
    try {
      final dial = debugDialBluetooth ?? BleCentral.instance.connect;
      return await dial(p).timeout(const Duration(seconds: 25));
    } catch (_) {
      return null;
    }
  }

  void retry() {
    if (_closed) return;
    _failures = 0;
    _lostRoom = false;
    _retry?.cancel();
    _setStatus(_everLive ? LinkStatus.reconnecting : LinkStatus.connecting);
    connect();
  }

  /// Stops reconnecting: the room has been gone from both Wi-Fi and
  /// Bluetooth for a while, so it most likely ended while this guest was cut
  /// off (a room that ends can only tell the guests connected right then).
  /// Shown as "the room may have ended", with a way to try again.
  void giveUp() {
    if (_closed || _link != null || _status != LinkStatus.reconnecting) return;
    _lostRoom = true;
    _retry?.cancel();
    _setStatus(LinkStatus.failed);
  }

  /// The room ended (or this device now hosts a different one).
  void _ended() {
    _closed = true;
    _retry?.cancel();
    final link = _link;
    _link = null;
    unawaited(link?.close());
    _setStatus(LinkStatus.ended);
  }

  /// Where the room was just seen: addresses (e.g. after the host moved to
  /// another network) and its device over Bluetooth. While cut off they're
  /// tried first, right away; while live they are kept for the next
  /// reconnect.
  void updateCandidates(List<Uri> fresh, {Peripheral? bluetooth}) {
    if (_closed) return;
    final newBle = bluetooth != null && bluetooth.uuid != _bluetooth?.uuid;
    if (bluetooth != null) _bluetooth = bluetooth;
    final live = _status == LinkStatus.live;
    final merged = <Uri>{
      if (live) ..._candidates,
      ...fresh,
      ..._candidates,
    }.take(_maxCandidates).toList();
    final newAddresses = !listEquals(merged, _candidates);
    if (!newAddresses && !newBle) return;
    _candidates
      ..clear()
      ..addAll(merged);
    if (_status == LinkStatus.reconnecting || _status == LinkStatus.connecting) {
      if (_connecting) {
        _kick = true;
      } else {
        _retry?.cancel();
        connect();
      }
    }
  }

  void updateSelf(Member member) {
    _self = member;
    _link?.send(jsonEncode({'t': 'hello', 'v': kProtocolVersion, 'member': member.toJson()}));
  }

  void _attach(RoomLink link) {
    _link = link;
    _kick = false;
    link.listen(_onData, onDone: () => _onDisconnected(link));
    link.send(jsonEncode({
      't': 'hello',
      'v': kProtocolVersion,
      'member': _self.toJson(),
      // Which room we mean: if the admin's device has moved on to another
      // room since, it says ours has ended instead of letting us in there.
      'room': ?_roomId,
      'wifi': ?_wifiForHost(link),
    }));
  }

  /// This phone's room-alert topics, when [link] reaches the admin's phone
  /// over the Wi-Fi they're for (the admin's own phone checks again).
  Map<String, Object>? _wifiForHost(RoomLink link) {
    final w = _wifiTopics?.call();
    final host = address?.host;
    if (w == null || host == null || link.transport != RoomTransport.wifi) return null;
    return sameLan(w.lan, lanKey([host])) ? wifiTopicsJson(w) : null;
  }

  void _onData(String data) {
    final Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      return;
    }
    switch (msg['t']) {
      case 'state':
        final room = RoomState.fromJson(Map<String, dynamic>.from(msg['room'] as Map));
        if (_roomId != null && room.id != _roomId) {
          // Reached the admin's device, but it hosts a different room now
          // (an older app that doesn't check which room we asked for).
          _ended();
          return;
        }
        final hostNow = (msg['now'] as num).toInt();
        _offset = Duration(milliseconds: hostNow - DateTime.now().millisecondsSinceEpoch);
        _state = room;
        _roomId ??= room.id;
        if (_status != LinkStatus.live) {
          _status = LinkStatus.live;
          _everLive = true;
          _failures = 0;
          _lostRoom = false;
          _cutOffSince = null;
        }
        notifyListeners();
      case 'event':
        if (!_events.isClosed) _events.add(RoomEvent.fromJson(msg));
      case 'error':
        if (!_events.isClosed) {
          _events.add(RoomEvent(kind: 'error', title: (msg['message'] as String?) ?? 'Something went wrong'));
        }
      case 'closed':
        _ended();
    }
  }

  void _onDisconnected(RoomLink link) {
    if (!identical(_link, link)) return;
    _link = null;
    if (_closed) return;
    if (_everLive) _cutOffSince ??= DateTime.now();
    _setStatus(_everLive ? LinkStatus.reconnecting : LinkStatus.connecting);
    _retry?.cancel();
    _retry = Timer(const Duration(milliseconds: 800), connect);
  }

  void _setStatus(LinkStatus s) {
    if (_status == s) return;
    _status = s;
    notifyListeners();
  }

  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    final link = _link;
    if (link == null || _status != LinkStatus.live) {
      if (!_events.isClosed) {
        _events.add(const RoomEvent(
          kind: 'error',
          title: 'Not connected',
          subtitle: 'Reconnecting to the room…',
        ));
      }
      return;
    }
    link.send(jsonEncode({...payload, 't': type}));
  }

  @override
  Future<void> close({bool end = true}) async {
    _closed = true;
    _retry?.cancel();
    final link = _link;
    _link = null;
    await link?.close();
    await _events.close();
  }
}
