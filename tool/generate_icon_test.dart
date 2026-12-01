// Renders the app icon (the six palette pills, stacked) to assets/icon/.
// Run with: flutter test tool/generate_icon_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:call_slot/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _render(String path, {required bool background, double scale = 1}) async {
  const size = 1024.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, size, size));
  const full = Rect.fromLTWH(0, 0, size, size);

  if (background) {
    canvas.drawRect(
      full,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [DarkPalette.deep, DarkPalette.ink],
        ).createShader(full),
    );
    // Soft pine glow behind the stack.
    canvas.drawCircle(
      const Offset(size / 2, size * 0.56),
      size * 0.5,
      Paint()
        ..shader = RadialGradient(colors: [
          DarkPalette.pine.withValues(alpha: 0.75),
          DarkPalette.pine.withValues(alpha: 0),
        ]).createShader(Rect.fromCircle(center: const Offset(size / 2, size * 0.56), radius: size * 0.5)),
    );
  }

  canvas.save();
  canvas.translate(size / 2, size / 2);
  canvas.scale(scale);
  canvas.translate(-size / 2, -size / 2);

  const colors = [DarkPalette.ink, DarkPalette.deep, DarkPalette.forest, DarkPalette.pine, DarkPalette.sage, DarkPalette.mint];
  const pillW = 600.0, pillH = 250.0, step = 78.0;
  const total = pillH + step * 5;
  const top0 = (size - total) / 2;
  for (var i = 0; i < colors.length; i++) {
    final c = colors[i];
    final r = RRect.fromRectAndRadius(
      Rect.fromLTWH((size - pillW) / 2, top0 + i * step, pillW, pillH),
      const Radius.circular(pillH / 2),
    );
    // Shadow cast upward onto the pill behind.
    canvas.drawRRect(
      r.shift(const Offset(0, -10)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
    );
    canvas.drawRRect(
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(c, Colors.white, 0.14)!, c, Color.lerp(c, Colors.black, 0.15)!],
          stops: const [0, 0.35, 1],
        ).createShader(r.outerRect),
    );
    canvas.drawRRect(
      r.deflate(1.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = DarkPalette.mint.withValues(alpha: i == 0 ? 0.22 : 0.12),
    );
  }
  canvas.restore();

  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File(path)..createSync(recursive: true);
  file.writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  test('render app icon', () async {
    await _render('assets/icon/icon.png', background: true);
    // Android adaptive foreground: transparent, inset into the safe zone.
    await _render('assets/icon/icon_foreground.png', background: false, scale: 0.72);
  });
}
