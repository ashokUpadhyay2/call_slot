import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/ids.dart';
import '../../models/member.dart';
import '../../theme/app_theme.dart';

/// Up to two initials: first + last word ("Ana Lopez" → "AL", "Ben" → "B").
String initialsOf(String name) {
  final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return '?';
  final first = words.first.characters.first;
  final last = words.length > 1 ? words.last.characters.first : '';
  return (first + last).toUpperCase();
}

/// A person's monogram: their initials on a flat, muted disc. The tone is
/// picked from their id so it stays the same on every device.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.member, this.size = 44, this.online, this.ring = false});

  final Member member;
  final double size;

  /// Shows a presence dot when non-null.
  final bool? online;
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = Palette.monograms[stableHash(member.id) % Palette.monograms.length];
    final initials = initialsOf(member.name);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: bg,
              border: Border.all(
                color: Palette.mint.withValues(alpha: ring ? 0.85 : 0.14),
                width: ring ? 2 : 1,
              ),
              boxShadow: [
                if (ring) BoxShadow(color: Palette.sage.withValues(alpha: 0.35), blurRadius: size * 0.3),
              ],
            ),
            child: Text(
              initials,
              maxLines: 1,
              style: TextStyle(
                color: fg,
                fontSize: size * (initials.length > 1 ? 0.36 : 0.42),
                height: 1,
                fontWeight: FontWeight.w600,
                letterSpacing: size * 0.01,
              ),
            ),
          ),
          if (online != null)
            Positioned(
              right: -1,
              bottom: -1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: size * 0.3,
                height: size * 0.3,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: online! ? Palette.mint : Palette.pine,
                  border: Border.all(color: Palette.ink, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Overlapping avatars; new faces pop in with a springy bounce.
class AvatarStack extends StatelessWidget {
  const AvatarStack({super.key, required this.members, this.size = 32, this.max = 4});

  final List<Member> members;
  final double size;
  final int max;

  @override
  Widget build(BuildContext context) {
    final shown = members.take(max).toList();
    final extra = members.length - shown.length;
    final step = size * 0.62;
    final count = shown.length + (extra > 0 ? 1 : 0);
    return SizedBox(
      height: size,
      width: count == 0 ? 0 : size + step * (count - 1),
      child: Stack(
        children: [
          for (var i = 0; i < shown.length; i++)
            Positioned(
              key: ValueKey(shown[i].id),
              left: i * step,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: Color(0x66051F20), blurRadius: 6)],
                ),
                child: Avatar(member: shown[i], size: size),
              ).animate().scale(
                    begin: const Offset(0.3, 0.3),
                    duration: 600.ms,
                    curve: Curves.elasticOut,
                  ),
            ),
          if (extra > 0)
            Positioned(
              left: shown.length * step,
              child: Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Palette.forest,
                  border: Border.all(color: Palette.mint.withValues(alpha: 0.3)),
                ),
                child: Text('+$extra', style: T.caption.copyWith(color: Palette.mint, fontSize: size * 0.36)),
              ),
            ),
        ],
      ),
    );
  }
}
