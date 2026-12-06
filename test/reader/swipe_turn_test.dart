// A swipe in paged Reader mode (None and Fade page turns, and Slide under
// reduced motion) turns the page only when it is a fling. A drag that stops,
// or a vertical swipe the horizontal recognizer wins by default, used to
// turn back a page: the "jumps back while reading" report.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';

import 'harness.dart';

void main() {
  testWidgets('only a fling turns the page; a vertical swipe or a stopped drag does not', (WidgetTester t) async {
    t.view.physicalSize = const Size(400, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final ReaderController c = ReaderController(paragraphs(200), start: (0, 60, 0));
    await t.pumpWidget(readerView(c));
    await t.pumpAndSettle();
    final int start = c.globalPage;
    expect(start, greaterThan(0));

    await t.dragFrom(const Offset(200, 600), const Offset(0, -400)); // vertical swipe up
    await t.pumpAndSettle();
    expect(c.globalPage, start, reason: 'a vertical swipe is not a page turn');

    final TestGesture g = await t.startGesture(const Offset(300, 350));
    await g.moveBy(const Offset(-60, 0));
    await t.pump(const Duration(seconds: 1)); // stop before lifting: no velocity
    await g.up();
    await t.pumpAndSettle();
    expect(c.globalPage, start, reason: 'a drag that stops has no direction');

    await t.flingFrom(const Offset(300, 350), const Offset(-200, 0), 1500);
    await t.pumpAndSettle();
    expect(c.globalPage, start + 1, reason: 'a fling left turns forward');
  });
}
