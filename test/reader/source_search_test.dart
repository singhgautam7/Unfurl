// Markdown source view: Search lives in the overflow (no button in the top bar, no position subtitle), opens the
// shared header, its steppers are round discs, and Back closes search before it leaves the page.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/design_system/buttons.dart';
import 'package:unfurl/design_system/search_field.dart';
import 'package:unfurl/features/reader/chrome.dart';
import 'package:unfurl/features/reader/markdown_source_view.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/formats/text/markdown_source.dart';

void main() {
  testWidgets('search opens from the overflow, steps with discs and Back closes it', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 860);
    addTearDown(tester.view.reset);
    addTearDown(tester.view.resetViewInsets);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences p = await SharedPreferences.getInstance();
    final String text = <String>[for (int i = 0; i < 40; i++) i % 10 == 0 ? 'alpha line $i' : 'plain line $i']
        .join('\n');
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[prefsProvider.overrideWithValue(p)],
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MarkdownSourceView(
                    source: MarkdownSource.parse(Uint8List.fromList(utf8.encode(text))),
                    title: 'notes.md',
                    initialLine: 0,
                    onLine: (_) {},
                    onRendered: (_) {},
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Source'), findsNothing, reason: 'no subtitle in the header');
    expect(find.bySemanticsLabel('Search in source'), findsNothing, reason: 'no search button in the bar');
    await tester.tap(find.bySemanticsLabel('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search in source'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchHeader), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'alpha');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('1 of 4 results'), findsOneWidget);
    final AppIconButton next = tester.widget<AppIconButton>(
      find.byWidgetPredicate((Widget w) => w is AppIconButton && w.semanticLabel == 'Next result'),
    );
    expect(next.kind, AppIconButtonKind.filled);
    await tester.tap(find.bySemanticsLabel('Next result'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 4 results'), findsOneWidget);
    // Next kept the field focused.
    final FocusNode focus = tester.widget<SearchField>(find.byType(SearchField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    // With the keyboard up, Back only hides it; the next Back closes search and stays on the page.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SearchHeader), findsOneWidget);
    expect(focus.hasFocus, isFalse);
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SearchHeader), findsNothing);
    expect(find.byType(MarkdownSourceView), findsOneWidget);
    h.dispose();
  });
}
