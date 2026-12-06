import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/pdf/pdf_pages.dart';
import 'package:unfurl/features/pdf/pdf_render.dart';

/// Needs a host PDFium (see pdf_pages_test.dart); skipped without PDFIUM_PATH.
final String? _pdfium = Platform.environment['PDFIUM_PATH'];

/// A [n]-page PDF of short A5-ish pages, so the last pages fit on one screen.
Uint8List _tiny(int n) {
  final StringBuffer b = StringBuffer('%PDF-1.4\n');
  final List<int> offs = <int>[];
  void obj(String body) {
    offs.add(b.length);
    b.write('${offs.length} 0 obj\n$body\nendobj\n');
  }

  obj('<< /Type /Catalog /Pages 2 0 R >>');
  obj('<< /Type /Pages /Kids [${<String>[for (int i = 0; i < n; i++) '${4 + i * 2} 0 R'].join(' ')}] /Count $n >>');
  obj('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  for (int i = 0; i < n; i++) {
    final String s = 'BT /F1 18 Tf 20 150 Td (Page ${i + 1}) Tj ET';
    obj(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << /Font << /F1 3 0 R >> >> /Contents ${5 + i * 2} 0 R >>',
    );
    obj('<< /Length ${s.length} >>\nstream\n$s\nendstream');
  }
  final int xref = b.length;
  b.write('xref\n0 ${offs.length + 1}\n0000000000 65535 f \n');
  for (final int o in offs) {
    b.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  b.write('trailer\n<< /Size ${offs.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(b.toString().codeUnits);
}

void main() {
  late PdfDocument pdf;
  late PdfDocument long;
  late PageRenderer renderer;

  setUpAll(() async {
    if (_pdfium == null) return;
    Pdfrx.pdfiumModulePath = _pdfium;
    await pdfrxInitialize();
    pdf = await PdfDocument.openData(_tiny(3));
    long = await PdfDocument.openData(_tiny(300));
  });

  tearDownAll(() async {
    if (_pdfium != null) {
      await pdf.dispose();
      await long.dispose();
    }
  });

  setUp(() {
    if (_pdfium != null) renderer = PageRenderer(pdf);
  });

  tearDown(() {
    if (_pdfium != null) renderer.dispose();
  });

  testWidgets('a short document opens on its saved page, and no other page is reported on the way', (tester) async {
    final List<(int, double)> seen = <(int, double)>[];
    final GlobalKey<PdfPagesState> key = GlobalKey<PdfPagesState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: PdfPages(
          key: key,
          pdf: pdf,
          renderer: renderer,
          initialPage: 3,
          paged: false,
          topInset: 0,
          lookFor: (int p) => const PageLook(),
          paintFor: (int p) => const <(Rect, Color)>[],
          pageAspect: (int p) => pdf.pages[p - 1].width / pdf.pages[p - 1].height,
          cropFor: (int p) => null,
          needText: (int p) {},
          onPage: (int p, double o) => seen.add((p, o)),
          onTap: (int p, Offset f, double x) {},
          onLongPressStart: (int p, Offset f) {},
          onLongPressMove: (int p, Offset f) {},
          onLongPressEnd: () {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // ignore: avoid_print
    print('seen $seen');
    expect(seen, isNotEmpty);
    expect(seen.every(((int, double) e) => e.$1 >= 2), isTrue, reason: '$seen');
  }, skip: _pdfium == null);

  testWidgets('go to page lands on that page in a long document', (tester) async {
    final List<(int, double)> seen = <(int, double)>[];
    final GlobalKey<PdfPagesState> key = GlobalKey<PdfPagesState>();
    final PageRenderer r = PageRenderer(long);
    addTearDown(r.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: PdfPages(
          key: key,
          pdf: long,
          renderer: r,
          initialPage: 1,
          paged: false,
          topInset: 0,
          lookFor: (int p) => const PageLook(),
          paintFor: (int p) => const <(Rect, Color)>[],
          pageAspect: (int p) => long.pages[p - 1].width / long.pages[p - 1].height,
          cropFor: (int p) => null,
          needText: (int p) {},
          onPage: (int p, double o) => seen.add((p, o)),
          onTap: (int p, Offset f, double x) {},
          onLongPressStart: (int p, Offset f) {},
          onLongPressMove: (int p, Offset f) {},
          onLongPressEnd: () {},
        ),
      ),
    );
    await tester.pump();
    key.currentState!.goTo(110);
    await tester.pump(const Duration(milliseconds: 500));
    // ignore: avoid_print
    print('seen ${seen.last}');
    expect(seen.last.$1, 110);
    expect(seen.last.$2, lessThan(0.1));
  }, skip: _pdfium == null);

  testWidgets('crops landing after a jump do not move the reader off the page', (tester) async {
    final List<(int, double)> seen = <(int, double)>[];
    final GlobalKey<PdfPagesState> key = GlobalKey<PdfPagesState>();
    final Map<int, Rect> crops = <int, Rect>{};
    late StateSetter set;
    final PageRenderer r = PageRenderer(long);
    addTearDown(r.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: StatefulBuilder(
          builder: (BuildContext c, StateSetter s) {
            set = s;
            return PdfPages(
              key: key,
              pdf: long,
              renderer: r,
              initialPage: 1,
              paged: false,
              topInset: 0,
              lookFor: (int p) => const PageLook(),
              paintFor: (int p) => const <(Rect, Color)>[],
              pageAspect: (int p) {
                final Rect b = crops[p] ?? const Rect.fromLTRB(0, 0, 1, 1);
                return (long.pages[p - 1].width * b.width) / (long.pages[p - 1].height * b.height);
              },
              cropFor: (int p) => crops[p],
              needText: (int p) {},
              onPage: (int p, double o) => seen.add((p, o)),
              onTap: (int p, Offset f, double x) {},
              onLongPressStart: (int p, Offset f) {},
              onLongPressMove: (int p, Offset f) {},
              onLongPressEnd: () {},
            );
          },
        ),
      ),
    );
    await tester.pump();
    key.currentState!.goTo(110);
    await tester.pump();
    // One crop lands per frame, as measured pages arrive.
    for (int p = 106; p <= 114; p++) {
      set(() => crops[p] = const Rect.fromLTRB(0, 0.1, 1, 0.9));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(seen.last.$1, 110, reason: '${seen.last}');
    expect(seen.last.$2, lessThan(0.5));
  }, skip: _pdfium == null);
}
