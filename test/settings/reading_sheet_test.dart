import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/features/reader/sheets.dart';

Future<ProviderContainer> _open(WidgetTester t, {required bool pdf}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final SharedPreferences p = await SharedPreferences.getInstance();
  await t.binding.setSurfaceSize(const Size(420, 1400));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(
    ProviderScope(
      overrides: <Override>[prefsProvider.overrideWithValue(p)],
      child: MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: MotionScope(
          level: MotionLevel.off,
          child: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showReadingSettings(context, pdf: pdf),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return ProviderScope.containerOf(t.element(find.text('open')));
}

void main() {
  testWidgets('Page settings: Reader colours shows only while Recolour pages is on', (WidgetTester t) async {
    final ProviderContainer c = await _open(t, pdf: true);
    expect(c.read(readingPrefsProvider).pdfRecolour, isFalse);
    expect(find.text('Reader colours').hitTestable(), findsNothing);
    await t.tap(find.bySemanticsLabel(RegExp('^Recolour pages')));
    await t.pumpAndSettle();
    expect(c.read(readingPrefsProvider).pdfRecolour, isTrue);
    expect(find.text('Reader colours').hitTestable(), findsOneWidget);
    expect(find.text('Keep screen on'), findsOneWidget);
    expect(find.text('Brightness'), findsOneWidget);
  });

  testWidgets('Reading settings: Line spacing row opens a choice sheet that applies at once', (WidgetTester t) async {
    final ProviderContainer c = await _open(t, pdf: false);
    expect(find.text('Medium'), findsWidgets);
    await t.tap(find.bySemanticsLabel(RegExp('^Line spacing')));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel(RegExp('^Loose')));
    await t.pumpAndSettle();
    expect(c.read(readingPrefsProvider).lineHeight, 1.8);
  });

  testWidgets('Reading settings: every group has a title, Page first', (WidgetTester t) async {
    await _open(t, pdf: false);
    for (final String g in <String>['PAGE', 'SCREEN', 'TEXT']) {
      expect(find.text(g), findsOneWidget);
    }
    expect(t.getTopLeft(find.text('PAGE')).dy, lessThan(t.getTopLeft(find.text('SCREEN')).dy));
    expect(t.getTopLeft(find.text('SCREEN')).dy, lessThan(t.getTopLeft(find.text('TEXT')).dy));
  });

  testWidgets('Page settings (PDF): every group has a title', (WidgetTester t) async {
    await _open(t, pdf: true);
    for (final String g in <String>['SCROLLING', 'SCREEN', 'PAGES']) {
      expect(find.text(g), findsOneWidget);
    }
    expect(find.text('Lock rotation'), findsOneWidget);
  });

  testWidgets('Layout row opens a selector; Continuous disables Page turn', (WidgetTester t) async {
    final ProviderContainer c = await _open(t, pdf: false);
    expect(find.text('Paged'), findsOneWidget);
    expect(find.text('Only in Paged mode'), findsNothing);
    await t.tap(find.bySemanticsLabel(RegExp('^Layout')));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel(RegExp('^Continuous')));
    await t.pumpAndSettle();
    expect(c.read(readingPrefsProvider).layout, ReaderLayout.scroll);
    await t.tapAt(const Offset(210, 20));
    await t.pumpAndSettle();
    expect(find.text('Only in Paged mode'), findsOneWidget);
    await t.tap(find.text('Page turn'), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(find.text('Slide'), findsNothing);
  });
}
