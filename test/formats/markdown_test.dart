import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/formats/text/markdown_source.dart';
import 'package:unfurl/formats/text/text_formats.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();
Uint8List utf(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  final ReadingDocument tour = TextFormats.markdown(fixture('markdown-tour.md'), 'markdown-tour.md');
  final List<Block> blocks = tour.sections.single.blocks;
  String? kindsOf(BlockKind k) => blocks.where((Block b) => b.kind == k).map((Block b) => b.text).join('|');

  test('soft breaks join with a space, hard breaks break', () {
    final Block p = blocks[1];
    expect(p.kind, BlockKind.paragraph);
    expect(p.text, startsWith('A paragraph that is hard-wrapped across two lines, with emphasis'));
    expect(p.text, contains('in it.\nA hard break above'));
    expect(p.runs.any((Inline r) => r.bold && r.text == 'strong'), isTrue);
    expect(p.runs.any((Inline r) => r.mono && r.text == 'inline code'), isTrue);
    expect(p.runs.any((Inline r) => r.href == 'https://example.org/tour'), isTrue);
  });

  test('nested lists: every item is a list item at its depth', () {
    final List<Block> items = blocks.where((Block b) => b.kind == BlockKind.listItem).toList();
    List<String> at(int level, {bool numbered = false}) => items
        .where((Block b) => b.level == level && (b.ordinal != null) == numbered && b.checked == null)
        .map((Block b) => b.text)
        .toList();
    expect(at(0), <String>['First item', 'Second item with a child', 'Third item']);
    expect(at(1), <String>['Nested one', 'Nested two']);
    expect(at(2), <String>['Deeper']);
    expect(at(0, numbered: true), <String>['One', 'Two', 'Three']);
    expect(items.where((Block b) => b.ordinal != null).map((Block b) => b.ordinal), <int>[1, 2, 1, 3]);
    // No list text falls out as a paragraph.
    expect(blocks.where((Block b) => b.kind == BlockKind.paragraph).map((Block b) => b.text), <String>[
      blocks[1].text,
      'Second paragraph, after a blank line.',
      'Last paragraph.',
    ]);
  });

  test('task lists, code, quotes, tables, rules, images', () {
    expect(blocks.where((Block b) => b.checked == true).map((Block b) => b.text), <String>['Done task']);
    expect(blocks.where((Block b) => b.checked == false).map((Block b) => b.text), <String>['Open task']);
    final List<Block> code = blocks.where((Block b) => b.kind == BlockKind.code).toList();
    expect(code, hasLength(2));
    expect(code.every((Block b) => b.runs.single.mono), isTrue);
    expect(code[0].text, startsWith('void main() {\n  print('));
    expect(code[1].text, 'indented code\nsecond line');
    expect(kindsOf(BlockKind.quote), 'A quote that wraps over two source lines.|Nested quote.');
    final Block table = blocks.singleWhere((Block b) => b.kind == BlockKind.table);
    expect(table.rows, <List<String>>[
      <String>['Book', 'Pages', 'Notes'],
      <String>['Persuasion', '249', 'late'],
      <String>['Emma', '474', 'long'],
    ]);
    expect(blocks.where((Block b) => b.kind == BlockKind.rule), hasLength(1));
    // Pictures beside the file are not readable here: their alt text stays.
    expect(kindsOf(BlockKind.caption), '[Local figure]|[Missing picture]');
  });

  test('headings give the title, the contents and link targets', () {
    expect(tour.title, 'Markdown tour');
    expect(tour.toc.map((TocEntry t) => t.title), <String>[
      'Markdown tour',
      'Lists',
      'Code',
      'Quote',
      'Table',
      'Images',
    ]);
    final TextFormatsLink doc = TextFormatsLink(TextFormats.markdown(utf('# A\n\n[go](#b-c)\n\n## B C\n'), 'x.md'));
    expect(doc.target('b-c'), 'B C');
    expect(doc.linkHref, 'b-c');
  });

  test('a data: image is kept as a resource', () {
    const String png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
    final ReadingDocument d = TextFormats.markdown(utf('![dot](data:image/png;base64,$png)\n'), 'x.md');
    expect(d.sections.single.blocks.single.kind, BlockKind.image);
    expect(d.resources, hasLength(1));
  });

  test('Source mode keeps the place: block to line and back', () {
    final MarkdownSource src = MarkdownSource.parse(fixture('markdown-tour.md'));
    final List<int> map = src.blockLines(tour);
    expect(map, hasLength(blocks.length));
    expect(map.first, 0);
    for (int i = 1; i < map.length; i++) {
      expect(map[i], greaterThanOrEqualTo(map[i - 1]));
    }
    for (int b = 0; b < blocks.length; b++) {
      if (blocks[b].kind == BlockKind.rule) continue;
      final int line = map[b];
      // A block starts on the line that holds its first words, and that line maps back to it.
      // (A rule, which has no words, shares the line of the block before it.)
      final int back = MarkdownSource.blockAt(map, line);
      expect(map[back], line, reason: '${blocks[b].kind.name} ${blocks[b].text}');
      expect(back, greaterThanOrEqualTo(b));
      if (blocks[b].kind != BlockKind.caption) expect(back, b);
    }
    final int code = blocks.indexWhere((Block b) => b.kind == BlockKind.heading && b.text == 'Code');
    expect(src.lines[map[code]], '## Code');
    final int nested = blocks.indexWhere((Block b) => b.text == 'Nested two');
    expect(src.lines[map[nested]].trim(), '- Nested two');
    // A line in the middle of a paragraph lands on that paragraph.
    expect(MarkdownSource.blockAt(map, map[1] + 1), 1);
  });

  test('Source kinds: headings, fences and code between them', () {
    final MarkdownSource src = MarkdownSource.parse(utf('# T\n\n```\n# not a heading\n```\n> q\n---\ntext\n'));
    expect(src.kinds.map((int k) => SourceKind.values[k]), <SourceKind>[
      SourceKind.heading,
      SourceKind.plain,
      SourceKind.fence,
      SourceKind.code,
      SourceKind.fence,
      SourceKind.quote,
      SourceKind.rule,
      SourceKind.plain,
    ]);
  });

  group('plain text', () {
    test('hard-wrapped prose reflows; blank lines separate paragraphs', () {
      const String gutenberg =
          'CHAPTER I\n\nIt is a truth universally acknowledged, that a single man in possession\n'
          'of a good fortune, must be in want of a wife.\n\nHowever little known the feelings or views of such a\n'
          'man may be on his first entering a neighbourhood, this truth is so well\nfixed in the minds.\n';
      final List<Block> b = TextFormats.plain(utf(gutenberg), 'p.txt').sections.single.blocks;
      expect(b.map((Block x) => x.text), <String>[
        'CHAPTER I',
        'It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.',
        'However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds.',
      ]);
    });

    test('short-line prose is not split into a block per line', () {
      // Wrapped narrow (about 40 columns), not a list: lines of 36 to 42 chars.
      final String narrow = List<String>.generate(
        6,
        (int i) => 'line number $i of a narrow wrapped paragraph',
      ).join('\n');
      final List<Block> b = TextFormats.plain(
        utf('$narrow\n\nSecond one is\nshort too.\n'),
        'n.txt',
      ).sections.single.blocks;
      expect(b, hasLength(2));
      expect(b.first.text.split('\n'), hasLength(6));
    });

    test('a list keeps its lines, with no empty blocks', () {
      final List<Block> b = TextFormats.plain(fixture('packing-list.txt'), 'packing-list.txt').sections.single.blocks;
      expect(b.first.text, 'Packing, Lisbon');
      expect(b, hasLength(2));
      expect(b.last.text.split('\n'), hasLength(8));
      expect(b.any((Block x) => x.text.isEmpty), isFalse);
    });
  });
}

/// Test helper: the anchor map and the first link of a one-section document.
class TextFormatsLink {
  TextFormatsLink(this.doc);
  final ReadingDocument doc;
  String target(String anchor) {
    final (int, int) at = doc.anchors[anchor]!;
    return doc.sections[at.$1].blocks[at.$2].text;
  }

  String? get linkHref => doc.sections.single.blocks[1].runs.first.href;
}
