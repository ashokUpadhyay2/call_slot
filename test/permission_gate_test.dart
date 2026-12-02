import 'dart:async';

import 'package:call_slot/core/permission_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a prompt waits until the one before it is answered', () async {
    final order = <String>[];
    final notifications = Completer<bool>();
    final first = PermissionGate.run(() {
      order.add('notifications asked');
      return notifications.future;
    });
    final second = PermissionGate.run(() async {
      order.add('bluetooth asked');
      return true;
    });

    await Future<void>.delayed(Duration.zero);
    expect(order, ['notifications asked'], reason: 'Bluetooth must not ask while the other prompt is up');

    notifications.complete(true);
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(order, ['notifications asked', 'bluetooth asked']);
  });

  test('a prompt that fails doesn’t hold up the next', () async {
    final failed = PermissionGate.run<bool>(() async => throw StateError('no activity'));
    final next = PermissionGate.run(() async => true);
    await expectLater(failed, throwsStateError);
    expect(await next, isTrue);
  });
}
