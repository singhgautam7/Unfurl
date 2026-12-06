// A motion level change (an accessibility service connecting turns motion Off) must not rebuild content that came in
// through [Reveal]: it keeps the same wrappers at every level, so the content keeps its state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/kit.dart';

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int n = 0;

  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: () => setState(() => n++), child: Text('count $n'));
}

void main() {
  testWidgets('content in a Reveal keeps its state across motion levels', (WidgetTester tester) async {
    Widget at(MotionLevel level) => MotionScope(
      level: level,
      child: const MaterialApp(home: Scaffold(body: Center(child: Reveal(child: _Counter())))),
    );
    await tester.pumpWidget(at(MotionLevel.expressive));
    await tester.pumpAndSettle();
    await tester.tap(find.text('count 0'));
    await tester.pump();
    for (final MotionLevel level in <MotionLevel>[MotionLevel.off, MotionLevel.subtle, MotionLevel.expressive]) {
      await tester.pumpWidget(at(level));
      await tester.pumpAndSettle();
      expect(find.text('count 1'), findsOneWidget, reason: 'state kept at $level');
    }
  });
}
