import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/tokens.dart';
import 'package:unfurl/design_system/app_slider.dart';
import 'package:unfurl/features/reader/sheets.dart';

Widget host(Widget child, {MotionLevel level = MotionLevel.expressive}) => MaterialApp(
  theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
  home: MotionScope(
    level: level,
    child: Scaffold(
      body: Center(child: SizedBox(width: 300, child: child)),
    ),
  ),
);

AppSliderPainter painter(WidgetTester t) =>
    t.widget<CustomPaint>(find.byKey(const ValueKey<String>('slider-paint'))).painter! as AppSliderPainter;

class _Holder extends StatefulWidget {
  const _Holder({this.log});
  final List<String>? log;
  @override
  State<_Holder> createState() => _HolderState();
}

class _HolderState extends State<_Holder> {
  double v = 0.2;
  @override
  Widget build(BuildContext context) => AppSlider(
    value: v,
    label: 'Level',
    onChangeStart: (double _) => widget.log?.add('start'),
    onChangeEnd: (double _) => widget.log?.add('end'),
    onChanged: (double x) => setState(() => v = x),
  );
}

void main() {
  testWidgets('the track thickens while pressed and eases back on release', (WidgetTester t) async {
    await t.pumpWidget(host(const _Holder()));
    expect(painter(t).trackHeight, SliderSpec.trackRest);
    expect(painter(t).thumbHeight, SliderSpec.thumbRest);
    final TestGesture g = await t.startGesture(t.getCenter(find.byType(AppSlider)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(painter(t).trackHeight, closeTo(SliderSpec.trackActive, 0.01));
    expect(painter(t).thumbHeight, closeTo(SliderSpec.thumbActive, 0.01));
    await g.up();
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));
    expect(painter(t).trackHeight, closeTo(SliderSpec.trackRest, 0.01));
  });

  testWidgets('it moves on a spring at Expressive and not at all under Off', (WidgetTester t) async {
    await t.pumpWidget(host(const _Holder()));
    final TestGesture g = await t.startGesture(t.getCenter(find.byType(AppSlider)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    final double mid = painter(t).trackHeight;
    expect(mid, greaterThan(SliderSpec.trackRest));
    expect(mid, lessThan(SliderSpec.trackActive));
    await g.up();
    await t.pump(const Duration(seconds: 1));

    await t.pumpWidget(host(const _Holder(), level: MotionLevel.off));
    final TestGesture off = await t.startGesture(t.getCenter(find.byType(AppSlider)));
    await t.pump();
    expect(painter(t).trackHeight, SliderSpec.trackActive);
    await off.up();
    await t.pump();
    expect(painter(t).trackHeight, SliderSpec.trackRest);
  });

  testWidgets('dragging changes the value and reports start and end once', (WidgetTester t) async {
    final List<String> log = <String>[];
    await t.pumpWidget(host(_Holder(log: log)));
    final Offset at = t.getCenter(find.byType(AppSlider));
    final TestGesture g = await t.startGesture(at);
    await g.moveBy(const Offset(60, 0));
    await t.pump();
    // 300 wide: the centre is 0.5, 60 further is 0.7.
    expect(painter(t).fraction, closeTo(0.7, 0.01));
    await g.up();
    await t.pump();
    expect(log, <String>['start', 'end']);
  });

  testWidgets('semantics: a slider with a value, increase and decrease', (WidgetTester t) async {
    final SemanticsHandle h = t.ensureSemantics();
    await t.pumpWidget(host(const _Holder()));
    final SemanticsNode n = t.getSemantics(find.byType(AppSlider));
    expect(n.label, 'Level');
    expect(n.value, '20%');
    expect(n.getSemanticsData().hasAction(SemanticsAction.increase), isTrue);
    expect(n.getSemanticsData().hasAction(SemanticsAction.decrease), isTrue);
    t.semantics.increase(find.semantics.byLabel('Level'));
    await t.pump();
    expect(t.getSemantics(find.byType(AppSlider)).value, '30%');
    h.dispose();
  });

  testWidgets('disabled: no change, no growth', (WidgetTester t) async {
    await t.pumpWidget(host(const AppSlider(value: 0.2, onChanged: null)));
    final TestGesture g = await t.startGesture(t.getCenter(find.byType(AppSlider)));
    await t.pump(const Duration(milliseconds: 500));
    expect(painter(t).trackHeight, SliderSpec.trackRest);
    await g.up();
  });

  testWidgets('the brightness row uses AppSlider', (WidgetTester t) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences p = await SharedPreferences.getInstance();
    await t.pumpWidget(
      ProviderScope(
        overrides: <Override>[prefsProvider.overrideWithValue(p)],
        child: host(const BrightnessRow(live: false)),
      ),
    );
    expect(find.byType(AppSlider), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
  });
}
