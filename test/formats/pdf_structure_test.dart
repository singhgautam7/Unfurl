import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/pdf/pdf_reflow.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/formats/reading_document_codec.dart';

/// A 200 x 300 page. Lines are (text, left, top, glyph height); each glyph is
/// 5 wide on a 6 unit pitch.
PdfPageInput page(List<(String, double, double, double)> lines, {List<PdfLinkInput> links = const <PdfLinkInput>[]}) {
  final StringBuffer text = StringBuffer();
  final List<double> rects = <double>[];
  for (final (String t, double x, double top, double h) in lines) {
    for (int i = 0; i < t.length; i++) {
      text.write(t[i]);
      rects.addAll(<double>[x + i * 6, top, x + i * 6 + 5, top - h]);
    }
    text.write('\n');
    rects.addAll(<double>[0, 0, 0, 0]);
  }
  return PdfPageInput(text: text.toString(), rects: rects, width: 200, height: 300, links: links);
}

/// Body lines of one page: ~28 characters a line, full justified width.
List<(String, double, double, double)> body(String seed, {double from = 250, int count = 14}) =>
    <(String, double, double, double)>[
      for (int i = 0; i < count; i++) ('$seed line $i of plain running prose, ok', 10, from - i * 12, 8),
    ];

const List<String> _prose = <String>[
  'She thought about the life she had left behind her',
  'and wondered whether any of it was ever real at all',
  'the shelves went on and on into the grey distance',
  'as a man came over to ask if she wanted some more',
  'tea or coffee in a voice so warm it seemed to glow',
];

void main() {
  // Three chapters of two pages each; the second chapter also carries a big
  // drop-cap letter and a big "* * *" ornament mid-text.
  List<PdfPageInput> book({bool noise = true}) => <PdfPageInput>[
    page(<(String, double, double, double)>[('CHAPTER ONE', 50, 280, 14), ...body('a', from: 250)]),
    page(body('b')),
    page(<(String, double, double, double)>[
      ('CHAPTER TWO', 50, 280, 14),
      if (noise) ('T', 10, 255, 20),
      ...body('c', from: 250),
      if (noise) ('* * *', 80, 70, 14),
    ]),
    page(body('d')),
    page(<(String, double, double, double)>[('CHAPTER THREE', 50, 280, 14), ...body('e', from: 250)]),
    page(body('f')),
  ];

  test('stray big lines (drop cap, ornament) do not split sections', () {
    final ReadingDocument d = PdfReflow.analyse(book(), title: 't');
    expect(d.sections.length, 3);
    expect(d.sections.map((Section s) => s.title).toList(), <String>['Chapter one', 'Chapter two', 'Chapter three']);
    expect(d.chapters.map((Chapter c) => c.title).toList(), <String>['Chapter one', 'Chapter two', 'Chapter three']);
  });

  test('links become runs with hrefs, internal ones resolve to the first block on the page', () {
    final List<PdfPageInput> pages = book(noise: false);
    // "a line 0 of plain" is the first body line on page 1: link it to page 3 and the url one to the web.
    final PdfPageInput p1 = page(
      <(String, double, double, double)>[('CHAPTER ONE', 50, 280, 14), ...body('a')],
      links: <PdfLinkInput>[
        const PdfLinkInput(rects: <double>[10, 250, 10 + 6 * 6, 242], page: 3),
        const PdfLinkInput(rects: <double>[10, 238, 10 + 6 * 6, 230], url: 'https://example.com/x'),
      ],
    );
    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[p1, ...pages.skip(1)], title: 't');
    final List<Inline> runs = <Inline>[
      for (final Section s in d.sections)
        for (final Block b in s.blocks) ...b.runs,
    ];
    expect(runs.where((Inline r) => r.href == '#pdfpage=3').map((Inline r) => r.text).join(), 'a line');
    expect(runs.any((Inline r) => r.href == 'https://example.com/x'), isTrue);
    final (int, int) at = d.anchors['#pdfpage=3']!;
    expect(d.sections[at.$1].blocks[at.$2].source!.page, greaterThanOrEqualTo(3));
    expect(d.sections[at.$1].blocks[at.$2].text, startsWith('CHAPTER TWO'));
    expect(at.$2, 0);
  });

  test('the outline decides sections, chapter titles and levels', () {
    final ReadingDocument d = PdfReflow.analyse(
      book(),
      title: 't',
      outline: const <PdfOutlineInput>[
        PdfOutlineInput('The Library', 1, 0),
        PdfOutlineInput('Part a', 2, 1),
        PdfOutlineInput('Regret', 3, 0),
        PdfOutlineInput('Fire', 5, 0),
      ],
    );
    expect(d.sections.length, 3);
    expect(d.chapters.map((Chapter c) => c.title).toList(), <String>['The Library', 'Regret', 'Fire']);
    expect(d.sections[1].blocks.first.text, startsWith('CHAPTER TWO'));
  });

  test('hrefs and anchors survive the disk cache', () {
    final PdfPageInput p1 = page(
      <(String, double, double, double)>[('CHAPTER ONE', 50, 280, 14), ...body('a')],
      links: <PdfLinkInput>[
        const PdfLinkInput(rects: <double>[10, 250, 10 + 6 * 6, 242], page: 3),
      ],
    );
    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[p1, ...book(noise: false).skip(1)], title: 't');
    final ReadingDocument? back = ReadingDocumentCodec.decode(ReadingDocumentCodec.encode(d));
    expect(back!.anchors, d.anchors);
    expect(back.anchors, isNotEmpty);
    expect(
      [for (final Block b in back.sections.first.blocks) ...b.runs.map((Inline r) => r.href)].whereType<String>(),
      contains('#pdfpage=3'),
    );
  });

  test('tight glyph boxes: a line full of tall letters is body text, not a heading', () {
    // PDFium can box each glyph tightly: x-height letters 7 high, ascenders (and "i") and
    // descenders 10.6, "j" 13. A median made "ldhfdlbk" lines a heading.
    PdfPageInput tight(List<(String, double)> lines) {
      final StringBuffer text = StringBuffer();
      final List<double> rects = <double>[];
      for (final (String t, double top) in lines) {
        for (int i = 0; i < t.length; i++) {
          final String ch = t[i];
          final double h = ch == 'j' ? 13 : (RegExp(r'[A-Zbdfhiklt]|[gpqy]').hasMatch(ch) ? 10.6 : 7);
          text.write(ch);
          rects.addAll(<double>[10 + i * 6, top, 15 + i * 6, top - h]);
        }
        text.write('\n');
        rects.addAll(<double>[0, 0, 0, 0]);
      }
      return PdfPageInput(text: text.toString(), rects: rects, width: 300, height: 300);
    }

    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[
      tight(<(String, double)>[
        for (int i = 0; i < 8; i++) (_prose[i % _prose.length], 280 - i * 14),
        ('Bold Old Handled Light Dark Folded Thought', 280 - 8 * 14),
        ('Nora jumped up and jogged to the jar', 280 - 9 * 14),
        for (int i = 10; i < 18; i++) (_prose[i % _prose.length], 280 - i * 14),
      ]),
    ], title: 't');
    final List<Block> blocks = <Block>[for (final Section s in d.sections) ...s.blocks];
    expect(blocks.where((Block b) => b.kind == BlockKind.heading), isEmpty);
  });
}
