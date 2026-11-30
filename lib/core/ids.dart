import 'dart:math';

final Random _rng = Random.secure();
const String _alphabet = 'abcdefghijkmnpqrstuvwxyz23456789';

/// Short, URL-safe random identifier.
String newId([int length = 10]) =>
    List.generate(length, (_) => _alphabet[_rng.nextInt(_alphabet.length)]).join();

/// Deterministic hash that is identical on every device (unlike String.hashCode).
int stableHash(String s) {
  var h = 0;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}
