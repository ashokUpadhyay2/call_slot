import 'dart:ui';

import 'package:flutter/material.dart';

/// A fixed-extent list that animates every change: new items glide in from
/// the side, removed items lift away and blur out, and reorders slide each
/// tile to its new position with a little liquid overshoot.
class AnimatedQueue<T> extends StatefulWidget {
  const AnimatedQueue({
    super.key,
    required this.items,
    required this.idOf,
    required this.itemBuilder,
    required this.itemExtent,
    this.spacing = 10,
  });

  final List<T> items;
  final String Function(T item) idOf;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final double itemExtent;
  final double spacing;

  @override
  State<AnimatedQueue<T>> createState() => _AnimatedQueueState<T>();
}

class _Slot<T> {
  _Slot(this.id, this.item, this.index, this.controller);
  final String id;
  T item;
  int index;
  final AnimationController controller;
  bool leaving = false;
}

class _AnimatedQueueState<T> extends State<AnimatedQueue<T>> with TickerProviderStateMixin {
  final Map<String, _Slot<T>> _slots = {};

  AnimationController _controller() => AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 560),
        reverseDuration: const Duration(milliseconds: 420),
      );

  @override
  void initState() {
    super.initState();
    for (var i = 0; i < widget.items.length; i++) {
      final item = widget.items[i];
      final id = widget.idOf(item);
      final c = _controller();
      _slots[id] = _Slot(id, item, i, c);
      Future.delayed(Duration(milliseconds: 70 * i), () {
        if (mounted) c.forward();
      });
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedQueue<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = <String>{};
    for (var i = 0; i < widget.items.length; i++) {
      final item = widget.items[i];
      final id = widget.idOf(item);
      ids.add(id);
      final slot = _slots[id];
      if (slot == null) {
        _slots[id] = _Slot(id, item, i, _controller()..forward());
      } else {
        slot
          ..item = item
          ..index = i;
        if (slot.leaving) {
          slot.leaving = false;
          slot.controller.forward();
        }
      }
    }
    for (final slot in _slots.values.where((s) => !ids.contains(s.id) && !s.leaving).toList()) {
      slot.leaving = true;
      slot.controller.reverse().whenCompleteOrCancel(() {
        if (mounted && slot.leaving) {
          setState(() => _slots.remove(slot.id));
          slot.controller.dispose();
        }
      });
    }
  }

  @override
  void dispose() {
    for (final s in _slots.values) {
      s.controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final extent = widget.itemExtent + widget.spacing;
    final count = widget.items.length;
    // Leaving tiles render underneath the rest.
    final ordered = [
      ..._slots.values.where((s) => s.leaving),
      ..._slots.values.where((s) => !s.leaving),
    ];
    return AnimatedContainer(
      duration: const Duration(milliseconds: 480),
      curve: Curves.easeOutCubic,
      height: count == 0 ? 0 : count * extent - widget.spacing,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final s in ordered)
            AnimatedPositioned(
              key: ValueKey(s.id),
              duration: const Duration(milliseconds: 650),
              curve: Curves.easeOutBack,
              left: 0,
              right: 0,
              top: s.index * extent,
              height: widget.itemExtent,
              child: IgnorePointer(
                ignoring: s.leaving,
                child: _SlotTransition(
                  animation: s.controller,
                  leaving: s.leaving,
                  child: widget.itemBuilder(context, s.item, s.index),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SlotTransition extends AnimatedWidget {
  const _SlotTransition({required Animation<double> animation, required this.leaving, required this.child})
      : super(listenable: animation);

  final bool leaving;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final raw = (listenable as Animation<double>).value;
    final v = Curves.easeOutCubic.transform(raw.clamp(0.0, 1.0));
    final inv = 1 - v;
    final offset = leaving ? Offset(0, -26 * inv) : Offset(46 * inv, 0);
    final scale = leaving ? 1 + 0.05 * inv : 0.9 + 0.1 * v;
    final sigma = 7 * inv;
    // Keep the same widget structure at rest so tile state is never remounted.
    return Opacity(
      opacity: v,
      child: ImageFiltered(
        enabled: sigma > 0.3,
        imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: Transform.translate(
          offset: offset,
          child: Transform.scale(scale: scale, child: child),
        ),
      ),
    );
  }
}
