import 'package:call_slot/ui/widgets/common.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Rebuilds a [TickBuilder] with whatever interval [pace] holds.
class _Host extends StatefulWidget {
  const _Host({required this.pace, required this.onBuild});
  final ValueNotifier<Duration> pace;
  final VoidCallback onBuild;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Duration>(
        valueListenable: widget.pace,
        builder: (context, pace, _) => TickBuilder(
          interval: pace,
          builder: (context) {
            widget.onBuild();
            return const SizedBox();
          },
        ),
      );
}

void main() {
  testWidgets('a ticker built slow speeds up as soon as it is asked to', (tester) async {
    // Like the timeline: built with no meeting running (a slow 30 s pace),
    // then a meeting starts and it should count every second.
    final pace = ValueNotifier(const Duration(seconds: 30));
    var builds = 0;
    await tester.pumpWidget(_Host(pace: pace, onBuild: () => builds++));
    final first = builds;

    await tester.pump(const Duration(seconds: 5));
    expect(builds, first, reason: 'nothing due yet at the slow pace');

    pace.value = const Duration(seconds: 1);
    await tester.pump(); // the rebuild with the new pace
    final atSwitch = builds;

    // Five seconds at the new pace: about five ticks, not none.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(builds - atSwitch, inInclusiveRange(4, 6));

    // And back to slow: no more ticks every second.
    pace.value = const Duration(seconds: 30);
    await tester.pump();
    final atSlow = builds;
    await tester.pump(const Duration(seconds: 5));
    expect(builds, atSlow);

    await tester.pumpWidget(const SizedBox()); // disposes the timer
  });

  testWidgets('ticks keep coming, one per interval', (tester) async {
    var builds = 0;
    await tester.pumpWidget(TickBuilder(
      interval: const Duration(seconds: 1),
      alignTo: DateTime.now().subtract(const Duration(milliseconds: 400)),
      builder: (context) {
        builds++;
        return const SizedBox();
      },
    ));
    final first = builds;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(builds - first, inInclusiveRange(9, 11));
    await tester.pumpWidget(const SizedBox());
  });
}
