import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

import '../models/member.dart';
import 'net_utils.dart';

/// Live snapshot of a room, fetched from the host's `/info` endpoint.
class RoomInfo {
  const RoomInfo({
    required this.online,
    required this.waiting,
    required this.hostNow,
    required this.receivedAt,
    this.activeName,
    this.activeId,
    this.nextName,
    this.availableFrom,
    this.availableUntil,
    this.minutesLeft,
  });

  final List<Member> online;
  final int waiting;
  final String? activeName;
  final String? activeId;
  final String? nextName;

  /// The admin's available time (host clock), when the host reports it.
  final DateTime? availableFrom;
  final DateTime? availableUntil;

  /// Unbooked minutes in that window.
  final int? minutesLeft;
  final DateTime hostNow;
  final DateTime receivedAt;

  bool get busy => activeName != null;
  bool get full => minutesLeft != null && minutesLeft! < 1;

  /// Host clock minus local clock.
  Duration get offset => hostNow.difference(receivedAt);

  factory RoomInfo.fromJson(Map<String, dynamic> j) {
    final a = j['active'] as Map?;
    DateTime? at(String key) {
      final v = j[key];
      return v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    }

    return RoomInfo(
      online: [
        for (final m in (j['online'] as List? ?? const []))
          Member.fromJson(Map<String, dynamic>.from(m as Map)),
      ],
      waiting: (j['waiting'] as num?)?.toInt() ?? 0,
      activeName: a?['name'] as String?,
      activeId: a?['id'] as String?,
      nextName: j['next'] as String?,
      availableFrom: at('from'),
      availableUntil: at('until'),
      minutesLeft: (j['left'] as num?)?.toInt(),
      hostNow: DateTime.fromMillisecondsSinceEpoch((j['now'] as num).toInt()),
      receivedAt: DateTime.now(),
    );
  }
}

class DiscoveredRoom {
  DiscoveredRoom({required this.id});

  final String id;
  String name = 'Room';
  String emoji = '💬';
  String meetingWith = '';
  String hostName = '';
  List<String> ips = const [];
  String? hostname;
  int port = 0;
  RoomInfo? info;
  int failures = 0;

  /// Bonjour service name, while the room is advertised over mDNS.
  String? serviceName;

  /// Address where the background subnet scan found this room, if it did.
  String? scannedIp;

  /// The address that answered the latest poll; null once a poll fails.
  String? lastGoodHost;

  bool _polling = false;

  bool get reachable => failures < 3;

  List<String> get _hosts => {?lastGoodHost, ...ips, ?scannedIp, ?hostname}.toList();

  List<Uri> get wsCandidates => [for (final h in _hosts) wsUri(h, port)];
  List<Uri> get infoCandidates => [for (final h in _hosts) infoUri(h, port)];
}

/// Fetches a host's `/info` and returns it only if it looks like a Call Slot
/// room (has an `id` and the host's clock).
Future<Map<String, dynamic>?> fetchRoomInfo(
  Uri uri, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    final res = await req.close().timeout(timeout);
    if (res.statusCode != HttpStatus.ok) return null;
    final body = await res.transform(utf8.decoder).join().timeout(timeout);
    final json = jsonDecode(body);
    if (json is! Map) return null;
    final map = Map<String, dynamic>.from(json);
    final id = map['id'];
    return id is String && id.isNotEmpty && map['now'] is num ? map : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Checks [host]:[port] for a Call Slot room without relying on mDNS. A quick
/// TCP connect weeds out empty addresses before the HTTP request.
Future<Map<String, dynamic>?> probeRoom(
  String host,
  int port, {
  Duration connectTimeout = const Duration(milliseconds: 900),
}) async {
  try {
    final socket = await Socket.connect(host, port, timeout: connectTimeout);
    socket.destroy();
  } catch (_) {
    return null;
  }
  return fetchRoomInfo(infoUri(host, port));
}

/// Finds rooms on the local network and keeps their live status fresh by
/// polling each host's `/info` endpoint.
///
/// Two sources feed the list, merged by room id:
///  * Bonjour / mDNS: instant, but many office and guest Wi-Fi networks drop
///    multicast between devices, so rooms never show up.
///  * A background sweep of the local /24 for hosts answering on
///    [kPreferredPort]: works wherever devices can reach each other directly.
class DiscoveryService extends ChangeNotifier {
  static const int _probeConcurrency = 32;
  static const Duration _quickGap = Duration(seconds: 4);
  static const Duration _steadyGap = Duration(seconds: 15);

  /// Sweeps right after start / resume / pull-to-refresh use [_quickGap].
  static const int _quickSweepCount = 3;

  /// Nothing announces that a scan-only room went away, so it is dropped after
  /// this many failed polls in a row.
  static const int _scanDropAfter = 2;

  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _sub;
  Timer? _poll;
  Timer? _sweepTimer;
  final Map<String, DiscoveredRoom> _rooms = {}; // by room id
  bool _starting = false;
  bool _started = false;
  bool _foreground = true;
  int _gen = 0; // bumped by stop() so in-flight sweeps from before bail out
  int? _sweepingGen;
  int _quickSweeps = 0;

  /// Non-null when mDNS isn't available on this device / network.
  String? error;
  bool get running => _discovery != null;

  List<DiscoveredRoom> get rooms {
    final list = _rooms.values.where((r) => r.port > 0).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  DiscoveredRoom? roomById(String id) => _rooms[id];

  /// Look again right away, e.g. because the room we're in just dropped and
  /// its host may have moved to a new address.
  void searchNow() {
    if (!_started) return;
    _quickSweeps = _quickSweepCount;
    unawaited(refresh());
    unawaited(_sweep());
  }

  Future<void> start() async {
    if (_discovery != null || _starting) return;
    _starting = true;
    if (!_started) {
      _started = true;
      _quickSweeps = _quickSweepCount;
      unawaited(_sweep());
    }
    try {
      final d = BonsoirDiscovery(type: kServiceType);
      await d.initialize();
      // Set before start(): "found" events can arrive before it returns.
      _discovery = d;
      _sub = d.eventStream?.listen(_onEvent);
      await d.start();
      error = null;
    } catch (e) {
      _discovery = null;
      await _sub?.cancel();
      _sub = null;
      error = 'Automatic discovery is unavailable on this network.';
      debugPrint('CallSlot discovery error: $e');
    } finally {
      _starting = false;
    }
    _poll ??= Timer.periodic(const Duration(seconds: 4), (_) => refresh());
    notifyListeners();
  }

  Future<void> stop() async {
    _gen++;
    _started = false;
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _poll?.cancel();
    _poll = null;
    await _sub?.cancel();
    _sub = null;
    try {
      await _discovery?.stop();
    } catch (_) {}
    _discovery = null;
  }

  /// Restart mDNS browsing and the subnet sweep (useful after a network change).
  Future<void> restart() async {
    await stop();
    _rooms.clear();
    notifyListeners();
    await start();
  }

  /// Pause the background sweep while the app isn't visible; catch up on resume.
  void setForeground(bool foreground) {
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (!foreground) {
      _sweepTimer?.cancel();
      _sweepTimer = null;
      return;
    }
    unawaited(refresh());
    if (_started) {
      _quickSweeps = _quickSweepCount - 1;
      unawaited(_sweep());
    }
  }

  // ---------------------------------------------------------------------------
  // Bonjour / mDNS

  void _onEvent(BonsoirDiscoveryEvent event) {
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent(:final service):
        final d = _discovery;
        if (d != null) service.resolve(d.serviceResolver);
      case BonsoirDiscoveryServiceResolvedEvent(:final service):
      case BonsoirDiscoveryServiceUpdatedEvent(:final service):
        _upsert(service);
      case BonsoirDiscoveryServiceLostEvent(:final service):
        _onLost(service.name);
      default:
        break;
    }
  }

  void _upsert(BonsoirService service) {
    if (service.port <= 0) return;
    final a = service.attributes;
    final id = a['id'] ?? service.name;
    final room = _rooms[id] ??= DiscoveredRoom(id: id);
    room
      ..serviceName = service.name
      ..name = (a['n']?.trim().isNotEmpty ?? false) ? a['n']! : room.name
      ..emoji = a['e'] ?? room.emoji
      ..meetingWith = a['w'] ?? room.meetingWith
      ..hostName = a['h'] ?? room.hostName
      ..ips = [for (final ip in (a['ip'] ?? '').split(',')) if (ip.trim().isNotEmpty) ip.trim()]
      ..hostname = service.host?.replaceAll(RegExp(r'\.$'), '')
      ..port = service.port
      ..failures = 0;
    notifyListeners();
    _fetchInfo(room);
  }

  void _onLost(String serviceName) {
    final room = _rooms.values.where((r) => r.serviceName == serviceName).firstOrNull;
    if (room == null) return;
    room.serviceName = null;
    if (room.scannedIp == null) {
      _rooms.remove(room.id);
      notifyListeners();
      return;
    }
    // Also found by scanning: keep it only while the host still answers.
    unawaited(_fetchInfo(room).then((ok) {
      if (!ok && room.serviceName == null && identical(_rooms[room.id], room)) {
        _rooms.remove(room.id);
        notifyListeners();
      }
    }));
  }

  // ---------------------------------------------------------------------------
  // Subnet sweep

  Future<void> _sweep() async {
    final gen = _gen;
    if (!_started || !_foreground || _sweepingGen == gen) return;
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _sweepingGen = gen;
    bool live() => gen == _gen && _foreground;
    try {
      // At most two LAN interfaces (e.g. Wi-Fi + Ethernet); never cellular/VPN.
      final targets = subnetHosts((await lanIPv4Addresses()).take(2));
      var next = 0;
      Future<void> worker() async {
        while (next < targets.length && live()) {
          final ip = targets[next++];
          final json = await probeRoom(ip, kPreferredPort);
          if (json != null && gen == _gen) _upsertScanned(ip, kPreferredPort, json);
        }
      }

      await Future.wait([
        for (var i = 0; i < min(_probeConcurrency, targets.length); i++) worker(),
      ]);
    } catch (e) {
      debugPrint('CallSlot scan error: $e');
    } finally {
      if (_sweepingGen == gen) _sweepingGen = null;
    }
    if (gen == _gen) _scheduleSweep();
  }

  void _scheduleSweep() {
    _sweepTimer?.cancel();
    _sweepTimer = null;
    if (!_started || !_foreground) return;
    final gap = _quickSweeps > 0 ? _quickGap : _steadyGap;
    if (_quickSweeps > 0) _quickSweeps--;
    _sweepTimer = Timer(gap, () => unawaited(_sweep()));
  }

  void _upsertScanned(String ip, int port, Map<String, dynamic> json) {
    final id = json['id'] as String;
    final room = _rooms[id] ?? DiscoveredRoom(id: id);
    if (!_apply(room, json)) return;
    room
      ..scannedIp = ip
      ..lastGoodHost = ip;
    if (room.port <= 0) room.port = port;
    _rooms[id] = room;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Live status

  Future<void> refresh() async {
    final live = _rooms.values.where((r) => r.port > 0).toList();
    await Future.wait(live.map(_fetchInfo));
  }

  /// Polls a room's `/info`. Returns whether any of its addresses answered.
  Future<bool> _fetchInfo(DiscoveredRoom room) async {
    if (room._polling) return room.lastGoodHost != null;
    room._polling = true;
    try {
      return await _pollAddresses(room);
    } finally {
      room._polling = false;
    }
  }

  Future<bool> _pollAddresses(DiscoveredRoom room) async {
    for (final uri in room.infoCandidates) {
      final json = await fetchRoomInfo(uri);
      if (json == null) continue;
      if (json['id'] != room.id) {
        // This address now hosts a different room (e.g. the host started anew).
        _upsertScanned(uri.host, uri.port, json);
        continue;
      }
      if (!_apply(room, json)) continue;
      room.lastGoodHost = uri.host; // tried first next time
      notifyListeners();
      return true;
    }
    room
      ..failures += 1
      ..lastGoodHost = null;
    if (room.serviceName == null &&
        room.failures >= _scanDropAfter &&
        identical(_rooms[room.id], room)) {
      _rooms.remove(room.id);
    }
    notifyListeners();
    return false;
  }

  /// Copies a host's `/info` answer onto [room]. False if it didn't parse.
  bool _apply(DiscoveredRoom room, Map<String, dynamic> json) {
    final RoomInfo info;
    try {
      info = RoomInfo.fromJson(json);
    } catch (_) {
      return false;
    }
    String? text(String key) {
      final v = json[key];
      return v is String && v.trim().isNotEmpty ? v : null;
    }

    final host = json['host'];
    room
      ..info = info
      ..failures = 0
      ..name = text('name') ?? room.name
      ..emoji = text('emoji') ?? room.emoji
      ..meetingWith = json['with'] is String ? json['with'] as String : room.meetingWith
      ..hostName = host is Map && host['name'] is String ? host['name'] as String : room.hostName;
    return true;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
