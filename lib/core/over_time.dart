/// Reminders for a meeting that has run past the time its guest asked for.
///
/// The admin and that guest get the first one the moment the time runs out,
/// with a slight buzz, then another every [every] until the meeting is
/// completed (or given more time). Each buzzes longer than the one before,
/// up to [buzzMs]'s last length.
abstract final class OverTime {
  /// Time between reminders.
  static const every = Duration(minutes: 1);

  /// How long each reminder vibrates, in milliseconds: the first is a slight
  /// buzz; from the last one on, they stay that long.
  static const buzzMs = [300, 700, 1200, 1800, 2500, 3000];

  /// The vibration for reminder number [reminder] (1 = the first).
  static int buzzFor(int reminder) => buzzMs[(reminder - 1).clamp(0, buzzMs.length - 1)];

  /// How many reminders are due by [now] for a meeting whose time ran out at
  /// [due]: 0 before then, 1 at [due], 2 a minute later, and so on.
  static int dueBy(DateTime due, DateTime now) =>
      now.isBefore(due) ? 0 : now.difference(due).inMicroseconds ~/ every.inMicroseconds + 1;

  /// When reminder number [reminder] goes off.
  static DateTime at(DateTime due, int reminder) => due.add(every * (reminder - 1));

  /// "Ana’s meeting is over time", then "… is 3 min over time".
  static String overBy(int reminder) => reminder <= 1 ? 'over time' : '${reminder - 1} min over time';
}
