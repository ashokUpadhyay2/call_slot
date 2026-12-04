import 'package:call_slot/core/room_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // RoomWatch.kt decodes these same bytes: version, admin (3), room (2).
  test('the advertisement tag carries the admin and room tags', () {
    final bytes = RoomWatch.advertisement(adminId: 'admin-123', roomId: 'room-9');
    expect(bytes, hasLength(6));
    expect(bytes[0], 1);
    final admin = bytes[1] << 16 | bytes[2] << 8 | bytes[3];
    final room = bytes[4] << 8 | bytes[5];
    expect(admin, RoomWatch.adminTag('admin-123'));
    expect(room, RoomWatch.roomTag('room-9'));
    expect(RoomWatch.seenKey(adminId: 'admin-123', roomId: 'room-9'), '$admin:$room');
  });

  test('tags are stable FNV-1a hashes, cut to size', () {
    // FNV-1a of "" is its offset basis, 0x811c9dc5.
    expect(RoomWatch.adminTag(''), 0x1c9dc5);
    expect(RoomWatch.roomTag(''), 0x9dc5);
    // The same admin is recognised across rooms; rooms differ.
    expect(RoomWatch.adminTag('abc'), RoomWatch.adminTag('abc'));
    expect(RoomWatch.roomTag('r1'), isNot(RoomWatch.roomTag('r2')));
    expect(RoomWatch.adminTag('a very long member id that goes on'), lessThan(1 << 24));
  });
}
