import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/pdf/pdf_screen.dart';
import 'package:unfurl/features/reader/sheets.dart';

void main() {
  test('progress reaches 100% only at the end of the document', () {
    expect(pdfProgress(10, 10, 0.2), closeTo(0.92, 1e-9));
    expect(pdfProgress(10, 10, 0.2, atEnd: true), 1);
    expect(pdfProgress(1, 10, 0), 0);
  });

  Future<void> open(WidgetTester t, void Function(int?) got) async {
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: Builder(
          builder: (BuildContext c) => TextButton(
            onPressed: () async => got(await showGoToSheet(c, current: 5, pages: 269)),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  testWidgets('a typed page is returned', (WidgetTester t) async {
    int? got;
    await open(t, (int? p) => got = p);
    expect(find.text('5'), findsOneWidget);
    await t.enterText(find.byType(TextField), '42');
    await t.tap(find.text('Go'));
    await t.pumpAndSettle();
    expect(got, 42);
  });

  testWidgets('an out of range page shows the error and stays', (WidgetTester t) async {
    int? got;
    await open(t, (int? p) => got = p);
    await t.enterText(find.byType(TextField), '300');
    await t.tap(find.text('Go'));
    await t.pumpAndSettle();
    expect(find.text('Pick a page from 1 to 269'), findsOneWidget);
    expect(got, isNull);
  });
}
