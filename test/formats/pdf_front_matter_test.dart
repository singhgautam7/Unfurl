// Front matter in a reflowed PDF: standalone pages keep their own page, a printed contents list is one block per
// entry (numbers kept apart, links kept or taken from the outline), and none of it changes chapters.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:unfurl/formats/pdf/pdf_reflow.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/formats/reading_document_codec.dart';

/// A 200 x 300 page; lines are (text, left, top, glyph height), 6 units a glyph.
PdfPageInput page(List<(String, double, double, double)> lines, {List<PdfLinkInput> links = const <PdfLinkInput>[]}) {
  final StringBuffer text = StringBuffer();
  final List<double> rects = <double>[];
  for (final (String t, double x, double top, double h) in lines) {
    for (int i = 0; i < t.length; i++) {
      text.write(t[i]);
      rects.addAll(<double>[x + i * 6, top, x + i * 6 + 5, top - h]);
    }
    text.write('\n');
    rects.addAll(<double>[0, 0, 0, 0]);
  }
  return PdfPageInput(text: text.toString(), rects: rects, width: 200, height: 300, links: links);
}

List<(String, double, double, double)> body(String seed, {int count = 19}) => <(String, double, double, double)>[
  for (int i = 0; i < count; i++) ('$seed line $i of plain running prose, ok', 10, 280 - i * 12, 8),
  ('And that was that.', 10, 280 - count * 12, 8),
];

List<(String, double, double, double)> list(List<String> items, {double top = 250}) =>
    <(String, double, double, double)>[for (int i = 0; i < items.length; i++) (items[i], 20, top - i * 14, 8)];

List<Block> blocks(ReadingDocument d) => <Block>[for (final Section s in d.sections) ...s.blocks];

void main() {
  final List<PdfPageInput> book = <PdfPageInput>[
    page(body('a')),
    // An epigraph, a short block in the middle of the page.
    page(<(String, double, double, double)>[
      ('Between life and death there is a', 20, 160, 8),
      ('library, she said. Every book gives', 20, 148, 8),
      ('a chance to try another life.', 20, 136, 8),
    ]),
    // The contents: no page numbers, no links.
    page(<(String, double, double, double)>[
      ('Contents', 70, 280, 14),
      ...list(<String>['A Conversation About Rain', 'Nineteen Years Later', 'The Man at the Door', 'Doors']),
    ]),
    page(body('b')),
    page(body('c')),
  ];
  final List<PdfOutlineInput> outline = <PdfOutlineInput>[
    const PdfOutlineInput('A Conversation About Rain', 4, 0),
    const PdfOutlineInput('Nineteen Years Later', 5, 0),
  ];

  test('an epigraph page and a contents page each keep their own page', () {
    final ReadingDocument d = PdfReflow.analyse(book, title: 't', outline: outline);
    Block first(int pg) => blocks(d).firstWhere((Block b) => b.source!.page == pg);
    expect(first(2).breakBefore, isTrue, reason: 'the epigraph starts a page');
    expect(first(3).breakBefore, isTrue, reason: 'the contents start a page');
    expect(first(4).breakBefore, isTrue, reason: 'the page after the contents starts a page');
    // Nothing after the epigraph shares its block.
    expect(blocks(d).where((Block b) => b.source!.page == 2 && b.source!.lastPage == 3), isEmpty);
    // Body pages that run into each other do not get breaks.
    expect(blocks(d).where((Block b) => b.source!.page == 5 && b.breakBefore).length, lessThanOrEqualTo(1));
  });

  test('a contents list is one block per entry; the outline links entries the file does not', () {
    final ReadingDocument d = PdfReflow.analyse(book, title: 't', outline: outline);
    final List<Block> entries = blocks(d).where((Block b) => b.contents).toList();
    expect(entries.map((Block b) => b.text).toList(), <String>[
      'A Conversation About Rain',
      'Nineteen Years Later',
      'The Man at the Door',
      'Doors',
    ]);
    expect(entries[0].runs.single.href, '#pdfpage=4');
    expect(entries[1].runs.single.href, '#pdfpage=5');
    expect(entries[2].runs.single.href, isNull);
    expect(d.anchors['#pdfpage=4'], isNotNull);
  });

  test('numbered entries: dot leaders go, the number is kept apart, the file link stays', () {
    final PdfPageInput toc = page(<(String, double, double, double)>[
      ('Contents', 70, 280, 14),
      ('Introduction ........ 1', 20, 250, 8),
      ('Scale from zero . . . . 12', 20, 236, 8),
      ('Estimation          34', 20, 222, 8),
      ('Chapter 3 Framework', 20, 208, 8),
    ]);
    final PdfPageInput linked = PdfPageInput(
      text: toc.text,
      rects: toc.rects,
      width: toc.width,
      height: toc.height,
      links: const <PdfLinkInput>[
        PdfLinkInput(rects: <double>[20, 250, 20 + 22 * 6, 242], page: 3),
      ],
    );
    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[page(body('a')), linked, page(body('b'))], title: 't');
    final List<Block> e = blocks(d).where((Block b) => b.contents).toList();
    expect(e.length, 4);
    expect(e[0].text, 'Introduction  1');
    expect(e[1].text, 'Scale from zero  12');
    expect(e[2].text, 'Estimation  34');
    expect(e[3].text, 'Chapter 3 Framework', reason: 'a title with no page number is left alone');
    expect(e[0].runs.any((Inline r) => r.href == '#pdfpage=3'), isTrue);
    // Offsets still map to the page text.
    expect(e[1].source!.locate(0).$1, 2);
  });

  test('a sentence that runs across a sparse page is not cut', () {
    final ReadingDocument d = PdfReflow.analyse(<PdfPageInput>[
      page(<(String, double, double, double)>[
        for (int i = 0; i < 4; i++) ('this paragraph goes on and on and on so far ${i}x', 10, 280 - i * 12, 8),
        ('and on and on and on and on and on and on', 10, 232, 8),
      ]),
      page(<(String, double, double, double)>[('until it ends here.', 10, 280, 8)]),
      page(body('z')),
    ], title: 't');
    expect(blocks(d).where((Block b) => b.source!.page == 1 && b.source!.lastPage == 2), isNotEmpty);
  });

  test('breakBefore and contents survive the codec', () {
    final ReadingDocument d = PdfReflow.analyse(book, title: 't', outline: outline);
    final ReadingDocument back = ReadingDocumentCodec.decode(ReadingDocumentCodec.encode(d))!;
    expect(blocks(back).map((Block b) => b.breakBefore).toList(), blocks(d).map((Block b) => b.breakBefore).toList());
    expect(blocks(back).map((Block b) => b.contents).toList(), blocks(d).map((Block b) => b.contents).toList());
  });

  test('page breaks add no chapters: only the outline makes chapters', () {
    final ReadingDocument d = PdfReflow.analyse(book, title: 't', outline: outline);
    expect(d.chapters.map((Chapter c) => c.title).toList(), <String>[
      '',
      'A Conversation About Rain',
      'Nineteen Years Later',
    ]);
  });

  // The real books: chapters and contents as they were before front matter handling.
  final String? pdfium = Platform.environment['PDFIUM_PATH'];
  final String? sdi = Platform.environment['SDI_PDF'], midnight = Platform.environment['MIDNIGHT_PDF'];

  Future<ReadingDocument> real(String path) async {
    Pdfrx.pdfiumModulePath = pdfium;
    await pdfrxInitialize();
    final PdfDocument pdf = await PdfDocument.openFile(path);
    final List<PdfPageInput> ins = <PdfPageInput>[];
    final Map<String, Uint8List> imgs = <String, Uint8List>{};
    for (int i = 0; i < pdf.pages.length; i++) {
      final PdfPage p = pdf.pages[i];
      final PdfPageRawText? raw = await p.loadText();
      final List<double> rects = <double>[
        for (final PdfRect r in raw?.charRects ?? const <PdfRect>[]) ...<double>[r.left, r.top, r.right, r.bottom],
      ];
      final PdfPageInput t0 = PdfPageInput(text: raw?.fullText ?? '', rects: rects, width: p.width, height: p.height);
      final PdfImage? img = await p.render(
        fullWidth: 720,
        fullHeight: 720 * p.height / p.width,
        backgroundColor: 0xFFFFFFFF,
      );
      final List<double> found = PdfReflow.findRegions(t0, img?.pixels, img?.width ?? 0, img?.height ?? 0);
      final List<double> regs = <double>[];
      final List<PdfTable> tabs = <PdfTable>[];
      for (int k = 0; k + 3 < found.length; k += 4) {
        final List<double> box = found.sublist(k, k + 4);
        final PdfTable? tb = PdfReflow.tableGrid(t0, box, img?.pixels, img?.width ?? 0, img?.height ?? 0);
        if (tb == null) {
          regs.addAll(box);
          imgs[PdfReflow.regionKey(i + 1, regs.length ~/ 4 - 1)] = Uint8List(1);
        } else {
          tabs.add(tb);
        }
      }
      img?.dispose();
      final List<PdfLink> links = await p.loadLinks(compact: true, enableAutoLinkDetection: false);
      ins.add(
        PdfPageInput(
          text: t0.text,
          rects: rects,
          width: p.width,
          height: p.height,
          regions: regs,
          tables: tabs,
          links: <PdfLinkInput>[
            for (final PdfLink l in links)
              if (l.dest != null || l.url != null)
                PdfLinkInput(
                  rects: <double>[
                    for (final PdfRect r in l.rects) ...<double>[r.left, r.top, r.right, r.bottom],
                  ],
                  page: l.dest?.pageNumber,
                  url: l.url?.toString(),
                ),
          ],
        ),
      );
    }
    final List<PdfOutlineInput> outline = <PdfOutlineInput>[];
    void walk(List<PdfOutlineNode> ns, int lv) {
      for (final PdfOutlineNode n in ns) {
        if (n.dest != null) outline.add(PdfOutlineInput(n.title, n.dest!.pageNumber, lv));
        walk(n.children, lv + 1);
      }
    }

    walk(await pdf.loadOutline(), 0);
    await pdf.dispose();
    return PdfReflow.analyse(ins, title: 't', images: imgs, outline: outline);
  }

  /// Section starts that are not a break of the new kind: new visual breaks only.
  int newBreaks(ReadingDocument d) =>
      <Block>[for (final Section s in d.sections) ...s.blocks.skip(1)].where((Block b) => b.breakBefore).length;

  test('real books: Midnight Library', () async {
    final ReadingDocument d = await real(midnight!);
    // Chapter list and contents as before the change (checked against the old analysis).
    expect(d.chapters.length, 74);
    expect(d.toc.length, 73);
    expect(d.chapters[1].title, 'A Conversation About Rain');
    expect(d.sections[d.chapters[1].section].blocks[d.chapters[1].block].source!.page, 12);
    final List<Block> all = blocks(d);
    Block first(int pg) => all.firstWhere((Block b) => b.source!.page == pg);
    expect(first(7).breakBefore, isTrue, reason: 'epigraph');
    expect(first(8).breakBefore, isTrue, reason: 'second epigraph is not merged into the first');
    expect(first(9).breakBefore, isTrue, reason: 'contents');
    expect(all.where((Block b) => b.source!.page == 7 && b.source!.lastPage == 8), isEmpty);
    expect(all.where((Block b) => b.contents).length, greaterThan(70));
    expect(all.where((Block b) => b.contents).every((Block b) => b.runs.any((Inline r) => r.href != null)), isTrue);
    expect(newBreaks(d), 8);
  }, skip: pdfium == null || midnight == null ? 'needs PDFIUM_PATH and MIDNIGHT_PDF' : null);

  test('real books: System Design Interview', () async {
    final ReadingDocument d = await real(sdi!);
    expect(d.chapters.length, 19);
    expect(d.toc.length, 19);
    expect(d.chapters[1].title, 'FORWARD');
    final List<Block> entries = blocks(d).where((Block b) => b.contents).toList();
    expect(entries.length, 19);
    expect(entries.every((Block b) => b.runs.single.href != null), isTrue, reason: 'linked through the outline');
    expect(entries[2].text, 'CHAPTER 1: SCALE FROM ZERO TO MILLIONS OF USERS');
    expect(entries.every((Block b) => b.text.length < 80), isTrue);
    expect(newBreaks(d), 3);
  }, skip: pdfium == null || sdi == null ? 'needs PDFIUM_PATH and SDI_PDF' : null);
}
