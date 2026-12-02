import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/widgets/liquid_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _render(Size size, void Function(Canvas c) paint) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final image = await recorder.endRecording().toImage(size.width.toInt(), size.height.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  testWidgets('the half-resolution background looks the same as the full one', (t) async {
    await t.runAsync(() async {
      const size = Size(320, 690); // a phone, in logical pixels
      for (final brightness in Brightness.values) {
        Palette.brightness = brightness;
        for (final v in [0.0, 0.23, 0.58, 0.91]) {
          final layered = await _render(size, (c) => paintLiquidBackdrop(c, size, v));
          await LiquidBackdropImage.debugPrepare(size, 3, v);
          final fast = await _render(size, (c) => paintLiquidBackdropFast(c, size, v, devicePixelRatio: 3));
          final diffs = <int>[];
          var shift = 0;
          for (var i = 0; i < layered.length; i += 4) {
            diffs.add([0, 1, 2].map((k) => (layered[i + k] - fast[i + k]).abs()).reduce(max));
            shift += fast[i + 1] - layered[i + 1];
          }
          diffs.sort();
          final drift = shift / diffs.length;
          final p999 = diffs[(diffs.length * 0.999).floor()];
          // ignore: avoid_print
          print('${brightness.name} v=$v: drift ${drift.toStringAsFixed(2)}/255, 99.9% within $p999, max ${diffs.last}');
          // The same picture. The layered gradients are dithered (a step or
          // two of noise per pixel), so compare the overall colour, which
          // mustn't drift, and how far any pixel strays.
          expect(drift.abs(), lessThan(0.3));
          expect(p999, lessThanOrEqualTo(5));
          expect(diffs.last, lessThan(40)); // only droplet edges, antialiased a bit differently
        }
      }
    });
  });
}
