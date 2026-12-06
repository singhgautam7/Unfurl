import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/insights/insights_data.dart';
import 'package:unfurl/features/insights/insights_widgets.dart';

const List<String> tips = <String>['Mon, 1 Dec · 10 min read', 'Tue, 2 Dec · 42 min read', 'Wed, 3 Dec · no reading'];

Widget host() => MaterialApp(
  theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
  home: const MotionScope(
    level: MotionLevel.off,
    child: Scaffold(
      body: Column(
        children: <Widget>[
          SizedBox(height: 40),
          SizedBox(
            width: 300,
            child: BarChart(values: <int>[10, 42, 0], labels: <String>['M', 'T', 'W'], tips: tips),
          ),
          SizedBox(height: 300, width: 300),
        ],
      ),
    ),
  ),
);

Offset bar(WidgetTester t, int i) {
  final Rect r = t.getRect(find.byType(BarChart));
  return Offset(r.left + (i + 0.5) * r.width / 3, r.top + 40);
}

void main() {
  testWidgets('tap shows the popup; same bar or elsewhere dismisses; drag moves it', (WidgetTester t) async {
    await t.pumpWidget(host());
    await t.pumpAndSettle();
    expect(find.text(tips[1]), findsNothing);
    await t.tapAt(bar(t, 1));
    await t.pumpAndSettle();
    expect(find.text(tips[1]), findsOneWidget);
    await t.tapAt(bar(t, 1));
    await t.pumpAndSettle();
    expect(find.text(tips[1]), findsNothing);
    await t.tapAt(bar(t, 0));
    await t.pumpAndSettle();
    expect(find.text(tips[0]), findsOneWidget);
    await t.tapAt(const Offset(150, 300));
    await t.pumpAndSettle();
    expect(find.text(tips[0]), findsNothing);
    final TestGesture g = await t.startGesture(bar(t, 0));
    await g.moveTo(bar(t, 1));
    await t.pumpAndSettle();
    expect(find.text(tips[1]), findsOneWidget);
    await g.moveTo(bar(t, 2));
    await t.pumpAndSettle();
    expect(find.text(tips[2]), findsOneWidget);
    expect(find.text(tips[1]), findsNothing);
    await g.up();
  });

  testWidgets('each bar has a semantics label', (WidgetTester t) async {
    final SemanticsHandle h = t.ensureSemantics();
    await t.pumpWidget(host());
    await t.pumpAndSettle();
    final List<String> labels = <String>[];
    void walk(SemanticsNode n) {
      if (n.label.isNotEmpty) labels.add(n.label);
      n.visitChildren((SemanticsNode c) {
        walk(c);
        return true;
      });
    }

    walk(t.getSemantics(find.byType(BarChart)));
    expect(labels, containsAll(tips));
    h.dispose();
  });

  test('tip text', () {
    expect(barTip('Tue, 3 Dec', 42), 'Tue, 3 Dec · 42 min read');
    expect(barTip('Tue, 3 Dec', 190), 'Tue, 3 Dec · 3 h 10 min read');
    expect(barTip('Tue, 3 Dec', 0), 'Tue, 3 Dec · no reading');
    expect(formatWeekday(DateTime(2026, 12, 3), now: DateTime(2026, 12, 5)), 'Thu, 3 Dec');
  });
}
