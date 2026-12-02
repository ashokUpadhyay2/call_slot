import 'dart:async';
import 'dart:io';

/// What carries a connection to a room.
enum RoomTransport {
  /// The local network (WebSocket).
  wifi,

  /// Bluetooth Low Energy, straight between the two devices.
  bluetooth,
}

/// One connection between a guest and the room's host, whatever carries it.
/// Messages are the room protocol's JSON text, in order.
abstract class RoomLink {
  RoomTransport get transport;

  /// Starts delivering messages. [onDone] runs once, when the link closes
  /// for any reason (including [close]).
  void listen(void Function(String message) onMessage, {required void Function() onDone});

  /// Queues [message]; never throws (a broken link reports through onDone).
  void send(String message);

  Future<void> close();
}

/// A [RoomLink] over a WebSocket on the local network.
class WebSocketLink implements RoomLink {
  WebSocketLink(this._ws) {
    _ws.pingInterval = const Duration(seconds: 4);
  }

  final WebSocket _ws;

  @override
  RoomTransport get transport => RoomTransport.wifi;

  @override
  void listen(void Function(String message) onMessage, {required void Function() onDone}) {
    var done = false;
    void finish() {
      if (done) return;
      done = true;
      onDone();
    }

    _ws.listen(
      (data) {
        if (data is String) onMessage(data);
      },
      onDone: finish,
      onError: (_) => finish(),
      cancelOnError: true,
    );
  }

  @override
  void send(String message) {
    try {
      _ws.add(message);
    } catch (_) {}
  }

  @override
  Future<void> close() => _ws.close().catchError((_) {});
}
