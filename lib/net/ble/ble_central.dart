import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';

import '../../core/permission_gate.dart';
import '../room_link.dart';
import 'ble_wire.dart';

/// Bluetooth on the guest's side: scanning for rooms, reading their
/// details, and connecting to them.
///
/// One connection per room device is shared by everything that needs it
/// (the lobby reading its details, the room session), and closed shortly
/// after the last user lets go. Android runs one Bluetooth operation at a
/// time per connection, so every operation on a connection is queued.
class BleCentral {
  BleCentral._();
  static final BleCentral instance = BleCentral._();

  CentralManager? _m;
  bool _wired = false;
  final Map<String, _Connection> _connections = {};

  /// Devices with a connection still winding down (disconnecting, or a
  /// connect we gave up on that Android hasn't finished yet). A new
  /// connection to the same device waits for it: the Android plugin keeps
  /// one connection per device address, so overlapping ones trample each
  /// other and leak the older one.
  final Map<String, Future<void>> _windingDown = {};

  /// Ends the connection to [p] in the background, holding back new
  /// connections to the device until it's done.
  void _windDown(String key, Future<void> Function() ending) {
    late final Future<void> done;
    done = () async {
      try {
        await ending();
      } catch (_) {}
    }()
        .whenComplete(() {
      if (identical(_windingDown[key], done)) _windingDown.remove(key);
    });
    _windingDown[key] = done;
  }

  Future<void> _disconnectQuietly(Peripheral p) async {
    try {
      await _manager.disconnect(p).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  CentralManager get _manager {
    final m = _m ??= CentralManager();
    if (!_wired) {
      _wired = true;
      m.connectionStateChanged.listen((e) {
        if (e.state != ConnectionState.disconnected) return;
        final c = _connections[e.peripheral.uuid.toString()];
        if (c == null) return;
        // Android has closed this connection itself; nothing to hang up.
        c._droppedByDevice = true;
        c._lost();
      });
      m.characteristicNotified.listen((e) {
        final c = _connections[e.peripheral.uuid.toString()];
        if (c != null && e.characteristic.uuid == c._toGuest?.uuid) c._notified(e.value);
      });
    }
    return m;
  }

  /// Creating the manager is what asks for Bluetooth permission on iOS, so
  /// it waits for the first call.
  BluetoothLowEnergyState get state => _m?.state ?? BluetoothLowEnergyState.unknown;
  Stream<BluetoothLowEnergyStateChangedEventArgs> get stateChanged => _manager.stateChanged;

  /// Makes sure Bluetooth can be used, asking for permission on Android.
  /// Returns the state it ends up in.
  Future<BluetoothLowEnergyState> prepare() async {
    try {
      final m = _manager;
      await settledState(m);
      if (Platform.isAndroid &&
          m.state == BluetoothLowEnergyState.unauthorized &&
          await PermissionGate.run(m.authorize)) {
        // The state is read again as the app resumes from the system prompt.
        await settledState(m, from: BluetoothLowEnergyState.unauthorized);
      }
      return m.state;
    } catch (e) {
      debugPrint('CallSlot: Bluetooth unavailable ($e)');
      return _m?.state ?? BluetoothLowEnergyState.unsupported;
    }
  }

  Future<void> showSettings() async {
    try {
      await _manager.showAppSettings();
    } catch (_) {}
  }

  Stream<DiscoveredEventArgs> get discovered => _manager.discovered;

  /// When scans were started lately. Android silently stops delivering
  /// results to an app that starts more than 5 scans in 30 s, so a sixth is
  /// put off until it wouldn't count.
  final List<DateTime> _scanStarts = [];
  Timer? _deferredScan;

  Future<void> startScan() async {
    _deferredScan?.cancel();
    _deferredScan = null;
    final now = DateTime.now();
    _scanStarts.removeWhere((t) => now.difference(t) > const Duration(seconds: 30));
    if (_scanStarts.length >= 4) {
      final wait = const Duration(seconds: 31) - now.difference(_scanStarts.first);
      _deferredScan = Timer(wait, () {
        _deferredScan = null;
        startScan().catchError((Object e) => debugPrint('CallSlot: Bluetooth scan failed ($e)'));
      });
      return;
    }
    _scanStarts.add(now);
    await _manager.startDiscovery(serviceUUIDs: [UUID.fromString(kRoomServiceUuid)]);
  }

  Future<void> stopScan() async {
    _deferredScan?.cancel();
    _deferredScan = null;
    try {
      await _m?.stopDiscovery();
    } catch (_) {}
  }

  /// The room's details (the same JSON as `/info`), or null.
  Future<Map<String, dynamic>?> readInfo(Peripheral p) async {
    _Connection? c;
    try {
      c = await _open(p);
      final info = c._info!;
      final bytes = await c._queue(() => _manager.readCharacteristic(p, info)).timeout(const Duration(seconds: 8));
      final json = jsonDecode(bleInflate(bytes));
      if (json is! Map) return null;
      final map = Map<String, dynamic>.from(json);
      final id = map['id'];
      return id is String && id.isNotEmpty && map['now'] is num ? map : null;
    } catch (e) {
      debugPrint('CallSlot: couldn’t read a room over Bluetooth ($e)');
      // A live session on the same connection notices trouble on its own.
      if (c != null && c._link == null) c._lost();
      return null;
    } finally {
      if (c != null) _release(c);
    }
  }

  /// A live link into the room on [p].
  Future<RoomLink> connect(Peripheral p) async {
    final c = await _open(p);
    // A session being replaced (e.g. rejoining the same room) lets go first.
    await c._link?.close();
    try {
      final toGuest = c._toGuest!;
      await c._queue(() => _manager.setCharacteristicNotifyState(p, toGuest, state: true))
          .timeout(const Duration(seconds: 8));
      final link = _PeripheralLink(this, c);
      c._link = link;
      return link;
    } catch (_) {
      c._lost();
      _release(c);
      rethrow;
    }
  }

  Future<_Connection> _open(Peripheral p) async {
    final key = p.uuid.toString();
    final ending = _windingDown[key];
    if (ending != null) {
      // A disconnect takes a moment; an abandoned connect can take up to
      // ~30 s on Android. Wait briefly, then let the caller try again later
      // rather than start a second connection to the same device.
      await ending.timeout(const Duration(seconds: 6), onTimeout: () {});
      if (_windingDown.containsKey(key)) throw StateError('Still finishing the last connection to this device');
    }
    var c = _connections[key];
    if (c == null || c._dead) {
      c = _Connection(p, key);
      _connections[key] = c;
      c._ready = _setUp(c);
    }
    c._refs++;
    c._idle?.cancel();
    try {
      await c._ready;
      if (c._dead) throw StateError('Disconnected');
      return c;
    } catch (_) {
      _release(c);
      rethrow;
    }
  }

  Future<void> _setUp(_Connection c) async {
    final m = _manager;
    final p = c.peripheral;
    final connecting = m.connect(p);
    try {
      await connecting.timeout(const Duration(seconds: 12));
      c._connected = true;
    } on TimeoutException {
      c._dead = true;
      c._windingDown = true;
      if (Platform.isAndroid) {
        // Don't cancel it: Android never reports back on a cancelled pending
        // connect, so the plugin would keep that connection's resources for
        // good — and after enough of them the phone can't connect to any
        // Bluetooth device until Bluetooth is turned off and on. Let Android
        // finish (then hang up) or give up by itself (~30 s; it cleans up).
        _windDown(c.key, () => connecting.then((_) => _disconnectQuietly(p)).timeout(const Duration(seconds: 60)));
      } else {
        // iOS cancels a pending connect cleanly.
        _windDown(c.key, () => _disconnectQuietly(p));
      }
      rethrow;
    } catch (_) {
      // The connect failed by itself; nothing is left open.
      c._dead = true;
      rethrow;
    }
    try {
      if (Platform.isAndroid) {
        // Android starts at 23 bytes a packet; iOS negotiates by itself.
        try {
          await m.requestMTU(p, mtu: 517).timeout(const Duration(seconds: 5));
        } catch (_) {}
      }
      final services = await m.discoverGATT(p).timeout(const Duration(seconds: 10));
      final service = services.where((s) => s.uuid == UUID.fromString(kRoomServiceUuid)).firstOrNull;
      if (service == null) throw StateError('Not a Call Slot room');
      GATTCharacteristic? char(String uuid) =>
          service.characteristics.where((x) => x.uuid == UUID.fromString(uuid)).firstOrNull;
      c._info = char(kInfoUuid);
      c._toGuest = char(kToGuestUuid);
      c._toHost = char(kToHostUuid);
      if (c._info == null || c._toGuest == null || c._toHost == null) throw StateError('Not a Call Slot room');
      c._writeSize = (await m.getMaximumWriteLength(p, type: GATTCharacteristicWriteType.withoutResponse))
          .clamp(20, 512);
    } catch (e) {
      c._dead = true;
      if (!c._windingDown && !c._droppedByDevice) {
        c._windingDown = true;
        // Connected, so this disconnect is reported back and cleaned up.
        _windDown(c.key, () => _disconnectQuietly(p));
      }
      rethrow;
    }
  }

  /// Lets go of [c]; the connection closes a moment after its last user, so
  /// reading a room's details and then joining it reuses one connection.
  void _release(_Connection c) {
    c._refs--;
    if (c._refs > 0) return;
    c._idle?.cancel();
    c._idle = Timer(const Duration(seconds: 3), () {
      if (c._refs > 0) return;
      c._dead = true;
      // A newer connection to the same device has taken over: leave it be.
      if (!identical(_connections[c.key], c)) return;
      _connections.remove(c.key);
      // Only hang up a connection that's actually up. One that never
      // connected (or failed setting up) is already being wound down by
      // [_setUp] — cancelling a pending connect here is exactly what leaks
      // it on Android — and one the device dropped has nothing left to end.
      if (c._connected && !c._windingDown && !c._droppedByDevice) {
        c._windingDown = true;
        _windDown(c.key, () => _disconnectQuietly(c.peripheral));
      }
    });
  }
}

/// Waits (briefly) until [m] reports a state other than [from].
Future<void> settledState(
  BluetoothLowEnergyManager m, {
  BluetoothLowEnergyState from = BluetoothLowEnergyState.unknown,
}) async {
  if (m.state != from) return;
  try {
    await m.stateChanged.firstWhere((e) => e.state != from).timeout(const Duration(seconds: 3));
  } on TimeoutException {
    // Carry on with whatever it says.
  }
}

class _Connection {
  _Connection(this.peripheral, this.key);

  final Peripheral peripheral;
  final String key;
  late Future<void> _ready;
  int _refs = 0;
  Timer? _idle;
  bool _dead = false;

  /// The connect itself succeeded (setting up may still have failed).
  bool _connected = false;

  /// Already being ended (or a connect we gave up on is being waited out).
  bool _windingDown = false;

  /// Android reported the connection gone (and closed it itself).
  bool _droppedByDevice = false;

  GATTCharacteristic? _info;
  GATTCharacteristic? _toGuest;
  GATTCharacteristic? _toHost;
  int _writeSize = 20;

  _PeripheralLink? _link;
  Future<void> _ops = Future.value();

  /// Runs Bluetooth operations on this connection one at a time.
  Future<T> _queue<T>(Future<T> Function() op) {
    final result = _ops.then((_) => op());
    _ops = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _notified(Uint8List chunk) => _link?._receive(chunk);

  void _lost() {
    if (_dead && _link == null) return;
    _dead = true;
    final link = _link;
    _link = null;
    link?._lost();
  }
}

/// The guest's connection to a room over Bluetooth.
class _PeripheralLink implements RoomLink {
  _PeripheralLink(this._central, this._c);

  final BleCentral _central;
  final _Connection _c;
  final BleReassembler _in = BleReassembler();
  void Function(String message)? _onMessage;
  void Function()? _onDone;
  final List<String> _early = [];
  bool _closed = false;

  @override
  RoomTransport get transport => RoomTransport.bluetooth;

  @override
  void listen(void Function(String message) onMessage, {required void Function() onDone}) {
    _onMessage = onMessage;
    _onDone = onDone;
    for (final m in _early) {
      onMessage(m);
    }
    _early.clear();
    if (_closed) _finish();
  }

  void _receive(Uint8List chunk) {
    final message = _in.add(chunk);
    if (message == null || _closed) return;
    final deliver = _onMessage;
    deliver == null ? _early.add(message) : deliver(message);
  }

  @override
  void send(String message) {
    if (_closed) return;
    final p = _c.peripheral;
    final toHost = _c._toHost!;
    for (final chunk in bleFrames(message, _c._writeSize)) {
      _c
          ._queue(() => _central._manager
              .writeCharacteristic(p, toHost, value: chunk, type: GATTCharacteristicWriteType.withResponse)
              .timeout(const Duration(seconds: 8)))
          .catchError((Object e) {
        debugPrint('CallSlot: Bluetooth write failed ($e)');
        _c._lost();
      });
    }
  }

  void _lost() {
    if (_closed) return;
    _closed = true;
    _finish();
    _central._release(_c);
  }

  void _finish() {
    final done = _onDone;
    _onDone = null;
    done?.call();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    // Let queued writes (e.g. leaving the queue) go out first.
    try {
      await _c._queue(() async {}).timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (identical(_c._link, this)) _c._link = null;
    _lost();
  }
}
