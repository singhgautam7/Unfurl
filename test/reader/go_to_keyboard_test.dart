// "Go to" closes with a result: the keyboard goes with it, and nothing under the sheet takes it back.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/reader/sheets.dart';

bool get _typing => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

void main() {
  testWidgets('Go to: the field is unfocused once the sheet has closed', (t) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MotionScope(
        level: MotionLevel.expressive,
        child: MaterialApp(
          navigatorKey: nav,
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          // The page under the sheet still remembers a focused search field.
          home: const Scaffold(body: TextField(autofocus: true)),
        ),
      ),
    );
    await t.pump();
    int? result;
    unawaited(showGoToSheet(nav.currentContext!, pages: 100, current: 3).then((int? v) => result = v));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(_typing, isTrue);
    await t.enterText(find.byType(TextField).last, '42');
    await t.testTextInput.receiveAction(TextInputAction.go);
    await t.pumpAndSettle();
    expect(result, 42);
    expect(find.byType(EditableText), findsOneWidget);
    expect(_typing, isFalse);
  });
}
