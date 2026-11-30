/// Admin sign-in, for now with one fixed set of credentials built into the
/// app. Override them per build without touching the code:
///
///   flutter run --dart-define=ADMIN_USERNAME=priya --dart-define=ADMIN_PASSWORD=...
///
/// Anything compiled into the app can be read out of it, so treat these as a
/// convenience lock for a trusted office, not real security.
const String kAdminUsername = String.fromEnvironment('ADMIN_USERNAME', defaultValue: 'admin');
const String kAdminPassword = String.fromEnvironment('ADMIN_PASSWORD', defaultValue: 'CallSlot@123');

/// Whether [username] / [password] are the admin credentials. The username
/// ignores case and surrounding spaces; the password must match exactly.
bool checkAdminCredentials(String username, String password) {
  final userOk = username.trim().toLowerCase() == kAdminUsername.toLowerCase();
  final passOk = _constantTimeEquals(password, kAdminPassword);
  return userOk && passOk;
}

bool _constantTimeEquals(String a, String b) {
  var diff = a.length ^ b.length;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i % (b.isEmpty ? 1 : b.length));
  }
  return diff == 0 && b.isNotEmpty;
}
