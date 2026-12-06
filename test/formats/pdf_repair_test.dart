import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/pdf/pdf_reflow.dart';
import 'package:unfurl/formats/reading_document.dart';

/// One line, 5 wide glyphs on a 6 pitch; a space in [flat] is zero-width, as PDFium reports one it made.
PdfPageInput line(String t, {Set<int> flat = const <int>{}}) {
  final List<double> rects = <double>[];
  for (int i = 0; i < t.length; i++) {
    final double x = i * 6;
    rects.addAll(flat.contains(i) ? <double>[x, 10, x, 0] : <double>[x, 10, x + 5, 0]);
  }
  return PdfPageInput(text: t, rects: rects, width: 200, height: 300);
}

void main() {
  test('PDFium hyphen markers become hyphens, same length', () {
    final PdfPageInput p = PdfReflow.repair(<PdfPageInput>[line('problem\u0002solving rain\u0002glossed well￾known')])
        .first;
    expect(p.text, 'problem-solving rain-glossed well-known');
    expect(p.rects.length, line('problem\u0002solving rain\u0002glossed well￾known').rects.length);
  });

  test('a split ligature ("Suf er") is mended, a real "of the" is not', () {
    final List<PdfPageInput> pages = <PdfPageInput>[
      for (int i = 0; i < 4; i++) line('the end of the day if it is of use', flat: <int>{10, 17, 20}),
      line('To Live Is to Suf er', flat: <int>{2, 7, 10, 13, 17}),
    ];
    final List<PdfPageInput> r = PdfReflow.repair(pages);
    expect(r[0].text, pages[0].text);
    expect(r[4].text, 'To Live Is to Suffer');
  });

  test('the letter is the one that spells a word elsewhere', () {
    final List<PdfPageInput> r = PdfReflow.repair(<PdfPageInput>[
      line('a conf ict'.replaceAll('f ', 'f '), flat: <int>{6}),
      line('the conflict ended'),
    ]);
    expect(r[0].text, 'a conflict');
  });

  test('mid-line markers survive analysis as hyphens and ligature code points expand', () {
    PdfPageInput page() {
      final StringBuffer text = StringBuffer();
      final List<double> rects = <double>[];
      for (int n = 0; n < 12; n++) {
        const String t = 'a problem\u0002solving of \uFB01nd the rest of this plain running prose, ok';
        for (int i = 0; i < t.length; i++) {
          text.write(t[i]);
          rects.addAll(<double>[10 + i * 2.5, 280 - n * 12, 10 + i * 2.5 + 2, 272 - n * 12]);
        }
        text.write('\n');
        rects.addAll(<double>[0, 0, 0, 0]);
      }
      return PdfPageInput(text: text.toString(), rects: rects, width: 200, height: 300);
    }

    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[page(), page()], title: 't');
    final List<Block> blocks = d.sections.expand((Section s) => s.blocks).toList();
    final String all = blocks.map((Block b) => b.text).join(' ');
    expect(all, contains('problem-solving'));
    expect(all, contains('find'));
    expect(all, isNot(contains('\u0002')));
    for (final Block b in blocks) {
      expect(b.source?.charMap?.length ?? b.text.length, b.text.length);
    }
  });
}
