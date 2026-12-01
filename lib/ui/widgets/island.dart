import 'dart:io' show Platform;
import 'dart:math';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';

class _IslandMessage {
  _IslandMessage(this.title, this.subtitle, this.icon, this.hold);
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Duration hold;
}

/// Dynamic-Island-style notifications: a black pill that grows out of the top
/// of the screen, shows the message, then shrinks back.
abstract final class Island {
  static final List<_IslandMessage> _queue = [];
  static final ValueNotifier<int> _signal = ValueNotifier(0);
  static OverlayEntry? _entry;

  static void show(
    OverlayState? overlay, {
    required String title,
    String? subtitle,
    IconData? icon,
    Duration hold = const Duration(milliseconds: 2600),
  }) {
    if (overlay == null) return;
    // Drop duplicates already waiting in line.
    if (_queue.any((m) => m.title == title && m.subtitle == subtitle)) return;
    _queue.add(_IslandMessage(title, subtitle, icon, hold));
    if (_queue.length > 4) _queue.removeAt(0);
    if (_entry == null) {
      _entry = OverlayEntry(builder: (_) => const _IslandView());
      overlay.insert(_entry!);
    }
    _signal.value++;
  }

  static void _remove() {
    _entry?.remove();
    _entry = null;
  }
}

class _IslandView extends StatefulWidget {
  const _IslandView();

  @override
  State<_IslandView> createState() => _IslandViewState();
}

class _IslandViewState extends State<_IslandView> with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  _IslandMessage? _current;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 750),
      reverseDuration: const Duration(milliseconds: 450),
    );
    Island._signal.addListener(_pump);
    WidgetsBinding.instance.addPostFrameCallback((_) => _pump());
  }

  @override
  void dispose() {
    Island._signal.removeListener(_pump);
    _c.dispose();
    super.dispose();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    while (Island._queue.isNotEmpty && mounted) {
      setState(() => _current = Island._queue.removeAt(0));
      HapticFeedback.lightImpact();
      await _c.forward(from: 0);
      await Future<void>.delayed(_current!.hold);
      if (!mounted) return;
      await _c.reverse();
    }
    _running = false;
    if (mounted) Island._remove();
  }

  @override
  Widget build(BuildContext context) {
    final msg = _current;
    if (msg == null) return const SizedBox.shrink();
    final mq = MediaQuery.of(context);
    final hasIsland = Platform.isIOS && mq.padding.top >= 51 && mq.size.shortestSide < 600;
    final restTop = mq.padding.top + 6;
    final maxW = min(mq.size.width - 24, 400.0);

    // On Dynamic Island iPhones the pill starts exactly over the hardware
    // island, then drops below the status bar as it expands.
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final expand = Curves.easeOutCubic.transform(((_c.value - 0.1) / 0.9).clamp(0.0, 1.0));
        return Positioned(
          top: hasIsland ? lerpDouble(11, restTop, expand)! : restTop,
          left: 0,
          right: 0,
          // Purely informational: never block the header buttons beneath it.
          child: IgnorePointer(child: child!),
        );
      },
      child: Center(
        child: Material(
          type: MaterialType.transparency,
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final v = _c.value;
              final appear = Curves.easeOut.transform((v / 0.25).clamp(0.0, 1.0));
              final expand = Curves.easeOutBack.transform(((v - 0.15) / 0.85).clamp(0.0, 1.0));
              final w = lerpDouble(126, maxW, expand)!;
              final h = lerpDouble(37, 68, expand)!;
              final contentOpacity = ((expand - 0.55) / 0.45).clamp(0.0, 1.0);
              return Opacity(
                opacity: appear,
                child: Transform.scale(
                  scale: lerpDouble(0.6, 1, appear)!,
                  child: Container(
                    width: w,
                    height: h,
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: BorderRadius.circular(h / 2),
                      border: Border.all(color: DarkPalette.mint.withValues(alpha: 0.10 * expand.clamp(0, 1))),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.4 * expand.clamp(0, 1)),
                          blurRadius: 30,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Opacity(
                      opacity: contentOpacity,
                      child: OverflowBox(
                        maxWidth: maxW,
                        minWidth: maxW,
                        maxHeight: 68,
                        minHeight: 68,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(colors: [DarkPalette.pine, DarkPalette.sage]),
                                ),
                                child: Icon(msg.icon ?? CupertinoIcons.bell_fill, color: DarkPalette.mint, size: 20),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(msg.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: T.callout.copyWith(fontWeight: FontWeight.w600, fontSize: 15, color: DarkPalette.mint)),
                                    if (msg.subtitle != null)
                                      Text(msg.subtitle!,
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption.copyWith(color: DarkPalette.sage)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              const _Pulse(),
                              const SizedBox(width: 6),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse();
  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: DarkPalette.mint,
            boxShadow: [BoxShadow(color: DarkPalette.mint.withValues(alpha: 0.7), blurRadius: 8)],
          ),
        ),
      );
}
