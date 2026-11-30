// Visual + frame-timing check of the glass UI on ONE device or simulator.
//
//   flutter test integration_test/glass_perf_test.dart -d <device>
//
// For real numbers run it on a phone in profile mode:
//   flutter drive --profile -d <device> \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/glass_perf_test.dart
//
// Prints one "PERF ..." line per scenario and captures PNGs to tmp/caps/ in
// the app container (see tour_helpers.capture).
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:call_slot/main.dart' as app;
import 'package:call_slot/models/member.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/ui/widgets/avatar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tour_helpers.dart';

/// The live test binding draws a frame on every vsync no matter what (it
/// re-schedules after each frame), so "frames drawn" says nothing about the
/// app. Instead count frames that begin with app callbacks queued — running
/// tickers and frame callbacks like the ambient clock's — i.e. the frames the
/// app itself would have asked the screen for.
class _AppFrameCounter {
  bool counting = false;
  int frames = 0;

  void install() {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final original = dispatcher.onBeginFrame;
    dispatcher.onBeginFrame = (timeStamp) {
      if (counting && SchedulerBinding.instance.transientCallbackCount > 0) frames++;
      original?.call(timeStamp);
    };
  }
}

final _binding = _AppFrameCounter();

/// Sits still for [d] without pumping (a pump is itself a frame request).
Future<void> idle(Duration d) => Future<void>.delayed(d);

/// Runs [body] while recording every frame's build and raster time.
Future<void> measure(WidgetTester t, String label, Future<void> Function() body) async {
  final timings = <FrameTiming>[];
  void onTimings(List<FrameTiming> batch) => timings.addAll(batch);
  SchedulerBinding.instance.addTimingsCallback(onTimings);
  _binding
    ..frames = 0
    ..counting = true;
  final sw = Stopwatch()..start();
  await body();
  _binding.counting = false;
  final seconds = sw.elapsedMilliseconds / 1000;
  final rate = _binding.frames / seconds;
  // Timings arrive in batches; give the engine a moment to flush the last one.
  await idle(const Duration(milliseconds: 1200));
  SchedulerBinding.instance.removeTimingsCallback(onTimings);

  double ms(Duration d) => d.inMicroseconds / 1000;
  String stats(List<double> v) {
    if (v.isEmpty) return 'n/a';
    v.sort();
    final avg = v.reduce((a, b) => a + b) / v.length;
    final p90 = v[min(v.length - 1, (v.length * 0.9).floor())];
    return 'avg ${avg.toStringAsFixed(2)} p90 ${p90.toStringAsFixed(2)} max ${v.last.toStringAsFixed(2)}';
  }

  final raster = [for (final f in timings) ms(f.rasterDuration)];
  final build = [for (final f in timings) ms(f.buildDuration)];
  // A frame misses a 60 Hz deadline if either thread takes longer than 16.7 ms.
  final slow = timings.where((f) => max(ms(f.buildDuration), ms(f.rasterDuration)) > 16.7).length;
  // ignore: avoid_print
  print('PERF $label | app frames ${rate.toStringAsFixed(1)}/s | timed ${timings.length} '
      '| raster ${stats(raster)} | build ${stats(build)} | >16.7ms $slow');
}

/// Where screenshots go. On a simulator, pass a Mac folder with
/// `--dart-define=CAPS_DIR=/some/dir`, since `flutter test` uninstalls the app
/// (and its tmp folder) when it finishes.
const _capsDir = String.fromEnvironment('CAPS_DIR');

Future<void> shot(WidgetTester t, String name) async {
  if (_capsDir.isEmpty) return capture(t, name);
  final view = t.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final image = await layer.toImage(Offset.zero & view.flutterView.physicalSize);
  final bytes = await image.toByteData(format: ImageByteFormat.png);
  File('$_capsDir/$name.png')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('glass check', (t) async {
    await (await SharedPreferences.getInstance()).clear();
    app.main();
    await pumpFor(t, const Duration(seconds: 3));
    _binding.install(); // after the app's bindings set up their frame handlers

    await t.enterText(find.byType(EditableText), 'Ashok Kumar');
    await pumpFor(t, const Duration(milliseconds: 500));
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpFor(t, const Duration(milliseconds: 600));
    await t.tap(find.text('Get started'));
    await pumpFor(t, const Duration(milliseconds: 2500));

    // A few rooms "elsewhere on the Wi-Fi" so the lobby has cards to render.
    final hosts = <HostSession>[
      for (final (name, emoji, who) in const [
        ('Design crit', '🎨', 'Maya'),
        ('Standup', '🚀', 'Leo'),
        ('1:1s with Priya', '☕️', 'Priya'),
        ('Hiring sync', '🧭', 'Sam'),
      ])
        await HostSession.create(
          self: Member(id: 'host-$name', name: who),
          name: name,
          emoji: emoji,
          meetingWith: who,
        ),
    ];
    // One busy room, so a card shows a live countdown.
    hosts[1]
      ..send('join', {'minutes': 10})
      ..send('start', {'id': hosts[1].state.entryOf('host-Standup')!.id});

    final discovery = controllerOf(t).discovery;
    await pumpUntil(t, () => discovery.rooms.length >= hosts.length && discovery.rooms.every((r) => r.info != null),
        timeout: const Duration(seconds: 40), what: 'rooms to be discovered');
    await pumpFor(t, const Duration(seconds: 2));
    await shot(t, 'glass_home');

    await measure(t, 'home idle', () => idle(const Duration(seconds: 5)));
    await measure(t, 'home scroll', () async {
      final list = find.byType(CustomScrollView).first;
      for (var i = 0; i < 4; i++) {
        await t.drag(list, const Offset(0, -260));
        await pumpFor(t, const Duration(milliseconds: 500));
        await t.drag(list, const Offset(0, 260));
        await pumpFor(t, const Duration(milliseconds: 500));
      }
    });

    await t.tap(find.byType(Avatar).first);
    await pumpFor(t, const Duration(milliseconds: 1200));
    await shot(t, 'glass_sheet');
    await measure(t, 'sheet idle', () => idle(const Duration(seconds: 3)));
    await t.tapAt(const Offset(40, 120)); // tap the dimmed page to dismiss
    await pumpFor(t, const Duration(milliseconds: 900));

    await measure(t, 'open room', () async {
      await t.tap(find.text('Standup'));
      await pumpFor(t, const Duration(milliseconds: 2500));
    });
    await shot(t, 'glass_room');
    await measure(t, 'room idle', () => idle(const Duration(seconds: 4)));

    for (final h in hosts) {
      await h.close();
    }
  });
}
