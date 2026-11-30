import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;

import '../models/meeting_record.dart';
import '../models/member.dart';
import '../models/room_event.dart';
import '../models/room_state.dart';
import 'net_utils.dart';
import 'room_session.dart';

/// A guest's connection to a room hosted on another device. Reconnects
/// automatically if the Wi-Fi blips or the host's app is briefly backgrounded.
class ClientSession extends RoomSession {
  ClientSession({
    required Member self,
    required List<Uri> candidates,
    required String displayName,
    required String displayEmoji,
    String? roomId,
  })  : _self = self,
        _candidates = [...candidates],
        _displayName = displayName,
        _displayEmoji = displayEmoji,
        _roomId = roomId;

  Member _self;
  final List<Uri> _candidates;
  final String _displayName;
  final String _displayEmoji;
  String? _roomId;

  WebSocket? _ws;
  RoomState? _state;
  Duration _offset = Duration.zero;
  LinkStatus _status = LinkStatus.connecting;
  final StreamController<RoomEvent> _events = StreamController.broadcast();
  Timer? _retry;
  bool _closed = false;
  bool _connecting = false;
  bool _everLive = false;
  int _failures = 0;

  /// Waiting for the host's answer to a history request.
  Completer<List<MeetingRecord>>? _history;

  /// New addresses arrived mid-attempt: retry immediately instead of backing off.
  bool _kick = false;
  static const int _maxCandidates = 8;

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

  /// The address that worked most recently.
  Uri? get address => _candidates.firstOrNull;

  Future<void> connect() async {
    if (_closed || _connecting) return;
    _connecting = true;
    try {
      for (final uri in List.of(_candidates)) {
        if (_closed) return;
        try {
          final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
          final ws = await WebSocket.connect(uri.toString(), customClient: client)
              .timeout(const Duration(seconds: 5));
          if (_closed) {
            await ws.close();
            return;
          }
          _candidates
            ..remove(uri)
            ..insert(0, uri);
          _attach(ws);
          return;
        } catch (_) {
          // Try the next address.
        }
      }
      _failures++;
      final kicked = _kick;
      _kick = false;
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

  void retry() {
    if (_closed) return;
    _failures = 0;
    _retry?.cancel();
    _setStatus(LinkStatus.connecting);
    connect();
  }

  /// Addresses the room was just seen at, e.g. after the host moved to another
  /// network. While cut off they're tried first, right away; while live they
  /// are kept as fallbacks for the next reconnect.
  void updateCandidates(List<Uri> fresh) {
    if (_closed || fresh.isEmpty) return;
    final live = _status == LinkStatus.live;
    final merged = <Uri>{
      if (live) ..._candidates,
      ...fresh,
      ..._candidates,
    }.take(_maxCandidates).toList();
    if (listEquals(merged, _candidates)) return;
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
    _ws?.add(jsonEncode({'t': 'hello', 'v': kProtocolVersion, 'member': member.toJson()}));
  }

  void _attach(WebSocket ws) {
    _ws = ws;
    _kick = false;
    ws.pingInterval = const Duration(seconds: 4);
    ws.add(jsonEncode({'t': 'hello', 'v': kProtocolVersion, 'member': _self.toJson()}));
    ws.listen(
      _onData,
      onDone: () => _onDisconnected(ws),
      onError: (_) => _onDisconnected(ws),
      cancelOnError: true,
    );
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    final Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      return;
    }
    switch (msg['t']) {
      case 'state':
        final hostNow = (msg['now'] as num).toInt();
        _offset = Duration(milliseconds: hostNow - DateTime.now().millisecondsSinceEpoch);
        _state = RoomState.fromJson(Map<String, dynamic>.from(msg['room'] as Map));
        _roomId ??= _state!.id;
        if (_status != LinkStatus.live) {
          _status = LinkStatus.live;
          _everLive = true;
          _failures = 0;
        }
        notifyListeners();
      case 'event':
        if (!_events.isClosed) _events.add(RoomEvent.fromJson(msg));
      case 'history':
        final pending = _history;
        _history = null;
        if (pending != null && !pending.isCompleted) {
          pending.complete([
            for (final r in (msg['items'] as List? ?? const []))
              if (r is Map) MeetingRecord.fromJson(Map<String, dynamic>.from(r)),
          ]);
        }
      case 'error':
        if (!_events.isClosed) {
          _events.add(RoomEvent(kind: 'error', title: (msg['message'] as String?) ?? 'Something went wrong'));
        }
      case 'closed':
        _closed = true;
        _retry?.cancel();
        _ws?.close();
        _setStatus(LinkStatus.ended);
    }
  }

  void _onDisconnected(WebSocket ws) {
    if (!identical(_ws, ws)) return;
    _ws = null;
    if (_closed) return;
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
    final ws = _ws;
    if (ws == null || _status != LinkStatus.live) {
      if (!_events.isClosed) {
        _events.add(const RoomEvent(
          kind: 'error',
          title: 'Not connected',
          subtitle: 'Reconnecting to the room…',
        ));
      }
      return;
    }
    ws.add(jsonEncode({...payload, 't': type}));
  }

  @override
  Future<List<MeetingRecord>> fetchHistory() {
    final ws = _ws;
    if (ws == null || _status != LinkStatus.live) {
      return Future.error(StateError('Not connected to the room'));
    }
    final pending = _history ??= Completer<List<MeetingRecord>>();
    ws.add(jsonEncode({'t': 'get_history'}));
    return pending.future.timeout(const Duration(seconds: 6), onTimeout: () {
      if (identical(_history, pending)) _history = null;
      throw TimeoutException('The host didn’t answer');
    });
  }

  @override
  Future<void> close({bool end = true}) async {
    _closed = true;
    _retry?.cancel();
    await _ws?.close().catchError((_) {});
    _ws = null;
    await _events.close();
  }
}
