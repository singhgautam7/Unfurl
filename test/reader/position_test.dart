// Reader mode keeps the reader's place: opening from a Page view locator,
// a settings change, a relayout, and nothing saved before the place is on screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/locator.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/reading_theme.dart';
import 'package:unfurl/features/reader/engine/reader_style.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'harness.dart';

/// A reflowed "PDF": paragraph i is on page i + 1, its text rejoined into one line.
ReadingDocument reflowed() => ReadingDocument(
  title: 't',
  sections: <Section>[
    Section(
      title: '',
      blocks: <Block>[
        for (int i = 0; i < 40; i++)
          Block(
            kind: BlockKind.paragraph,
            runs: <Inline>[Inline('Paragraph $i. ${'the of and to in is it you that he was for ' * 3}')],
            source: SourceRef(page: i + 1, start: 0, end: 160),
          ),
      ],
    ),
  ],
);

ReaderStyle themed(ReadingThemeId id, {double size = 18}) => ReaderStyle.of(
  ReadingPrefs(pageTurn: PageTurn.none, size: size),
  ReadingTheme.of(ThemeFamily.saffron, id),
  book: true,
);

Widget viewWith(ReaderController c, ReaderStyle style, {ReaderLayout layout = ReaderLayout.paged}) =>
    readerView(c, style: style, layout: layout);

void main() {
  group('Locator.resolveIn from Page view', () {
    test('the page hints decide, not a weak quote match elsewhere', () {
      final ReadingDocument d = reflowed();
      // Page 30's text as PDFium gives it: line breaks the reflow does not have,
      // so the strict quote misses, and its middle third is common words that
      // also open the book.
      const String exact = 'the of and\nto in is it\nyou that he';
      const Locator l = Locator(page: 30, pageStart: 20, exact: exact, prefix: 'Paragraph 29', progress: 0.7);
      final (int s, int b, int o) = l.resolveIn(d);
      expect((s, b), (0, 29), reason: 'page 30 is block 29');
      expect(o, greaterThan(0));
    });

    test('a Reader locator whose hint is stale still prefers its quote', () {
      final ReadingDocument d = reflowed();
      final int at = d.plainText.indexOf('Paragraph 12.');
      final (int s, int b, int o) = d.positionOfIndex(at);
      final Locator l = Locator.inDocument(d, s, b, o, length: 13);
      // Hints point at the wrong block (as after a re-extraction).
      final Locator stale = Locator(
        section: 0,
        block: 3,
        offset: 0,
        page: l.page,
        pageStart: l.pageStart,
        exact: l.exact,
        prefix: l.prefix,
        suffix: l.suffix,
      );
      expect(stale.resolveIn(d), (s, b, o));
    });

    test('an ambiguous middle third is not taken as the place', () {
      final ReadingDocument d = reflowed();
      const Locator l = Locator(exact: 'zzzz the of and to zzzz zzzz', progress: 0.5);
      // Not found whole; the common middle is everywhere, so progress decides.
      expect(l.resolveIn(d), d.positionAt(0.5));
    });
  });

  group('ReaderView keeps the place', () {
    Future<void> phone(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
    }

    testWidgets('the start place counts as placed only once it is on screen', (WidgetTester tester) async {
      await phone(tester);
      final ReaderController c = ReaderController(paragraphs(), start: (0, 35, 0));
      expect(c.placed, isFalse);
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light)));
      await tester.pumpAndSettle();
      expect(c.placed, isTrue);
      expect(c.position.$2, lessThanOrEqualTo(35));
      expect(c.position.$2, greaterThan(25), reason: 'opened on the start place, not page one');
    });

    testWidgets('a theme change keeps the page and tells the bars', (WidgetTester tester) async {
      await phone(tester);
      final ReaderController c = ReaderController(paragraphs(), start: (0, 35, 0));
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light)));
      await tester.pumpAndSettle();
      final (int, int, int) before = c.position;
      int heard = 0;
      c.addListener(() => heard++);
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.dark)));
      await tester.pumpAndSettle();
      expect(c.position, before);
      expect(heard, greaterThan(0), reason: 'the relayout inside a frame still notifies once it is over');
    });

    testWidgets('a font size change keeps the passage and the page count is announced', (WidgetTester tester) async {
      await phone(tester);
      final ReaderController c = ReaderController(paragraphs(), start: (0, 35, 0));
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light)));
      await tester.pumpAndSettle();
      final int pages = c.totalPages;
      int heard = 0;
      c.addListener(() => heard++);
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light, size: 26)));
      await tester.pumpAndSettle();
      expect(c.globalIndex, lessThanOrEqualTo(c.doc.sections[0].blocks[35].start + 1));
      expect(c.doc.positionOfIndex(c.globalIndex).$2, inInclusiveRange(30, 35));
      expect(c.lastVisible.$2, greaterThanOrEqualTo(35), reason: 'the passage is on the page');
      expect(heard, greaterThan(0));
      expect(c.totalPages, isNot(pages));
    });

    testWidgets('scroll layout: a font size change stays on the passage (the list anchors on its items)', (
      WidgetTester tester,
    ) async {
      await phone(tester);
      final ReaderController c = ReaderController(paragraphs(), start: (0, 35, 0));
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light), layout: ReaderLayout.scroll));
      await tester.pumpAndSettle();
      expect(c.placed, isTrue);
      expect(c.position.$2, inInclusiveRange(34, 35));
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light, size: 28), layout: ReaderLayout.scroll));
      await tester.pumpAndSettle();
      expect(c.position.$2, inInclusiveRange(34, 35));
      // What is on screen, not only what was last reported: a nudge reads it.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(
        c.position.$2,
        inInclusiveRange(34, 35),
        reason: 'the list kept its pixel offset and drifted to other text',
      );
    });

    testWidgets('scroll layout: nothing is reported while the opening jump is under way', (WidgetTester tester) async {
      await phone(tester);
      final ReaderController c = ReaderController(paragraphs(), start: (0, 50, 0));
      expect(c.placed, isFalse);
      await tester.pumpWidget(viewWith(c, themed(ReadingThemeId.light), layout: ReaderLayout.scroll));
      expect(c.position, (0, 50, 0), reason: 'the list at its top must not overwrite the start');
      await tester.pumpAndSettle();
      expect(c.placed, isTrue);
      expect(c.position.$2, inInclusiveRange(49, 50));
    });
  });
}
