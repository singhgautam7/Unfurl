import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/formats/html_blocks.dart';
import 'package:unfurl/formats/pdf/pdf_reflow.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/formats/text/text_formats.dart';

List<Block> blocks(String html) =>
    HtmlBlocks(resolveImage: (String s) => null).convert(HtmlBlocks.parse('<body>$html</body>'));

void main() {
  group('text decoding', () {
    test('UTF-16 LE and BE with BOM', () {
      final List<int> le = <int>[
        0xFF,
        0xFE,
        for (final int c in 'Hi é'.codeUnits) ...<int>[c & 255, c >> 8],
      ];
      final List<int> be = <int>[
        0xFE,
        0xFF,
        for (final int c in 'Hi é'.codeUnits) ...<int>[c >> 8, c & 255],
      ];
      expect(TextFormats.decode(Uint8List.fromList(le)), 'Hi é');
      expect(TextFormats.decode(Uint8List.fromList(be)), 'Hi é');
    });
    test('Windows-1252 curly quotes, euro and dash', () {
      final Uint8List b = Uint8List.fromList(<int>[0x93, 0x41, 0x94, 0x20, 0x80, 0x20, 0x96]);
      expect(TextFormats.decode(b), '“A” € –');
    });
    test('one stray byte in UTF-8 keeps the rest', () {
      final Uint8List b = Uint8List.fromList(<int>[...utf8.encode('${'café ' * 300}x'), 0xFF, ...utf8.encode(' y')]);
      final String s = TextFormats.decode(b);
      expect(s, contains('café'));
      expect(s, isNot(contains('Ã')));
    });
  });

  group('pdf hyphens', () {
    final Map<String, int> v = PdfReflow.wordCounts(<String>[
      'a self-contained unit',
      'hyphenation is nice',
      'self',
      'contained',
    ]);
    test('real hyphen kept when spelled hyphenated elsewhere', () {
      expect(PdfReflow.joinsAcrossBreak('a self-', 'contained'), isTrue);
      expect(PdfReflow.keepsHyphen('a self-', 'contained unit', v), isTrue);
    });
    test('typesetting break joins', () {
      expect(PdfReflow.keepsHyphen('the hyphen-', 'ation is', v), isFalse);
    });
    test('soft hyphen code points join', () {
      for (final String c in <String>['￾', '­', '\u0002']) {
        expect(PdfReflow.joinsAcrossBreak('hyphen$c', 'ation'), isTrue);
      }
    });
  });

  group('html blocks', () {
    test('a name anchor is recorded, id wins', () {
      expect(blocks('<p><a name="n1"></a>Hello</p>').first.anchor, 'n1');
      expect(blocks('<p id="i" ><a name="n1"></a>Hello</p>').first.anchor, 'i');
    });
    test('pre keeps br', () {
      expect(blocks('<pre>a<br/>b</pre>').first.runs.map((Inline r) => r.text).join(), 'a\nb');
    });
    test('nested table reads once', () {
      final Block t = blocks('<table><tr><td>x</td><td><table><tr><td>a</td><td>b</td></tr></table></td></tr></table>')
          .firstWhere((Block b) => b.kind == BlockKind.table);
      expect(t.rows, <List<String>>[
        <String>['x', 'a b'],
      ]);
    });
  });
}
