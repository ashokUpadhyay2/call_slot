/// A notable thing that happened in a room, shown as a toast on every device.
class RoomEvent {
  const RoomEvent({
    required this.kind,
    required this.title,
    this.subtitle,
    this.actorId,
    this.targetId,
  });

  /// joined · left · removed · started · finished · called · moved · presence ·
  /// swap_request · swap_declined · swapped · next · window · error
  ///
  /// swap_request, swap_declined and next are only shown to [targetId].
  final String kind;
  final String title;
  final String? subtitle;

  /// Who caused it.
  final String? actorId;

  /// Who it is about (e.g. the person who is now up).
  final String? targetId;

  bool get isError => kind == 'error';

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (actorId != null) 'actorId': actorId,
        if (targetId != null) 'targetId': targetId,
      };

  factory RoomEvent.fromJson(Map<String, dynamic> json) => RoomEvent(
        kind: (json['kind'] as String?) ?? 'info',
        title: (json['title'] as String?) ?? '',
        subtitle: json['subtitle'] as String?,
        actorId: json['actorId'] as String?,
        targetId: json['targetId'] as String?,
      );
}
