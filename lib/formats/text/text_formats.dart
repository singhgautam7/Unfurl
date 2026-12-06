import 'dart:typed_data';

import 'package:markdown/markdown.dart' as md;
import 'package:xml/xml.dart';

import '../charsets.dart';
import '../epub/epub.dart' show BookMeta;
import '../html_blocks.dart';
import '../reading_document.dart';

/// Markdown and plain text into the reader (Reader mode is their only view).
abstract final class TextFormats {
  static String decode(Uint8List bytes) => Charsets.decodeText(bytes);

  /// CommonMark with GitHub's extensions (tables, task lists, strikethrough,
  /// autolinks, heading ids), through the `markdown` package's HTML, then the
  /// same block converter as HTML books. Soft line breaks join with a space;
  /// only a hard break (two spaces or a backslash) breaks a line.
  static ReadingDocument markdown(Uint8List bytes, String name) {
    final String html = md.markdownToHtml(decode(bytes), extensionSet: md.ExtensionSet.gitHubWeb);
    final Map<String, Uint8List> resources = <String, Uint8List>{};
    final List<Block> blocks = HtmlBlocks(
      altForMissing: true,
      resolveImage: (String src) => _dataImage(src, resources),
      resolveLink: (String href) => href.startsWith('#') ? href.substring(1) : href,
    ).convert(HtmlBlocks.parse('<body>$html</body>'));
    final String title =
        blocks.where((Block b) => b.kind == BlockKind.heading && b.level == 1).map((Block b) => b.text).firstOrNull ??
        _stem(name);
    return ReadingDocument(
      title: title,
      unitLabel: 'Section',
      resources: resources,
      sections: <Section>[
        Section(title: _stem(name), blocks: blocks.isEmpty ? <Block>[_empty()] : blocks),
      ],
      anchors: <String, (int, int)>{
        for (int i = 0; i < blocks.length; i++)
          if (blocks[i].anchor != null) blocks[i].anchor!: (0, i),
      },
      toc: <TocEntry>[
        for (int i = 0; i < blocks.length; i++)
          if (blocks[i].kind == BlockKind.heading && blocks[i].level <= 3)
            TocEntry(title: blocks[i].text, section: 0, block: i, level: blocks[i].level - 1),
      ],
    );
  }

  /// A `data:` image as a resource key; anything else (a path beside the
  /// file, a URL) is not readable here and falls back to its alt text.
  static String? _dataImage(String src, Map<String, Uint8List> resources) {
    final UriData? data = src.startsWith('data:') ? Uri.tryParse(src)?.data : null;
    if (data == null || !data.mimeType.startsWith('image/')) return null;
    final String key = 'img${resources.length}';
    resources[key] = data.contentAsBytes();
    return key;
  }

  /// A single-file HTML or XHTML book: sanitised like EPUB content (scripts,
  /// styles and publisher CSS dropped), images only when embedded as data URIs.
  static ReadingDocument html(Uint8List bytes, String name) {
    final Map<String, Uint8List> resources = <String, Uint8List>{};
    final XmlDocument doc = HtmlBlocks.parse(Charsets.decode(bytes, Charsets.declared(bytes)));
    final List<Block> blocks = HtmlBlocks(
      resolveImage: (String src) => _dataImage(src, resources),
      resolveLink: (String href) => href.startsWith('#') ? href.substring(1) : href,
    ).convert(doc);
    final (String title, String? author) = _htmlMeta(doc, blocks, name);
    return ReadingDocument(
      title: title,
      author: author,
      unitLabel: 'Section',
      resources: resources,
      sections: <Section>[
        Section(title: title, blocks: blocks.isEmpty ? <Block>[_empty()] : blocks),
      ],
      anchors: <String, (int, int)>{
        for (int i = 0; i < blocks.length; i++)
          if (blocks[i].anchor != null) blocks[i].anchor!: (0, i),
      },
      toc: <TocEntry>[
        for (int i = 0; i < blocks.length; i++)
          if (blocks[i].kind == BlockKind.heading && blocks[i].level <= 3)
            TocEntry(title: blocks[i].text, section: 0, block: i, level: blocks[i].level - 1),
      ],
    );
  }

  /// Title (the `<title>`, else the first top heading, else the file name)
  /// and author (`<meta name="author">`), for the library index.
  static BookMeta htmlMeta(Uint8List bytes, String name) {
    final XmlDocument doc = HtmlBlocks.parse(Charsets.decode(bytes, Charsets.declared(bytes)));
    final (String title, String? author) = _htmlMeta(doc, const <Block>[], name);
    return BookMeta(title: title, author: author);
  }

  static (String, String?) _htmlMeta(XmlDocument doc, List<Block> blocks, String name) {
    final String? title = doc.descendantElements
        .where((XmlElement e) => e.localName.toLowerCase() == 'title')
        .map((XmlElement e) => e.innerText.trim())
        .where((String t) => t.isNotEmpty)
        .firstOrNull;
    final String? author = doc.descendantElements
        .where(
          (XmlElement e) => e.localName.toLowerCase() == 'meta' && e.getAttribute('name')?.toLowerCase() == 'author',
        )
        .map((XmlElement e) => e.getAttribute('content')?.trim())
        .where((String? t) => t != null && t.isNotEmpty)
        .firstOrNull;
    final String? heading = blocks
        .where((Block b) => b.kind == BlockKind.heading && b.level == 1)
        .map((Block b) => b.text)
        .firstOrNull;
    return (title ?? heading ?? _stem(name), author);
  }

  static ReadingDocument plain(Uint8List bytes, String name) {
    final String text = decode(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final List<String> lines = text.split('\n');
    final List<String> nonEmpty = lines.where((String l) => l.trim().isNotEmpty).toList();
    // Code or a table: symbols, pipes, indentation. Lists: short lines.
    final int codeLike = nonEmpty.where((String l) => RegExp(r'[{};=|<>]|^\s{2,}|^[-+]{3,}').hasMatch(l)).length;
    final bool mono = nonEmpty.isNotEmpty && codeLike / nonEmpty.length > 0.3;
    final List<Block> blocks = <Block>[];
    if (mono) {
      // Code or a table: only the font changes (board 4, V4). Each run of
      // lines is one paragraph with its line breaks and indents kept, so it
      // reads as one piece, not a box per line.
      for (final String run in text.split(RegExp(r'\n[ \t]*\n'))) {
        final String kept = run.replaceAll(RegExp(r'^\n+|\s+$'), '');
        if (kept.trim().isNotEmpty) {
          blocks.add(Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(kept, mono: true)]));
        }
      }
    } else {
      // Blank lines separate paragraphs; a single newline is a soft wrap
      // (hard-wrapped Gutenberg text reflows). A chunk of short lines (a
      // list, verse, an address) keeps its line breaks instead, in blocks of
      // at most 30 lines so a file with no blank lines still pages.
      for (final String chunk in text.split(RegExp(r'\n[ \t]*\n'))) {
        final List<String> rows = chunk
            .split('\n')
            .map((String l) => l.trim())
            .where((String l) => l.isNotEmpty)
            .toList();
        if (rows.isEmpty) continue;
        final bool short = rows.length > 1 && rows.fold<int>(0, (int n, String l) => n + l.length) / rows.length < 45;
        if (!short) {
          blocks.add(Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(rows.join(' '))]));
        } else {
          for (int i = 0; i < rows.length; i += 30) {
            blocks.add(Block(kind: BlockKind.paragraph, runs: <Inline>[Inline(rows.skip(i).take(30).join('\n'))]));
          }
        }
      }
    }
    return ReadingDocument(
      title: _stem(name),
      unitLabel: 'Section',
      mono: mono,
      sections: <Section>[
        Section(title: _stem(name), blocks: blocks.isEmpty ? <Block>[_empty()] : blocks),
      ],
      toc: const <TocEntry>[],
    );
  }

  static Block _empty() => Block(kind: BlockKind.paragraph, runs: const <Inline>[Inline('')]);

  static String _stem(String name) {
    final int dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }
}
