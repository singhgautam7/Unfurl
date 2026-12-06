// Reader mode counts source pages for its percentage (the same formula as PDF Page view), the "Go back" chip's
// arrow follows the direction of the jump, and the search bar fades and slides in and out.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/db/database.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/design_system/app_icon.dart';
import 'package:unfurl/design_system/buttons.dart';
import 'package:unfurl/features/pdf/pdf_screen.dart' show pdfProgress;
import 'package:unfurl/features/reader/chrome.dart';
import 'package:unfurl/features/reader/reader_scaffold.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'goto_search_test.dart' show doc, phone, showChrome;
import 'scaffold_position_test.dart' show rig, settle, finish, Rig;

Future<ReaderScaffoldState> open(WidgetTester tester, Rig r, ReadingDocument d) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: r.container,
      child: MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light, expressive: true),
        home: ReaderScaffold(doc: r.doc, reading: d, pageLabel: (SourceRef src) => 'p. ${src.page}'),
      ),
    ),
  );
  await settle(tester);
  return tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
}

Future<void> goTo(WidgetTester tester, int page, {bool chromeShown = false}) async {
  if (!chromeShown) await showChrome(tester);
  await tester.tap(find.byKey(const ValueKey<String>('goto')));
  await settle(tester);
  await tester.enterText(find.byType(TextField), '$page');
  await tester.tap(find.text('Go'));
  await settle(tester);
}

AppButton chip(WidgetTester tester) => tester.widget<AppButton>(
  find.ancestor(of: find.textContaining('Go back to page'), matching: find.byType(AppButton)),
);

void main() {
  final ReadingDocument d = doc(<String>[for (int i = 0; i < 60; i++) 'Paragraph $i. ${'word ' * 40}'], pdf: true);

  testWidgets('Reader mode percent comes from the page; the end is 100%', (WidgetTester tester) async {
    await phone(tester);
    final Rig r = await rig(tester);
    final ReaderScaffoldState s = await open(tester, r, d);
    await goTo(tester, 30);
    final int page = s.controller.position.$2 + 1; // one block per source page
    await tester.runAsync(() async {
      await s.saveForTest();
      final Document row = await r.row();
      expect(row.progress, pdfProgress(page, 60, 0));
      expect(row.progress, isNot(closeTo(s.controller.progress, 0.0001)));
    });
    // The label names the first page that starts on the screen; the percent counts from the first line.
    expect(find.textContaining('· ${(pdfProgress(page, 60, 0) * 100).round()}%'), findsWidgets);
    s.controller.goTo((0, 59, d.sections[0].blocks[59].text.length));
    await settle(tester);
    await tester.runAsync(() async {
      await s.saveForTest();
      expect((await r.row()).progress, 1);
    });
    await finish(tester);
  });

  testWidgets('the Go back arrow is on the left for an earlier place, on the right for a later one', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final Rig r = await rig(tester);
    await open(tester, r, d);
    await goTo(tester, 40); // from page 1: back is earlier
    expect(chip(tester).iconAfterLabel, isFalse);
    expect(chip(tester).icon, AppIcons.back);
    await tester.pump(const Duration(seconds: 8));
    await goTo(tester, 10, chromeShown: true); // from page ~40: back is later
    expect(chip(tester).iconAfterLabel, isTrue);
    expect(chip(tester).icon, AppIcons.arrowForward);
    await finish(tester);
  });

  testWidgets('ChromeSwitch fades and slides, not a hard swap', (WidgetTester tester) async {
    bool alt = false;
    late StateSetter set;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (BuildContext _, StateSetter s) {
            set = s;
            return ChromeSwitch(showAlternate: alt, primary: const Text('bar'), alternate: const Text('search'));
          },
        ),
      ),
    );
    set(() => alt = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final double o = tester
        .widget<FadeTransition>(find.ancestor(of: find.text('search'), matching: find.byType(FadeTransition)).first)
        .opacity
        .value;
    expect(o, inExclusiveRange(0, 1));
    expect(find.text('bar'), findsOneWidget, reason: 'the old bar is still leaving');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('bar'), findsNothing);
    expect(find.text('search'), findsOneWidget);
  });

  testWidgets('after Go to N, the bottom bar and the page footer both read p. N', (WidgetTester tester) async {
    await phone(tester);
    // Every paragraph runs across a page break: its first half on page i + 1, the rest on page i + 2. A PDF page
    // (half of two paragraphs) is longer than a screen, as on a phone.
    final String body = 'word ' * 400;
    final ReadingDocument spanning = ReadingDocument(
      title: 't',
      sections: <Section>[
        Section(
          title: '',
          blocks: <Block>[
            for (int i = 0; i < 60; i++)
              Block(
                kind: BlockKind.paragraph,
                runs: <Inline>[Inline(body)],
                source: SourceRef(
                  page: i + 1,
                  charMap: <int>[
                    for (int c = 0; c < body.length; c++)
                      (c < 1000 ? i + 1 : i + 2) * SourceRef.kPage + (c < 1000 ? 1000 + c : c - 1000),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
    final Rig r = await rig(tester);
    await open(tester, r, spanning);
    for (final int n in <int>[16, 30]) {
      await goTo(tester, n);
      final Set<String> labels = <String>{
        for (final Text t in tester.widgetList<Text>(find.byType(Text)))
          if (t.data != null && RegExp(r'^p\. \d+ · \d+%$').hasMatch(t.data!)) t.data!.split(' · ').first,
      };
      expect(labels, <String>{'p. $n'}, reason: 'Go to $n');
      await showChrome(tester);
    }
    await finish(tester);
  });

  testWidgets('the bar reads "Page N of M · pct" and "Chapter N", short forms only when they do not fit', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final Rig r = await rig(tester);
    await open(tester, r, d);
    await showChrome(tester);
    expect(find.textContaining(RegExp(r'^Page \d+ of 60 · \d+%$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Chapter \d+$')), findsOneWidget);
    tester.view.physicalSize = const Size(280, 860);
    await settle(tester);
    expect(find.textContaining(RegExp(r'^P\. \d+ of 60 · \d+%$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Ch\. \d+$')), findsOneWidget);
    await finish(tester);
  });
}
