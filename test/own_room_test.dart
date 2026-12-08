import 'dart:convert';

import 'package:call_slot/app_controller.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:call_slot/net/discovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const priya = Member(id: 'priya', name: 'Priya Sharma');

  test('an admin knows their own room, even one left open when the app closed', () async {
    final now = DateTime.now();
    final room = RoomState(
      id: 'room-1',
      name: 'Infinity again',
      emoji: '💬',
      meetingWith: '',
      host: priya,
      createdAt: now,
      availableFrom: now,
      availableMinutes: 120,
    );
    // The app closed while hosting it.
    SharedPreferences.setMockInitialValues({
      'member_id': priya.id,
      'member_name': priya.name,
      'role': 'admin',
      'hosted_room_v1': jsonEncode({'savedAt': now.millisecondsSinceEpoch, 'room': room.toJson()}),
    });
    final app = AppController();
    await app.init();
    expect(app.resumableRoom?.id, 'room-1');

    // Still advertised for a moment, though no one answers: whose it is
    // isn't known yet, but it's the one to resume.
    expect(app.isOwnRoom(DiscoveredRoom(id: 'room-1')), isTrue);
    // Any room the admin's own phone advertises.
    expect(app.isOwnRoom(DiscoveredRoom(id: 'room-2')..hostId = priya.id), isTrue);
    // Someone else's.
    expect(app.isOwnRoom(DiscoveredRoom(id: 'room-3')..hostId = 'ben'), isFalse);
    expect(app.isOwnRoom(DiscoveredRoom(id: 'room-3')), isFalse);

    await app.discardResumable();
    expect(app.isOwnRoom(DiscoveredRoom(id: 'room-1')), isFalse);
  });
}
