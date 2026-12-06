import 'dart:math' as math;
import 'dart:typed_data';

import '../reading_document.dart';
import 'text_formats.dart';

/// The raw side of a Markdown file, for the Source view: its lines, the kind
/// of each, and how rendered blocks map onto them. Pure Dart, so it runs on an
/// isolate (see [MarkdownSource.parse]).
class MarkdownSource {
  const MarkdownSource(this.lines, this.kinds);

  final List<String> lines;

  /// One [SourceKind] index per line.
  final Uint8List kinds;

  static MarkdownSource parse(Uint8List bytes) {
    final List<String> lines = TextFormats.decode(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
    final Uint8List kinds = Uint8List(lines.length);
    String? fence; // the opening run, e.g. ``` or ~~~~
    for (int i = 0; i < lines.length; i++) {
      final String l = lines[i];
      final RegExpMatch? f = _fence.firstMatch(l);
      if (fence != null) {
        final bool closes = f != null && f.group(1)!.startsWith(fence[0]) && f.group(1)!.length >= fence.length;
        kinds[i] = (closes ? SourceKind.fence : SourceKind.code).index;
        if (closes) fence = null;
      } else if (f != null) {
        fence = f.group(1);
        kinds[i] = SourceKind.fence.index;
      } else if (_heading.hasMatch(l)) {
        kinds[i] = SourceKind.heading.index;
      } else if (_rule.hasMatch(l)) {
        kinds[i] = SourceKind.rule.index;
      } else if (l.trimLeft().startsWith('>')) {
        kinds[i] = SourceKind.quote.index;
      }
    }
    return MarkdownSource(lines, kinds);
  }

  static final RegExp _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');
  static final RegExp _heading = RegExp(r'^ {0,3}#{1,6}(\s|$)');
  static final RegExp _rule = RegExp(r'^ {0,3}([-*_])( *\1){2,} *$');

  /// For each block of [reading], the line it starts on (non-decreasing).
  /// A block is found by its first words, searched forward from the previous
  /// block, so repeated phrases resolve in reading order.
  List<int> blockLines(ReadingDocument reading) {
    final List<Block> blocks = reading.sections.expand((Section s) => s.blocks).toList();
    final List<String> flat = <String>[for (final String l in lines) _flat(l.replaceFirst(_marker, ''))];
    final List<int> out = List<int>.filled(blocks.length, -1);
    int cursor = 0;
    for (int b = 0; b < blocks.length; b++) {
      // The first words of the first line only: a wrapped paragraph's text
      // runs across source lines, so a longer key would never match one.
      final String key = _flat(blocks[b].text.split('\n').first);
      if (key.isEmpty) continue;
      final String k = key.length > 16 ? key.substring(0, 16) : key;
      final int end = math.min(flat.length, cursor + 200);
      int at = -1;
      for (int i = cursor; i < end && at < 0; i++) {
        if (flat[i].startsWith(k) || (flat[i].length >= 4 && k.startsWith(flat[i]))) at = i;
      }
      for (int i = cursor; i < end && at < 0; i++) {
        if (flat[i].contains(k)) at = i;
      }
      if (at >= 0) {
        out[b] = at;
        cursor = at + 1;
      }
    }
    // Rules and anything not found sit where the block before them does.
    int last = 0;
    for (int b = 0; b < out.length; b++) {
      if (out[b] < 0) {
        out[b] = last;
      } else {
        last = out[b];
      }
    }
    return out;
  }

  /// The block whose start is nearest at or above [line].
  static int blockAt(List<int> blockLines, int line) {
    int lo = 0, hi = blockLines.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (blockLines[mid] <= line) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Heading hashes, quote marks, bullets, numbers and table bars before the words.
  static final RegExp _marker = RegExp(r'^\s*(?:#{1,6}\s+|>\s*|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+|\|\s*)+');
  static final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static String _flat(String s) => s.toLowerCase().replaceAll(_nonWord, '');
}

/// What a source line is, for light highlighting.
enum SourceKind { plain, heading, fence, code, quote, rule }
