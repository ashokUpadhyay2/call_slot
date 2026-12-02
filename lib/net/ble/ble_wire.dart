import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

/// How Call Slot talks over Bluetooth Low Energy.
///
/// The admin's device advertises [kRoomServiceUuid]; a guest's device that
/// sees it connects and reads [kInfoUuid] for the room's details (the same
/// JSON as the Wi-Fi `/info` endpoint). To be in the room, the guest
/// subscribes to [kToGuestUuid] and writes to [kToHostUuid]: the same JSON
/// messages as the WebSocket protocol, each deflated and cut into chunks
/// that fit one Bluetooth packet (see [bleFrames] and [BleReassembler]).
const String kRoomServiceUuid = 'd8765001-35f8-4bea-9809-7dc57a6495a0';

/// Read: the room's details, deflated JSON. Long reads use the offset.
const String kInfoUuid = 'd8765002-35f8-4bea-9809-7dc57a6495a0';

/// Notify: host → guest message chunks.
const String kToGuestUuid = 'd8765003-35f8-4bea-9809-7dc57a6495a0';

/// Write (with response): guest → host message chunks.
const String kToHostUuid = 'd8765004-35f8-4bea-9809-7dc57a6495a0';

/// First byte of a chunk: set when more chunks of the same message follow.
const int _more = 0x01;

/// The largest message (after deflating) either side will put back together.
const int kMaxBleMessage = 1 << 20;

final ZLibCodec _zlib = ZLibCodec(raw: true, level: 6);

Uint8List bleDeflate(String text) => Uint8List.fromList(_zlib.encode(utf8.encode(text)));

String bleInflate(List<int> bytes) => utf8.decode(_zlib.decode(bytes));

/// [message] as chunks of at most [chunkSize] bytes, each starting with a
/// flags byte.
List<Uint8List> bleFrames(String message, int chunkSize) {
  final body = bleDeflate(message);
  final room = (chunkSize - 1).clamp(19, 511);
  final chunks = <Uint8List>[];
  for (var i = 0; i < body.length || chunks.isEmpty; i += room) {
    final end = i + room < body.length ? i + room : body.length;
    final chunk = Uint8List(1 + end - i)
      ..[0] = end < body.length ? _more : 0
      ..setRange(1, 1 + end - i, body, i);
    chunks.add(chunk);
  }
  return chunks;
}

/// Puts [bleFrames] chunks back together, in the order they arrive.
class BleReassembler {
  final BytesBuilder _buf = BytesBuilder(copy: false);
  bool _overflow = false;

  /// The whole message once its last chunk arrives; null until then, and for
  /// anything that can't be decoded.
  String? add(List<int> chunk) {
    if (chunk.isEmpty) return null;
    if (!_overflow) _buf.add(chunk.sublist(1));
    if (_buf.length > kMaxBleMessage) {
      _overflow = true;
      _buf.clear();
    }
    if (chunk[0] & _more != 0) return null;
    final bytes = _buf.takeBytes();
    if (_overflow) {
      _overflow = false;
      return null;
    }
    try {
      return bleInflate(bytes);
    } catch (_) {
      return null;
    }
  }
}
