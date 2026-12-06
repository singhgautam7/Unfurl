import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/reading_theme.dart';
import 'package:unfurl/features/reader/engine/layout.dart';
import 'package:unfurl/features/reader/engine/reader_style.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/formats/reading_document.dart';

const String hebrew = 'שלום עולם, זו פסקה קצרה בעברית';
const double width = 320;

Block para(String t) => Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(t)]);

void main() {
  test('directionOf: the first strong character decides, neutrals are skipped', () {
    expect(directionOf('Hello'), TextDirection.ltr);
    expect(directionOf(hebrew), TextDirection.rtl);
    expect(directionOf('مرحبا بالعالم'), TextDirection.rtl);
    expect(directionOf('12. $hebrew'), TextDirection.rtl);
    expect(directionOf('"(1) Hello שלום'), TextDirection.ltr);
    expect(directionOf('123 ...'), TextDirection.ltr);
  });

  test('a Hebrew paragraph sits at the right margin and its indent is on the right', () {
    final ReadingDocument doc = ReadingDocument(
      title: 't',
      sections: <Section>[
        Section(title: '', blocks: <Block>[para('Hello there.'), para(hebrew)]),
      ],
    );
    final ReaderStyle style = ReaderStyle.of(
      const ReadingPrefs(),
      ReadingTheme.of(ThemeFamily.saffron, ReadingThemeId.light),
      book: true,
    );
    final Layout l = Layout(doc: doc, style: style, pageSize: const Size(width, 800), images: ImageSizes());
    l.ensure(0);
    final Fragment f = l.sections[0]!.first.fragments.where((Fragment f) => f.block.text == hebrew).single;
    final TextPainter tp = f.painter!;
    expect(tp.textDirection, TextDirection.rtl);
    final double indent = style.indentFor(f.block, doc.sections[0].blocks[0]);
    expect(indent, greaterThan(0), reason: 'the book style indents a paragraph after a paragraph');
    final List<TextBox> first = tp.getBoxesForSelection(const TextSelection(baseOffset: 1, extentOffset: 2));
    expect(first.first.right, closeTo(width - indent, 1), reason: 'first letter, after the indent, from the right');
    final line = tp.computeLineMetrics().first;
    expect(line.left + line.width, closeTo(width, 1), reason: 'the line ends at the right margin');
  });
}
