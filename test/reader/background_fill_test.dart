// The slide pager and the reader's place while the rest of the book is laid
// out in the background. Chapters laid out before the reader's renumber its
// page, and the engine moves the pager before the pager is rebuilt with the
// new page count; the pager's own page report was clamped to the old count, a
// page near the start, which became the reader's place (and was saved).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/reading_theme.dart';
import 'package:unfurl/features/reader/engine/reader_style.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/formats/reading_document.dart';

/// 30 chapters of 40 paragraphs.
ReadingDocument book() => ReadingDocument(
  title: 't',
  sections: <Section>[
    for (int s = 0; s < 30; s++)
      Section(
        title: 'S$s',
        blocks: <Block>[
          for (int i = 0; i < 40; i++)
            Block(
              kind: BlockKind.paragraph,
              runs: <Inline>[Inline('S$s P$i. ${'The quick brown fox jumps over the lazy dog. ' * 6}')],
            ),
        ],
      ),
  ],
);

Widget slideReader(ReaderController c, {PageTurn turn = PageTurn.slide}) => MaterialApp(
  home: ReaderView(
    controller: c,
    style: ReaderStyle.of(
      const ReadingPrefs(pageTurn: PageTurn.slide, size: 18),
      ReadingTheme.of(ThemeFamily.saffron, ReadingThemeId.light),
      book: true,
    ),
    layoutMode: ReaderLayout.paged,
    pageTurn: turn,
    onCentreTap: () {},
    onLink: (_) {},
    onMarkTap: (_, _) {},
    onSelection: (_) {},
    onFontStep: (_) {},
  ),
);

void main() {
  const (int, int, int) far = (25, 10, 0);

  for (final bool openFar in <bool>[false, true]) {
    testWidgets('the place stays on the page shown while the book fills in (${openFar ? 'opened' : 'jumped'} far)', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final ReaderController c = ReaderController(book(), start: openFar ? far : null);
      final List<(int, int, int)> heard = <(int, int, int)>[];
      bool tracking = openFar;
      c.addListener(() {
        if (tracking) heard.add(c.position);
      });
      await tester.pumpWidget(slideReader(c));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      if (!openFar) {
        tracking = true;
        c.goTo(far);
      }
      PageController pager() => tester.widget<PageView>(find.byType(PageView)).controller!;
      for (int i = 0; i < 3000 && !c.layoutComplete; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        heard.add(c.position);
        final PageController p = pager();
        if (p.hasClients) expect(p.page!.round(), c.globalPage, reason: 'the page shown is not the reader\'s page');
      }
      await tester.pump(const Duration(seconds: 1));
      expect(c.layoutComplete, isTrue);
      expect(pager().page!.round(), c.globalPage);
      // Every place the reader was at holds the jump's paragraph: the page it starts on.
      for (final (int s, int b, int _) in heard) {
        expect(s, far.$1, reason: 'the place left the chapter: ($s, $b)');
        expect(b, inInclusiveRange(far.$2 - 3, far.$2));
      }
    });
  }

  testWidgets('a pager built again (the motion level or page turn changed) opens on the reader\'s page', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 860);
    addTearDown(tester.view.reset);
    final ReaderController c = ReaderController(book(), start: far);
    await tester.pumpWidget(slideReader(c));
    for (int i = 0; i < 3000 && !c.layoutComplete; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(seconds: 1));
    final int page = c.globalPage;
    // Earlier chapters laid out since the reader arrived renumbered its page.
    expect(page, greaterThan(100));
    await tester.pumpWidget(slideReader(c, turn: PageTurn.none));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpWidget(slideReader(c));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page!.round(), page);
    expect(c.globalPage, page);
    expect(c.position.$1, far.$1);
  });
}
