// The search layout: a bare field with a neutral outline, floating previous / next, and a results sheet that
// rides on the keyboard and opens its list on the hit nearest the place.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/design_system/search_field.dart';
import 'package:unfurl/features/reader/chrome.dart';
import 'package:unfurl/formats/reading_document.dart';
import 'package:unfurl/core/locator.dart';

import 'goto_search_test.dart' show doc, phone, search;
import 'scaffold_position_test.dart' show rig, app, settle, finish, Rig;

Finder get panelList => find.descendant(of: find.byType(SearchResultsPanel), matching: find.byType(Scrollable));

void main() {
  late ReadingDocument d;
  setUp(() => d = doc(<String>[for (int i = 0; i < 600; i++) 'alpha beta $i']));

  testWidgets('the header is the field alone: no count, a neutral outline, one x', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    expect(
      find.descendant(of: find.byType(SearchHeader), matching: find.textContaining(RegExp(r'\d+\s*(/|of)\s*\d+'))),
      findsNothing,
    );
    final BoxDecoration ring =
        tester
                .widget<AnimatedContainer>(
                  find.descendant(of: find.byType(SearchField), matching: find.byType(AnimatedContainer)),
                )
                .foregroundDecoration!
            as BoxDecoration;
    final UnfurlColors c = AppTheme.of(ThemeFamily.saffron, Tone.light, expressive: true).extension<UnfurlColors>()!;
    expect((ring.border! as Border).top.color, c.outline);
    expect(find.bySemanticsLabel(RegExp('(Clear|Close) search')), findsOneWidget);
    await finish(tester);
    h.dispose();
  });

  testWidgets('previous and next float under the header and step through the hits', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    expect(find.bySemanticsLabel('Next result'), findsNothing);
    await search(tester, 'alpha');
    expect(find.text('1 of 500+ results'), findsOneWidget);
    expect(tester.getTopRight(find.bySemanticsLabel('Next result')).dx, greaterThan(350));
    expect(
      tester.getTopLeft(find.bySemanticsLabel('Next result')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(SearchHeader)).dy),
    );
    // Side by side: previous on the left, next on the right, on one line.
    final Rect prev = tester.getRect(find.bySemanticsLabel('Previous result'));
    final Rect next = tester.getRect(find.bySemanticsLabel('Next result'));
    expect(prev.top, next.top);
    expect(prev.right, lessThanOrEqualTo(next.left));
    await tester.tap(find.bySemanticsLabel('Next result'));
    await settle(tester);
    expect(find.text('2 of 500+ results'), findsOneWidget);
    // Stepping keeps the query in the field.
    expect(find.descendant(of: find.byType(SearchHeader), matching: find.text('alpha')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Previous result'));
    await settle(tester);
    expect(find.text('1 of 500+ results'), findsOneWidget);
    await finish(tester);
    h.dispose();
  });

  testWidgets('stepping keeps the same field, its text and its focus while the keyboard comes and goes', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    final State before = tester.state(find.byType(SearchField));
    final FocusNode focus = tester.widget<SearchField>(find.byType(SearchField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    await tester.tap(find.bySemanticsLabel('Next result'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pump();
    tester.view.resetViewInsets();
    await settle(tester);
    expect(tester.state(find.byType(SearchField)), same(before));
    expect(find.descendant(of: find.byType(SearchHeader), matching: find.text('alpha')), findsOneWidget);
    // Back closes search and the keyboard does not come back by itself.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    expect(focus.hasFocus, isFalse);
    await finish(tester);
    h.dispose();
  });

  testWidgets('over the keyboard only the summary shows, just above it; without it the list opens', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    final Finder summary = find.text('1 of 500+ results');
    expect(summary, findsOneWidget);
    final double bottom = tester.getBottomLeft(summary).dy;
    expect(bottom, lessThanOrEqualTo(860 - 300));
    expect(bottom, greaterThan(860 - 300 - 60));
    expect(panelList, findsNothing);
    tester.view.resetViewInsets();
    await settle(tester);
    expect(panelList, findsOneWidget);
    expect(tester.getBottomLeft(summary).dy, lessThan(860));
    await finish(tester);
    h.dispose();
  });

  testWidgets('the list opens on the hit nearest the place, already scrolled', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d, start: Locator.inDocument(d, 0, 300, 0, length: 4)));
    await settle(tester);
    await search(tester, 'beta');
    final RegExpMatch m = RegExp(r'(\d+) of 500\+ results')
        .firstMatch(tester.widgetList<Text>(find.textContaining('of 500+')).first.data!)!;
    final int hit = int.parse(m.group(1)!) - 1;
    expect(hit, inInclusiveRange(200, 400));
    tester.view.resetViewInsets();
    await settle(tester);
    final ScrollableState list = tester.state<ScrollableState>(panelList);
    expect(list.position.pixels, greaterThan(1000));
    // The current row is on screen and marked.
    final Rect view = tester.getRect(panelList);
    final Finder rows = find.descendant(
      of: panelList,
      matching: find.byWidgetPredicate((Widget w) => w is ColoredBox && w.color.a == 1),
    );
    expect(rows, findsOneWidget);
    expect(view.overlaps(tester.getRect(rows)), isTrue);
    await finish(tester);
    h.dispose();
  });

  testWidgets('Back closes search', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    expect(find.byType(TextField), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('results'), findsNothing);
    await finish(tester);
    h.dispose();
  });

  testWidgets('Next and Previous leave the field focused', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    final FocusNode focus = tester.widget<SearchField>(find.byType(SearchField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    await tester.tap(find.bySemanticsLabel('Next result'));
    await settle(tester);
    expect(focus.hasFocus, isTrue);
    await tester.tap(find.bySemanticsLabel('Previous result'));
    await settle(tester);
    expect(focus.hasFocus, isTrue);
    expect(panelList, findsNothing, reason: 'the list stays shut while the keyboard is up');
    await finish(tester);
    h.dispose();
  });

  testWidgets('keepingFocus gives a field back the focus the action took', (WidgetTester tester) async {
    final FocusNode focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextField(focusNode: focus)),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    keepingFocus(focus.unfocus);
    await tester.pump();
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('Back with the keyboard up only hides it; the next Back closes search', (WidgetTester tester) async {
    final SemanticsHandle h = tester.ensureSemantics();
    await phone(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    await search(tester, 'alpha');
    final FocusNode focus = tester.widget<SearchField>(find.byType(SearchField)).focusNode!;
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TextField), findsOneWidget, reason: 'search stays open');
    expect(focus.hasFocus, isFalse);
    tester.view.resetViewInsets();
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    await finish(tester);
    h.dispose();
  });

  // An accessibility service connecting (here, on the owner's phone, uiautomator) turns motion Off while the
  // keyboard is up. The bar's transition used to change shape with the level, which rebuilt the search field from
  // scratch: the old field closed its input connection and the keyboard went down, the new one kept the focus.
  testWidgets('a motion level change keeps the search field and its keyboard', (WidgetTester tester) async {
    final FocusNode focus = FocusNode();
    final TextEditingController text = TextEditingController(text: 'the');
    addTearDown(focus.dispose);
    addTearDown(text.dispose);
    Widget at(MotionLevel level) => MotionScope(
      level: level,
      child: MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ChromeSwitch(
                  showAlternate: true,
                  primary: const SizedBox.shrink(),
                  alternate: SearchHeader(
                    hint: 'Search in book',
                    controller: text,
                    focusNode: focus,
                    onChanged: (_) {},
                    onClose: () {},
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(at(MotionLevel.expressive));
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    final State<StatefulWidget> field = tester.state(find.byType(EditableText));
    tester.testTextInput.log.clear();
    for (final MotionLevel level in <MotionLevel>[MotionLevel.off, MotionLevel.expressive, MotionLevel.subtle]) {
      await tester.pumpWidget(at(level));
      await tester.pump();
      expect(tester.state(find.byType(EditableText)), same(field), reason: 'the field is not rebuilt at $level');
    }
    expect(tester.testTextInput.log.map((MethodCall c) => c.method), isNot(contains('TextInput.clearClient')));
    expect(tester.testTextInput.isVisible, isTrue);
    expect(focus.hasFocus, isTrue);
  });
}
