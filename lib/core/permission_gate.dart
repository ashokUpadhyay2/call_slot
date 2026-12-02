/// Android shows one permission prompt at a time: a request made while
/// another is on screen is turned down on the spot, without asking. Opening
/// a room asks for notifications and for Bluetooth together, so every
/// prompt the app shows goes through here, one after the other.
class PermissionGate {
  PermissionGate._();

  static Future<void> _last = Future.value();

  /// Runs [ask] once every prompt asked for before it has been answered.
  static Future<T> run<T>(Future<T> Function() ask) {
    final result = _last.then((_) => ask());
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }
}
