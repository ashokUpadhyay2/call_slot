import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Optional organisation-wide code required to set up an admin account on a
/// device. Build with `--dart-define=ADMIN_SETUP_CODE=...` so that only people
/// who know it can become admins. Without it, any device can set one up.
const String kAdminSetupCode = String.fromEnvironment('ADMIN_SETUP_CODE');

const int _kIterations = 60000;

/// The admin login stored on this device. Only a salted PBKDF2-HMAC-SHA256
/// hash of the password is kept.
class AdminAccount {
  const AdminAccount({
    required this.username,
    required this.salt,
    required this.hash,
    required this.iterations,
  });

  final String username;
  final String salt; // base64
  final String hash; // base64
  final int iterations;

  static Future<AdminAccount> create({required String username, required String password}) async {
    final rng = Random.secure();
    final salt = base64Encode(List<int>.generate(16, (_) => rng.nextInt(256)));
    final hash = await _derive(password, salt, _kIterations);
    return AdminAccount(username: username.trim(), salt: salt, hash: hash, iterations: _kIterations);
  }

  bool matchesUser(String username) => username.trim().toLowerCase() == this.username.toLowerCase();

  Future<bool> verify(String password) async {
    final candidate = await _derive(password, salt, iterations);
    return _constantTimeEquals(candidate, hash);
  }

  Map<String, dynamic> toJson() => {'u': username, 's': salt, 'h': hash, 'i': iterations};

  factory AdminAccount.fromJson(Map<String, dynamic> j) => AdminAccount(
        username: j['u'] as String,
        salt: j['s'] as String,
        hash: j['h'] as String,
        iterations: (j['i'] as num).toInt(),
      );
}

/// Runs off the UI isolate: tens of thousands of HMAC rounds take a moment.
Future<String> _derive(String password, String salt, int iterations) =>
    Isolate.run(() => base64Encode(pbkdf2(utf8.encode(password), base64Decode(salt), iterations)));

/// PBKDF2-HMAC-SHA256 with a single 32-byte output block.
List<int> pbkdf2(List<int> password, List<int> salt, int iterations) {
  final hmac = Hmac(sha256, password);
  var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
  final out = List<int>.of(u);
  for (var i = 1; i < iterations; i++) {
    u = hmac.convert(u).bytes;
    for (var j = 0; j < out.length; j++) {
      out[j] ^= u[j];
    }
  }
  return out;
}

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}
