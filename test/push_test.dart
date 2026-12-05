import 'package:call_slot/core/push.dart';
import 'package:call_slot/core/room_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a "room opened" push names the admin and the room', () {
    final r = Push.roomFrom({
      'kind': 'room_opened',
      'adminId': 'priya-1',
      'adminName': 'Priya Sharma',
      'roomId': 'room-9',
      'roomName': 'Weekly 1:1s',
    });
    expect(r, isNotNull);
    expect(r!.admin.id, 'priya-1');
    expect(r.admin.name, 'Priya Sharma');
    expect(r.roomId, 'room-9');
    expect(r.roomName, 'Weekly 1:1s');
  });

  test('anything else is not a room alert', () {
    expect(Push.roomFrom({}), isNull);
    expect(Push.roomFrom({'title': 'Hello'}), isNull);
    expect(Push.roomFrom({'kind': 'room_opened', 'adminId': 'a'}), isNull);
    expect(Push.roomFrom({'kind': 'room_opened', 'roomId': 'r'}), isNull);
    expect(Push.roomFrom({'kind': 'other', 'adminId': 'a', 'roomId': 'r'}), isNull);
  });

  test('tags match what RoomWatch.kt works out from a push, so muting and "seen" agree', () {
    // Worked out separately (FNV-1a over UTF-8, as in RoomWatch.kt), including
    // characters that take more than one byte.
    expect(RoomWatch.adminTag('admin-123'), 13324917);
    expect(RoomWatch.roomTag('admin-123'), 21109);
    expect(RoomWatch.adminTag('room-9'), 8706852);
    expect(RoomWatch.roomTag('room-9'), 56100);
    expect(RoomWatch.adminTag('Zoë-ñ-🙂'), 9856100);
    expect(RoomWatch.roomTag('Zoë-ñ-🙂'), 25700);
  });
}
