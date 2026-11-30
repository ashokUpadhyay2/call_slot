/// A room the admin has opened before, so it can be opened again without
/// typing its details each time.
class SavedRoom {
  const SavedRoom({
    required this.name,
    required this.meetingWith,
    required this.minutes,
    required this.usedAt,
  });

  final String name;
  final String meetingWith;

  /// How long the admin was available last time.
  final int minutes;
  final DateTime usedAt;

  String get key => name.trim().toLowerCase();

  Map<String, dynamic> toJson() => {
        'n': name,
        'w': meetingWith,
        'min': minutes,
        'at': usedAt.millisecondsSinceEpoch,
      };

  factory SavedRoom.fromJson(Map<String, dynamic> j) => SavedRoom(
        name: j['n'] as String,
        meetingWith: (j['w'] as String?) ?? '',
        minutes: (j['min'] as num?)?.toInt() ?? 120,
        usedAt: DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0),
      );
}
