import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/motion/motion.dart';
import 'package:unfurl/core/platform/platform.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/design_system/states.dart';
import 'package:unfurl/features/viewer/document_screen.dart';
import 'package:unfurl/formats/format_problem.dart';

const DocRef _ref = DocRef(uri: 'content://x/book.pdf', name: 'book.pdf', size: 2 * 1024 * 1024);

Future<void> _pump(WidgetTester t, Widget home, {double scale = 1}) => t.pumpWidget(
  MaterialApp(
    theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
    builder: (BuildContext c, Widget? w) => MediaQuery(
      data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
      child: w!,
    ),
    home: home,
  ),
);

String _tip(WidgetTester t) =>
    (t.widget<Text>(find.byWidgetPredicate((Widget w) => w is Text && w.key is ValueKey<int>))).data!;

void main() {
  testWidgets('shows the percentage, no hairline, and the stay-open hint', (WidgetTester t) async {
    final ValueNotifier<double> p = ValueNotifier<double>(0.42);
    await _pump(t, OpeningCard(ref: _ref, immediate: true, progress: p, label: 'Preparing Reader mode', pages: 120));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('42%'), findsOneWidget);
    expect(find.byType(LoadingHairline), findsNothing);
    expect(find.text('Keep this page open while it prepares.'), findsOneWidget);
  });

  testWidgets('indeterminate keeps the hairline', (WidgetTester t) async {
    await _pump(t, const OpeningCard(ref: _ref, immediate: true));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(LoadingHairline), findsOneWidget);
  });

  testWidgets('keep reading button only with the callback', (WidgetTester t) async {
    await _pump(t, const OpeningCard(ref: _ref, immediate: true));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Read in Page view meanwhile'), findsNothing);
    int taps = 0;
    await _pump(
      t,
      OpeningCard(ref: _ref, immediate: true, progress: ValueNotifier<double>(0.1), onKeepReading: () => taps++),
      scale: 1.3,
    );
    await t.pump(const Duration(seconds: 1));
    expect(t.takeException(), isNull);
    await t.tap(find.text('Read in Page view meanwhile'));
    expect(taps, 1);
  });

  testWidgets('a tip changes after Motion.tipRotate', (WidgetTester t) async {
    await _pump(t, const OpeningCard(ref: _ref, immediate: true));
    await t.pump(const Duration(seconds: 1));
    final String first = _tip(t);
    await t.pump(Motion.tipRotate);
    await t.pump(const Duration(seconds: 1));
    expect(_tip(t), isNot(first));
    await t.pumpWidget(const SizedBox()); // disposes the timer
  });

  testWidgets('problemState tooLarge', (WidgetTester t) async {
    late Widget w;
    await _pump(
      t,
      Builder(
        builder: (BuildContext c) => w = problemState(c, _ref, const FormatProblem(ProblemKind.tooLarge, 'Too large')),
      ),
    );
    await t.pump();
    expect(find.text('This file is too large to open'), findsOneWidget);
    expect(find.text('Open in another app'), findsOneWidget);
    expect(w, isNotNull);
  });
}
