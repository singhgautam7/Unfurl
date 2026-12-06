import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/design_system/buttons.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'goto_search_test.dart' show phone, showChrome, doc;
import 'scaffold_position_test.dart' show rig, app, settle, finish, Rig;

Finder button(String label) =>
    find.byWidgetPredicate((Widget w) => w is AppIconButton && w.semanticLabel == label, description: label);

Finder disc(String label) => find.descendant(
  of: button(label),
  matching: find.byWidgetPredicate((Widget w) => w is SizedBox && w.width == 40 && w.height == 40),
);

void main() {
  testWidgets('reader bars: discs, search lives in the overflow, results chevron points up when collapsed', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 20; i++) 'alpha beta $i']);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await showChrome(tester);
    for (final String l in <String>['Back', 'More options', 'Contents', 'Reading settings']) {
      expect(disc(l), findsOneWidget, reason: l);
      expect(tester.widget<AppIconButton>(button(l)).kind, isNull, reason: l);
      expect(tester.widget<AppIconButton>(button(l)).filled, isTrue, reason: l);
    }
    expect(button('Search in book'), findsNothing);
    await tester.tap(button('More options'));
    await settle(tester);
    expect(find.text('Search in book'), findsOneWidget);
    await tester.tap(find.text('Search in book'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'alpha');
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    final Finder chevron = find.byIcon(Icons.expand_less_rounded);
    expect(chevron, findsOneWidget);
    double turn() => tester
        .widget<Transform>(find.ancestor(of: chevron, matching: find.byType(Transform)).first)
        .transform
        .getRotation()
        .entry(0, 0);
    expect(turn(), closeTo(-1, 1e-6)); // list open: pointing down
    await tester.tap(chevron);
    await settle(tester);
    expect(turn(), closeTo(1, 1e-6)); // collapsed: pointing up
    await finish(tester);
    h.dispose();
  });
}
