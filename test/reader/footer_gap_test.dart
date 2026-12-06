// The footer's three rows breathe evenly: the line's text to the slider's track equals the track to the icon discs,
// in Reader mode and in the bar every other viewer builds from the same shared pieces.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/tokens.dart';
import 'package:unfurl/design_system/app_icon.dart';
import 'package:unfurl/design_system/app_slider.dart';
import 'package:unfurl/design_system/buttons.dart';
import 'package:unfurl/features/reader/chrome.dart';
import 'package:unfurl/features/reader/reader_scaffold.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'goto_search_test.dart' show doc, phone, showChrome;
import 'scaffold_position_test.dart' show rig, settle, finish, Rig;

/// (labels to track, track to discs) in dp, measured from the painted rects.
(double, double) gaps(WidgetTester tester) {
  final Rect text = tester.getRect(find.descendant(of: find.byType(BarLabels), matching: find.byType(RichText)).first);
  final Rect box = tester.getRect(
    find.descendant(of: find.byType(PageScrubber), matching: find.byType(AppSliderTrack)),
  );
  final Rect track = Rect.fromCenter(center: box.center, width: box.width, height: SliderSpec.trackRest);
  final Finder bar = find.ancestor(of: find.byType(PageScrubber), matching: find.byType(ReaderBottomBar));
  final Finder discs = find.descendant(
    of: bar,
    matching: find.byWidgetPredicate((Widget w) => w is SizedBox && w.width == 40 && w.height == 40),
  );
  final double discTop = tester.getRect(discs.first).top;
  return (track.top - text.bottom, discTop - track.bottom);
}

void main() {
  testWidgets('Reader mode: labels to track equals track to discs', (WidgetTester tester) async {
    await phone(tester);
    final Rig r = await rig(tester);
    final ReadingDocument d = doc(<String>[for (int i = 0; i < 60; i++) 'Paragraph $i. ${'word ' * 40}'], pdf: true);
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
    await showChrome(tester);
    final (double a, double b) = gaps(tester);
    expect(a, closeTo(b, 1), reason: 'labels to track $a, track to discs $b');
    // Where you are lives in the footer only.
    expect(tester.widget<ReaderTopBar>(find.byType(ReaderTopBar)).subtitle, isNull);
    expect(find.textContaining('Page ', findRichText: true), findsWidgets);
    await finish(tester);
  });

  testWidgets('a viewer bar built from the shared pieces has the same gaps', (WidgetTester tester) async {
    await phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light, expressive: true),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ReaderBottomBar(
              children: <Widget>[
                BarLabels(onTap: () {}, page: 25, pages: 276, noun: 'Page', percent: 9, chapterTitle: 'Chapter 7'),
                PageScrubber(value: 0.09, label: (double v) => 'p. 25', onChanged: (_) {}),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    AppIconButton(icon: AppIcons.toc, semanticLabel: 'Contents', onPressed: () {}),
                    AppIconButton(icon: AppIcons.gridView, semanticLabel: 'Pages', onPressed: () {}),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final (double a, double b) = gaps(tester);
    expect(a, closeTo(b, 1), reason: 'labels to track $a, track to discs $b');
    expect(find.text('Chapter 7'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('goto')), findsOneWidget);
  });

  testWidgets('BarLabels: long forms when they fit, short when they do not; the title gives way', (
    WidgetTester tester,
  ) async {
    Future<void> at(double width, {String? title}) => tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: Center(
          child: SizedBox(
            width: width,
            child: BarLabels(
              onTap: () {},
              page: 201,
              pages: 276,
              noun: 'Page',
              percent: 72,
              chapter: 55,
              chapterTitle: title,
            ),
          ),
        ),
      ),
    );
    await at(380);
    expect(find.textContaining('Page 201 of 276', findRichText: true), findsOneWidget);
    expect(find.text('Chapter 55'), findsOneWidget);
    await at(230);
    expect(find.textContaining('P. 201 of 276', findRichText: true), findsOneWidget);
    expect(find.text('Ch. 55'), findsOneWidget);
    await at(380, title: 'A very long chapter title that cannot possibly fit on the line');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('A very long chapter'), findsOneWidget);
  });
}
