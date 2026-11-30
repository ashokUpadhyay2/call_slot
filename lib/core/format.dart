String _two(int v) => v.toString().padLeft(2, '0');

/// 3:05 PM  /  15:05
String fmtTime(DateTime t, {bool use24h = false}) {
  if (use24h) return '${_two(t.hour)}:${_two(t.minute)}';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${_two(t.minute)} ${t.hour < 12 ? 'AM' : 'PM'}';
}

/// 45m  /  1h  /  1h 20m
String fmtMinutes(int minutes) {
  if (minutes < 60) return '${minutes}m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

/// 07:42  /  1:02:09 — always positive.
String fmtCountdown(Duration d) {
  final s = d.inSeconds.abs();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  return h > 0 ? '$h:${_two(m)}:${_two(sec)}' : '${_two(m)}:${_two(sec)}';
}

/// 12m 30s  /  45s  /  1h 4m
String fmtElapsed(Duration d) {
  final s = d.inSeconds.abs();
  if (s < 60) return '${s}s';
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  if (h > 0) return '${h}h ${m}m';
  return sec == 0 ? '${m}m' : '${m}m ${sec}s';
}

/// "now", "in 4 min", "in 1h 20m"
String fmtFromNow(Duration d) {
  final m = (d.inSeconds / 60).ceil();
  if (m <= 0) return 'now';
  return 'in ${m < 60 ? '$m min' : fmtMinutes(m)}';
}

String greetingFor(DateTime t) {
  if (t.hour < 12) return 'Good morning';
  if (t.hour < 17) return 'Good afternoon';
  return 'Good evening';
}
