import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide TableCell;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/reading_theme.dart';
import 'package:unfurl/features/reader/engine/layout.dart';
import 'package:unfurl/features/reader/engine/reader_style.dart';
import 'package:unfurl/features/reader/markdown_source_view.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/formats/text/markdown_source.dart';
import 'package:unfurl/formats/text/text_formats.dart';

List<ReaderPage> lay(List<Block> blocks, {double width = 320, double height = 800}) {
  final ReadingDocument doc = ReadingDocument(
    title: 't',
    sections: <Section>[Section(title: '', blocks: blocks)],
  );
  final Layout l = Layout(
    doc: doc,
    style: ReaderStyle.of(const ReadingPrefs(), ReadingTheme.of(ThemeFamily.saffron, ReadingThemeId.light), book: true),
    pageSize: Size(width, height),
    images: ImageSizes(),
  );
  l.ensure(0);
  return l.sections[0]!;
}

List<Block> md(String s) => TextFormats.markdown(Uint8List.fromList(utf8.encode(s)), 'x.md').sections.single.blocks;

void main() {
  test('a long line of code does not wrap: one line, scrolls sideways', () {
    final String line = 'final x = ${'veryLongIdentifierName + ' * 12}1;';
    final Block code = Block(kind: BlockKind.code, runs: <Inline>[Inline('$line\nshort', mono: true)]);
    final Fragment f = lay(<Block>[code]).first.fragments.single;
    expect(f.painter!.computeLineMetrics(), hasLength(2));
    expect(f.scroll, isNotNull);
    expect(f.rect.width, greaterThan(320));
    f.scroll!.value = 100;
    // Boxes follow the scroll.
    expect(f.boxes(0, 1).single.left, lessThan(f.rect.left));
  });

  test('short code stays put', () {
    final Fragment f = lay(md('```\nok\n```')).first.fragments.single;
    expect(f.scroll, isNull);
    expect(f.rect.width, lessThanOrEqualTo(320));
  });

  test('HTML pre becomes code that scrolls too', () {
    final List<Block> b = TextFormats.html(
      Uint8List.fromList(utf8.encode('<pre>${'x' * 200}</pre>')),
      'x.html',
    ).sections.single.blocks;
    expect(lay(b).first.fragments.single.scroll, isNotNull);
  });

  test('GFM column alignment reaches the painters, on every layout of the table', () {
    final List<Block> b = md('| A | B | C |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\n');
    final Block t = b.singleWhere((Block x) => x.kind == BlockKind.table);
    expect(t.aligns, <int>[0, 1, 2]);
    final Fragment f = lay(b).first.fragments.single;
    expect(f.cells!.map((TableCell c) => c.painter.textAlign), <TextAlign>[
      TextAlign.start,
      TextAlign.center,
      TextAlign.end,
      TextAlign.start,
      TextAlign.center,
      TextAlign.end,
    ]);
    // A cell's painter fills its column, so alignment is visible.
    expect(f.cells![2].rect.width, greaterThan(f.cells![2].painter.maxIntrinsicWidth - 0.5));
    // Released and shown again: the same.
    f.release();
    expect(f.cells!.first.painter.textAlign, TextAlign.start);
  });

  test('table cells keep bold, code and links', () {
    final Block t = md('| F | S |\n|---|---|\n| **E** | `y` |\n| [P](https://e.com) | *z* |\n')
        .singleWhere((Block x) => x.kind == BlockKind.table);
    expect(t.rows![1], <String>['E', 'y']);
    expect(t.cells![1][0].single.bold, isTrue);
    expect(t.cells![1][1].single.mono, isTrue);
    expect(t.cells![2][0].single.href, 'https://e.com');
    expect(t.cells![2][1].single.italic, isTrue);
    final Fragment f = lay(<Block>[t]).first.fragments.single;
    final TableCell link = f.cells!.firstWhere((TableCell c) => c.runs.any((Inline r) => r.href != null));
    final Offset at = f.rect.topLeft + link.rect.topLeft + const Offset(2, 5);
    expect(f.linkAt(at), 'https://e.com');
    final TableCell plain = f.cells!.first;
    expect(f.linkAt(f.rect.topLeft + plain.rect.center), isNull);
    final TextSpan span = link.painter.text! as TextSpan;
    expect((span.children!.single as TextSpan).style!.decoration, TextDecoration.underline);
  });

  testWidgets('Source mode text has no fallback underline', (WidgetTester t) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences p = await SharedPreferences.getInstance();
    await t.pumpWidget(
      ProviderScope(
        overrides: <Override>[prefsProvider.overrideWithValue(p)],
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          home: MarkdownSourceView(
            source: MarkdownSource.parse(Uint8List.fromList(utf8.encode('# Title\n\nbody text\n'))),
            title: 'x',
            initialLine: 0,
            onLine: (_) {},
            onRendered: (_) {},
          ),
        ),
      ),
    );
    await t.pump();
    final Finder row = find.textContaining('body text', findRichText: true);
    expect(row, findsWidgets);
    expect(DefaultTextStyle.of(t.element(row.first)).style.decoration, isNull);
  });
}
