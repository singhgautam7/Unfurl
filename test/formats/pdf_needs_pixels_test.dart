import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/pdf/pdf_reflow.dart';

/// A 200 x 300 page; each character is 6 units wide and 8 tall.
PdfPageInput page(List<(String, double, double)> lines) {
  final StringBuffer text = StringBuffer();
  final List<double> rects = <double>[];
  for (final (String t, double x, double top) in lines) {
    for (int i = 0; i < t.length; i++) {
      text.write(t[i]);
      rects.addAll(<double>[x + i * 6, top, x + i * 6 + 5, top - 8]);
    }
    text.write('\n');
    rects.addAll(<double>[0, 0, 0, 0]);
  }
  return PdfPageInput(text: text.toString(), rects: rects, width: 200, height: 300);
}

const String full = 'Lorem ipsum dolor sit amet cons'; // 31 chars, 185 units: 92% of the page

/// Twenty-two full lines from the usual top (285) down to 285 - 21 * 12 = 33.
List<(String, double, double)> body({
  int skip = -1,
  double gap = 0,
  Map<int, String> override = const <int, String>{},
}) {
  return <(String, double, double)>[
    for (int i = 0; i < 22; i++) (override[i] ?? full, 5, 285 - i * 12.0 - (skip >= 0 && i >= skip ? gap : 0)),
  ];
}

void main() {
  final PdfPageInput plain = page(body());
  final PdfBody book = PdfBody.of(<PdfPageInput>[plain, plain, plain]);

  test('the book body is read from the text', () {
    expect(book.firstTop, closeTo(285 / 300, 1e-9));
    expect(book.lastBottom, closeTo(25 / 300, 1e-9));
    expect(book.width, closeTo(0.92, 0.01));
  });

  test('a plain paragraph page needs no pixels', () {
    expect(PdfReflow.needsPixels(plain, book), isFalse);
  });

  test('a textless page needs pixels', () {
    expect(PdfReflow.needsPixels(page(<(String, double, double)>[('12', 90, 20)]), book), isTrue);
  });

  test('a 10% vertical gap needs pixels', () {
    expect(PdfReflow.needsPixels(page(body(skip: 10, gap: 30)), book), isTrue);
  });

  test('a first line lower, or a last line higher, than the book needs pixels', () {
    final List<(String, double, double)> low = body()
        .map(((String, double, double) l) => (l.$1, l.$2, l.$3 - 20))
        .toList();
    expect(PdfReflow.needsPixels(page(low), book), isTrue, reason: 'a chapter opening');
    expect(PdfReflow.needsPixels(page(body().sublist(0, 10)), book), isTrue, reason: 'ends early');
  });

  test('a block of short lines on one side needs pixels', () {
    final Map<int, String> short = <int, String>{for (int i = 8; i < 12; i++) i: 'Lorem ipsum'};
    expect(PdfReflow.needsPixels(page(body(override: short)), book), isTrue);
  });

  test('dialogue (short lines that end anywhere) needs no pixels', () {
    final Map<int, String> short = <int, String>{8: 'Lorem', 9: 'Lorem ipsum dolor', 10: 'Lorem ipsum'};
    expect(PdfReflow.needsPixels(page(body(override: short)), book), isFalse);
  });

  test('a tabular gap on a line needs pixels', () {
    expect(PdfReflow.needsPixels(page(body(override: <int, String>{5: 'Lorem ipsum        dolor sit'})), book), isTrue);
  });
}
