import 'dart:math' as math;
import 'dart:typed_data';

import '../reading_document.dart';

/// One page's raw text as PDFium reports it, with a rectangle per character
/// in PDF units (origin bottom-left, so top > bottom).
class PdfPageInput {
  const PdfPageInput({
    required this.text,
    required this.rects,
    required this.width,
    required this.height,
    this.regions = const <double>[],
    this.tables = const <PdfTable>[],
    this.links = const <PdfLinkInput>[],
  });

  final String text;

  /// left, top, right, bottom per character, flattened.
  final List<double> rects;
  final double width;
  final double height;

  /// Figures and tables kept as pictures (left, top, right, bottom per
  /// region, PDF units), found by [PdfReflow.findRegions]. Their text
  /// leaves the flow; image `PdfReflow.regionKey(page, i)` takes its place.
  final List<double> regions;

  /// Tables, rebuilt as rows of text by [PdfReflow.tableGrid]: their text
  /// leaves the flow and a table block takes its place.
  final List<PdfTable> tables;

  /// The page's link annotations.
  final List<PdfLinkInput> links;
}

/// A link on a page: its rectangles (left, top, right, bottom each, PDF
/// units) and where it goes, a 1-based [page] of this file or an external [url].
class PdfLinkInput {
  const PdfLinkInput({required this.rects, this.page, this.url});

  final List<double> rects;
  final int? page;
  final String? url;

  /// The href a reflowed run carries: the URL itself, or `#pdfpageN` resolved
  /// through `ReadingDocument.anchors`.
  String? get href => url ?? (page == null ? null : PdfReflow.pageHref(page!));
}

/// One entry of the PDF's own outline: its target page (1-based) and depth.
class PdfOutlineInput {
  const PdfOutlineInput(this.title, this.page, this.level);

  final String title;
  final int page;
  final int level;
}

/// A table's grid in PDF units: column edges left to right, row edges top
/// to bottom (top > bottom), outer edges included.
class PdfTable {
  const PdfTable(this.xs, this.ys);

  final List<double> xs;
  final List<double> ys;

  Rect4 get box => Rect4(xs.first, ys.first, xs.last, ys.last);
}

class _Line {
  _Line(this.page, this.start, this.end, this.text, this.left, this.top, this.right, this.bottom, this.size);

  final int page;

  /// Character range in the page text.
  final int start;
  final int end;
  final String text;
  final double left, top, right, bottom;

  /// Median glyph height: the font size, near enough.
  final double size;
  int column = 0;

  /// A figure: its image key; the line has no text.
  String? region;

  /// A table: its grid; the line has no text.
  PdfTable? table;
}

/// Turns positioned PDF text into reader blocks (Phase 5 of the brief):
/// detect columns, strip running heads and feet, rejoin hyphenated breaks,
/// build paragraphs from spacing and indents, infer headings from size and
/// centring, and keep a character map back to each page. Pure Dart, so it
/// runs in an isolate.
abstract final class PdfReflow {
  /// Bump whenever the analysis changes what it produces: Reader mode kept on
  /// disk (`ReflowCache`) under an older version is prepared again.
  static const int version = 9;

  static String regionKey(int page, int index) => 'p${page}r$index';

  /// The anchor key of an internal link to [page].
  static String pageHref(int page) => '#pdfpage=$page';

  /// Figures and tables on a page, in PDF units (l, t, r, b per region):
  ///
  /// - drawn ink that isn't text ([bgra] is the page rendered [w] x [h]):
  ///   pictures, charts, and ruled tables (their rules), grown to take in
  ///   the text inside them;
  /// - text laid out in a grid: three or more consecutive lines, each with
  ///   two or more wide gaps between words (an unruled table).
  ///
  /// A scanned book's paper is tinted, so ink is what differs from the
  /// page's own paper colour; a page with almost no text, or a scan, keeps a
  /// picture as big as the page (a full-page illustration, a cover).
  ///
  /// ponytail: pixel heuristics, no PDF object model. Background tints that
  /// cover most of a page with text on it are ignored; a very busy page may
  /// read as one picture. PDFium's page objects would be exact if pdfrx
  /// exposes them.
  static List<double> findRegions(PdfPageInput p, Uint8List? bgra, int w, int h) {
    final List<Rect4> found = <Rect4>[];
    final double sx = p.width / math.max(1, w), sy = p.height / math.max(1, h);
    if (bgra != null && w > 0 && h > 0) {
      final int cell = math.max(4, w ~/ 90);
      final int gw = (w + cell - 1) ~/ cell, gh = (h + cell - 1) ~/ cell;
      final Uint8List ink = Uint8List(gw * gh);
      final bool textless = p.text.replaceAll(RegExp(r'\s'), '').length < _textlessChars;
      final (int pr, int pg, int pb) = _paper(bgra, w, h);
      final bool white = pr >= 235 && pg >= 235 && pb >= 235;
      bool isMark(int x, int y) {
        final int i = (y * w + x) * 4;
        final int b = bgra[i], g = bgra[i + 1], r = bgra[i + 2];
        final int hi = math.max(r, math.max(g, b)), lo = math.min(r, math.min(g, b));
        return white ? hi < 230 || hi - lo > 40 : (r - pr).abs() + (g - pg).abs() + (b - pb).abs() > _scanInk;
      }

      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          if (isMark(x, y)) ink[(y ~/ cell) * gw + x ~/ cell] = 1;
        }
      }
      // Clear text: each glyph's cells, grown by one.
      for (int i = 0; i + 3 < p.rects.length; i += 4) {
        if (i ~/ 4 < p.text.length && p.text[i ~/ 4].trim().isEmpty) continue;
        final int x0 = (p.rects[i] / sx / cell).floor() - 1, x1 = (p.rects[i + 2] / sx / cell).ceil() + 1;
        final int y0 = ((p.height - p.rects[i + 1]) / sy / cell).floor() - 1;
        final int y1 = ((p.height - p.rects[i + 3]) / sy / cell).ceil() + 1;
        for (int y = math.max(0, y0); y < math.min(gh, y1); y++) {
          for (int x = math.max(0, x0); x < math.min(gw, x1); x++) {
            ink[y * gw + x] = 0;
          }
        }
      }
      // Join nearby marks (a chart's bars and axes) by growing ink 2 cells,
      // then take connected groups.
      final Uint8List grown = Uint8List(gw * gh);
      for (int y = 0; y < gh; y++) {
        for (int x = 0; x < gw; x++) {
          if (ink[y * gw + x] == 0) continue;
          for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
              final int yy = y + dy, xx = x + dx;
              if (yy >= 0 && yy < gh && xx >= 0 && xx < gw) grown[yy * gw + xx] = 1;
            }
          }
        }
      }
      final Int32List stack = Int32List(gw * gh);
      for (int start = 0; start < grown.length; start++) {
        if (grown[start] != 1) continue;
        int top = 0, x0 = gw, y0 = gh, x1 = -1, y1 = -1;
        stack[top++] = start;
        grown[start] = 2;
        while (top > 0) {
          final int at = stack[--top];
          final int x = at % gw, y = at ~/ gw;
          // The box is the drawn ink's, not the two cells it was grown by: that margin reached a line of
          // text beside the picture and took it in.
          if (ink[at] == 1) {
            x0 = math.min(x0, x);
            x1 = math.max(x1, x);
            y0 = math.min(y0, y);
            y1 = math.max(y1, y);
          }
          for (final int n in <int>[at - 1, at + 1, at - gw, at + gw]) {
            if (n < 0 || n >= grown.length || (n % gw - x).abs() > 1 || grown[n] != 1) continue;
            grown[n] = 2;
            stack[top++] = n;
          }
        }
        final double bw = (x1 - x0 + 1) / gw, bh = (y1 - y0 + 1) / gh;
        // Large enough to be a picture or a table, not a rule or a bullet,
        // and not a tint behind a page of text (a scan's paper is already
        // left out, so there a page-sized region is a picture).
        if (bw < 0.12 || bh < 0.05 || bw * bh < 0.015 || (bw * bh > 0.7 && white && !textless)) continue;
        // On a scan, specks of dirt grown together are sparse; a drawing isn't.
        if (!white) {
          int marks = 0;
          for (int y = y0; y <= y1; y++) {
            for (int x = x0; x <= x1; x++) {
              marks += ink[y * gw + x];
            }
          }
          if (marks < _scanDensity * (x1 - x0 + 1) * (y1 - y0 + 1)) continue;
        }
        // To the pixel: a cell is several points, enough to reach the line of text beside the picture.
        int px0 = w, py0 = h, px1 = -1, py1 = -1;
        for (int y = y0 * cell; y < math.min(h, (y1 + 1) * cell); y++) {
          for (int x = x0 * cell; x < math.min(w, (x1 + 1) * cell); x++) {
            if (ink[(y ~/ cell) * gw + x ~/ cell] == 0 || !isMark(x, y)) continue;
            px0 = math.min(px0, x);
            px1 = math.max(px1, x);
            py0 = math.min(py0, y);
            py1 = math.max(py1, y);
          }
        }
        if (px1 < 0) continue;
        found.add(
          Rect4(
            px0 * sx,
            p.height - py0 * sy,
            math.min(p.width, (px1 + 1) * sx),
            math.max(0, p.height - (py1 + 1) * sy),
          ),
        );
      }
    }
    final int pictures = found.length;
    // Unruled tables: runs of lines with two or more wide gaps.
    final List<_Line> lines = _lines(1, p);
    int run = 0;
    for (int i = 0; i <= lines.length; i++) {
      final bool grid = i < lines.length && _gaps(p, lines[i]) >= 2;
      final bool joined =
          grid &&
          run > 0 &&
          lines[i - 1].bottom - lines[i].top < lines[i].size * 2.5 &&
          lines[i].top < lines[i - 1].top;
      if (grid && (run == 0 || joined)) {
        run++;
        continue;
      }
      if (run >= 3) {
        final List<_Line> rows = lines.sublist(i - run, i);
        final double pad = rows.first.size * 0.6;
        found.add(
          Rect4(
            rows.map((_Line l) => l.left).reduce(math.min) - pad,
            rows.first.top + pad,
            rows.map((_Line l) => l.right).reduce(math.max) + pad,
            rows.last.bottom - pad,
          ),
        );
      }
      run = grid ? 1 : 0;
    }
    // Pictures (from ink) take in short labels at their edges: axis
    // numbers and legend entries are text, so they were cleared above.
    final List<bool> picture = <bool>[for (int k = 0; k < found.length; k++) k < pictures];
    // Regions within a few points of each other are one: clearing a cell's
    // text also clears the rule beside it, so a table can arrive in pieces.
    void merge() {
      bool changed = true;
      while (changed) {
        changed = false;
        for (int a = 0; a < found.length && !changed; a++) {
          for (int b = a + 1; b < found.length; b++) {
            if (found[a].inflate(6).overlaps(found[b])) {
              found[a] = found[a].union(found[b]);
              picture[a] = picture[a] || picture[b];
              found.removeAt(b);
              picture.removeAt(b);
              changed = true;
              break;
            }
          }
        }
      }
    }

    merge();
    for (int k = 0; k < found.length; k++) {
      bool grew = true;
      while (grew) {
        grew = false;
        for (final _Line l in lines) {
          final Rect4 box = Rect4(l.left, l.top, l.right, l.bottom);
          if (found[k].contains(box)) continue;
          final bool inside = found[k].holdsMost(l.left, l.top, l.right, l.bottom);
          // A short line at the picture's edge is a label, unless it is the last line of the paragraph above
          // (or the first of the one below): a wide line right beside it, at the same left edge.
          final bool tail = lines.any(
            (_Line u) =>
                !identical(u, l) &&
                (u.left - l.left).abs() < 3 &&
                u.right - u.left > p.width * 0.5 &&
                ((u.bottom - l.top).abs() < l.size || (l.bottom - u.top).abs() < l.size),
          );
          final bool label =
              picture[k] && !tail && l.right - l.left < p.width * 0.3 && found[k].inflate(l.size * 1.5).overlaps(box);
          if (inside || label) {
            found[k] = found[k].union(box);
            grew = true;
          }
        }
      }
    }
    merge();
    // A little air around each, inside the page, and never through a line of
    // text: a line mostly inside is the picture's (see `analyse`), a line
    // mostly outside stays text and the edge backs off to clear it.
    return <double>[
      for (final Rect4 r in found)
        ..._clearOfText(
          Rect4(math.max(0, r.l - 4), math.min(p.height, r.t + 4), math.min(p.width, r.r + 4), math.max(0, r.b - 4)),
          lines,
        ),
    ];
  }

  /// [r] as l, t, r, b, with each text line that it cuts through and doesn't
  /// mostly hold left outside by moving the edge that cuts the least.
  static List<double> _clearOfText(Rect4 r, List<_Line> lines) {
    double l = r.l, t = r.t, rt = r.r, b = r.b;
    for (final _Line ln in lines) {
      final Rect4 box = Rect4(ln.left, ln.top, ln.right, ln.bottom);
      final Rect4 cur = Rect4(l, t, rt, b);
      if (!cur.overlaps(box) || cur.contains(box) || cur.holdsMost(ln.left, ln.top, ln.right, ln.bottom)) continue;
      final double nl = l, nt = t, nr = rt, nb = b;
      final double depthV = math.min(t, ln.top) - math.max(b, ln.bottom);
      final double depthH = math.min(rt, ln.right) - math.max(l, ln.left);
      if (depthV <= depthH) {
        if ((ln.top + ln.bottom) / 2 > (t + b) / 2) {
          t = ln.bottom - 0.5;
        } else {
          b = ln.top + 0.5;
        }
      } else if ((ln.left + ln.right) / 2 < (l + rt) / 2) {
        l = ln.right + 0.5;
      } else {
        rt = ln.left - 0.5;
      }
      if (t <= b || rt <= l) {
        l = nl;
        t = nt;
        rt = nr;
        b = nb;
      }
    }
    return <double>[l, t, rt, b];
  }

  /// How far (summed over r, g, b) a pixel on tinted paper must be from the
  /// paper to be ink: above a scan's grain and JPEG noise.
  static const int _scanInk = 90;

  /// The share of a scanned region's cells that must be ink to be a picture.
  static const double _scanDensity = 0.13;

  /// Fewer characters than this (a page number, OCR specks): an
  /// illustration page.
  static const int _textlessChars = 24;

  /// The page's paper: the commonest colour (4 bits a channel) in a sample of
  /// the render, averaged within that bucket.
  static (int, int, int) _paper(Uint8List bgra, int w, int h) {
    final Int32List count = Int32List(4096);
    final Int32List sum = Int32List(4096 * 3);
    for (int i = 0; i + 3 < bgra.length; i += 4 * 7) {
      final int b = bgra[i], g = bgra[i + 1], r = bgra[i + 2];
      final int k = (r >> 4) << 8 | (g >> 4) << 4 | b >> 4;
      count[k]++;
      sum[k * 3] += r;
      sum[k * 3 + 1] += g;
      sum[k * 3 + 2] += b;
    }
    int best = 0;
    for (int k = 1; k < count.length; k++) {
      if (count[k] > count[best]) best = k;
    }
    final int n = math.max(1, count[best]);
    return (sum[best * 3] ~/ n, sum[best * 3 + 1] ~/ n, sum[best * 3 + 2] ~/ n);
  }

  /// Symbol-font bullets (Wingdings, Symbol) arrive in the private use
  /// area, which reading fonts draw as empty boxes: they read as "•".
  static const List<String> _ligatures = <String>['ff', 'fi', 'fl', 'ffi', 'ffl', 'st', 'st'];

  static String _glyph(String ch) {
    final int c = ch.codeUnitAt(0);
    if (c >= 0xFB00 && c <= 0xFB06) return _ligatures[c - 0xFB00];
    return c >= 0xE000 && c <= 0xF8FF ? '•' : ch;
  }

  /// Typesetter hyphens as PDFium reports them: always dropped when a word is rejoined.
  static const String _softHyphens = '\uFFFE\u00AD\u0002';

  static final RegExp _letters = RegExp(r'[a-zA-Z]+');

  /// PDFium's text with its two known faults mended, character for character (so every
  /// offset into the page, and every rectangle, still holds):
  ///
  /// * the in-word hyphen it reports as U+0002 (U+FFFE elsewhere) becomes '-';
  /// * a ligature's second letter ("ff" in "Suffer") arrives as a space with no width, so
  ///   "Suf er". Such a space follows an 'f' and joins two fragments that are neither a word
  ///   of this document (a real "of the", "if you" has a common word on its left), and the
  ///   letter is the one that spells a word the text has elsewhere (f, i or l), else 'f'.
  static List<PdfPageInput> repair(List<PdfPageInput> pages) {
    final Map<String, int> vocab = <String, int>{};
    for (final PdfPageInput p in pages) {
      for (final RegExpMatch m in _letters.allMatches(p.text)) {
        vocab.update(m[0]!.toLowerCase(), (int n) => n + 1, ifAbsent: () => 1);
      }
    }
    int count(String w) => vocab[w.toLowerCase()] ?? 0;
    return <PdfPageInput>[
      for (final PdfPageInput p in pages)
        if (!p.text.contains(RegExp('[\u0002\uFFFE]')) && !p.text.contains('f '))
          p
        else
          PdfPageInput(
            text: _mend(p, count),
            rects: p.rects,
            width: p.width,
            height: p.height,
            regions: p.regions,
            tables: p.tables,
            links: p.links,
          ),
    ];
  }

  static String _mend(PdfPageInput p, int Function(String) count) {
    final String t = p.text.replaceAll('\u0002', '-').replaceAll('\uFFFE', '-');
    final List<String> out = t.split('');
    for (int i = 1; i + 1 < t.length; i++) {
      if (t[i] != ' ' || t[i - 1] != 'f' || !RegExp(r'[a-z]').hasMatch(t[i + 1]) || i * 4 + 3 >= p.rects.length) {
        continue;
      }
      if (p.rects[i * 4 + 2] - p.rects[i * 4] > 0.5) continue;
      int a = i - 1;
      while (a > 0 && _letters.hasMatch(t[a - 1])) {
        a--;
      }
      int b = i + 2;
      while (b < t.length && _letters.hasMatch(t[b])) {
        b++;
      }
      final String left = t.substring(a, i), right = t.substring(i + 1, b);
      if (count(left) >= 3 || count(right) >= 3) continue;
      out[i] = <String>['f', 'i', 'l'].firstWhere((String c) => count('$left$c$right') > 0, orElse: () => 'f');
    }
    return out.join();
  }

  /// Lower-cased word counts of the whole text (a hyphenated word counts as one word).
  static Map<String, int> wordCounts(Iterable<String> lines) {
    final Map<String, int> out = <String, int>{};
    final RegExp w = RegExp(r'[a-zA-Z]+(?:-[a-zA-Z]+)*');
    for (final String l in lines) {
      for (final RegExpMatch m in w.allMatches(l)) {
        out.update(m[0]!.toLowerCase(), (int n) => n + 1, ifAbsent: () => 1);
      }
    }
    return out;
  }

  /// Whether [sofar] ends in a hyphen (plain or soft) that [next] continues as one word.
  static bool joinsAcrossBreak(String sofar, String next) {
    if (sofar.length < 2 || next.isEmpty) return false;
    final String last = sofar[sofar.length - 1];
    final bool soft = _softHyphens.contains(last);
    if (!soft && last != '-') return false;
    if (!RegExp(r'[a-zA-Z]$').hasMatch(sofar.substring(0, sofar.length - 1))) return false;
    return soft || RegExp(r'^[a-z]').hasMatch(next);
  }

  /// A plain hyphen at a line end stays ("self-contained") when the document spells the word with
  /// it, or never spells it joined while both halves are common words; else it was a typesetting break.
  static bool keepsHyphen(String sofar, String next, Map<String, int> vocab) {
    final String left = RegExp(r'[a-zA-Z]+(?:-[a-zA-Z]+)*(?=-$)').firstMatch(sofar)?[0]?.toLowerCase() ?? '';
    final String right = RegExp(r'^[a-z]+').firstMatch(next)?[0] ?? '';
    if (left.isEmpty || right.isEmpty) return false;
    if (vocab.containsKey('$left-$right')) return true;
    if (vocab.containsKey('$left$right')) return false;
    return left.length >= 3 && right.length >= 3 && (vocab[left] ?? 0) >= 2 && (vocab[right] ?? 0) >= 2;
  }

  static bool _bulleted(String pageText, _Line l) {
    if (l.start >= l.end) return false;
    final int c = pageText.codeUnitAt(l.start);
    return (c >= 0xE000 && c <= 0xF8FF) || '•◦▪‣*·'.contains(pageText[l.start]);
  }

  /// The region [box] (l, t, r, b) as a table, or null when it's a picture.
  ///
  /// Columns and rows come from the table's own rules where it has them
  /// (dark pixel runs across most of the region in [bgra], the page drawn
  /// [w] x [h]), else from the gaps between columns of text and from its
  /// lines. It is a table only when it is text and rules: little other ink,
  /// no colour, and text in at least a third of its cells.
  static PdfTable? tableGrid(PdfPageInput p, List<double> box, Uint8List? bgra, int w, int h) {
    final Rect4 r = Rect4(box[0], box[1], box[2], box[3]);
    final List<int> chars = <int>[
      for (int i = 0; i < p.text.length && i * 4 + 3 < p.rects.length; i++)
        if (p.text[i].trim().isNotEmpty &&
            r.holdsMost(p.rects[i * 4], p.rects[i * 4 + 1], p.rects[i * 4 + 2], p.rects[i * 4 + 3]))
          i,
    ];
    if (chars.length < 6) return null;
    final double size = _median(<double>[for (final int i in chars) p.rects[i * 4 + 1] - p.rects[i * 4 + 3]]);
    final List<double> vRules = <double>[], hRules = <double>[];
    if (bgra != null && w > 0 && h > 0) {
      final double sx = p.width / w, sy = p.height / h;
      final int x0 = (r.l / sx).floor().clamp(0, w - 1), x1 = (r.r / sx).ceil().clamp(0, w - 1);
      final int y0 = ((p.height - r.t) / sy).floor().clamp(0, h - 1),
          y1 = ((p.height - r.b) / sy).ceil().clamp(0, h - 1);
      if (x1 - x0 < 8 || y1 - y0 < 8) return null;
      bool dark(int x, int y) {
        final int i = (y * w + x) * 4;
        return (bgra[i + 2] * 54 + bgra[i + 1] * 183 + bgra[i] * 19) >> 8 < 215;
      }

      int colour = 0;
      for (int y = y0; y <= y1; y += 2) {
        for (int x = x0; x <= x1; x += 2) {
          final int i = (y * w + x) * 4;
          final int hi = math.max(bgra[i], math.max(bgra[i + 1], bgra[i + 2]));
          final int lo = math.min(bgra[i], math.min(bgra[i + 1], bgra[i + 2]));
          if (hi - lo > 40) colour++;
        }
      }
      if (colour > ((x1 - x0) * (y1 - y0) / 4) * 0.02) return null; // a chart or a photo
      List<double> runs(int from, int to, bool Function(int) hit, double Function(double) toPdf) {
        final List<double> out = <double>[];
        int? start;
        for (int k = from; k <= to + 1; k++) {
          final bool on = k <= to && hit(k);
          if (on) start ??= k;
          if (!on && start != null) {
            out.add(toPdf((start + k - 1) / 2));
            start = null;
          }
        }
        return out;
      }

      vRules.addAll(
        runs(x0, x1, (int x) {
          int n = 0;
          for (int y = y0; y <= y1; y++) {
            if (dark(x, y)) n++;
          }
          return n > (y1 - y0) * 0.8;
        }, (double x) => x * sx),
      );
      hRules.addAll(
        runs(y0, y1, (int y) {
          int n = 0;
          for (int x = x0; x <= x1; x++) {
            if (dark(x, y)) n++;
          }
          return n > (x1 - x0) * 0.8;
        }, (double y) => p.height - y * sy),
      );
      // Other ink (not text, not rules) means a picture.
      int other = 0, total = 0;
      bool nearRule(int x, int y) =>
          vRules.any((double v) => (v / sx - x).abs() < 2) ||
          hRules.any((double v) => ((p.height - v) / sy - y).abs() < 2);
      for (int y = y0; y <= y1; y += 2) {
        for (int x = x0; x <= x1; x += 2) {
          total++;
          if (!dark(x, y) || nearRule(x, y)) continue;
          final double px = x * sx, py = p.height - y * sy;
          final bool text = chars.any(
            (int i) =>
                px >= p.rects[i * 4] - 1.5 &&
                px <= p.rects[i * 4 + 2] + 1.5 &&
                py <= p.rects[i * 4 + 1] + 1.5 &&
                py >= p.rects[i * 4 + 3] - 1.5,
          );
          if (!text) other++;
        }
      }
      if (other > total * 0.03) return null;
    }
    double cy(int i) => (p.rects[i * 4 + 1] + p.rects[i * 4 + 3]) / 2;
    final double tl = chars.map((int i) => p.rects[i * 4]).reduce(math.min) - 1;
    final double tr = chars.map((int i) => p.rects[i * 4 + 2]).reduce(math.max) + 1;
    final double tt = chars.map((int i) => p.rects[i * 4 + 1]).reduce(math.max) + 1;
    final double tb = chars.map((int i) => p.rects[i * 4 + 3]).reduce(math.min) - 1;
    // Columns: the rules, else the gaps no character crosses.
    List<double> xs;
    if (vRules.length >= 2) {
      xs = vRules;
    } else {
      final List<(double, double)> spans = <(double, double)>[
        for (final int i in chars) (p.rects[i * 4], p.rects[i * 4 + 2]),
      ]..sort(((double, double) a, (double, double) b) => a.$1.compareTo(b.$1));
      xs = <double>[];
      double reach = spans.first.$2;
      for (final (double l, double rr) in spans.skip(1)) {
        if (l - reach > size * 0.9) xs.add((l + reach) / 2);
        reach = math.max(reach, rr);
      }
    }
    // Rows: the rules, else the lines of text.
    List<double> ys;
    if (hRules.length >= 2) {
      ys = hRules;
    } else {
      final List<double> centres = chars.map(cy).toList()..sort((double a, double b) => b.compareTo(a));
      ys = <double>[];
      for (int k = 1; k < centres.length; k++) {
        if (centres[k - 1] - centres[k] > size * 0.8) ys.add((centres[k - 1] + centres[k]) / 2);
      }
    }
    xs = <double>[
      if (xs.isEmpty || xs.first > tl) math.min(tl, xs.firstOrNull ?? tl),
      ...xs,
      if (xs.isEmpty || xs.last < tr) math.max(tr, xs.lastOrNull ?? tr),
    ];
    ys = <double>[
      if (ys.isEmpty || ys.first < tt) math.max(tt, ys.firstOrNull ?? tt),
      ...ys,
      if (ys.isEmpty || ys.last > tb) math.min(tb, ys.lastOrNull ?? tb),
    ];
    xs.sort();
    ys.sort((double a, double b) => b.compareTo(a));
    final PdfTable t = PdfTable(xs, ys);
    final List<List<List<int>>> cells = _cells(p, t, chars);
    final int filled = cells.fold<int>(
      0,
      (int n, List<List<int>> row) => n + row.where((List<int> c) => c.isNotEmpty).length,
    );
    final int rows = cells.where((List<List<int>> row) => row.any((List<int> c) => c.isNotEmpty)).length;
    final int cols = xs.length - 1;
    if (rows < 2 || cols < 2 || filled < 3 || filled < rows * cols / 3) return null;
    // Text that crosses a column edge: not a grid after all.
    for (final int i in chars) {
      if (xs.skip(1).take(cols - 1).any((double x) => p.rects[i * 4] < x - 0.5 && p.rects[i * 4 + 2] > x + 0.5)) {
        return null;
      }
    }
    return t;
  }

  /// Character indices of [chars] by row and column of [t].
  static List<List<List<int>>> _cells(PdfPageInput p, PdfTable t, List<int> chars) {
    final List<List<List<int>>> out = <List<List<int>>>[
      for (int r = 0; r < t.ys.length - 1; r++) <List<int>>[for (int c = 0; c < t.xs.length - 1; c++) <int>[]],
    ];
    for (final int i in chars) {
      final double x = (p.rects[i * 4] + p.rects[i * 4 + 2]) / 2, y = (p.rects[i * 4 + 1] + p.rects[i * 4 + 3]) / 2;
      int r = -1, c = -1;
      for (int k = 0; k < t.ys.length - 1; k++) {
        if (y <= t.ys[k] && y > t.ys[k + 1]) r = k;
      }
      for (int k = 0; k < t.xs.length - 1; k++) {
        if (x >= t.xs[k] && x < t.xs[k + 1]) c = k;
      }
      if (r >= 0 && c >= 0) out[r][c].add(i);
    }
    return out;
  }

  /// A table block: each cell's text in reading order, words spaced, empty
  /// rows and columns dropped, and a character map back to the page.
  static Block? _tableBlock(PdfPageInput p, int page, PdfTable t) {
    final List<int> chars = <int>[
      for (int i = 0; i < p.text.length && i * 4 + 3 < p.rects.length; i++)
        if (p.text[i].trim().isNotEmpty &&
            t.box.holdsMost(p.rects[i * 4], p.rects[i * 4 + 1], p.rects[i * 4 + 2], p.rects[i * 4 + 3]))
          i,
    ];
    final List<List<List<int>>> grid = _cells(p, t, chars);
    final List<int> keepCols = <int>[
      for (int c = 0; c < t.xs.length - 1; c++)
        if (grid.any((List<List<int>> row) => row[c].isNotEmpty)) c,
    ];
    final List<List<List<int>>> rowsIdx = <List<List<int>>>[
      for (final List<List<int>> row in grid)
        if (row.any((List<int> c) => c.isNotEmpty)) <List<int>>[for (final int c in keepCols) row[c]..sort()],
    ];
    if (rowsIdx.isEmpty) return null;
    final List<List<String>> rows = <List<String>>[];
    final List<int> map = <int>[];
    for (int r = 0; r < rowsIdx.length; r++) {
      final List<String> row = <String>[];
      for (int c = 0; c < rowsIdx[r].length; c++) {
        final StringBuffer cell = StringBuffer();
        int? last;
        for (final int i in rowsIdx[r][c]) {
          // Spaces and line breaks aren't in the cell, so anything between
          // this character and the last one on the page is a word break.
          if (last != null && i != last + 1) {
            cell.write(' ');
            map.add(-1);
          }
          cell.write(_glyph(p.text[i]));
          map.add(page * SourceRef.kPage + i);
          last = i;
        }
        row.add(cell.toString());
        if (c < rowsIdx[r].length - 1) map.add(-1); // the tab
      }
      rows.add(row);
      if (r < rowsIdx.length - 1) map.add(-1); // the newline
    }
    return Block(
      kind: BlockKind.table,
      rows: rows,
      source: SourceRef(page: page, charMap: map),
    );
  }

  /// A table that carries on from the one just before it, over a page
  /// break: same columns, nothing between them (running heads are gone).
  static bool _continues(Block prev, Block t) =>
      prev.kind == BlockKind.table &&
      prev.rows!.first.length == t.rows!.first.length &&
      t.source!.page == prev.source!.lastPage + 1;

  /// One table from both, so the second page's first row isn't drawn as a
  /// header. A header repeated at the top of the second page is dropped.
  static Block _joinTables(Block prev, Block t) {
    final List<int> map = t.source!.charMap!;
    List<List<String>> rows = t.rows!;
    int from = 0;
    if (rows.length > 1 && rows.first.join('\t') == prev.rows!.first.join('\t')) {
      // The repeated row's text and its newline.
      from = rows.first.fold<int>(0, (int n, String c) => n + c.length) + rows.first.length;
      rows = rows.sublist(1);
    }
    return Block(
      kind: BlockKind.table,
      rows: <List<String>>[...prev.rows!, ...rows],
      source: SourceRef(page: prev.source!.page, charMap: <int>[...prev.source!.charMap!, -1, ...map.sublist(from)]),
    );
  }

  /// Wide gaps between neighbouring glyphs on a line: column breaks.
  static int _gaps(PdfPageInput p, _Line l) {
    int gaps = 0;
    double? lastRight;
    for (int i = l.start; i < l.end && i * 4 + 3 < p.rects.length; i++) {
      if (p.text[i].trim().isEmpty) continue;
      final double left = p.rects[i * 4];
      if (lastRight != null && left - lastRight > l.size * 1.6) gaps++;
      lastRight = p.rects[i * 4 + 2];
    }
    return gaps;
  }

  /// Whether Reader mode must look at the page's pixels, or its text alone
  /// settles it. Conservative: when in doubt, render. A page skips the render
  /// only when it has text and none of these hold (each stays below what
  /// [findRegions] keeps, regions of 12% width, 5% height and 1.5% area):
  ///
  /// - a gap of 4% of the page height or more between consecutive lines;
  /// - a first line 4% lower, or a last line 4% higher, than the book's
  ///   (a figure above or below the text; chapter openings render, too);
  /// - three or more consecutive lines under 60% of the body's width, on the
  ///   same side of the page (a figure beside the text);
  /// - a gap of 4% of the page width between neighbouring glyphs on a line
  ///   (a table or columns).
  ///
  /// Skipped pages still get [findRegions] with no pixels, which finds
  /// text grids.
  static bool needsPixels(PdfPageInput p, PdfBody body) {
    if (p.width <= 0 || p.height <= 0) return true;
    if (p.text.replaceAll(RegExp(r'\s'), '').length < _textlessChars) return true;
    final List<_Line> lines = _lines(1, p);
    if (lines.isEmpty) return true;
    final double w = p.width, h = p.height;
    double top = -double.infinity, bottom = double.infinity;
    for (final _Line l in lines) {
      top = math.max(top, l.top);
      bottom = math.min(bottom, l.bottom);
    }
    if (top / h < body.firstTop - _skipBand || bottom / h > body.lastBottom + _skipBand) return true;
    final double narrow = body.width * w * 0.6;
    // A figure beside the text leaves short lines that all stop at its edge:
    // their inner edges line up. Dialogue's one-line paragraphs end anywhere.
    int run = 0, side = 0;
    double lo = 0, hi = 0;
    for (int i = 0; i < lines.length; i++) {
      final _Line l = lines[i];
      if (i > 0 && lines[i - 1].bottom - l.top >= h * _skipBand) return true;
      if (_gapWider(p, l, w * _skipBand)) return true;
      final int s = (l.left + l.right) / 2 < w / 2 ? -1 : 1;
      if (l.right - l.left < narrow) {
        final double edge = s < 0 ? l.right : l.left;
        if (run > 0 && s == side) {
          run++;
          lo = math.min(lo, edge);
          hi = math.max(hi, edge);
        } else {
          run = 1;
          lo = hi = edge;
        }
        side = s;
        if (hi - lo > w * _edgeSpread) {
          run = 1;
          lo = hi = edge;
        }
        if (run >= 3) return true;
      } else {
        run = 0;
      }
    }
    return false;
  }

  /// 4% of the page: the gaps [needsPixels] looks for.
  static const double _skipBand = 0.04;

  /// How far apart (page width) the inner edges of a run of short lines may be to read as one figure's edge.
  static const double _edgeSpread = 0.08;

  static bool _gapWider(PdfPageInput p, _Line l, double limit) {
    double? lastRight;
    for (int i = l.start; i < l.end && i * 4 + 3 < p.rects.length; i++) {
      if (p.text[i].trim().isEmpty) continue;
      if (lastRight != null && p.rects[i * 4] - lastRight > limit) return true;
      lastRight = p.rects[i * 4 + 2];
    }
    return false;
  }

  static ReadingDocument analyse(
    List<PdfPageInput> input, {
    required String title,
    String? author,
    Map<String, Uint8List> images = const <String, Uint8List>{},
    List<PdfOutlineInput> outline = const <PdfOutlineInput>[],
  }) {
    final List<PdfPageInput> pages = repair(input);
    final List<List<_Line>> perPage = <List<_Line>>[for (int i = 0; i < pages.length; i++) _lines(i + 1, pages[i])];
    final int textChars = perPage.fold<int>(
      0,
      (int n, List<_Line> l) => n + l.fold<int>(0, (int m, _Line x) => m + x.text.length),
    );
    if (textChars < 20 * math.max(1, pages.length ~/ 2)) {
      return ReadingDocument(
        title: title,
        author: author,
        scanned: true,
        sections: <Section>[
          Section(
            title: '',
            blocks: <Block>[
              Block(kind: BlockKind.paragraph, runs: const <Inline>[Inline('')]),
            ],
          ),
        ],
      );
    }
    _stripRunningLines(perPage, pages);
    bool simplified = false;
    // Tables: their text leaves the flow; a table block takes the place of
    // the first line below its top.
    for (int i = 0; i < perPage.length; i++) {
      for (final PdfTable t in pages[i].tables) {
        final Rect4 box = t.box;
        final List<_Line> inside = perPage[i]
            .where((_Line l) => l.region == null && l.table == null && box.holdsMost(l.left, l.top, l.right, l.bottom))
            .toList();
        perPage[i].removeWhere(inside.contains);
        final int at = perPage[i].indexWhere((_Line l) => l.region == null && l.table == null && l.top < box.t);
        perPage[i].insert(
          at < 0 ? perPage[i].length : at,
          _Line(i + 1, 0, 0, '', box.l, box.t, box.r, box.b, 0)..table = t,
        );
      }
    }
    // Figures: their text leaves the flow; the picture takes the
    // place of the first line below its top.
    for (int i = 0; i < perPage.length; i++) {
      final List<double> r = pages[i].regions;
      for (int k = 0; k + 3 < r.length; k += 4) {
        final String key = regionKey(i + 1, k ~/ 4);
        if (!images.containsKey(key)) continue;
        final Rect4 box = Rect4(r[k], r[k + 1], r[k + 2], r[k + 3]);
        final List<_Line> inside = perPage[i]
            .where((_Line l) => l.region == null && box.holdsMost(l.left, l.top, l.right, l.bottom))
            .toList();
        perPage[i].removeWhere(inside.contains);
        final int at = perPage[i].indexWhere((_Line l) => l.region == null && l.top < box.t);
        // Anchored at the first character in it (a label), else the line
        // after it, so positions on a picture map back to its place.
        inside.sort((_Line a, _Line b) => b.top.compareTo(a.top));
        final int anchor =
            inside.firstOrNull?.start ?? (at >= 0 ? perPage[i][at].start : (perPage[i].lastOrNull?.end ?? 0));
        perPage[i].insert(
          at < 0 ? perPage[i].length : at,
          _Line(i + 1, anchor, anchor, '', box.l, box.t, box.r, box.b, 0)..region = key,
        );
        simplified = true;
      }
    }
    for (int i = 0; i < perPage.length; i++) {
      if (_orderColumns(perPage[i], pages[i])) simplified = true;
      if (_looksTabular(perPage[i])) simplified = true;
    }
    final List<_Line> all = <_Line>[for (final List<_Line> l in perPage) ...l];
    if (all.isEmpty) {
      return ReadingDocument(
        title: title,
        author: author,
        scanned: true,
        sections: <Section>[
          Section(
            title: '',
            blocks: <Block>[
              Block(kind: BlockKind.paragraph, runs: const <Inline>[Inline('')]),
            ],
          ),
        ],
      );
    }
    final List<_Line> textLines = all.where((_Line l) => l.region == null && l.table == null).toList();
    final double body = _median(textLines.map((_Line l) => l.size).toList());
    final List<double> gaps = <double>[];
    for (int i = 1; i < textLines.length; i++) {
      final _Line a = textLines[i - 1], b = textLines[i];
      if (a.page == b.page && a.column == b.column && (a.size - body).abs() < body * 0.2) gaps.add(a.bottom - b.top);
    }
    final double gap = gaps.isEmpty
        ? body * 0.4
        : _median(gaps.where((double g) => g > -body).toList()..add(body * 0.3));

    final Map<String, int> vocab = wordCounts(textLines.map((_Line l) => l.text));
    // Pages that stand alone (an epigraph, a dedication) or hold the printed contents start a reader page of
    // their own, and so does what follows them.
    final Map<String, int> outlineKeys = <String, int>{};
    for (final PdfOutlineInput o in outline) {
      outlineKeys.putIfAbsent(_key(o.title), () => o.page);
    }
    outlineKeys.remove('');
    final List<Map<int, int>?> hitCache = List<Map<int, int>?>.filled(pages.length, null);
    Map<int, int> hitsOf(int pg) => hitCache[pg] ??= _linkHits(pages[pg]);
    final List<bool> isContents = <bool>[
      for (int i = 0; i < pages.length; i++) _contentsPage(pages[i], perPage[i], outlineKeys, () => hitsOf(i)),
    ];
    final List<double> tops = <double>[], bottoms = <double>[];
    for (int i = 0; i < pages.length; i++) {
      if (perPage[i].isEmpty) continue;
      tops.add(perPage[i].map((_Line l) => l.top).reduce(math.max) / pages[i].height);
      bottoms.add(perPage[i].map((_Line l) => l.bottom).reduce(math.min) / pages[i].height);
    }
    final double bodyTop = _median(tops), bodyBottom = _median(bottoms);
    final Set<int> breakPages = <int>{};
    bool stopped(int i) =>
        perPage[i].isEmpty ||
        perPage[i].map((_Line l) => l.bottom).reduce(math.min) / pages[i].height - bodyBottom >
            (bodyTop - bodyBottom) * 0.3;
    // A few lines, as a title, epigraph or dedication has; a page of prose that stops half way (a figure
    // did not fit) is not one.
    bool littleText(int i) => perPage[i].fold<int>(0, (int n, _Line l) => n + l.text.length) < 450;
    bool alone(int i) => _sparse(pages[i], perPage[i]) && _floats(pages[i], perPage[i]);
    for (int i = 1; i < pages.length; i++) {
      // A short page after one that stopped early (a dedication after a copyright page).
      final bool shortPage = littleText(i) && _sparse(pages[i], perPage[i]);
      if (isContents[i] != isContents[i - 1] ||
          perPage[i - 1].isEmpty ||
          alone(i) ||
          alone(i - 1) ||
          (stopped(i - 1) && shortPage)) {
        breakPages.add(i + 1);
      }
    }
    // A page set entirely centred (copyright, a list of titles): centring says nothing about headings there.
    final List<bool> centredPage = <bool>[for (final List<_Line> l in perPage) _centredPage(l)];
    final RegExp sentenceEnd = RegExp(r'[.!?:"”’)]$');
    bool pageBreak = false, blockBreak = false, blockContents = false, prevEntry = false;
    int lastPage = 0;
    final List<Block> blocks = <Block>[];
    final StringBuffer text = StringBuffer();
    final List<int> map = <int>[];
    BlockKind kind = BlockKind.paragraph;
    int level = 0;
    int firstPage = 1;
    _Line? prev;
    bool prevDropCap = false;

    // Link hrefs by (page, character), built once per page that has links.
    final List<Map<int, String>?> linkAt = List<Map<int, String>?>.filled(pages.length, null);
    String? hrefAt(int ref) {
      if (ref < 0) return null;
      final int pg = ref ~/ SourceRef.kPage - 1;
      if (pg < 0 || pg >= pages.length || pages[pg].links.isEmpty) return null;
      return (linkAt[pg] ??= _linkChars(pages[pg]))[ref % SourceRef.kPage];
    }

    List<Inline> runsOf(String t, List<int> m) {
      final List<String?> h = <String?>[for (final int r in m) hrefAt(r)];
      if (h.every((String? x) => x == null)) return <Inline>[Inline(t)];
      for (int i = 1; i + 1 < h.length; i++) {
        // A space the analyser added inside a link belongs to it.
        if (m[i] < 0 && h[i - 1] != null && h[i - 1] == h[i + 1]) h[i] = h[i - 1];
      }
      final List<Inline> runs = <Inline>[];
      int from = 0;
      for (int i = 1; i <= t.length; i++) {
        if (i == t.length || h[i] != h[from]) {
          runs.add(Inline(t.substring(from, i), href: h[from]));
          from = i;
        }
      }
      return runs;
    }

    void flush() {
      final String t = text.toString().trim();
      if (t.isNotEmpty) {
        final int lead = text.toString().indexOf(t);
        final List<int> m = map.sublist(lead, lead + t.length);
        List<Inline> runs = runsOf(t, m);
        if (blockContents && runs.every((Inline r) => r.href == null)) {
          // A contents entry the file does not link: the outline knows the page of an entry with the same title.
          final int cut = t.lastIndexOf(_pageGap);
          final int? to = outlineKeys[_key(cut > 0 ? t.substring(0, cut) : t)];
          if (to != null) runs = <Inline>[Inline(t, href: pageHref(to))];
        }
        blocks.add(
          Block(
            kind: kind,
            level: level,
            runs: runs,
            source: SourceRef(page: firstPage, charMap: m),
            breakBefore: blockBreak,
            contents: blockContents,
          ),
        );
      }
      text.clear();
      map.clear();
      kind = BlockKind.paragraph;
      level = 0;
      blockBreak = false;
      blockContents = false;
    }

    final Map<(int, int), (double, double)> columns = <(int, int), (double, double)>{};
    (double, double) columnOf(_Line l) => columns.putIfAbsent((
      l.page,
      l.column,
    ), () => (_columnLeft(perPage[l.page - 1], l.column), _columnRight(perPage[l.page - 1], l.column)));
    for (final _Line line in all) {
      if (line.page != lastPage) {
        pageBreak = breakPages.contains(line.page) && (blocks.isNotEmpty || text.isNotEmpty);
        lastPage = line.page;
      }
      if (line.table != null) {
        flush();
        final Block? t = _tableBlock(pages[line.page - 1], line.page, line.table!);
        final Block? last = blocks.lastOrNull;
        if (t != null && last != null && !pageBreak && _continues(last, t)) {
          blocks[blocks.length - 1] = _joinTables(last, t);
        } else if (t != null) {
          blocks.add(t..breakBefore = pageBreak);
        }
        pageBreak = false;
        prev = null;
        prevEntry = false;
        continue;
      }
      if (line.region != null) {
        flush();
        blocks.add(
          Block(
            kind: BlockKind.image,
            image: line.region,
            source: SourceRef(page: line.page, start: line.start, end: line.start),
            breakBefore: pageBreak,
          ),
        );
        pageBreak = false;
        prev = null;
        prevEntry = false;
        continue;
      }
      final (double colLeft, double colRight) = columnOf(line);
      final double colWidth = math.max(1, colRight - colLeft);
      final bool large = line.size > body * 1.25;
      // A drop cap: one big letter, then the paragraph it opens.
      final bool dropCap =
          large && line.text.length <= 2 && RegExp(r'^[\p{L}"“‘]+$', unicode: true).hasMatch(line.text);
      final double centre = (line.left + line.right) / 2;
      final bool centred =
          (centre - (colLeft + colRight) / 2).abs() < colWidth * 0.06 && (line.right - line.left) < colWidth * 0.75;
      // A line of a printed contents list is an entry of its own, never a heading or a bullet.
      final bool entry = isContents[line.page - 1] && !_contentsTitle.hasMatch(line.text.trim());
      final bool flowCentred =
          centredPage[line.page - 1] && (centre - (colLeft + colRight) / 2).abs() < colWidth * 0.06;
      final bool bulleted = !entry && _bulleted(pages[line.page - 1].text, line);
      final bool headingLike =
          !entry &&
          !bulleted &&
          !dropCap &&
          (large ||
              // A bold sub-heading is set in the body size but its boxes are a little taller: a short line
              // that does not end a sentence, and is taller than the text around it, is one.
              (line.size > body * 1.1 &&
                  line.text.length < 70 &&
                  line.right - line.left < colWidth * 0.6 &&
                  !RegExp(r'[.,;]$').hasMatch(line.text) &&
                  RegExp(r'^[\p{Lu}\p{N}]', unicode: true).hasMatch(line.text)) ||
              (centred &&
                  !flowCentred &&
                  line.text.length < 70 &&
                  !RegExp(r'[,;]$').hasMatch(line.text) &&
                  line.text.split(' ').length < 10));
      // A list item's wrapped lines hang under its text.
      final bool hanging = kind == BlockKind.listItem && !bulleted && line.left > colLeft + body * 0.7;
      final BlockKind lineKind = headingLike
          ? BlockKind.heading
          : (bulleted || hanging ? BlockKind.listItem : BlockKind.paragraph);

      bool breakBefore = prev == null;
      if (prev != null && prevDropCap && prev.page == line.page) {
        breakBefore = false;
      } else if (prev != null) {
        final bool samePlace = prev.page == line.page && prev.column == line.column;
        final double vgap = samePlace ? prev.bottom - line.top : 0;
        final bool bigGap = samePlace && vgap > gap * 1.8 + body * 0.35;
        // A list item's wrapped lines hang under its text, not a new paragraph.
        final bool prevShort = prev.right < colRight - body * 2.5 && RegExp(r'[.!?:"”’)]$').hasMatch(prev.text);
        // A block that is indented as a whole (numbered steps, a quote) keeps its wrapped lines together:
        // a paragraph starts at an indent only when the line before sits further left.
        final bool indented =
            line.left > colLeft + body * 0.7 &&
            !centred &&
            !(kind == BlockKind.listItem && !bulleted) &&
            !(samePlace && (line.left - prev.left).abs() < body * 0.7 && !prevShort);
        final bool kindChange = lineKind != kind || (headingLike && (prev.size - line.size).abs() > body * 0.15);
        breakBefore =
            bigGap || indented || (prevShort && !hanging) || kindChange || bulleted || (headingLike && !samePlace);
        // A paragraph runs on across a page or column break unless the next
        // line is indented or the previous one ended a sentence.
        if (!samePlace &&
            !indented &&
            !headingLike &&
            kind == BlockKind.paragraph &&
            !RegExp(r'[.!?:"”’]$').hasMatch(prev.text)) {
          breakBefore = false;
        }
        // Centred lines are separate (one title each) unless the one before runs the full measure.
        if (flowCentred && samePlace && !entry && !prevEntry) {
          breakBefore = bigGap || kindChange || prev.right - prev.left < colWidth * 0.8;
        }
        if (entry || prevEntry) {
          // One block per entry; a title that wraps onto a second line (the same link) stays whole.
          final bool both = entry && prevEntry && line.page == prev.page;
          final bool linked = both && pages[line.page - 1].links.isNotEmpty;
          final bool wraps = linked
              ? hitsOf(line.page - 1)[prev.end - 1] != null &&
                    hitsOf(line.page - 1)[prev.end - 1] == hitsOf(line.page - 1)[line.start]
              : both && RegExp(r'^\p{Ll}', unicode: true).hasMatch(line.text);
          breakBefore = !wraps;
        }
        // A page that starts a reader page of its own, unless a sentence runs straight across it.
        if (pageBreak && !breakBefore) {
          final bool midSentence =
              !headingLike &&
              kind == BlockKind.paragraph &&
              !sentenceEnd.hasMatch(prev.text) &&
              prev.right - prev.left > (columnOf(prev).$2 - columnOf(prev).$1) * 0.6;
          if (!midSentence) breakBefore = true;
        }
      }
      if (breakBefore) {
        flush();
        blockBreak = pageBreak;
        blockContents = entry;
        kind = lineKind;
        level = headingLike ? (line.size > body * 1.25 ? 1 : 3) : (bulleted ? 1 : 0);
        firstPage = line.page;
      } else if (text.isNotEmpty && prevDropCap) {
        // The paragraph goes on straight after the capital.
      } else if (text.isNotEmpty) {
        final String sofar = text.toString();
        if (joinsAcrossBreak(sofar, line.text)) {
          // Rejoin a word broken across the line; a real hyphen stays (see keepsHyphen).
          if (_softHyphens.contains(sofar[sofar.length - 1]) || !keepsHyphen(sofar, line.text, vocab)) {
            final String trimmed = sofar.substring(0, sofar.length - 1);
            text
              ..clear()
              ..write(trimmed);
            map.removeLast();
          }
        } else {
          text.write(' ');
          map.add(-1);
        }
      }
      final String src = pages[line.page - 1].text;
      // A contents entry: dot leaders go and the page number is kept apart from the title.
      final (int, int)? numbered = entry ? _pageNumber(pages[line.page - 1], line) : null;
      int from = line.start;
      if (bulleted && breakBefore) {
        // The engine draws the bullet; the text starts after it.
        from++;
        while (from < line.end && src[from].trim().isEmpty) {
          from++;
        }
      }
      for (int i = from; i < line.end; i++) {
        final String ch = src[i];
        if (ch == '\r' || ch == '\n') continue;
        if (numbered != null && i >= numbered.$1 && i < numbered.$2) {
          if (i == numbered.$1) {
            text.write(_pageGap);
            map.addAll(const <int>[-1, -1]);
          }
          continue;
        }
        final String shown = _glyph(ch);
        text.write(shown);
        for (int k = 0; k < shown.length; k++) {
          map.add(line.page * SourceRef.kPage + i);
        }
      }
      prev = line;
      prevDropCap = dropCap;
      prevEntry = entry;
      pageBreak = false;
    }
    flush();

    // Consecutive large headings ("CHAPTER III." "STRUGGLE FOR EXISTENCE.")
    // are one heading.
    final List<Block> merged = <Block>[];
    for (final Block b in blocks) {
      if (merged.isNotEmpty &&
          b.kind == BlockKind.heading &&
          merged.last.kind == BlockKind.heading &&
          merged.last.level == b.level &&
          b.level == 1) {
        final Block a = merged.removeLast();
        final List<int> m = <int>[...?a.source?.charMap, -1, ...?b.source?.charMap];
        merged.add(
          Block(
            kind: BlockKind.heading,
            level: 1,
            runs: <Inline>[Inline('${a.text} ${b.text}')],
            source: SourceRef(page: a.source!.page, charMap: m),
            breakBefore: a.breakBefore,
          ),
        );
      } else {
        merged.add(b);
      }
    }

    final (List<Section> sections, List<TocEntry> toc) = outline.isEmpty
        ? _byHeadings(merged)
        : _byOutline(merged, outline);
    final Map<String, (int, int)> anchors = _pageAnchors(sections);
    return ReadingDocument(
      title: title,
      author: author,
      sections: sections,
      toc: toc,
      anchors: anchors,
      resources: images,
      simplified: simplified,
      unitLabel: 'Chapter',
    );
  }

  /// Between a contents entry's title and its page number.
  static const String _pageGap = '\u2003\u2003';

  static final RegExp _contentsTitle = RegExp(r'^(table of )?contents?$', caseSensitive: false);

  /// Letters and digits only, lower case: titles compared across spacing and punctuation.
  static String _key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// A contents line's page number: (end of the title, start of the number) in the page text, with the
  /// dot leaders and gap between them. A number counts after leaders, or after a gap wider than a word.
  static (int, int)? _pageNumber(PdfPageInput p, _Line l) {
    final RegExpMatch? lead = RegExp(
      r'(?:\s*(?:\.\s?){2,}|\s*[…·_]{2,}|\s*-{3,})\s*(\d{1,4}|[ivxlcdm]{1,6})$',
      caseSensitive: false,
    ).firstMatch(l.text);
    if (lead != null && lead.start > 0 && _letter.hasMatch(l.text.substring(0, lead.start))) {
      return (l.start + lead.start, l.start + lead.end - lead.group(1)!.length);
    }
    final RegExpMatch? m = RegExp(r'^(.*\S)\s+(\d{1,4})$', dotAll: true).firstMatch(l.text);
    if (m == null || !_letter.hasMatch(m.group(1)!)) return null;
    final int last = l.start + m.group(1)!.length - 1, first = l.start + m.end - m.group(2)!.length;
    if (first * 4 + 3 >= p.rects.length) return null;
    final double gap = p.rects[first * 4] - p.rects[last * 4 + 2];
    return gap >= l.size * 1.5 ? (last + 1, first) : null;
  }

  /// Whether a page holds a printed list of contents: headed "Contents" with entries under it, or four
  /// or more short lines of which most end in a page number, link to a page of the file, or are titles
  /// in its outline.
  static bool _contentsPage(
    PdfPageInput p,
    List<_Line> lines,
    Map<String, int> outline,
    Map<int, int> Function() hits,
  ) {
    final List<_Line> text = lines.where((_Line l) => l.region == null && l.table == null).toList();
    if (text.length < 4) return false;
    if (_contentsTitle.hasMatch(text.first.text.trim())) return true;
    if (_median(<double>[for (final _Line l in text) l.text.length.toDouble()]) > 90) return false;
    int numbered = 0, linked = 0, named = 0;
    for (final _Line l in text) {
      final (int, int)? n = _pageNumber(p, l);
      if (n != null) numbered++;
      if (outline.containsKey(_key(n == null ? l.text : p.text.substring(l.start, n.$1)))) named++;
      if (p.links.isNotEmpty) {
        final Map<int, int> h = hits();
        int ink = 0, inLink = 0;
        for (int i = l.start; i < l.end; i++) {
          if (p.text[i].trim().isEmpty) continue;
          ink++;
          final int? k = h[i];
          if (k != null && p.links[k].page != null) inLink++;
        }
        if (ink > 0 && inLink >= ink * 0.6) linked++;
      }
    }
    final double most = text.length * 0.6;
    return numbered >= most || linked >= most || named >= most;
  }

  /// Four or more short lines, nearly all centred on the page's text: a page of centred prose or titles.
  static bool _centredPage(List<_Line> lines) {
    final List<_Line> text = lines.where((_Line l) => l.region == null && l.table == null).toList();
    if (text.length < 4) return false;
    final double left = text.map((_Line l) => l.left).reduce(math.min);
    final double right = text.map((_Line l) => l.right).reduce(math.max);
    final double width = right - left, mid = (left + right) / 2;
    final List<_Line> short = text.where((_Line l) => l.right - l.left < width * 0.75).toList();
    return short.length >= 4 &&
        short.where((_Line l) => ((l.left + l.right) / 2 - mid).abs() < width * 0.06).length >= short.length * 0.8;
  }

  /// Text covers a small part of the page's height: a title page, epigraph, dedication, a chapter's last lines.
  static bool _sparse(PdfPageInput p, List<_Line> lines) {
    if (lines.isEmpty) return false;
    final double top = lines.map((_Line l) => l.top).reduce(math.max);
    final double bottom = lines.map((_Line l) => l.bottom).reduce(math.min);
    return top - bottom < p.height * 0.4;
  }

  /// The text starts well down the page (centred, or lower), as a standalone page's does; a chapter's
  /// last lines start at the top.
  static bool _floats(PdfPageInput p, List<_Line> lines) =>
      lines.isNotEmpty && lines.map((_Line l) => l.top).reduce(math.max) < p.height * 0.75;

  /// Page character index -> index into [PdfPageInput.links], for the characters under a link.
  static Map<int, int> _linkHits(PdfPageInput p) {
    final Map<int, int> out = <int, int>{};
    for (int n = 0; n < p.links.length; n++) {
      final PdfLinkInput l = p.links[n];
      if (l.href == null) continue;
      for (int i = 0; i < p.text.length && i * 4 + 3 < p.rects.length; i++) {
        final double cx = (p.rects[i * 4] + p.rects[i * 4 + 2]) / 2, cy = (p.rects[i * 4 + 1] + p.rects[i * 4 + 3]) / 2;
        for (int k = 0; k + 3 < l.rects.length; k += 4) {
          if (cx >= l.rects[k] && cx <= l.rects[k + 2] && cy <= l.rects[k + 1] && cy >= l.rects[k + 3]) {
            out[i] = n;
            break;
          }
        }
      }
    }
    return out;
  }

  /// Page character index -> href, for the characters under a link.
  static Map<int, String> _linkChars(PdfPageInput p) => <int, String>{
    for (final MapEntry<int, int> e in _linkHits(p).entries) e.key: p.links[e.value].href!,
  };

  /// `#pdfpageN` -> the first block that starts on page N or later.
  static Map<String, (int, int)> _pageAnchors(List<Section> sections) {
    final Set<int> wanted = <int>{};
    for (final Section s in sections) {
      for (final Block b in s.blocks) {
        for (final Inline r in b.runs) {
          final String? h = r.href;
          if (h != null && h.startsWith('#pdfpage=')) wanted.add(int.tryParse(h.substring(9)) ?? 0);
        }
      }
    }
    final Map<String, (int, int)> out = <String, (int, int)>{};
    for (final int n in wanted) {
      (int, int)? at;
      for (int s = 0; s < sections.length && at == null; s++) {
        for (int b = 0; b < sections[s].blocks.length; b++) {
          if ((sections[s].blocks[b].source?.page ?? 0) >= n) {
            at = (s, b);
            break;
          }
        }
      }
      if (at == null && sections.isNotEmpty) at = (sections.length - 1, math.max(0, sections.last.blocks.length - 1));
      if (at != null) out[pageHref(n)] = at;
    }
    return out;
  }

  /// A big heading opens a section only after this much text; shorter runs
  /// (ornaments, drop caps, stray display lines) stay inside the chapter.
  static const int _minSection = 600;

  static (List<Section>, List<TocEntry>) _byHeadings(List<Block> merged) {
    final List<Section> sections = <Section>[];
    final List<TocEntry> toc = <TocEntry>[];
    List<Block> current = <Block>[];
    String sectionTitle = '';
    int chars = 0;
    for (final Block b in merged) {
      final bool real =
          b.kind == BlockKind.heading &&
          b.level == 1 &&
          RegExp(r'\p{L}{3}', unicode: true).hasMatch(b.text) &&
          b.text.length <= 120;
      final bool opens = real && (sections.isEmpty && current.isEmpty || chars >= _minSection);
      if (opens && current.isNotEmpty) {
        sections.add(Section(title: sectionTitle, blocks: current));
        current = <Block>[];
        chars = 0;
      }
      if (b.kind == BlockKind.heading) {
        toc.add(
          TocEntry(title: _titleCase(b.text), section: sections.length, block: current.length, level: opens ? 0 : 1),
        );
        if (opens) sectionTitle = _titleCase(b.text);
      } else {
        chars += b.text.length;
      }
      current.add(b);
    }
    if (current.isNotEmpty) sections.add(Section(title: sectionTitle, blocks: current));
    return (sections, toc);
  }

  /// The PDF's own outline decides: a section starts at each top-level entry's
  /// block (the first one on its page), and every entry is a contents line.
  static (List<Section>, List<TocEntry>) _byOutline(List<Block> merged, List<PdfOutlineInput> outline) {
    int blockFor(int page) {
      final int i = merged.indexWhere((Block b) => (b.source?.page ?? 0) >= page);
      return i < 0 ? merged.length - 1 : i;
    }

    final int top = outline.map((PdfOutlineInput o) => o.level).reduce(math.min);
    final List<(PdfOutlineInput, int)> at = <(PdfOutlineInput, int)>[
      for (final PdfOutlineInput o in outline) (o, blockFor(o.page)),
    ];
    final List<int> cuts = <int>{
      for (final (PdfOutlineInput o, int i) in at)
        if (o.level == top && i > 0) i,
    }.toList()..sort();
    final List<Section> sections = <Section>[];
    final List<int> starts = <int>[0, ...cuts];
    for (int k = 0; k < starts.length; k++) {
      final int end = k + 1 < starts.length ? starts[k + 1] : merged.length;
      final String title =
          at
              .where(((PdfOutlineInput, int) e) => e.$2 == starts[k] && e.$1.level == top)
              .map(((PdfOutlineInput, int) e) => e.$1.title)
              .firstOrNull ??
          '';
      sections.add(Section(title: title, blocks: merged.sublist(starts[k], end)));
    }
    int sectionOf(int block) {
      int s = 0;
      for (int k = 0; k < starts.length; k++) {
        if (starts[k] <= block) s = k;
      }
      return s;
    }

    final List<TocEntry> toc = <TocEntry>[
      for (final (PdfOutlineInput o, int i) in at)
        TocEntry(title: o.title, section: sectionOf(i), block: i - starts[sectionOf(i)], level: o.level - top),
    ];
    return (sections, toc);
  }

  static List<_Line> _lines(int page, PdfPageInput p) {
    final List<_Line> out = <_Line>[];
    int start = 0;
    void emit(int end) {
      double l = double.infinity, t = -double.infinity, r = -double.infinity, b = double.infinity;
      final List<double> heights = <double>[];
      for (int i = start; i < end; i++) {
        if (i * 4 + 3 >= p.rects.length) break;
        final double cl = p.rects[i * 4], ct = p.rects[i * 4 + 1], cr = p.rects[i * 4 + 2], cb = p.rects[i * 4 + 3];
        if (cr - cl <= 0 || ct - cb <= 0 || p.text[i].trim().isEmpty) continue;
        l = math.min(l, cl);
        r = math.max(r, cr);
        t = math.max(t, ct);
        b = math.min(b, cb);
        if (_letter.hasMatch(p.text[i])) heights.add(ct - cb);
      }
      int s = start, e = end;
      while (s < e && p.text[s].trim().isEmpty) {
        s++;
      }
      while (e > s && p.text[e - 1].trim().isEmpty) {
        e--;
      }
      // A line's size is the height of its tall letters: PDFium's boxes can be
      // tight to each glyph ("x" 7 high, "d" 10.6, "j" more), so a median made a
      // line full of ascenders look half again as big as its neighbours (a
      // heading), and a maximum let one "j" do the same. The upper quartile is
      // ascender height on any line with a few tall letters.
      if (e > s && l.isFinite) {
        out.add(_Line(page, s, e, p.text.substring(s, e), l, t, r, b, heights.isEmpty ? t - b : _upper(heights)));
      }
    }

    for (int i = 0; i < p.text.length; i++) {
      if (p.text[i] == '\n') {
        emit(i);
        start = i + 1;
      }
    }
    emit(p.text.length);
    return out;
  }

  /// Lines repeated in the top or bottom tenth on many pages (running heads,
  /// feet) and bare page numbers there are dropped.
  static void _stripRunningLines(List<List<_Line>> perPage, List<PdfPageInput> pages) {
    String key(_Line l) => l.text.toLowerCase().replaceAll(RegExp(r'\d+'), '#').replaceAll(RegExp(r'\s+'), ' ').trim();
    bool inBand(_Line l) {
      final double h = pages[l.page - 1].height;
      return l.bottom > h * 0.9 || l.top < h * 0.1;
    }

    final Map<String, int> counts = <String, int>{};
    for (final List<_Line> lines in perPage) {
      for (final String k in lines.where(inBand).map(key).toSet()) {
        counts[k] = (counts[k] ?? 0) + 1;
      }
    }
    final int threshold = math.max(2, (perPage.length * 0.4).ceil());
    for (final List<_Line> lines in perPage) {
      lines.removeWhere(
        (_Line l) =>
            inBand(l) &&
            ((counts[key(l)] ?? 0) >= threshold ||
                RegExp(r'^[\divxlc]+$', caseSensitive: false).hasMatch(l.text.trim())),
      );
    }
  }

  /// Two columns: order the left column top to bottom, then the right.
  static bool _orderColumns(List<_Line> lines, PdfPageInput p) {
    if (lines.length < 8) return false;
    final double mid = p.width / 2;
    final List<_Line> right = lines
        .where((_Line l) => l.left > mid - p.width * 0.02 && l.right - l.left < p.width * 0.55)
        .toList();
    final List<_Line> left = lines.where((_Line l) => l.right < mid + p.width * 0.02).toList();
    if (right.length < lines.length * 0.25 || left.length < lines.length * 0.25) return false;
    for (final _Line l in right) {
      l.column = 1;
    }
    lines.sort((_Line a, _Line b) => a.column != b.column ? a.column - b.column : b.top.compareTo(a.top));
    return true;
  }

  /// Several lines with wide internal gaps: a table the reflow linearised.
  static bool _looksTabular(List<_Line> lines) =>
      lines.where((_Line l) => RegExp(r'\S {3,}\S').hasMatch(l.text) || '\t'.allMatches(l.text).length >= 2).length >=
      3;

  static double _columnLeft(List<_Line> lines, int column) {
    final List<double> lefts =
        lines
            .where((_Line l) => l.column == column && l.region == null && l.table == null)
            .map((_Line l) => l.left)
            .toList()
          ..sort();
    return lefts.isEmpty ? 0 : lefts[lefts.length ~/ 10];
  }

  static double _columnRight(List<_Line> lines, int column) {
    final List<double> rights =
        lines
            .where((_Line l) => l.column == column && l.region == null && l.table == null)
            .map((_Line l) => l.right)
            .toList()
          ..sort();
    return rights.isEmpty ? 0 : rights[rights.length * 9 ~/ 10];
  }

  static final RegExp _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);

  static double _upper(List<double> v) => (List<double>.of(v)..sort())[v.length * 3 ~/ 4];

  static double _median(List<double> v) {
    if (v.isEmpty) return 0;
    final List<double> s = List<double>.of(v)..sort();
    return s[s.length ~/ 2];
  }

  /// "CHAPTER III. STRUGGLE FOR EXISTENCE." reads "Chapter III. Struggle for existence." in a table of contents.
  static String _titleCase(String s) {
    if (s.toUpperCase() != s) return s;
    final String lower = s.toLowerCase();
    return lower
        .replaceAllMapped(RegExp(r'(^|[.:]\s+)([a-z])'), (Match m) => '${m[1]}${m[2]!.toUpperCase()}')
        .replaceAllMapped(RegExp(r'\b(i{1,3}|iv|v|vi{0,3}|ix|x{1,3}|xi{0,3})\b'), (Match m) => m[0]!.toUpperCase());
  }
}

/// What the whole book's text says about its body, as fractions of the page:
/// the median top of a page's first line, the median bottom of its last line
/// and the median line width. [PdfReflow.needsPixels] compares a page to it.
class PdfBody {
  const PdfBody({required this.firstTop, required this.lastBottom, required this.width});

  /// Top of the first line over page height (1 is the page's top edge).
  final double firstTop;

  /// Bottom of the last line over page height.
  final double lastBottom;

  /// Line width over page width.
  final double width;

  factory PdfBody.of(List<PdfPageInput> pages) {
    final List<double> tops = <double>[], bottoms = <double>[], widths = <double>[];
    for (final PdfPageInput p in pages) {
      if (p.width <= 0 || p.height <= 0) continue;
      final List<_Line> lines = PdfReflow._lines(1, p);
      if (lines.isEmpty) continue;
      tops.add(lines.map((_Line l) => l.top).reduce(math.max) / p.height);
      bottoms.add(lines.map((_Line l) => l.bottom).reduce(math.min) / p.height);
      widths.addAll(<double>[for (final _Line l in lines) (l.right - l.left) / p.width]);
    }
    return PdfBody(
      firstTop: PdfReflow._median(tops),
      lastBottom: PdfReflow._median(bottoms),
      width: PdfReflow._median(widths),
    );
  }
}

/// A rectangle in PDF units (top above bottom).
class Rect4 {
  const Rect4(this.l, this.t, this.r, this.b);

  final double l, t, r, b;

  bool overlaps(Rect4 o) => l < o.r && o.l < r && b < o.t && o.b < t;

  bool contains(Rect4 o) => o.l >= l && o.r <= r && o.t <= t && o.b >= b;

  Rect4 inflate(double d) => Rect4(l - d, t + d, r + d, b - d);

  Rect4 union(Rect4 o) => Rect4(math.min(l, o.l), math.max(t, o.t), math.max(r, o.r), math.min(b, o.b));

  /// Most of the box (l, t, r, b) lies inside this one.
  bool holdsMost(double l2, double t2, double r2, double b2) {
    final double w = math.min(r, r2) - math.max(l, l2), h = math.min(t, t2) - math.max(b, b2);
    if (w <= 0 || h <= 0) return false;
    return w * h >= 0.6 * math.max(1e-6, (r2 - l2) * (t2 - b2));
  }
}
