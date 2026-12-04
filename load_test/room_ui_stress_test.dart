// ignore_for_file: invalid_use_of_visible_for_testing_member
// UI stress tests: the room screen with 20 people in it, at phone and tablet
// sizes, text at 100–200 %, light and dark, as the admin and as a guest; the
// room's sheets; and the screen while the queue churns as fast as it can.
//
//   flutter test load_test/room_ui_stress_test.dart --reporter expanded
//
// Real Roboto metrics are loaded (Flutter's test font draws every letter as a
// full square, which would flag overflows no phone would show).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:call_slot/app.dart' show navigatorKey;
import 'package:call_slot/app_controller.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_link.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/screens/history_screen.dart';
import 'package:call_slot/ui/screens/room_screen.dart';
import 'package:call_slot/ui/screens/room_widgets.dart' show MeetingTile;
import 'package:call_slot/ui/sheets/sheets.dart';
import 'package:call_slot/ui/widgets/liquid_background.dart';
import 'package:call_slot/ui/widgets/time_chart.dart';
import 'package:call_slot/ui/widgets/transitions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart' show FakePeripheral, names, notes;

// ignore: avoid_print
void say(Object o) => print(o);

// ---------------------------------------------------------------------------
// Fonts

String get _flutterRoot {
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null && env.isNotEmpty) return env;
  // <root>/bin/cache/artifacts/engine/<platform>/flutter_tester(.exe)
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 5; i++) {
    dir = dir.parent;
  }
  return dir.path;
}

Future<void> _loadFonts() async {
  final dir = Directory('$_flutterRoot/bin/cache/artifacts/material_fonts');
  final roboto = dir
      .listSync()
      .whereType<File>()
      .where((f) => RegExp(r'roboto-[a-z]+\.ttf$').hasMatch(f.path.toLowerCase()) && !f.path.contains('italic'))
      .toList();
  if (roboto.isEmpty) throw StateError('Roboto not found in ${dir.path}');
  for (final family in ['Roboto', '.SF Pro Text', '.SF Pro Display', 'CupertinoSystemText', 'CupertinoSystemDisplay']) {
    final loader = FontLoader(family);
    for (final f in roboto) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }
  final icons = File('${dir.path}/materialicons-regular.otf');
  if (icons.existsSync()) {
    await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
  }
}

// ---------------------------------------------------------------------------
// An in-memory link (whole messages, no Bluetooth framing) and a raw guest.

class PlainLink implements RoomLink {
  late PlainLink other;
  void Function(String)? _onMessage;
  void Function()? _onDone;
  bool closed = false;

  static (PlainLink, PlainLink) pair() {
    final a = PlainLink();
    final b = PlainLink();
    a.other = b;
    b.other = a;
    return (a, b);
  }

  @override
  RoomTransport get transport => RoomTransport.bluetooth;

  @override
  void listen(void Function(String message) onMessage, {required void Function() onDone}) {
    _onMessage = onMessage;
    _onDone = onDone;
  }

  @override
  void send(String message) {
    if (closed) return;
    scheduleMicrotask(() {
      if (!other.closed) other._onMessage?.call(message);
    });
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    _onDone?.call();
    if (!other.closed) await other.close();
  }
}

/// A guest phone that only sends: what it sees comes back through the host.
class RawBot {
  RawBot(this.member, HostSession h) {
    final (mine, theirs) = PlainLink.pair();
    link = mine;
    h.debugAttach(theirs);
    mine.listen((_) {}, onDone: () {});
    send('hello', {'v': kProtocolVersion, 'member': member.toJson()});
  }
  final Member member;
  late final PlainLink link;
  void send(String t, [Map<String, dynamic> p = const {}]) => link.send(jsonEncode({...p, 't': t}));
}

// ---------------------------------------------------------------------------
// A room with 20 guests, 10 meetings behind it, one in progress and swaps.

const _admin = Member(id: 'admin', name: 'Priya Sharma');
const _me = Member(id: 'me', name: 'Alexandra Konstantinopoulou-Whitfield');

class Fixture {
  late AppController app;
  late HostSession host;
  final bots = <RawBot>[];
  ClientSession? guest;
  RoomSession get session => guest ?? host;

  Future<void> close() async {
    for (final b in bots) {
      await b.link.close();
    }
    await guest?.close();
    await host.close();
    ClientSession.debugDialBluetooth = null;
  }
}

Future<void> _wait(bool Function() ok, String what, {int seconds = 10}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('fixture: $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Builds the room for real (host engine + links). Run inside runAsync.
Future<Fixture> _buildRoom({required bool asGuest}) async {
  final f = Fixture();
  final self = asGuest ? _me : _admin;
  SharedPreferences.setMockInitialValues({
    'member_id': self.id,
    'member_name': self.name,
    'role': asGuest ? 'guest' : 'admin',
  });
  f.app = AppController();
  await f.app.init();
  f.host = await HostSession.create(
    self: _admin,
    name: 'Weekly 1:1s with Priya Sharma (Platform Engineering)',
    // A long agenda: the header and room menu have to cope with it.
    agenda: 'Management Discussions: Q3 planning, hiring and the platform roadmap',
    availableMinutes: 720,
    log: asGuest ? null : f.app.meetingLog,
    advertise: false,
  );
  final h = f.host;
  final n = asGuest ? 19 : 20;
  for (var i = 0; i < n; i++) {
    f.bots.add(RawBot(Member(id: 'g$i', name: names[i]), h));
  }
  if (asGuest) {
    ClientSession.debugDialBluetooth = (p) async {
      final (g, toHost) = PlainLink.pair();
      h.debugAttach(toHost);
      return g;
    };
    f.guest = ClientSession(
      self: _me,
      candidates: const [],
      bluetooth: FakePeripheral(),
      displayName: 'Weekly 1:1s',
      displayEmoji: '☕️',
    );
    unawaited(f.guest!.connect());
    await _wait(() => f.guest!.status == LinkStatus.live, 'guest live');
  }
  await _wait(() => h.state.online.length == 21, 'everyone online');

  final rng = Random(3);
  for (final b in f.bots) {
    b.send('join', {'minutes': 5 + rng.nextInt(26), 'note': notes[rng.nextInt(notes.length)]});
  }
  await _wait(() => h.state.waiting.length == n, 'all bots in line');
  // Ten meetings happen (each finish calls in the next person); those ten
  // line up again.
  h.send('start', {'id': h.state.upNext!.id});
  for (var i = 0; i < 10; i++) {
    h.send('finish', {'id': h.state.active!.id});
  }
  for (final b in f.bots) {
    if (h.state.entryOf(b.member.id) == null) b.send('join', {'minutes': 10, 'note': 'Follow-up'});
  }
  await _wait(() => h.state.queue.length == n, 'follow-ups back in line'); // one of them in a meeting
  if (asGuest) {
    f.guest!.send('join', {'minutes': 25, 'note': notes[5]});
    await _wait(() => h.state.entryOf('me') != null, 'me in line');
  }
  if (h.state.active == null) h.send('start', {'id': h.state.upNext!.id});
  // Two swap requests: between bots, and one to me / to someone near the top.
  final w = h.state.waiting;
  f.bots.firstWhere((b) => b.member.id == w[6].member.id).send('swap_request', {'id': w[7].id});
  final target = asGuest ? h.state.entryOf('me')! : w[2];
  f.bots.firstWhere((b) => b.member.id == w[9].member.id).send('swap_request', {'id': target.id});
  await _wait(() => h.state.swaps.length == 2, 'two swap requests');
  if (asGuest) await _wait(() => f.guest!.state?.revision == h.state.revision, 'guest caught up');
  return f;
}

// ---------------------------------------------------------------------------
// Collecting what breaks.

const _outDir = String.fromEnvironment('OUT_DIR');

class Findings {
  /// "message @ lib/file.dart:line" → where it happened (in order of first sighting).
  final Map<String, Set<String>> byKind = {};

  /// Full text of the first error of each kind (later ones are often fallout).
  final Map<String, String> firstText = {};
  int renders = 0;

  void add(FlutterErrorDetails d, String where) {
    final text = d.toString();
    final first = d.exceptionAsString().split('\n').first.trim();
    final loc = RegExp(r'lib[/\\][\w/\\.]+\.dart:\d+').allMatches(text).map((m) => m.group(0)!).firstOrNull ??
        RegExp(r'package:call_slot/[\w/.]+\.dart:\d+').firstMatch(text)?.group(0) ??
        '(no app frame)';
    final kind = '$first @ ${loc.replaceAll(r'\', '/')}';
    byKind.putIfAbsent(kind, () => {}).add(where);
    firstText.putIfAbsent(kind, () => '[$where]\n${text.split('\n').take(90).join('\n')}');
  }

  void report(String title) {
    say('==== $title: $renders screens checked ====');
    if (byKind.isEmpty) {
      say('  no overflows or exceptions');
      return;
    }
    byKind.forEach((k, where) {
      final list = where.toList()..sort();
      say('  • $k\n      first: ${firstText[k]!.split('\n').first}  seen in ${where.length}: '
          '${list.take(6).join(' | ')}${where.length > 6 ? ' | …' : ''}');
    });
    if (_outDir.isNotEmpty) {
      final name = title.replaceAll(RegExp(r'[^\w]+'), '_');
      File('$_outDir/errors_$name.txt').writeAsStringSync(firstText.values.join('\n\n${'=' * 100}\n\n'));
    }
  }
}

/// Runs [body] with every Flutter error collected into [f] (tagged [where]).
Future<void> _capture(WidgetTester t, Findings f, String Function() where, Future<void> Function() body) async {
  final old = FlutterError.onError;
  FlutterError.onError = (d) => f.add(d, where());
  try {
    await body();
    Object? e;
    while ((e = t.takeException()) != null) {
      f.add(FlutterErrorDetails(exception: e!), where());
    }
  } finally {
    FlutterError.onError = old;
  }
}

Widget _app(AppController app, Widget home) => AppScope(
      controller: app,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        builder: (context, child) => LiquidBackground(child: child!),
        home: home,
      ),
    );

Future<void> _frames(WidgetTester t, Duration total, {Duration step = const Duration(milliseconds: 50)}) async {
  for (var e = Duration.zero; e < total; e += step) {
    await t.pump(step);
  }
}

/// Scrolls every vertical scrollable on screen from top to bottom.
Future<void> _scrollThrough(WidgetTester t) async {
  final states = t.stateList<ScrollableState>(find.byType(Scrollable)).where((s) {
    final d = s.position.axisDirection;
    return (d == AxisDirection.down || d == AxisDirection.up) && s.position.hasContentDimensions;
  }).toList();
  for (final s in states) {
    final p = s.position;
    if (p.maxScrollExtent <= 0) continue;
    for (var off = 0.0; off < p.maxScrollExtent + p.viewportDimension; off += p.viewportDimension * 0.7) {
      p.jumpTo(min(off, p.maxScrollExtent));
      await t.pump(const Duration(milliseconds: 60));
    }
    p.jumpTo(0);
    await t.pump(const Duration(milliseconds: 60));
  }
}

const _sizes = <(String, Size, double)>[
  ('320×568 small phone', Size(320, 568), 2.0),
  ('384×853 Galaxy M06', Size(384, 853), 1.875),
  ('412×915 large phone', Size(412, 915), 2.625),
  ('768×1024 tablet', Size(768, 1024), 2.0),
  ('1180×820 tablet landscape', Size(1180, 820), 2.0),
];
const _scales = [1.0, 1.3, 2.0];

void _setView(WidgetTester t, Size size, double dpr, double scale) {
  t.view.physicalSize = size * dpr;
  t.view.devicePixelRatio = dpr;
  t.platformDispatcher.textScaleFactorTestValue = scale;
}

void _resetView(WidgetTester t) {
  t.view.resetPhysicalSize();
  t.view.resetDevicePixelRatio();
  t.platformDispatcher.clearTextScaleFactorTestValue();
  Palette.brightness = Brightness.dark;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  for (final asGuest in [false, true]) {
    final role = asGuest ? 'guest' : 'admin';

    testWidgets('$role: room with 20 people at every size, text scale and theme', (t) async {
      final f = (await t.runAsync(() => _buildRoom(asGuest: asGuest)))!;
      final found = Findings();
      addTearDown(() => _resetView(t));
      try {
        for (final (label, size, dpr) in _sizes) {
          for (final scale in _scales) {
            for (final b in [Brightness.dark, if (scale == 1.0) Brightness.light]) {
              final where = '$label @${(scale * 100).round()}% ${b.name}';
              _setView(t, size, dpr, scale);
              Palette.brightness = b;
              await _capture(t, found, () => where, () async {
                await t.pumpWidget(_app(f.app, RoomScreen(session: f.session)));
                await _frames(t, const Duration(milliseconds: 1500));
                await _scrollThrough(t);
              });
              found.renders++;
              await t.pumpWidget(const SizedBox());
            }
          }
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 5));
        await t.runAsync(f.close);
      }
      found.report('$role room screen, 20 people');
      expect(found.byKind, isEmpty, reason: 'the room screen should lay out cleanly everywhere');
    }, timeout: const Timeout(Duration(minutes: 10)));

    testWidgets('$role: sheets and screens with 20 people (small phone → tablet, 100% and 200% text)', (t) async {
      final f = (await t.runAsync(() => _buildRoom(asGuest: asGuest)))!;
      final found = Findings();
      addTearDown(() => _resetView(t));
      final s = f.session;
      final longest = f.host.state.waiting.reduce((a, b) => a.member.name.length >= b.member.name.length ? a : b);
      final sheets = <String, Widget Function()>{
        'People': () => PeopleSheet(session: s),
        'Room menu': () => RoomMenuSheet(session: s),
        'Entry actions (longest name)': () => EntryActionsSheet(entry: longest, session: s),
        if (asGuest) 'Join queue': () => JoinQueueSheet(session: s),
        if (asGuest)
          'Edit my slot': () => JoinQueueSheet(session: s, editing: true, initialMinutes: 25, initialNote: notes[5]),
      };
      try {
        for (final (label, size, dpr) in [_sizes[0], _sizes[1], _sizes[4]]) {
          for (final scale in [1.0, 2.0]) {
            _setView(t, size, dpr, scale);
            // The room behind the sheets (its own overflows are the other test's).
            await _capture(t, Findings(), () => '', () async {
              await t.pumpWidget(_app(f.app, RoomScreen(session: s)));
              await _frames(t, const Duration(milliseconds: 800));
            });
            for (final MapEntry(key: name, value: build) in sheets.entries) {
              final where = '$name · $label @${(scale * 100).round()}%';
              await _capture(t, found, () => where, () async {
                unawaited(showGlassSheet<void>(navigatorKey.currentContext!, builder: (_) => build()));
                await _frames(t, const Duration(milliseconds: 900));
                await _scrollThrough(t);
                navigatorKey.currentState!.pop();
                await _frames(t, const Duration(milliseconds: 600));
              });
              found.renders++;
            }
            if (!asGuest) {
              final where = 'Meeting history · $label @${(scale * 100).round()}%';
              await _capture(t, found, () => where, () async {
                unawaited(navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => HistoryScreen(session: s))));
                await _frames(t, const Duration(milliseconds: 1200));
                await _scrollThrough(t);
                navigatorKey.currentState!.pop();
                await _frames(t, const Duration(milliseconds: 600));
              });
              found.renders++;
            }
            await _capture(t, Findings(), () => '', () => t.pumpWidget(const SizedBox()));
          }
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 5));
        await t.runAsync(f.close);
      }
      found.report('$role sheets');
      expect(found.byKind, isEmpty, reason: 'sheets should lay out cleanly with a full room');
    }, timeout: const Timeout(Duration(minutes: 10)));

    for (final semantics in [true, false]) {
    testWidgets('$role: screen stays up while 20 people churn the queue (600 rapid changes, '
        'semantics ${semantics ? 'on' : 'off'})', semanticsEnabled: semantics, (t) async {
      final f = (await t.runAsync(() => _buildRoom(asGuest: asGuest)))!;
      final found = Findings();
      addTearDown(() => _resetView(t));
      final h = f.host;
      final rng = Random(11);
      var changes = 0;
      try {
        _setView(t, _sizes[1].$2, _sizes[1].$3, 1.3);
        await t.pumpWidget(_app(f.app, RoomScreen(session: f.session)));
        await _frames(t, const Duration(milliseconds: 1000));
        await _capture(t, found, () => 'churn step $changes', () async {
          for (var step = 0; step < 600; step++) {
            final st = h.state;
            final b = f.bots[rng.nextInt(f.bots.length)];
            final mine = st.entryOf(b.member.id);
            final roll = rng.nextInt(100);
            if (roll < 18) {
              final a = st.active;
              if (a != null) {
                h.send('finish', {'id': a.id});
              } else if (st.upNext != null) {
                h.send('start', {'id': st.upNext!.id});
              }
            } else if (mine == null) {
              b.send('join', {'minutes': 5 + rng.nextInt(20), 'note': notes[rng.nextInt(notes.length)]});
            } else if (roll < 35 && mine.isWaiting) {
              b.send('leave', {'id': mine.id});
            } else if (roll < 50 && mine.isWaiting) {
              final others = st.waiting.where((e) => e.member.id != b.member.id).toList();
              if (others.isNotEmpty) b.send('swap_request', {'id': others[rng.nextInt(others.length)].id});
            } else if (roll < 62) {
              final toMe = st.swapsTo(b.member.id);
              if (toMe.isNotEmpty) b.send('swap_respond', {'id': toMe.first.id, 'accept': rng.nextBool()});
            } else if (roll < 74 && mine.isWaiting) {
              b.send('edit', {'id': mine.id, 'minutes': 5 + rng.nextInt(25), 'note': notes[rng.nextInt(notes.length)]});
            } else if (roll < 84 && st.waiting.length > 2) {
              h.send('move', {'id': st.waiting[rng.nextInt(st.waiting.length)].id, 'delta': rng.nextInt(5) - 2});
            } else if (roll < 88 && st.waiting.isNotEmpty) {
              h.send('leave', {'id': st.waiting[rng.nextInt(st.waiting.length)].id}); // admin removes someone
            } else if (mine.isWaiting) {
              b.send('move', {'id': mine.id, 'delta': 1});
            }
            changes++;
            // Most changes land within a frame of each other; now and then the
            // screen gets a moment to finish its animations (cards flying to
            // "Completed", ripples…).
            await t.pump(Duration(milliseconds: step % 40 == 39 ? 700 : 16));
          }
          await _frames(t, const Duration(seconds: 2));
        });
        found.renders = changes;
        expect(find.byType(RoomScreen), findsOneWidget);
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 5));
        await t.runAsync(f.close);
      }
      say('$role churn: final revision ${h.state.revision}, ${h.state.queue.length} in queue, '
          '${h.state.completed.length} completed');
      found.report('$role screen under churn semantics ${semantics ? 'on' : 'off'}');
      expect(found.byKind, isEmpty, reason: 'rapid queue changes must not break the screen');
    }, timeout: const Timeout(Duration(minutes: 10)));
    }
  }

  // ---------------------------------------------------------------------------
  // Deterministic repros for what the churn turned up.

  // Completing a meeting calls in the next person at once, so the dock swaps
  // one meeting card for the next while the old one is still fading out.
  testWidgets('repro: admin swipes meetings complete back to back', (t) async {
    final f = (await t.runAsync(() => _buildRoom(asGuest: false)))!;
    final found = Findings();
    addTearDown(() => _resetView(t));
    final h = f.host;
    try {
      _setView(t, _sizes[1].$2, _sizes[1].$3, 1.0);
      await t.pumpWidget(_app(f.app, RoomScreen(session: h)));
      await _frames(t, const Duration(milliseconds: 1500));
      await _capture(t, found, () => 'back to back', () async {
        for (var i = 0; i < 3; i++) {
          final before = h.state.active!;
          final next = h.state.waiting.first;
          final tile = find
              .ancestor(of: find.textContaining('swipe when done'), matching: find.byType(MeetingTile))
              .hitTestable();
          final g = await t.startGesture(t.getCenter(tile.first));
          for (var s = 0; s < 14; s++) {
            await g.moveBy(const Offset(22, 0));
            await t.pump(const Duration(milliseconds: 16));
          }
          await g.up();
          await _frames(t, const Duration(milliseconds: 1500), step: const Duration(milliseconds: 16));
          expect(h.state.completed.first.id, before.id);
          expect(h.state.active?.id, next.id, reason: 'the next person goes straight in');
          expect(find.textContaining('Start with'), findsNothing);
          expect(find.textContaining('Next meeting with'), findsNothing);
        }
      });
      found.renders = 3;
    } finally {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
      await t.runAsync(f.close);
    }
    found.report('repro dock back to back');
    expect(found.byKind, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('repro: tapping chart rows A, B, A quickly', (t) async {
    final f = (await t.runAsync(() => _buildRoom(asGuest: false)))!;
    final found = Findings();
    addTearDown(() => _resetView(t));
    try {
      _setView(t, _sizes[1].$2, _sizes[1].$3, 1.0);
      await t.pumpWidget(_app(f.app, RoomScreen(session: f.host)));
      await _frames(t, const Duration(milliseconds: 2000));
      final rows = find
          .descendant(
            of: find.byType(GuestTimeChart),
            matching: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Row'),
          )
          .hitTestable();
      final n = rows.evaluate().length;
      say('chart rows tappable: $n');
      expect(n, greaterThanOrEqualTo(2));
      await _capture(t, found, () => 'quick taps', () async {
        for (final i in [0, 1, 0, 1, 0]) {
          await t.tap(rows.at(i), warnIfMissed: false);
          await t.pump(const Duration(milliseconds: 60));
        }
        await _frames(t, const Duration(milliseconds: 800));
      });
      found.renders = 5;
    } finally {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
      await t.runAsync(f.close);
    }
    found.report('repro chart taps');
    expect(found.byKind, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
