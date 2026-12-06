// ReaderScaffold and the place: restore first, then persist; a settings change
// never moves it; nothing is written for page one while the reader is still
// finding its start; a reader handed to Page view stops saving.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unfurl/core/db/database.dart';
import 'package:unfurl/core/locator.dart';
import 'package:unfurl/core/platform/platform.dart';
import 'package:unfurl/core/providers.dart';
import 'package:unfurl/core/theme/app_theme.dart';
import 'package:unfurl/core/theme/palette.dart';
import 'package:unfurl/core/theme/reading_theme.dart';
import 'package:unfurl/features/reader/reader_scaffold.dart';
import 'package:unfurl/features/settings/settings_controller.dart';
import 'package:unfurl/features/reader/reading_prefs.dart';
import 'package:unfurl/features/viewer/document_screen.dart';
import 'package:unfurl/formats/format_registry.dart';
import 'package:unfurl/formats/reading_document.dart';

import 'harness.dart';

const String fp = 'fp-position';

class Rig {
  Rig(this.container, this.db, this.doc);
  final ProviderContainer container;
  final AppDatabase db;
  final OpenedDoc doc;

  Future<Document> row() async => (await (db.select(db.documents)..where((d) => d.fingerprint.equals(fp))).getSingle());
}

Future<Rig> rig(WidgetTester tester, {Locator? saved, Locator? at}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final SharedPreferences p = await SharedPreferences.getInstance();
  final AppDatabase db = AppDatabase(NativeDatabase.memory());
  final ProviderContainer container = ProviderContainer(
    overrides: <Override>[prefsProvider.overrideWithValue(p), databaseProvider.overrideWithValue(db)],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  const DocRef ref = DocRef(uri: 'content://x/book.epub', name: 'book.epub');
  Document? record;
  await tester.runAsync(() async {
    record = await container.read(libraryProvider).touch(fp, ref);
    if (saved != null) {
      await container
          .read(libraryProvider)
          .savePosition(fp, locator: saved.toJson(), progress: 0.5, where: 'saved', mode: 'reader');
      record = (await container.read(libraryProvider).document(fp))!;
    }
  });
  return Rig(container, db, OpenedDoc(ref: ref, fingerprint: fp, format: Formats.epub, record: record!, at: at));
}

Widget app(Rig r, ReadingDocument reading, {Locator? start, void Function(Locator)? onPageMode}) =>
    UncontrolledProviderScope(
      container: r.container,
      child: MaterialApp(
        theme: AppTheme.of(ThemeFamily.saffron, Tone.light, expressive: true),
        home: ReaderScaffold(doc: r.doc, reading: reading, start: start, onPageMode: onPageMode),
      ),
    );

/// Frames for a second; the scaffold keeps timers and streams, so it never "settles".
Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// Unmounts and lets drift's stream clean-up timer run.
Future<void> finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  Future<void> phone(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 860);
    addTearDown(tester.view.reset);
  }

  testWidgets('opens on the start place; the stored place is not overwritten with page one on the way', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final ReadingDocument d = paragraphs();
    final Locator saved = Locator.inDocument(d, 0, 40, 0, length: 12);
    final Rig r = await rig(tester, saved: saved);
    await tester.pumpWidget(app(r, d));
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    // Before the first page is on screen nothing may have been written.
    await tester.runAsync(() async {
      await s.saveForTest();
      final Document row = await r.row();
      expect(Locator.fromJson(row.position!).block, 40, reason: 'page one was saved over the stored place');
    });
    await settle(tester);
    expect(s.controller.placed, isTrue);
    expect(s.controller.position.$2, inInclusiveRange(34, 40));
    await finish(tester);
  });

  testWidgets('a reading setting changes the page, not the place, and what is saved is that place', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final ReadingDocument d = paragraphs();
    final Locator saved = Locator.inDocument(d, 0, 40, 0, length: 12);
    final Rig r = await rig(tester, saved: saved);
    await tester.pumpWidget(app(r, d));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    final (int, int, int) before = s.controller.position;
    final ReadingPrefsController prefs = r.container.read(readingPrefsProvider.notifier);
    for (final ReadingThemeId id in <ReadingThemeId>[ReadingThemeId.dark, ReadingThemeId.sepia]) {
      prefs.update((ReadingPrefs p) => p.copyWith(theme: id));
      await settle(tester);
      expect(s.controller.position, before, reason: 'theme $id moved the reader');
    }
    prefs.update((ReadingPrefs p) => p.copyWith(size: 24));
    await settle(tester);
    expect(s.controller.position.$2, inInclusiveRange(34, 40));
    await tester.runAsync(() async {
      await s.saveForTest();
      final Document row = await r.row();
      expect(Locator.fromJson(row.position!).block, inInclusiveRange(34, 40));
      expect(row.progress, greaterThan(0.4));
    });
    await finish(tester);
  });

  testWidgets('back to Page view saves the place once, and the closed reader writes nothing after', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final ReadingDocument d = paragraphs();
    final Rig r = await rig(tester);
    Locator? handed;
    await tester.pumpWidget(app(r, d, start: Locator.inDocument(d, 0, 30, 0), onPageMode: (Locator l) => handed = l));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    s.toPageModeForTest();
    expect(handed, isNotNull);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Page view's own save, as PdfScreen._toPage does.
      await r.container
          .read(libraryProvider)
          .savePosition(
            fp,
            locator: const Locator(page: 7, pageStart: 3).toJson(),
            progress: 0.1,
            where: 'Page 7',
            mode: 'page',
          );
    });
    s.controller.goTo((0, 50, 0));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Document row = await r.row();
      expect(row.mode, 'page', reason: 'the reader closing wrote over Page view\'s save');
      expect(Locator.fromJson(row.position!).page, 7);
    });
    await finish(tester);
  });

  testWidgets('a start made in Page view (page and character) opens on that page of the reflow', (
    WidgetTester tester,
  ) async {
    await phone(tester);
    final ReadingDocument d = reflowed();
    final Rig r = await rig(tester);
    await tester.pumpWidget(app(r, d, start: const Locator(page: 30, pageStart: 5, progress: 0.7)));
    await settle(tester);
    final ReaderScaffoldState s = tester.state<ReaderScaffoldState>(find.byType(ReaderScaffold));
    expect(s.controller.position.$2, inInclusiveRange(27, 29));
    await finish(tester);
  });
}

/// A reflowed "PDF": paragraph i is on page i + 1.
ReadingDocument reflowed() => ReadingDocument(
  title: 't',
  sections: <Section>[
    Section(
      title: '',
      blocks: <Block>[
        for (int i = 0; i < 40; i++)
          Block(
            kind: BlockKind.paragraph,
            runs: <Inline>[Inline('Paragraph $i. ${'the of and to in is it you that he was for ' * 6}')],
            source: SourceRef(page: i + 1, start: 0, end: 300),
          ),
      ],
    ),
  ],
);
