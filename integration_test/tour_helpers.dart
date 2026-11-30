import 'dart:io';
import 'dart:ui' as ui;

import 'package:call_slot/app_controller.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Directory get _snapDir => Directory('${Directory.systemTemp.path}/snaps');

/// Clears markers from a previous run.
void resetSnaps() {
  if (_snapDir.existsSync()) _snapDir.deleteSync(recursive: true);
}

/// Drops a marker file in the app's tmp dir; the host-side watcher polls for
/// it and takes a simulator screenshot within ~200 ms.
void mark(String name) {
  _snapDir.createSync(recursive: true);
  File('${_snapDir.path}/$name').writeAsStringSync('');
  // ignore: avoid_print
  print('SNAP:$name');
}

/// Marks a screenshot moment, then holds still briefly.
Future<void> snap(WidgetTester t, String name) async {
  mark(name);
  await pumpFor(t, const Duration(milliseconds: 1500));
}

/// Pump real frames for [d] so animations play as they would for a user.
Future<void> pumpFor(WidgetTester t, Duration d) async {
  final end = DateTime.now().add(d);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 32));
  }
}

Future<void> pumpUntil(
  WidgetTester t,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 60),
  String what = 'condition',
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TestFailure('Timed out waiting for $what');
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> pumpUntilFound(WidgetTester t, Finder f, {Duration timeout = const Duration(seconds: 60)}) =>
    pumpUntil(t, () => f.evaluate().isNotEmpty, timeout: timeout, what: f.describeMatch(Plurality.one));

AppController controllerOf(WidgetTester t) =>
    (find.byType(AppScope).evaluate().first.widget as AppScope).notifier!;

/// Where [capture] writes. On a simulator, pass a Mac folder with
/// `--dart-define=CAPS_DIR=/some/dir`: `flutter test` uninstalls the app (and
/// its tmp folder) when it finishes.
const _capsDir = String.fromEnvironment('CAPS_DIR');

/// Renders the exact current frame (including blur, overlays and toasts)
/// to NAME.png in [_capsDir], or tmp/caps/ inside the app container. Unlike a
/// simulator screenshot this has no latency, so it can catch sub-second moments.
Future<void> capture(WidgetTester t, String name) async {
  final view = t.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final physical = view.flutterView.physicalSize;
  final image = await layer.toImage(Offset.zero & physical);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final dir = Directory(_capsDir.isNotEmpty ? _capsDir : '${Directory.systemTemp.path}/caps')
    ..createSync(recursive: true);
  File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  // ignore: avoid_print
  print('CAPTURED:$name');
}
