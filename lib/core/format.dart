String _two(int v) => v.toString().padLeft(2, '0');

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// 3:05 PM  /  15:05
String fmtTime(DateTime t, {bool use24h = false}) {
  if (use24h) return '${_two(t.hour)}:${_two(t.minute)}';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${_two(t.minute)} ${t.hour < 12 ? 'AM' : 'PM'}';
}

/// "3:00 – 5:00 PM", "11:30 AM – 1:00 PM", "15:00 – 17:00"
String fmtTimeRange(DateTime from, DateTime to, {bool use24h = false}) {
  if (use24h) return '${fmtTime(from, use24h: true)} – ${fmtTime(to, use24h: true)}';
  final a = fmtTime(from);
  final b = fmtTime(to);
  final samePeriod = (from.hour < 12) == (to.hour < 12);
  return samePeriod ? '${a.substring(0, a.length - 3)} – $b' : '$a – $b';
}

/// Tue 1 Dec
String fmtDay(DateTime t) => '${_weekdays[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}';

/// "Today", "Yesterday", or "Tue 1 Dec" (with the year when it isn't this one).
String fmtRelativeDay(DateTime t, DateTime now) {
  final d = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(d).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff == -1) return 'Tomorrow';
  return t.year == now.year ? fmtDay(t) : '${fmtDay(t)} ${t.year}';
}

String monthName(int month) => _monthNames[month - 1];

/// 45m  /  1h  /  1h 20m
String fmtMinutes(int minutes) {
  if (minutes < 60) return '${minutes}m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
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

String greetingFor(DateTime t) {
  if (t.hour < 12) return 'Good morning';
  if (t.hour < 17) return 'Good afternoon';
  return 'Good evening';
}

/// Quick picks for a tentative next meeting, each spelled out with the day it
/// points at so it still reads right days later ("Next week · Mon 7 Dec").
List<String> nextMeetingPresets(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  DateTime plus(int days) => DateTime(today.year, today.month, today.day + days);
  final nextMonday = plus(8 - today.weekday);
  final nextMonth = DateTime(today.year, today.month + 1);
  return [
    if (now.hour < 18) 'Later today',
    'Tomorrow morning · ${fmtDay(plus(1))}',
    'Tomorrow evening · ${fmtDay(plus(1))}',
    'In 2 days · ${fmtDay(plus(2))}',
    'Next week · w/c ${fmtDay(nextMonday)}',
    'In 2 weeks · ${fmtDay(plus(14))}',
    'Next month · ${monthName(nextMonth.month)}${nextMonth.year == today.year ? '' : ' ${nextMonth.year}'}',
  ];
}
