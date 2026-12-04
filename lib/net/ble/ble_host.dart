import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';

import '../../core/permission_gate.dart';
import '../../core/room_watch.dart';
import '../room_link.dart';
import 'ble_central.dart' show settledState;
import 'ble_wire.dart';

/// Whether this device's room can be found over Bluetooth right now.
enum BleHostStatus { starting, on, off, unauthorized, unsupported }

/// Serves a room over Bluetooth Low Energy, next to the Wi-Fi server: it
/// advertises the room so devices within Bluetooth range see it without
/// sharing a network, answers reads of the room's details, and turns each
/// guest that subscribes into a [RoomLink] for the host session.
class BleRoomHost extends ChangeNotifier {
  BleRoomHost({required this.info, required this.onLink, this.tag});

  /// The room's details, as served at `/info`.
  final Map<String, dynamic> Function() info;

  /// Who the admin is and which room this is, in a few bytes, added to the
  /// advertisement so guests following the admin get an alert even with the
  /// app closed (see RoomWatch). Android only: iOS can't advertise it.
  final Uint8List? tag;

  /// A guest connected over Bluetooth.
  final void Function(RoomLink link) onLink;

  BleHostStatus _status = BleHostStatus.starting;
  BleHostStatus get status => _status;

  PeripheralManager? _pm;
  final List<StreamSubscription<Object>> _subs = [];
  final Map<String, _CentralLink> _links = {};

  /// The details each guest is part-way through reading (a long read comes
  /// in several requests that must see the same bytes).
  final Map<String, Uint8List> _reading = {};

  late final GATTCharacteristic _info = GATTCharacteristic.mutable(
    uuid: UUID.fromString(kInfoUuid),
    properties: [GATTCharacteristicProperty.read],
    permissions: [GATTCharacteristicPermission.read],
    descriptors: [],
  );
  late final GATTCharacteristic _toGuest = GATTCharacteristic.mutable(
    uuid: UUID.fromString(kToGuestUuid),
    properties: [GATTCharacteristicProperty.notify],
    permissions: [],
    descriptors: [],
  );
  late final GATTCharacteristic _toHost = GATTCharacteristic.mutable(
    uuid: UUID.fromString(kToHostUuid),
    properties: [GATTCharacteristicProperty.write],
    permissions: [GATTCharacteristicPermission.write],
    descriptors: [],
  );

  bool _serving = false;
  bool _stopped = false;
  Future<void> _op = Future.value();

  /// Setting up can fail while Android is still busy (e.g. right after a
  /// permission prompt), so it's tried again a few times.
  int _failures = 0;
  Timer? _retry;

  /// Starts serving once Bluetooth is available (now or when it's turned
  /// on). Never throws: without Bluetooth the room still works over Wi-Fi.
  Future<void> start() async {
    try {
      final pm = PeripheralManager();
      _pm = pm;
      _subs
        ..add(pm.stateChanged.listen((e) => _onState(e.state)))
        ..add(pm.characteristicReadRequested.listen(_onRead))
        ..add(pm.characteristicWriteRequested.listen(_onWrite))
        ..add(pm.characteristicNotifyStateChanged.listen(_onSubscribe));
      if (Platform.isAndroid) {
        // Darwin can't tell a peripheral when a central disconnects (it
        // unsubscribes instead); Android can.
        _subs.add(pm.connectionStateChanged.listen((e) {
          if (e.state == ConnectionState.disconnected) _links[e.central.uuid.toString()]?._lost();
        }));
        await settledState(pm);
        // While Bluetooth is off, Android reports "unsupported" (it can only
        // tell whether advertising works with the radio on) and nothing asks
        // for the advertise permission — so the room failed to advertise
        // once Bluetooth was turned on. Ask now in that case too; it costs
        // nothing if it's already granted.
        final before = pm.state;
        if ((before == BluetoothLowEnergyState.unauthorized || before == BluetoothLowEnergyState.unsupported) &&
            await PermissionGate.run(pm.authorize) &&
            before == BluetoothLowEnergyState.unauthorized) {
          await settledState(pm, from: BluetoothLowEnergyState.unauthorized);
        }
      }
      _onState(pm.state);
    } catch (e) {
      debugPrint('CallSlot: Bluetooth hosting unavailable ($e)');
      _set(BleHostStatus.unsupported);
    }
  }

  void _onState(BluetoothLowEnergyState state) {
    if (_stopped) return;
    switch (state) {
      case BluetoothLowEnergyState.poweredOn:
        _serialized(_serve);
      case BluetoothLowEnergyState.poweredOff:
        _retry?.cancel();
        _failures = 0;
        _dropAll();
        _serving = false;
        _set(BleHostStatus.off);
      case BluetoothLowEnergyState.unauthorized:
        _set(BleHostStatus.unauthorized);
      case BluetoothLowEnergyState.unsupported:
        // On Android that's also what Bluetooth being off looks like; the
        // scanning side knows the difference.
        _set(Platform.isAndroid && CentralManager().state == BluetoothLowEnergyState.poweredOff
            ? BleHostStatus.off
            : BleHostStatus.unsupported);
      case BluetoothLowEnergyState.unknown:
        break;
    }
  }

  void _serialized(Future<void> Function() f) => _op = _op.then((_) => f()).catchError((Object e) {
        debugPrint('CallSlot: Bluetooth hosting error ($e)');
      });

  Future<void> _serve() async {
    final pm = _pm;
    if (pm == null || _serving || _stopped) return;
    try {
      await pm.removeAllServices();
      await pm.addService(GATTService(
        uuid: UUID.fromString(kRoomServiceUuid),
        isPrimary: true,
        includedServices: [],
        characteristics: [_info, _toGuest, _toHost],
      ));
      // A failed start (e.g. refused for a missing permission) leaves Android
      // holding the advertisement's callback, and every later start fails
      // with "already started" until it's stopped. So always stop first.
      try {
        await pm.stopAdvertising();
      } catch (_) {}
      // The service, and on Android the admin's tag. No name: Android can only
      // name an advertisement by renaming the whole phone, and the details
      // are one read away anyway.
      final service = UUID.fromString(kRoomServiceUuid);
      final tag = Platform.isAndroid ? this.tag : null;
      try {
        await pm.startAdvertising(Advertisement(
          serviceUUIDs: [service],
          manufacturerSpecificData: [if (tag != null) ManufacturerSpecificData(id: RoomWatch.manufacturerId, data: tag)],
        ));
      } catch (e) {
        if (tag == null) rethrow;
        // The tag just fits an advertisement; should a phone refuse it, the
        // room is still found without it (only the closed-app alert is lost).
        debugPrint('CallSlot: advertising without the room alert tag ($e)');
        try {
          await pm.stopAdvertising();
        } catch (_) {}
        await pm.startAdvertising(Advertisement(serviceUUIDs: [service]));
      }
      if (_stopped) {
        await _halt(pm);
        return;
      }
      _serving = true;
      _failures = 0;
      _set(BleHostStatus.on);
    } catch (e) {
      debugPrint('CallSlot: couldn’t advertise the room over Bluetooth ($e)');
      _set(BleHostStatus.off);
      if (_stopped || ++_failures > 4) return;
      _retry?.cancel();
      _retry = Timer(Duration(seconds: 2 * _failures), () {
        if (!_stopped && pm.state == BluetoothLowEnergyState.poweredOn) _serialized(_serve);
      });
    }
  }

  Future<void> _halt(PeripheralManager pm) async {
    try {
      await pm.stopAdvertising();
    } catch (_) {}
    try {
      await pm.removeAllServices();
    } catch (_) {}
  }

  Future<void> stop() async {
    if (_stopped) return;
    // Let the last messages (the room closing) reach the guests first.
    final until = DateTime.now().add(const Duration(seconds: 2));
    while (_links.values.any((l) => l._busy) && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _stopped = true;
    _retry?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _dropAll();
    final pm = _pm;
    if (pm != null) {
      try {
        await _op.timeout(const Duration(seconds: 2));
      } catch (_) {}
      await _halt(pm);
    }
    _serving = false;
  }

  void _set(BleHostStatus s) {
    if (_status == s) return;
    _status = s;
    notifyListeners();
  }

  void _dropAll() {
    for (final link in _links.values.toList()) {
      link._lost();
    }
    _links.clear();
    _reading.clear();
  }

  // ---------------------------------------------------------------------------

  Future<void> _onRead(GATTCharacteristicReadRequestedEventArgs e) async {
    final pm = _pm;
    if (pm == null) return;
    try {
      if (e.characteristic.uuid != _info.uuid) {
        await pm.respondReadRequestWithError(e.request, error: GATTError.readNotPermitted);
        return;
      }
      final key = e.central.uuid.toString();
      final offset = e.request.offset;
      final bytes = offset == 0 || !_reading.containsKey(key)
          ? (_reading[key] = bleDeflate(jsonEncode(info())))
          : _reading[key]!;
      if (offset > bytes.length) {
        await pm.respondReadRequestWithError(e.request, error: GATTError.invalidOffset);
        return;
      }
      await pm.respondReadRequestWithValue(e.request, value: bytes.sublist(offset));
    } catch (err) {
      debugPrint('CallSlot: Bluetooth read failed ($err)');
    }
  }

  Future<void> _onWrite(GATTCharacteristicWriteRequestedEventArgs e) async {
    final pm = _pm;
    if (pm == null) return;
    final ours = e.characteristic.uuid == _toHost.uuid;
    try {
      if (ours) {
        await pm.respondWriteRequest(e.request);
      } else {
        await pm.respondWriteRequestWithError(e.request, error: GATTError.writeNotPermitted);
      }
    } catch (_) {}
    if (!ours || _stopped) return;
    _linkFor(e.central).receive(e.request.value);
  }

  void _onSubscribe(GATTCharacteristicNotifyStateChangedEventArgs e) {
    if (e.characteristic.uuid != _toGuest.uuid || _stopped) return;
    if (e.state) {
      _linkFor(e.central).subscribed = true;
    } else {
      _links[e.central.uuid.toString()]?._lost();
    }
  }

  _CentralLink _linkFor(Central central) {
    final key = central.uuid.toString();
    final existing = _links[key];
    if (existing != null) return existing;
    final link = _CentralLink(this, central, key);
    _links[key] = link;
    onLink(link);
    return link;
  }
}

/// One guest connected to this device over Bluetooth.
class _CentralLink implements RoomLink {
  _CentralLink(this._host, this._central, this._key);

  final BleRoomHost _host;
  final Central _central;
  final String _key;
  final BleReassembler _in = BleReassembler();

  void Function(String message)? _onMessage;
  void Function()? _onDone;
  final List<String> _early = [];

  /// Notifications only reach a guest once it has subscribed.
  bool subscribed = false;

  /// Messages waiting to go out, oldest first.
  final List<String> _outbox = [];
  bool _sending = false;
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

  void receive(Uint8List chunk) {
    if (_closed) return;
    final message = _in.add(chunk);
    if (message == null) return;
    final deliver = _onMessage;
    deliver == null ? _early.add(message) : deliver(message);
  }

  @override
  void send(String message) {
    if (_closed) return;
    // Bluetooth is slow: a newer room state replaces one not yet sent.
    if (_isState(message)) _outbox.removeWhere(_isState);
    _outbox.add(message);
    unawaited(_pump());
  }

  static bool _isState(String m) => m.startsWith('{"t":"state"');

  /// Still has something to send.
  bool get _busy => !_closed && (_sending || _outbox.isNotEmpty);

  Future<void> _pump() async {
    if (_sending) return;
    _sending = true;
    try {
      var waited = Duration.zero;
      while (_outbox.isNotEmpty && !_closed) {
        if (!subscribed) {
          // A guest subscribes before it writes; one that never does is gone.
          if (waited > const Duration(seconds: 10)) {
            _lost();
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
          waited += const Duration(milliseconds: 100);
          continue;
        }
        final pm = _host._pm;
        if (pm == null) return;
        final message = _outbox.removeAt(0);
        final size = await pm.getMaximumNotifyLength(_central);
        for (final chunk in bleFrames(message, size)) {
          if (_closed) return;
          await pm
              .notifyCharacteristic(_central, _host._toGuest, value: chunk)
              .timeout(const Duration(seconds: 10));
        }
      }
    } catch (e) {
      debugPrint('CallSlot: Bluetooth send failed ($e)');
      _lost();
    } finally {
      _sending = false;
    }
  }

  /// The guest went away (or out of range).
  void _lost() {
    if (_closed) return;
    _closed = true;
    _outbox.clear();
    if (identical(_host._links[_key], this)) {
      _host._links.remove(_key);
      _host._reading.remove(_key);
    }
    _finish();
  }

  void _finish() {
    final done = _onDone;
    _onDone = null;
    done?.call();
  }

  @override
  Future<void> close() async {
    // Let the last messages (e.g. "closed") go out before letting go.
    final until = DateTime.now().add(const Duration(seconds: 2));
    while (_busy && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final pm = _host._pm;
    _lost();
    if (Platform.isAndroid && pm != null) {
      try {
        await pm.disconnect(_central);
      } catch (_) {}
    }
  }
}
