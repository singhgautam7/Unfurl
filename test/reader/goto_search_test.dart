// Search (length-preserving case folding, the 500 cap) and "Go to" (a source page or a percent).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';
import 'package:unfurl/features/reader/reader_scaffold.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'scaffold_position_test.dart' show rig, app, settle, finish, Rig;

ReadingDocument doc(List<String> paras, {bool pdf = false}) => ReadingDocument(
  title: 't',
  sections: <Section>[
    Section(
      title: '',
      blocks: <Block>[
        for (int i = 0; i < paras.length; i++)
          Block(
            kind: BlockKind.paragraph,
            runs: <Inline>[Inline(paras[i])],
            source: pdf ? SourceRef(page: i + 1, start: 0, end: paras[i].length) : null,
          ),
      ],
    ),
  ],
);

Future<void> phone(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 860);
  addTearDown(tester.view.reset);
}

Future<void> showChrome(WidgetTester tester) async {
  await tester.tapAt(const Offset(200, 430));
  await settle(tester);
}

Future<void> search(WidgetTester tester, String q) async {
  await showChrome(tester);
  await tester.tap(find.bySemanticsLabel('More options'));
  await settle(tester);
  await tester.tap(find.text('Search in book'));
  await settle(tester);
  await tester.enterText(find.byType(TextField), q);
  await tester.pump(const Duration(seconds: 1));
  await settle(tester);
}

void main() {
  test('lowerText keeps every offset: a Turkish capital I with dot does not shift later hits', () {
    final ReadingDocument d = doc(<String>['İstanbul stanza', 'ÉCOLE stan']);
    expect(d.lowerText.length, d.plainText.length);
    expect(d.lowerText.indexOf('stanza'), d.plainText.indexOf('stanza'));
    expect(d.lowerText.indexOf('école'), d.plainText.indexOf('ÉCOLE'));
    expect(foldCase('ABC'), 'abc');
  });

  testWidgets('search says 500+ when it stopped at the cap', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 600; i++) 'alpha beta $i']);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    expect(find.text('1 of 500+ results'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'beta 59');
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(find.textContaining('500+'), findsNothing);
    await finish(tester);
    h.dispose();
  });

  testWidgets('the keyboard over a sheet neither resizes the page nor moves the place', (WidgetTester tester) async {
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 200; i++) 'Paragraph $i. ${'word ' * 40}']);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    s.controller.goTo((0, 60, 0));
    await settle(tester);
    final (int, int, int) before = s.controller.position;
    final Size page = tester.getSize(find.byType(ReaderView));
    await showChrome(tester);
    await tester.tap(find.byKey(const ValueKey<String>('goto')));
    await settle(tester);
    expect(find.text('Go to'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await settle(tester);
    expect(tester.getSize(find.byType(ReaderView)), page);
    expect(s.controller.position, before);
    tester.view.resetViewInsets();
    await finish(tester);
  });

  testWidgets('Go to a percent when the format has no pages', (WidgetTester tester) async {
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 200; i++) 'Paragraph $i. ${'word ' * 40}']);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const ValueKey<String>('goto')));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '101');
    await tester.tap(find.text('Go'));
    await settle(tester);
    expect(find.text('Pick a number from 0 to 100'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '50');
    await tester.tap(find.text('Go'));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    expect(s.controller.progress, closeTo(0.5, 0.05));
    expect(find.text('Go back'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Go to a page through the source map, with a calm message out of range', (WidgetTester tester) async {
    await phone(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 60; i++) 'Paragraph $i. ${'word ' * 40}'], pdf: true);
    final Rig r = await rig(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: r.container,
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light, expressive: true),
          home: ReaderScaffold(doc: r.doc, reading: d, pageLabel: (SourceRef src) => 'p. ${src.page}'),
        ),
      ),
    );
    await settle(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const ValueKey<String>('goto')));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '61');
    await tester.tap(find.text('Go'));
    await settle(tester);
    expect(find.text('Pick a page from 1 to 60'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '30');
    await tester.tap(find.text('Go'));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    // Paged: the page that holds source page 30 starts at that block or a little before it.
    expect(s.controller.position.$2, inInclusiveRange(24, 29));
    expect(find.text('Go back to page 1'), findsOneWidget);
    await finish(tester);
  });
}
