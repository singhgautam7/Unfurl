// The "Go back" chip stays for Motion.chipLinkBack, and Go to leaves no keyboard behind.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'goto_search_test.dart' show doc, phone, showChrome;
import 'scaffold_position_test.dart' show rig, app, settle, finish, Rig;

double _opacity(WidgetTester t) => t
    .widget<AnimatedOpacity>(find.ancestor(of: find.text('Go back'), matching: find.byType(AnimatedOpacity)).first)
    .opacity;

void main() {
  testWidgets('the Go back chip outlasts the first seconds, then fades at 6 s', (WidgetTester tester) async {
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 200; i++) 'Paragraph $i. ${'word ' * 40}']);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const ValueKey<String>('goto')));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '50');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settle(tester); // about 1 s
    expect(FocusManager.instance.primaryFocus?.context?.widget is EditableText, isFalse);
    expect(find.text('Go back'), findsOneWidget);
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(seconds: 3));
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Go back'), findsNothing);
    // The same jump again brings the chip back with a fresh 6 s (it used to stay faded).
    await tester.tap(find.byKey(const ValueKey<String>('goto')));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '50');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settle(tester);
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(seconds: 5));
    expect(_opacity(tester), 1);
    await finish(tester);
  });
}
