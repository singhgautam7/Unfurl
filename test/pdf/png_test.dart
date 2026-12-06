import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/pdf/pdf_render.dart';

void main() {
  testWidgets('encodePng writes a PNG that decodes to the same pixels', (WidgetTester t) async {
    const int w = 5, h = 3;
    final Uint8List bgra = Uint8List(w * h * 4);
    for (int i = 0; i < w * h; i++) {
      bgra.setAll(i * 4, <int>[i * 7, i * 11, i * 13, 255]);
    }
    final Uint8List png = encodePng(bgra, w, h);
    await t.runAsync(() async {
      final ui.FrameInfo f = await (await ui.instantiateImageCodec(png)).getNextFrame();
      expect((f.image.width, f.image.height), (w, h));
      final Uint8List rgba = (await f.image.toByteData())!.buffer.asUint8List();
      for (int i = 0; i < w * h; i++) {
        expect(rgba.sublist(i * 4, i * 4 + 4), <int>[i * 13, i * 11, i * 7, 255]);
      }
    });
  });
}
