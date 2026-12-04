import 'package:call_slot/app_controller.dart';
import 'package:call_slot/core/admin_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppController> fresh([Map<String, Object> prefs = const {}]) async {
    SharedPreferences.setMockInitialValues(prefs);
    final c = AppController();
    await c.init();
    return c;
  }

  test('the built-in credentials sign in; anything else does not', () async {
    expect(checkAdminCredentials(kAdminUsername, kAdminPassword), isTrue);
    expect(checkAdminCredentials(' ${kAdminUsername.toUpperCase()} ', kAdminPassword), isTrue);
    expect(checkAdminCredentials(kAdminUsername, '${kAdminPassword}x'), isFalse);
    expect(checkAdminCredentials(kAdminUsername, kAdminPassword.toLowerCase()), isFalse);
    expect(checkAdminCredentials('someone', kAdminPassword), isFalse);
    expect(checkAdminCredentials(kAdminUsername, ''), isFalse);
  });

  test('logging in makes this device an admin, and it stays signed in', () async {
    final c = await fresh();
    expect(c.signedIn, isFalse);

    expect(await c.loginAdmin(name: 'Priya', username: kAdminUsername, password: 'nope'), isNotNull);
    expect(c.isAdmin, isFalse);

    expect(await c.loginAdmin(name: 'Priya', username: kAdminUsername, password: kAdminPassword), isNull);
    expect(c.isAdmin, isTrue);
    expect(c.profile?.name, 'Priya');

    // After an app restart.
    final prefs = await SharedPreferences.getInstance();
    final again = AppController();
    await again.init();
    expect(again.isAdmin, isTrue);
    expect(prefs.getString('role'), 'admin');

    await again.logout();
    expect(again.isAdmin, isFalse);
    expect(again.signedIn, isFalse);
  });

  test('five wrong passwords lock admin login for a while', () async {
    final c = await fresh();
    for (var i = 0; i < 5; i++) {
      await c.loginAdmin(name: 'Priya', username: kAdminUsername, password: 'wrong$i');
    }
    final r = await c.loginAdmin(name: 'Priya', username: kAdminUsername, password: kAdminPassword);
    expect(r, contains('Try again'));
    expect(c.isAdmin, isFalse);
  });

  test('rooms the admin opens are remembered for next time, most recent first', () async {
    final c = await fresh();
    await c.loginAdmin(name: 'Priya', username: kAdminUsername, password: kAdminPassword);
    await c.hostRoom(name: '1:1s with Priya', agenda: 'Technical Discussions', availableMinutes: 90);
    await c.leaveSession();
    await c.hostRoom(name: 'Design reviews', availableMinutes: 60);
    await c.leaveSession();
    await c.hostRoom(name: '1:1S WITH PRIYA ', agenda: ' Admin Discussions ', availableMinutes: 120);
    await c.leaveSession();

    expect(c.savedRooms.map((r) => r.name), ['1:1S WITH PRIYA', 'Design reviews']);
    expect(c.savedRooms.first.minutes, 120);
    expect(c.savedRooms.first.agenda, 'Admin Discussions');
    expect(c.savedRooms.last.agenda, '');

    // Survives a restart; and can be forgotten.
    final again = AppController();
    await again.init();
    expect(again.savedRooms.length, 2);
    expect(again.savedRooms.first.agenda, 'Admin Discussions');
    await again.forgetRoom(again.savedRooms.last);
    expect(again.savedRooms.map((r) => r.name), ['1:1S WITH PRIYA']);
  });

  test('older per-device admin accounts are cleared; their users become guests', () async {
    final c = await fresh({'member_name': 'Priya', 'role': 'guest', 'admin_account_v1': '{"u":"priya"}'});
    expect(c.isAdmin, isFalse);
    expect(c.signedIn, isTrue);
    expect((await SharedPreferences.getInstance()).getString('admin_account_v1'), isNull);
  });
}
