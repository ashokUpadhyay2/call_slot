import 'package:call_slot/app_controller.dart';
import 'package:call_slot/core/admin_auth.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/screens/onboarding_screen.dart';
import 'package:call_slot/ui/widgets/buttons.dart';
import 'package:call_slot/ui/widgets/common.dart';
import 'package:call_slot/ui/widgets/liquid_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // The real lobby starts looking for rooms on the network.
  final lobby = OnboardingScreen.debugLobby;
  setUp(() => OnboardingScreen.debugLobby = (_) => const Scaffold(body: Text('Lobby')));
  tearDown(() => OnboardingScreen.debugLobby = lobby);

  Future<AppController> open(
    WidgetTester t, {
    Map<String, Object> prefs = const {},
    Widget screen = const OnboardingScreen(),
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    final app = AppController();
    await t.runAsync(app.init);
    t.view.physicalSize = const Size(1440, 2560);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppScope(controller: app, child: MaterialApp(theme: buildTheme(), home: screen)));
    await t.pump(const Duration(seconds: 1));
    return app;
  }

  Finder field(String hint) => find.byWidgetPredicate((w) => w is GlassField && w.hint == hint);
  PrimaryButton button(WidgetTester t) => t.widget<PrimaryButton>(find.byType(PrimaryButton));

  Future<void> type(WidgetTester t, String hint, String text) async {
    await t.enterText(field(hint), text);
    await t.pump();
  }

  /// Signs in, then waits out the page transition.
  Future<void> submit(WidgetTester t) async {
    await t.tap(find.byType(PrimaryButton));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 250));
    }
  }

  testWidgets('one form for everyone, no guest/admin switch: with just a name it carries on as a guest', (t) async {
    final app = await open(t);
    expect(find.byWidgetPredicate((w) => w is LiquidSelector), findsNothing);
    expect(field('Your name'), findsOneWidget);
    expect(field('Username'), findsOneWidget);
    expect(field('Password'), findsOneWidget);

    // Needs a name first.
    expect(button(t).label, 'Continue as guest');
    expect(button(t).onTap, isNull);
    await type(t, 'Your name', 'Arjun Mehta');
    expect(button(t).onTap, isNotNull);

    // Starting on the admin login makes it an admin login, which needs both.
    await type(t, 'Username', 'admin');
    expect(button(t).label, 'Log in as admin');
    expect(button(t).onTap, isNull);
    // Changed their mind.
    await type(t, 'Username', '');
    expect(button(t).label, 'Continue as guest');

    await submit(t);
    expect(app.signedIn, isTrue);
    expect(app.isAdmin, isFalse);
    expect(app.profile?.name, 'Arjun Mehta');
    expect(find.text('Lobby'), findsOneWidget);
  });

  testWidgets('an admin signs in on the same form; a wrong password says so and stays put', (t) async {
    final app = await open(t);
    await type(t, 'Your name', 'Priya Sharma');
    await type(t, 'Username', kAdminUsername);
    await type(t, 'Password', 'not it');
    expect(button(t).label, 'Log in as admin');

    await submit(t);
    expect(find.text('Wrong username or password.'), findsOneWidget);
    expect(app.isAdmin, isFalse);
    expect(find.text('Lobby'), findsNothing);
    // The password is cleared to try again; the rest stays.
    expect(t.widget<GlassField>(field('Password')).controller.text, isEmpty);
    expect(t.widget<GlassField>(field('Username')).controller.text, kAdminUsername);

    await type(t, 'Password', kAdminPassword);
    await submit(t);
    expect(app.isAdmin, isTrue);
    expect(app.profile?.name, 'Priya Sharma');
    expect(find.text('Lobby'), findsOneWidget);
  });

  testWidgets('"Admin login" from a guest\'s profile has their name and starts in the username field', (t) async {
    await open(
      t,
      prefs: {'member_id': 'arjun', 'member_name': 'Arjun Mehta', 'role': 'guest'},
      screen: const OnboardingScreen(adminLogin: true, canGoBack: true),
    );
    expect(t.widget<GlassField>(field('Your name')).controller.text, 'Arjun Mehta');
    final username = t.widget<EditableText>(find.descendant(of: field('Username'), matching: find.byType(EditableText)));
    expect(username.focusNode.hasFocus, isTrue);
  });
}
