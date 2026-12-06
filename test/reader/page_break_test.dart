// A block with breakBefore starts a new page in paged layout, and leaves a gap in scroll layout.
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/reader/engine/layout.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'harness.dart';

Block _p(String t, {bool brk = false}) => Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(t)], breakBefore: brk);

void main() {
  test('breakBefore starts a page and changes no chapter', () {
    final ReadingDocument d = ReadingDocument(
      title: 'b',
      sections: <Section>[
        Section(title: '', blocks: <Block>[_p('one'), _p('two', brk: true), _p('three')]),
      ],
    );
    final Layout l = Layout(doc: d, style: styleOf(), pageSize: const Size(360, 600), images: ImageSizes.of(d))
      ..ensure(0);
    expect(l.knownPages, 2);
    expect(l.page(0)!.fragments.map((Fragment f) => f.block.text).toList(), <String>['one']);
    expect(l.page(1)!.fragments.map((Fragment f) => f.block.text).toList(), <String>['two', 'three']);
    expect(d.chapters.length, 1);
  });

  test('scroll layout leaves extra space above a break', () {
    final Block plain = _p('b'), brk = _p('b', brk: true), prev = _p('a');
    final s = styleOf();
    expect(s.spaceBefore(brk, prev), greaterThan(s.spaceBefore(plain, prev)));
  });
}
