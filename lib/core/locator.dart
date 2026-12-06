import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../formats/reading_document.dart';

/// One place in a document, understood by both Page and Reader mode, for the
/// reading position, bookmarks and annotations alike (data rule 3).
///
/// A text-quote anchor (the exact text plus ~32 characters either side)
/// survives a re-extraction; the hints (reader section/block/offset, PDF page
/// and character range) make the common case instant. Resolution tries the
/// hints, checks them against the quote, and falls back to a quote search.
@immutable
class Locator {
  const Locator({
    this.section,
    this.block,
    this.offset,
    this.length = 0,
    this.page,
    this.pageStart,
    this.exact = '',
    this.prefix = '',
    this.suffix = '',
    this.progress = 0,
  });

  factory Locator.fromJson(String json) {
    final Map<String, Object?> m = jsonDecode(json) as Map<String, Object?>;
    return Locator(
      section: m['s'] as int?,
      block: m['b'] as int?,
      offset: m['o'] as int?,
      length: (m['l'] as int?) ?? 0,
      page: m['p'] as int?,
      pageStart: m['ps'] as int?,
      exact: (m['x'] as String?) ?? '',
      prefix: (m['pre'] as String?) ?? '',
      suffix: (m['suf'] as String?) ?? '',
      progress: ((m['pr'] as num?) ?? 0).toDouble(),
    );
  }

  /// Anchored at [offset] in a reading document, covering [length] chars.
  factory Locator.inDocument(ReadingDocument doc, int section, int block, int offset, {int length = 0}) {
    final Block b = doc.sections[section].blocks[block];
    final int global = b.start + offset;
    final String text = doc.plainText;
    final int end = (global + length).clamp(0, text.length);
    final (int, int)? at = b.source?.locate(offset);
    return Locator(
      section: section,
      block: block,
      offset: offset,
      length: length,
      page: at?.$1,
      pageStart: at?.$2,
      exact: text.substring(global.clamp(0, text.length), end),
      prefix: text.substring((global - context).clamp(0, text.length), global.clamp(0, text.length)),
      suffix: text.substring(end, (end + context).clamp(0, text.length)),
      progress: doc.progressAt(section, block, offset),
    );
  }

  /// Anchored at [start] in a PDF page's own text.
  factory Locator.inPage(int page, String pageText, int start, {int length = 0, double progress = 0}) {
    final int s = start.clamp(0, pageText.length);
    final int e = (s + length).clamp(0, pageText.length);
    return Locator(
      page: page,
      pageStart: s,
      length: length,
      exact: pageText.substring(s, e),
      prefix: pageText.substring((s - context).clamp(0, s), s),
      suffix: pageText.substring(e, (e + context).clamp(e, pageText.length)),
      progress: progress,
    );
  }

  static const int context = 32;

  final int? section;
  final int? block;
  final int? offset;
  final int length;

  /// 1-based PDF page, DOCX page or slide.
  final int? page;

  /// Character index in that page's text.
  final int? pageStart;
  final String exact;
  final String prefix;
  final String suffix;

  /// 0..1, for display ("62%") and sorting; never used to resolve.
  final double progress;

  String toJson() => jsonEncode(<String, Object?>{
    if (section != null) 's': section,
    if (block != null) 'b': block,
    if (offset != null) 'o': offset,
    if (length != 0) 'l': length,
    if (page != null) 'p': page,
    if (pageStart != null) 'ps': pageStart,
    if (exact.isNotEmpty) 'x': exact,
    if (prefix.isNotEmpty) 'pre': prefix,
    if (suffix.isNotEmpty) 'suf': suffix,
    'pr': double.parse(progress.toStringAsFixed(5)),
  });

  /// Resolves to (section, block, offset) in [doc]: the hint when it still
  /// holds the quote; else, with a page hint (a PDF in Reader mode), the quote
  /// only within two pages of that page, else the page through the source map;
  /// else the quote match nearest the stored progress, else the progress.
  ///
  /// A new Reader-mode analysis renumbers blocks, so hints go stale; the PDF
  /// page does not. A quote found anywhere in the book is not trusted for a
  /// PDF: a short line (a title, a running head) also appears pages away, and
  /// taking that copy moved a saved place from p. 269 to p. 2.
  (int, int, int) resolveIn(ReadingDocument doc) {
    final int? s = section, b = block, o = offset;
    if (s != null && b != null && o != null && s < doc.sections.length && b < doc.sections[s].blocks.length) {
      final String text = doc.sections[s].blocks[b].text;
      if (exact.isEmpty || (o + exact.length <= text.length && text.substring(o, o + exact.length) == exact)) {
        return (s, b, o.clamp(0, text.length));
      }
    }
    final int? p = page;
    final (int, int, int)? mapped = p == null ? null : fromPage(doc, p, pageStart ?? 0);
    if (mapped != null) {
      // A place made in Page view (page and character, no reader hints) is a
      // PDF page's own text: lines, hyphens and spacing differ from the reflow,
      // so its quote is a poor key and the source map is the exact one.
      if (s == null) return mapped;
      final int? found = quoteSearch(doc.plainText, near: _indexOf(doc, mapped));
      if (found != null) {
        final (int, int, int) at = doc.positionOfIndex(found);
        final SourceRef? src = doc.sections[at.$1].blocks[at.$2].source;
        if (src != null && (src.locate(at.$3).$1 - p!).abs() <= 2) return at;
      }
      return mapped;
    }
    final int? found = quoteSearch(doc.plainText, near: (progress.clamp(0, 1) * doc.plainText.length).round());
    if (found != null) return doc.positionOfIndex(found);
    return doc.positionAt(progress);
  }

  static int _indexOf(ReadingDocument doc, (int, int, int) at) => doc.sections[at.$1].blocks[at.$2].start + at.$3;

  /// Resolves to (page, index) given each page's text (1-based pages).
  (int, int) resolveInPages(List<String> pageTexts) {
    final int? p = page, ps = pageStart;
    if (p != null && p >= 1 && p <= pageTexts.length && ps != null) {
      final String t = pageTexts[p - 1];
      if (exact.isEmpty || (ps + exact.length <= t.length && t.substring(ps, ps + exact.length) == exact)) {
        return (p, ps);
      }
      final int? near = Locator(exact: exact, prefix: prefix, suffix: suffix).quoteSearch(t);
      if (near != null) return (p, near);
    }
    if (exact.isNotEmpty) {
      for (int i = 0; i < pageTexts.length; i++) {
        final int? at = quoteSearch(pageTexts[i]);
        if (at != null) return (i + 1, at);
      }
    }
    return (p ?? (progress * pageTexts.length).floor().clamp(0, pageTexts.length - 1) + 1, 0);
  }

  /// Index of the quote in [text], preferring the occurrence whose
  /// surroundings match the stored prefix and suffix best. Whitespace is
  /// compared loosely, since extraction may rejoin lines differently.
  /// Among equally good matches the one nearest [near] (a character index)
  /// wins, else the first.
  int? quoteSearch(String text, {int? near}) {
    if (exact.trim().isEmpty) return null;
    final String needle = exact.trim();
    int? best;
    int bestScore = -1;
    int from = 0;
    while (true) {
      final int at = text.indexOf(needle, from);
      if (at < 0) break;
      final int score =
          _common(text.substring((at - prefix.length).clamp(0, at), at), prefix, fromEnd: true) +
          _common(
            text.substring(at + needle.length, (at + needle.length + suffix.length).clamp(0, text.length)),
            suffix,
          );
      if (score > bestScore || (score == bestScore && near != null && (at - near).abs() < (best! - near).abs())) {
        bestScore = score;
        best = at;
      }
      from = at + 1;
    }
    if (best == null && needle.length > 12) {
      // The text changed around the quote: try its middle third, if that is
      // found in one place only (eight common characters are found everywhere,
      // and the first of them is page one).
      final String core = needle.substring(needle.length ~/ 3, needle.length * 2 ~/ 3);
      final int at = text.indexOf(core);
      if (at >= 0 && at == text.lastIndexOf(core)) return (at - needle.length ~/ 3).clamp(0, text.length);
    }
    return best;
  }

  static int _common(String a, String b, {bool fromEnd = false}) {
    final String x = a.replaceAll(RegExp(r'\s+'), ' ');
    final String y = b.replaceAll(RegExp(r'\s+'), ' ');
    int n = 0;
    while (n < x.length && n < y.length) {
      final bool same = fromEnd ? x[x.length - 1 - n] == y[y.length - 1 - n] : x[n] == y[n];
      if (!same) break;
      n++;
    }
    return n;
  }

  /// The reader position for a PDF page character, through the source map.
  static (int, int, int)? fromPage(ReadingDocument doc, int page, int pageIndex) {
    // The block that starts nearest before the character, on that page (a
    // picture of a table counts: its text isn't in the flow).
    (int, int)? best;
    int bestStart = -1;
    (int, int)? firstAfter;
    for (int s = 0; s < doc.sections.length; s++) {
      for (int b = 0; b < doc.sections[s].blocks.length; b++) {
        final SourceRef? src = doc.sections[s].blocks[b].source;
        if (src == null || src.page > page || src.lastPage < page) continue;
        final int? first = src.firstOn(page);
        if (first == null) continue;
        // Ties go to the earlier block (a heading before a picture anchored at the same place).
        if (first <= pageIndex && first > bestStart) {
          best = (s, b);
          bestStart = first;
        } else if (first > pageIndex) {
          firstAfter ??= (s, b);
        }
      }
    }
    if (best == null) return firstAfter == null ? null : (firstAfter.$1, firstAfter.$2, 0);
    final (int s, int b) = best;
    final int o = doc.sections[s].blocks[b].source!.offsetOf(page, pageIndex) ?? 0;
    return (s, b, o.clamp(0, doc.sections[s].blocks[b].text.length));
  }

  Locator withProgress(double p) => Locator(
    section: section,
    block: block,
    offset: offset,
    length: length,
    page: page,
    pageStart: pageStart,
    exact: exact,
    prefix: prefix,
    suffix: suffix,
    progress: p,
  );
}
