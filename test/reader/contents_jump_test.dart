// A Contents tap into a far chapter, before the layout has reached it, lands on the chapter's heading.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/locator.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'harness.dart';

Uint8List _png(int w, int h) {
  final ByteData b = ByteData(24);
  final Uint8List u = b.buffer.asUint8List()..setAll(0, <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  b.setUint32(16, w);
  b.setUint32(20, h);
  return u;
}

/// Chapters of a heading, two paragraphs and a tall figure (so the figure takes a page of its own, or most of one).
ReadingDocument _book(int chapters) => ReadingDocument(
  title: 't',
  sections: <Section>[
    for (int c = 0; c < chapters; c++)
      Section(
        title: 'Chapter $c',
        blocks: <Block>[
          Block(
            kind: BlockKind.heading,
            level: 1,
            runs: <Inline>[Inline('CHAPTER $c')],
            source: SourceRef(page: c * 3 + 1, start: 0, end: 9),
          ),
          for (int p = 0; p < 2; p++)
            Block(
              kind: BlockKind.paragraph,
              runs: <Inline>[
                Inline('Chapter $c paragraph $p. ${'The quick brown fox jumps over the lazy dog. ' * 14}'),
              ],
              source: SourceRef(page: c * 3 + 1, start: 20 + p * 600, end: 600 + p * 600),
            ),
          Block(
            kind: BlockKind.image,
            image: 'fig$c',
            source: SourceRef(page: c * 3 + 1, start: 1300, end: 1300),
          ),
          Block(
            kind: BlockKind.paragraph,
            runs: <Inline>[Inline('After the figure. ${'The quick brown fox jumps over the lazy dog. ' * 10}')],
            source: SourceRef(page: c * 3 + 2, start: 0, end: 400),
          ),
        ],
      ),
  ],
  resources: <String, Uint8List>{for (int c = 0; c < chapters; c++) 'fig$c': _png(800, 1000)},
  toc: <TocEntry>[for (int c = 0; c < chapters; c++) TocEntry(title: 'Chapter $c', section: c)],
);

void main() {
  for (final bool viaPage in <bool>[false, true]) {
    testWidgets('a far chapter from Contents lands on its heading (${viaPage ? 'page locator' : 'block'})', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final ReadingDocument d = _book(30);
      final ReaderController c = ReaderController(d);
      await tester.pumpWidget(readerView(c));
      await tester.pump();
      const int target = 22;
      final (int, int, int) to = viaPage
          ? const Locator(page: target * 3 + 1, pageStart: 0).resolveIn(d)
          : (target, 0, 0);
      expect(to, (target, 0, 0));
      c.goTo(to);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      for (int i = 0; i < 3000 && !c.layoutComplete; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(c.position, (target, 0, 0), reason: 'first position on screen is the chapter heading');
    });
  }
}
