// A heading that opens a chapter leaves two body lines of space under it.
import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:flutter/painting.dart' show TextPainter;

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/reader/engine/layout.dart';
import 'package:unfurl/features/reader/engine/reader_style.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'harness.dart';

String _words(int n, String tag) => List<String>.generate(n, (int i) => '$tag$i').join(' ');
Block _h(String t) => Block(kind: BlockKind.heading, level: 1, runs: <Inline>[Inline(t)]);
Block _p(String t) => Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(t)]);

Layout _layout(ReadingDocument doc, {double width = 360, double height = 600}) {
  final Layout l = Layout(doc: doc, style: styleOf(), pageSize: Size(width, height), images: ImageSizes.of(doc));
  l.ensure(0);
  return l;
}

/// Gap between a heading's bottom and the next fragment's top, on one page.
double _gapAfterHeading(Layout l, int page) {
  final List<Fragment> f = l.page(page)!.fragments;
  return f[1].rect.top - f[0].rect.bottom;
}

Layout _long(String title, {double height = 600, double size = 18, int block = 1}) {
  final ReadingDocument d = ReadingDocument(
    title: 'b',
    sections: <Section>[
      Section(title: '', blocks: <Block>[_p('Intro'), _h(title), _p(_words(60, 'a')), _p(_words(60, 'b'))]),
    ],
    toc: <TocEntry>[
      const TocEntry(title: 'Book', section: 0),
      TocEntry(title: title, section: 0, block: block),
    ],
  );
  final Layout l = Layout(
    doc: d,
    style: styleOf(size: size),
    pageSize: Size(360, height),
    images: ImageSizes.of(d),
  );
  l.ensure(0);
  return l;
}

Fragment _frag(Layout l, String text) {
  for (int p = 0; p < l.knownPages; p++) {
    for (final Fragment f in l.page(p)!.fragments) {
      if (f.block.text == text) return f;
    }
  }
  throw StateError('no $text');
}

void main() {
  // chapter 2 opens at block 3 (mid section); "Aside" at block 6 is just a heading.
  ReadingDocument doc() => ReadingDocument(
    title: 'b',
    sections: <Section>[
      Section(
        title: '',
        blocks: <Block>[
          _h('One'),
          _p(_words(30, 'a')),
          _p(_words(30, 'b')),
          _h('Two'),
          _p(_words(30, 'c')),
          _p(_words(30, 'd')),
          _h('Aside'),
          _p(_words(30, 'e')),
        ],
      ),
    ],
    toc: const <TocEntry>[
      TocEntry(title: 'One', section: 0),
      TocEntry(title: 'Two', section: 0, block: 3),
    ],
  );

  test('the first block under a chapter heading starts two lines lower', () {
    final ReadingDocument d = doc();
    final Layout l = _layout(d);
    final double extra = 2 * styleOf().size * styleOf().lineHeight;
    final double plain = styleOf().spaceBefore(d.sections[0].blocks[7], d.sections[0].blocks[6]);
    // Page 0 holds chapter One; chapter Two opens page 1 (new page).
    expect(_gapAfterHeading(l, 0), closeTo(plain + extra, 0.01));
    expect(_gapAfterHeading(l, 1), closeTo(plain + extra, 0.01));
  });

  test('a heading that does not open a chapter is unchanged', () {
    final Layout l = _layout(doc());
    final List<Fragment> f = l.page(1)!.fragments;
    final int at = f.indexWhere((Fragment x) => x.block.text == 'Aside');
    expect(at, greaterThan(0));
    final double extra = 2 * styleOf().size * styleOf().lineHeight;
    final double gap = f[at + 1].rect.top - f[at].rect.bottom;
    expect(gap, lessThan(extra));
  });

  test('heading, margin and first lines move to the next page together', () {
    // "Book" is a title page heading; the chapter heading shares its page until
    // the margin and two lines under it no longer fit. Whatever the height,
    // no page ends on a heading and the chapter heading sits with its text.
    final ReadingDocument d = ReadingDocument(
      title: 'b',
      sections: <Section>[
        Section(title: '', blocks: <Block>[_h('Book'), _h('One'), _p(_words(60, 'a')), _p(_words(60, 'b'))]),
      ],
      toc: const <TocEntry>[TocEntry(title: 'One', section: 0, block: 1)],
    );
    for (double h = 160; h <= 400; h += 12) {
      final Layout l = _layout(d, height: h);
      for (int p = 0; p < l.knownPages; p++) {
        final List<Fragment> f = l.page(p)!.fragments;
        expect(f.last.block.kind, isNot(BlockKind.heading), reason: 'heading ends page $p at height $h');
        final int one = f.indexWhere((Fragment x) => x.block.text == 'One');
        if (one >= 0) expect(one + 1 < f.length, isTrue, reason: 'chapter heading alone at height $h');
      }
    }
  });

  test('a chapter heading is centred; one inside a chapter is not', () {
    final Layout l = _layout(doc());
    final Fragment open = _frag(l, 'Two');
    final TextPainter tp = open.painter!;
    final ui.LineMetrics m = tp.computeLineMetrics().first;
    expect(m.left, closeTo((360 - m.width) / 2, 0.5));
    final Fragment aside = _frag(l, 'Aside');
    expect(aside.painter!.computeLineMetrics().first.left, closeTo(0, 0.5));
    expect(aside.painter!.text!.style!.fontSize, closeTo(styleOf().heading(aside.block).fontSize!, 0.001));
  });

  test('a very long title on a short page shrinks until heading and margin fit 40%', () {
    final String title = _words(16, 'a');
    const double page = 420;
    final Layout l = _long(title, height: page);
    final Fragment f = _frag(l, title);
    final double margin = 2 * 18 * styleOf().lineHeight;
    expect(f.painter!.text!.style!.fontSize, lessThan(styleOf().heading(f.block).fontSize!));
    expect(f.painter!.height + margin, lessThanOrEqualTo(page * ReaderStyle.openerMaxShare + 0.5));
  });

  test('a title that cannot fit stays at 1.25x body, wraps, and still paginates', () {
    final String title = _words(40, 'a');
    for (final double h in <double>[480, 560, 640]) {
      final Layout l = _long(title, height: h);
      final Fragment f = _frag(l, title);
      expect(f.painter!.text!.style!.fontSize, closeTo(18 * ReaderStyle.openerFloor, 0.001));
      for (int p = 0; p < l.knownPages; p++) {
        expect(l.page(p)!.fragments.last.block.kind, isNot(BlockKind.heading), reason: 'heading ends page $p at $h');
      }
    }
  });
}
