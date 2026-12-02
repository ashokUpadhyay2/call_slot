import 'dart:convert';
import 'dart:math';

import 'package:call_slot/net/ble/ble_wire.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('messages survive being cut into Bluetooth-sized chunks', () {
    final rng = Random(7);
    final big = jsonEncode({
      't': 'state',
      'room': {
        'history': [for (var i = 0; i < 100; i++) {'id': 'e$i', 'note': 'Topic ${rng.nextInt(1 << 30)} · “quoted” ✓'}],
      },
    });
    for (final size in [20, 23, 182, 512]) {
      final chunks = bleFrames(big, size);
      expect(chunks.every((c) => c.length <= size), isTrue, reason: 'chunk size $size');
      final r = BleReassembler();
      String? out;
      for (var i = 0; i < chunks.length; i++) {
        out = r.add(chunks[i]);
        if (i < chunks.length - 1) expect(out, isNull);
      }
      expect(out, big);
    }
    // Deflating makes the room state far cheaper to send.
    expect(bleDeflate(big).length, lessThan(utf8.encode(big).length ~/ 2));
  });

  test('tiny and back-to-back messages; garbage is dropped, not fatal', () {
    final r = BleReassembler();
    for (final m in ['{}', '{"t":"hello"}', '']) {
      final chunks = bleFrames(m, 20);
      expect(chunks, hasLength(1));
      expect(r.add(chunks.single), m);
    }
    // Not deflate data: never throws, and isn't a message (the receivers
    // drop anything that isn't JSON).
    final junk = r.add([0, 1, 2, 3]);
    expect(junk == null || junk.isEmpty, isTrue);
    expect(r.add(bleFrames('{"ok":true}', 20).single), '{"ok":true}'); // still works afterwards
  });
}
