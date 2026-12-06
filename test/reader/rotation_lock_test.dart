// Lock rotation: a stored pref, a row under Keep screen on, and DocumentScreen applying it while a
// document is open (released on dispose and in the background, applied again on resume).
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/db/database.dart';
import 'package:unfurl/core/platform/platform.dart';
import 'package:unfurl/core/motion/kit.dart';
import 'package:unfurl/core/open.dart';
import 'package:unfurl/core/providers.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/features/reader/sheets.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/features/viewer/document_screen.dart';

void main() {
  late SharedPreferences prefs;
  late AppDatabase db;
  final List<bool> calls = <bool>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase(NativeDatabase.memory());
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('unfurl/platform'),
      (MethodCall c) async {
        if (c.method == 'lockRotation') calls.add((c.arguments as Map<Object?, Object?>)['on']! as bool);
        return null;
      },
    );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('unfurl/platform'),
      null,
    );
    await db.close();
  });

  List<Override> overrides() => <Override>[
    prefsProvider.overrideWithValue(prefs),
    databaseProvider.overrideWithValue(db),
  ];

  testWidgets('the Lock rotation row sits under Keep screen on and flips the stored pref', (WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(420, 1400));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          home: MotionScope(
            level: MotionLevel.off,
            child: Builder(
              builder: (BuildContext context) => Scaffold(
                body: TextButton(onPressed: () => showReadingSettings(context), child: const Text('open')),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final ProviderContainer c = ProviderScope.containerOf(t.element(find.text('open')));
    expect(c.read(readingPrefsProvider).lockRotation, isFalse);
    expect(t.getTopLeft(find.text('Lock rotation')).dy, greaterThan(t.getTopLeft(find.text('Keep screen on')).dy));
    await t.tap(find.text('Lock rotation'));
    await t.pumpAndSettle();
    expect(c.read(readingPrefsProvider).lockRotation, isTrue);
    await t.tap(find.text('Lock rotation'));
    await t.pumpAndSettle();
    expect(c.read(readingPrefsProvider).lockRotation, isFalse);
  });

  testWidgets('DocumentScreen follows the pref, releases in the background and on dispose', (WidgetTester t) async {
    final ProviderContainer c = ProviderContainer(overrides: overrides());
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.of(ThemeFamily.saffron, Tone.light),
          home: const DocumentScreen(
            request: OpenRequest(DocRef(uri: 'content://x/a.epub', name: 'a.epub')),
          ),
        ),
      ),
    );
    await t.pump();
    expect(calls, <bool>[false], reason: 'applied once on open, with the pref off');
    c.read(readingPrefsProvider.notifier).update((ReadingPrefs p) => p.copyWith(lockRotation: true));
    await t.pump();
    expect(calls.last, isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(calls.last, isFalse);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(calls.last, isTrue);
    await t.pumpWidget(const SizedBox());
    expect(calls.last, isFalse);
    await t.pump(const Duration(seconds: 1));
  });
}
