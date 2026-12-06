// A field in a sheet or under a pushed page must not take the keyboard back when its route pops.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/design_system/search_field.dart';
import 'package:unfurl/design_system/sheets.dart';

bool get _typing =>
    FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null ||
    FocusManager.instance.primaryFocus?.context?.widget is EditableText;

void main() {
  testWidgets('a sheet field unfocuses when the sheet pops, and the field under it does not regain focus', (t) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MotionScope(
        level: MotionLevel.expressive,
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext c) {
                ctx = c;
                return const TextField(key: ValueKey<String>('under'), autofocus: true);
              },
            ),
          ),
        ),
      ),
    );
    await t.pump();
    expect(_typing, isTrue);
    unawaited(
      pushHeldSheet<int>(
        context: ctx,
        builder: (BuildContext c) => TextControllerScope(
          builder: (BuildContext c, TextEditingController text) =>
              TextField(controller: text, autofocus: true, onSubmitted: (_) => Navigator.of(c).pop(1)),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.enterText(find.byType(TextField).last, '5');
    await t.testTextInput.receiveAction(TextInputAction.go);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(EditableText), findsOneWidget);
    expect(_typing, isFalse);
  });

  testWidgets('returning from a pushed page does not refocus the search field', (t) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: TextField(autofocus: true)),
      ),
    );
    await t.pump();
    expect(_typing, isTrue);
    dismissKeyboard(); // what openDocument does before it pushes
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('book')))));
    await t.pumpAndSettle();
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(_typing, isFalse);
  });
}
