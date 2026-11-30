class Member {
  const Member({required this.id, required this.name});

  final String id;
  final String name;

  String get firstName {
    final parts = name.trim().split(RegExp(r'\s+'));
    return parts.isEmpty || parts.first.isEmpty ? 'Someone' : parts.first;
  }

  Member copyWith({String? name}) => Member(id: id, name: name ?? this.name);

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  factory Member.fromJson(Map<String, dynamic> json) => Member(
        id: json['id'] as String,
        name: (json['name'] as String?)?.trim().isNotEmpty == true ? json['name'] as String : 'Guest',
      );

  @override
  bool operator ==(Object other) => other is Member && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}
