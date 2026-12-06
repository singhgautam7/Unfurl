import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/reader/engine/layout.dart';
import 'package:unfurl/features/reader/engine/reader_view.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';

import 'harness.dart';

/// Paged and Continuous keep the reader's place, and a switch does no
/// whole-book work in a frame (a long book, the place far from the start).
void main() {
  Future<ReaderController> open(WidgetTester t, ReaderLayout layout, int blocks, int at) async {
    await t.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final ReaderController c = ReaderController(paragraphs(blocks), start: (0, at, 0));
    await t.pumpWidget(readerView(c, layout: layout, cache: ReaderLayoutCache()));
    await t.pumpAndSettle();
    return c;
  }

  /// The longest single frame (ms) from a switch until the view settles.
  Future<int> switchTo(WidgetTester t, ReaderController c, ReaderLayout to) async {
    int worst = 0;
    final Stopwatch w = Stopwatch();
    Future<void> frame(Future<void> Function() f) async {
      w
        ..reset()
        ..start();
      await f();
      w.stop();
      if (w.elapsedMilliseconds > worst) worst = w.elapsedMilliseconds;
    }

    await frame(() => t.pumpWidget(readerView(c, layout: to)));
    for (int i = 0; i < 60; i++) {
      await frame(() => t.pump(const Duration(milliseconds: 16)));
    }
    return worst;
  }

  testWidgets('switching keeps the place, both ways', (WidgetTester t) async {
    final ReaderController c = await open(t, ReaderLayout.paged, 400, 250);
    expect(c.position.$2, inInclusiveRange(245, 250));
    await t.pumpWidget(readerView(c, layout: ReaderLayout.scroll));
    await t.pumpAndSettle();
    expect(c.position.$2, inInclusiveRange(245, 250));
    await t.pumpWidget(readerView(c, layout: ReaderLayout.paged));
    await t.pumpAndSettle();
    expect(c.position.$2, inInclusiveRange(245, 250));
  });

  testWidgets('a switch in a long book: no frame lays out the book', (WidgetTester t) async {
    final ReaderController c = await open(t, ReaderLayout.paged, 20000, 10000);
    final int toScroll = await switchTo(t, c, ReaderLayout.scroll);
    final int toPaged = await switchTo(t, c, ReaderLayout.paged);
    // Before the fix the switch to Continuous was one 6 s frame; budget is generous for slow CI.
    expect(toScroll, lessThan(400));
    expect(toPaged, lessThan(400));
    expect(c.position.$2, inInclusiveRange(9990, 10000));
  });
}
