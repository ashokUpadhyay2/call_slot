/// A room the admin has opened before, so it can be opened again without
/// typing its details each time.
class SavedRoom {
  const SavedRoom({
    required this.name,
    this.agenda = '',
    required this.minutes,
    required this.usedAt,
  });

  final String name;

  /// What its meetings were about last time (may be empty).
  final String agenda;

  /// How long the admin was available last time.
  final int minutes;
  final DateTime usedAt;

  String get key => name.trim().toLowerCase();

  Map<String, dynamic> toJson() => {
        'n': name,
        if (agenda.isNotEmpty) 'ag': agenda,
        'min': minutes,
        'at': usedAt.millisecondsSinceEpoch,
      };

  // Rooms saved before agendas had a "meeting with" ('w') instead; it's no
  // longer asked for, so it's dropped.
  factory SavedRoom.fromJson(Map<String, dynamic> j) => SavedRoom(
        name: j['n'] as String,
        agenda: (j['ag'] as String?) ?? '',
        minutes: (j['min'] as num?)?.toInt() ?? 120,
        usedAt: DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0),
      );
}
