import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/pdf/pdf_render.dart';
import 'package:unfurl/features/pdf/pdf_screen.dart';

Uint8List _page(int w, int h, int fill, {int? x0, int? x1, int? y0, int? y1, int inner = 0}) {
  final Uint8List px = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final bool in_ = x >= (x0 ?? 0) && x < (x1 ?? 0) && y >= (y0 ?? 0) && y < (y1 ?? 0);
      final int v = in_ ? inner : fill;
      px.fillRange((y * w + x) * 4, (y * w + x) * 4 + 3, v);
    }
  }
  return px;
}

void main() {
  test('a pale image (grey 240) reaches its full edges, not cropped as margin', () {
    // 320x400 page, a 240-grey image from x 40..280, y 60..340.
    final Uint8List px = _page(320, 400, 255, x0: 40, x1: 280, y0: 60, y1: 340, inner: 240);
    final r = PageRenderer.bounds(px, 320, 400);
    expect(r.left * 320, lessThanOrEqualTo(40 - 8 + 1));
    expect(r.right * 320, greaterThanOrEqualTo(280 + 8 - 1));
    expect(r.top * 400, lessThanOrEqualTo(60));
    expect(r.bottom * 400, greaterThanOrEqualTo(340));
  });

  test('white margins are still cropped', () {
    final Uint8List px = _page(320, 400, 255, x0: 100, x1: 200, y0: 100, y1: 300, inner: 0);
    final r = PageRenderer.bounds(px, 320, 400);
    expect(r.left, greaterThan(0.2));
    expect(r.top, greaterThan(0.2));
  });

  test('thumbnail rows: current page, nearest bookmark at or after it', () {
    expect(thumbnailIndex(<int>[for (int i = 1; i <= 276; i++) i], 200), 199);
    expect(thumbnailIndex(<int>[5, 120, 250], 200), 2);
    expect(thumbnailIndex(<int>[5, 120], 200), 1);
    expect(thumbnailIndex(<int>[], 200), 0);
  });

  test('thumbnail offset centres page 200 of 276 and is 0 near the top', () {
    const double w = 360 - 2 * 20, vp = 640, a = 0.7;
    final double off = thumbnailOffset(index: 199, gridWidth: w, aspect: a, viewport: vp);
    expect(off, greaterThan(0));
    expect(thumbnailOffset(index: 1, gridWidth: w, aspect: a, viewport: vp), 0);
    expect(off, greaterThan(thumbnailOffset(index: 100, gridWidth: w, aspect: a, viewport: vp)));
  });
}
