import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart'
    show BluetoothLowEnergyState, DiscoveredEventArgs, Peripheral;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

import '../models/member.dart';
import 'ble/ble_central.dart';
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

  /// What the room's meetings are about; empty if the admin didn't say.
  String agenda = '';
  String hostName = '';

  /// The admin's member id, once the room's details have been read.
  String hostId = '';

  /// The admin's room-alert topics for its Wi-Fi, from the latest details
  /// read over the network (never over Bluetooth).
  WifiTopics? wifi;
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

  /// The host's device, while it's within Bluetooth range.
  Peripheral? bluetooth;
  DateTime? bluetoothSeenAt;

  /// Signal strength of the latest Bluetooth sighting, in dBm.
  int? rssi;

  bool _polling = false;

  /// Seen over Bluetooth in the last few seconds.
  bool get nearby =>
      bluetooth != null &&
      bluetoothSeenAt != null &&
      DateTime.now().difference(bluetoothSeenAt!) < DiscoveryService.bluetoothFresh;

  /// Answering on the local network.
  bool get onNetwork => lastGoodHost != null;

  bool get reachable => failures < 3 || nearby;

  /// Rough distance from the Bluetooth signal: "Very close", "Nearby" or
  /// "In range"; null when not seen over Bluetooth.
  String? get proximity {
    final r = rssi;
    if (!nearby || r == null) return null;
    if (r >= -60) return 'Very close';
    if (r >= -78) return 'Nearby';
    return 'In range';
  }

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
///  * Bluetooth: rooms advertise themselves, so a guest within range sees
///    one as soon as they walk up, on any network or none. The details come
///    from one quick read over Bluetooth, refreshed while the room isn't
///    also reachable over the network.
class DiscoveryService extends ChangeNotifier {
  /// A room not heard over Bluetooth for this long is out of range.
  static const Duration bluetoothFresh = Duration(seconds: 12);

  /// How often a room known only over Bluetooth has its details re-read.
  static const Duration _bluetoothInfoEvery = Duration(seconds: 12);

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

  /// Whether Bluetooth scanning works here (off, not allowed, …).
  BluetoothLowEnergyState bluetoothState = BluetoothLowEnergyState.unknown;
  bool get bluetoothOn => bluetoothState == BluetoothLowEnergyState.poweredOn;

  /// Bluetooth sightings by device, and the room each one turned out to be.
  final Map<String, _Sighting> _sightings = {};
  StreamSubscription<DiscoveredEventArgs>? _bleSub;
  StreamSubscription<Object>? _bleStateSub;
  bool _scanning = false;
  bool _bleStarting = false;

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
      unawaited(_startBluetooth());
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
    await _stopScan();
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
    _sightings.clear();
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
      unawaited(_stopScan());
      return;
    }
    unawaited(refresh());
    if (_started) {
      _quickSweeps = _quickSweepCount - 1;
      unawaited(_sweep());
      unawaited(_startScan());
    }
  }

  // ---------------------------------------------------------------------------
  // Bluetooth

  Future<void> _startBluetooth() async {
    if (_bleStarting) return;
    _bleStarting = true;
    try {
      final ble = BleCentral.instance;
      bluetoothState = await ble.prepare();
      _bleStateSub ??= ble.stateChanged.listen((e) {
        bluetoothState = e.state;
        if (e.state == BluetoothLowEnergyState.poweredOn) {
          unawaited(_startScan());
        } else {
          _scanning = false;
        }
        notifyListeners();
      });
      _bleSub ??= ble.discovered.listen(_onSighting);
      notifyListeners();
      await _startScan();
    } catch (e) {
      debugPrint('CallSlot: Bluetooth discovery unavailable ($e)');
    } finally {
      _bleStarting = false;
    }
  }

  /// Opens the phone's settings for this app, to allow Bluetooth.
  Future<void> openBluetoothSettings() => BleCentral.instance.showSettings();

  /// Asks again (e.g. after the guest allowed Bluetooth in Settings).
  Future<void> retryBluetooth() => _startBluetooth();

  Future<void> _startScan() async {
    if (_scanning || !_started || !_foreground || !bluetoothOn) return;
    _scanning = true;
    try {
      await BleCentral.instance.startScan();
    } catch (e) {
      _scanning = false;
      debugPrint('CallSlot: Bluetooth scan failed ($e)');
    }
  }

  Future<void> _stopScan() async {
    if (!_scanning) return;
    _scanning = false;
    await BleCentral.instance.stopScan();
  }

  void _onSighting(DiscoveredEventArgs e) {
    if (!_started) return;
    final key = e.peripheral.uuid.toString();
    final s = _sightings[key] ??= _Sighting(e.peripheral);
    s
      ..peripheral = e.peripheral
      ..rssi = e.rssi
      ..seenAt = DateTime.now();
    final room = s.roomId == null ? null : _rooms[s.roomId];
    if (room != null) {
      final wasNearby = room.nearby;
      room
        ..bluetooth = e.peripheral
        ..bluetoothSeenAt = s.seenAt
        ..rssi = e.rssi;
      if (!wasNearby) notifyListeners();
    }
    // Details on first sight; after that only while the network can't
    // give them (it's polled every few seconds anyway).
    final stale = room == null ||
        s.infoAt == null ||
        (!room.onNetwork && DateTime.now().difference(s.infoAt!) > _bluetoothInfoEvery);
    if (stale && !s.reading && s.backoffUntil.isBefore(DateTime.now())) unawaited(_readOverBluetooth(s));
  }

  Future<void> _readOverBluetooth(_Sighting s) async {
    s.reading = true;
    final gen = _gen;
    try {
      final json = await BleCentral.instance.readInfo(s.peripheral);
      if (gen != _gen) return;
      if (json == null) {
        s.failures++;
        // Not a room after all, or out of reach: back off before trying again.
        s.backoffUntil = DateTime.now().add(Duration(seconds: (5 * s.failures).clamp(5, 60)));
        return;
      }
      s
        ..failures = 0
        ..infoAt = DateTime.now();
      final id = json['id'] as String;
      final room = _rooms[id] ?? DiscoveredRoom(id: id);
      if (!_apply(room, json)) return;
      s.roomId = id;
      room
        ..bluetooth = s.peripheral
        ..bluetoothSeenAt = s.seenAt
        ..rssi = s.rssi;
      // Addresses to try over the network too, in case it's shared after all.
      final ips = [for (final ip in (json['ips'] as List? ?? const [])) if (ip is String) ip];
      if (room.ips.isEmpty && ips.isNotEmpty) room.ips = ips;
      final port = json['port'];
      if (room.port <= 0 && port is num) room.port = port.toInt();
      _rooms[id] = room;
      notifyListeners();
    } finally {
      s.reading = false;
    }
  }

  /// Forgets rooms that only Bluetooth knew about once they're out of range.
  void _pruneBluetooth() {
    final now = DateTime.now();
    _sightings.removeWhere((_, s) => now.difference(s.seenAt) > const Duration(minutes: 2) && !s.reading);
    var changed = false;
    for (final room in _rooms.values.toList()) {
      if (room.bluetooth == null || room.nearby) continue;
      room
        ..bluetooth = null
        ..rssi = null;
      changed = true;
      if (room.serviceName == null && !room.onNetwork) _rooms.remove(room.id);
    }
    if (changed) notifyListeners();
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
      ..agenda = a['ag'] ?? room.agenda
      ..hostName = a['h'] ?? room.hostName
      ..hostId = a['hid'] ?? room.hostId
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
    if (room.scannedIp == null && !room.nearby) {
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

  /// Lists a room at [ip]:[port] as if a sweep had found it (tests that host
  /// rooms on the same device, which Android doesn't discover for itself).
  @visibleForTesting
  void debugAddRoom(String ip, int port, Map<String, dynamic> json) => _upsertScanned(ip, port, json);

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
    _pruneBluetooth();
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
        !room.nearby &&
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
      ..agenda = json['agenda'] is String ? json['agenda'] as String : room.agenda
      ..hostName = host is Map && host['name'] is String ? host['name'] as String : room.hostName
      ..hostId = host is Map && host['id'] is String ? host['id'] as String : room.hostId
      ..wifi = wifiTopicsFrom(json['wifi']);
    return true;
  }

  @override
  void dispose() {
    stop();
    _bleSub?.cancel();
    _bleStateSub?.cancel();
    super.dispose();
  }
}

/// A device seen advertising a room over Bluetooth.
class _Sighting {
  _Sighting(this.peripheral);

  Peripheral peripheral;
  int rssi = -100;
  DateTime seenAt = DateTime.now();

  /// Which room it is, once its details have been read.
  String? roomId;
  DateTime? infoAt;
  bool reading = false;
  int failures = 0;
  DateTime backoffUntil = DateTime.fromMillisecondsSinceEpoch(0);
}
