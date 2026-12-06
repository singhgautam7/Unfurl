import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/db/database.dart';
import '../../core/files.dart';
import '../../core/layout.dart';
import '../../core/library/library.dart';
import '../../core/locator.dart';
import '../../core/motion/kit.dart';
import '../../core/platform/platform.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/reading_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/tracking/tracker.dart';
import '../../design_system/app_icon.dart';
import '../../design_system/app_menu.dart';
import '../../design_system/app_snackbar.dart';
import '../../design_system/buttons.dart';
import '../../design_system/containers.dart' show PressableRow;
import '../../design_system/covers.dart';
import '../../design_system/search_field.dart';
import '../../formats/format_registry.dart';
import '../../formats/reading_document.dart';
import '../settings/settings_controller.dart';
import '../cards/card_editor.dart';
import '../cards/share_card.dart';
import '../insights/book_insights.dart';
import '../viewer/document_screen.dart';
import 'chrome.dart';
import 'comfort.dart';
import 'engine/layout.dart' show ReaderLayoutCache;
import 'engine/reader_style.dart';
import 'engine/reader_view.dart';
import 'read_aloud.dart';
import 'reading_prefs.dart';
import 'sheets.dart';

/// Reading progress, 0..1, from pages: [offset] is the share of [page] already read, or 1 once the end is on
/// screen. Page view and Reader mode both use it, so one place is one percent.
double pageProgress(int page, int pages, double offset, {bool atEnd = false}) =>
    atEnd ? 1.0 : ((page - 1 + offset) / math.max(1, pages)).clamp(0.0, 1.0);

/// Reader mode, for every format that has it. One implementation of the
/// chrome, selection, highlights, notes, bookmarks, search, read aloud and
/// position, whichever file the [ReadingDocument] came from.
class ReaderScaffold extends ConsumerStatefulWidget {
  const ReaderScaffold({
    required this.doc,
    required this.reading,
    this.start,
    this.onPageMode,
    this.contents,
    this.pageIcon = AppIcons.article,
    this.pageLabel,
    this.overlay,
    this.approximate = false,
    this.layoutCache,
    this.ownsWindow = true,
    super.key,
  });

  final OpenedDoc doc;
  final ReadingDocument reading;

  /// Where to open; else the saved position.
  final Locator? start;

  /// Back to Page view (PDF, DOCX, slides), with the current place. Null
  /// hides the mode toggle (EPUB, Markdown, TXT have no other mode).
  final void Function(Locator at)? onPageMode;

  /// The document's own contents (a PDF's outline, as Page mode shows it),
  /// as (title, level, locator). Null: the reflow's headings.
  final List<(String, int, Locator)>? contents;
  final IconData pageIcon;

  /// "p. 62" for a block's source, where the original has pages.
  final String? Function(SourceRef src)? pageLabel;

  /// A note over the page ("Some layout may be simplified").
  final Widget? overlay;

  /// Office files: "Rendered approximately" in the overflow menu.
  final bool approximate;

  /// Keeps the laid-out pages while Reader mode is hidden (see [ReaderLayoutCache]).
  final ReaderLayoutCache? layoutCache;

  /// Sets and clears keep-screen-on, volume keys, brightness and the system
  /// UI mode. False when a parent screen (PDF, DOCX, slides) owns them.
  final bool ownsWindow;

  @override
  ConsumerState<ReaderScaffold> createState() => ReaderScaffoldState();
}

class ReaderScaffoldState extends ConsumerState<ReaderScaffold> with WidgetsBindingObserver, TickerProviderStateMixin {
  late final ReaderController controller;
  ReadAloud? _tts;
  bool _chrome = false;
  List<Rect> _selectionRects = const <Rect>[];
  List<Annotation> _annotations = const <Annotation>[];
  StreamSubscription<List<Annotation>>? _annotationSub;
  StreamSubscription<int>? _volumeSub;
  Timer? _saveTimer;

  /// Held so the position can still be saved from dispose().
  late final Library _library;
  Timer? _hideTimer;
  (int, int, int)? _lastSaved;

  /// Held so the session can be closed from dispose().
  late final ReadingSessionTracker _tracker;

  /// The next position change is a jump (contents, link, scrubber, search),
  /// not reading.
  bool _jumping = false;

  /// This book's or the reader's own speed, for time left (null: 230 wpm).
  double? _wpm;

  // V3-COMFORT.
  late final SleepTimer _sleep = SleepTimer(onExpire: _sleepExpired)..addListener(_onSleep);
  late final AutoAdvance _auto;

  /// The section End of chapter was set in.
  /// The chapter the sleep timer's "end of chapter" waits on.
  int? _sleepChapter;
  String? _backChip;
  (int, int, int)? _backTo;

  /// The place the chip returns to is later in the book than where the jump landed (arrow after the label).
  bool _backAhead = false;

  /// A new key per jump: a chip that already faded must show again, and each jump restarts its time.
  int _backSeq = 0;
  int? _sizeChip;
  // Search.
  bool _searching = false;
  final TextEditingController _searchText = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _query = '';
  List<int> _hits = const <int>[];
  int _hit = 0;
  bool _resultsOpen = true;
  int _searchSeq = 0;

  OpenedDoc get doc => widget.doc;
  ReadingDocument get reading => widget.reading;
  FormatModule get format => doc.format;

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider);
    WidgetsBinding.instance.addObserver(this);
    final Locator? at = widget.start ?? doc.resume;
    controller = ReaderController(reading, start: at?.resolveIn(reading));
    controller.addListener(_onPosition);
    _tracker = ref.read(trackerProvider);
    unawaited(
      _tracker.open(
        owner: this,
        fingerprint: doc.fingerprint,
        format: format.id,
        mode: 'reader',
        wordsBetween: reading.wordsBetween,
        startIndex: controller.globalIndex,
        fromLocator: at?.toJson(),
      ),
    );
    unawaited(
      _tracker.speeds(doc.fingerprint).then((Speeds s) {
        if (mounted) setState(() => _wpm = s.wpm);
      }),
    );
    _annotationSub = ref.read(libraryProvider).watchAnnotations(doc.fingerprint).listen((List<Annotation> a) {
      _annotations = a;
      _refreshMarks();
    });
    final ReadingPrefs prefs = ref.read(readingPrefsProvider);
    if (widget.ownsWindow) {
      if (prefs.keepScreenOn) unawaited(Platform.keepScreenOn(on: true));
      if (prefs.volumeKeys) unawaited(Platform.volumeKeys(on: true));
      if (prefs.brightness != null) {
        unawaited(Platform.setBrightness(prefs.brightness));
      }
    }
    _volumeSub = Platform.volumeKeyPresses.listen(_onVolumeKey);
    _auto = AutoAdvance(
      vsync: this,
      paged: prefs.layout == ReaderLayout.paged,
      scrollBy: controller.scrollBy,
      turn: () {
        if (controller.atEnd) return false;
        controller.turn(1);
        return true;
      },
      level: ComfortPrefs.level(ref.read(prefsProvider), 'reader'),
      seconds: ComfortPrefs.seconds(ref.read(prefsProvider)),
      onTick: _tracker.activity,
    )..addListener(_onAuto);
    if (widget.ownsWindow) unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_save(force: true));
    unawaited(_tracker.close(this));
    unawaited(_saveWords());
    _saveTimer?.cancel();
    _searchTimer?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    _hideTimer?.cancel();
    unawaited(_annotationSub?.cancel());
    unawaited(_volumeSub?.cancel());
    controller.removeListener(_onPosition);
    controller.dispose();
    _tts?.dispose();
    _auto.dispose();
    _sleep.dispose();
    if (widget.ownsWindow) {
      unawaited(Platform.keepScreenOn(on: false));
      unawaited(Platform.volumeKeys(on: false));
      unawaited(Platform.setBrightness(null));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      unawaited(_save(force: true));
    }
    // Android may end the app in the background without disposing the
    // reader: words left (for time-left estimates) are saved here too.
    if (state == AppLifecycleState.paused) unawaited(_saveWords());
  }

  // ------------------------------------------------------------ position

  /// The current place as a [Locator], for the toggle and for saving.
  Locator get here {
    final (int s, int b, int o) = controller.position;
    return Locator.inDocument(reading, s, b, o, length: math.min(24, reading.sections[s].blocks[b].text.length - o));
  }

  void _onPosition() {
    if (controller.position != _lastSaved) {
      _saveTimer?.cancel();
      _saveTimer = Timer(Motion.saveDelay, _save);
      _tracker.readerAt(controller.globalIndex, jump: _jumping);
      _jumping = false;
      final int? sleepChapter = _sleepChapter;
      if (sleepChapter != null &&
          reading.chapterAt(controller.globalIndex) > sleepChapter &&
          !(_tts?.playing ?? false)) {
        _sleep.chapterEnded();
      }
    }
    // The scaffold itself rebuilds only for what it lays out from the
    // selection; what shows the position (top bar, bottom bar, the pages'
    // footers) listens to the controller on its own.
    if (mounted && controller.selection != _selection) {
      _selection = controller.selection;
      setState(() {});
    }
  }

  (int, int)? _selection;

  /// For book insights' "Estimated time left". Static work on plain data in
  /// an isolate: counting a long book's words is not trivial.
  Future<void> _saveWords() async {
    final String text = reading.plainText;
    final int at = controller.globalIndex;
    final (int total, int left) = await Isolate.run(() => _countWords(text, at));
    await _tracker.words(doc.fingerprint, total: total, left: left);
  }

  static (int, int) _countWords(String text, int at) {
    final RegExp word = RegExp(r'\S+');
    final int total = word.allMatches(text).length;
    final int before = word.allMatches(text.substring(0, at.clamp(0, text.length))).length;
    return (total, total - before);
  }

  /// Moves somewhere not reached by reading.
  void _jump((int, int, int) to) {
    _jumping = true;
    controller.goTo(to);
  }

  String get _where {
    final String? page = _labelOn(controller.position, controller.lastVisible);
    if (page != null) return page;
    final int c = reading.chapterAt(controller.globalIndex);
    final String title = reading.chapters[c].title;
    return title.isNotEmpty ? title : '${reading.unitLabel} ${c + 1}';
  }

  /// Handed to Page view, which saves the place itself from here on.
  bool _handedOff = false;

  Future<void> _save({bool force = false}) async {
    if (!mounted && !force) return;
    // Before the start place is on screen, position is only where the reader
    // was asked to open (page 1 for a book with no place yet): not a place to
    // keep. A reader left behind for Page view must not write over its save.
    if (!controller.placed || _handedOff) return;
    final (int, int, int) at = controller.position;
    if (at == _lastSaved) return;
    _lastSaved = at;
    final double progress = _progressOf(at);
    await _library.savePosition(
      doc.fingerprint,
      locator: here.toJson(),
      progress: progress >= 0.995 ? 1 : progress,
      where: _where,
      mode: 'reader',
    );
  }

  @visibleForTesting
  Future<void> saveForTest() => _save();

  @visibleForTesting
  void toPageModeForTest() => _toPageMode();

  /// Back to Page view: the place is saved here once, then it is Page view's.
  void _toPageMode() {
    final Locator at = here;
    unawaited(_save(force: true));
    _handedOff = true;
    widget.onPageMode!(at);
  }

  int _global((int, int, int) at) => reading.sections[at.$1].blocks[at.$2].start + at.$3;

  /// "6 min left in chapter" for the page from [first] to [last], at this
  /// book's measured speed, else the reader's own (Insights), else v2's
  /// saved pace, else 230 wpm. "End of chapter" exactly when the page holds
  /// the chapter's last words (chapters from the TOC, `ReadingDocument.chapters`).
  String _timeLeft((int, int, int) first, (int, int, int) last) {
    final Document d = doc.record;
    final double wpm = _wpm ?? ((d.readMs > 60000 && d.readWords > 50) ? d.readWords / (d.readMs / 60000) : 230);
    final int from = _global(first);
    final String unit = reading.unitLabel.toLowerCase();
    if (reading.endsChapter(from, _global(last))) return 'End of $unit';
    final int min = math.max(1, (reading.wordsToChapterEnd(from) / math.max(60, wpm)).ceil());
    return '$min min left in $unit';
  }

  /// The chapter's title, else the section's, else the book's.
  String _runningHead((int, int, int) at) {
    final String chapter = reading.chapters[reading.chapterAt(_global(at))].title;
    if (chapter.isNotEmpty) return chapter;
    if (reading.sections[at.$1].title.isNotEmpty) return reading.sections[at.$1].title;
    return reading.title.isEmpty ? doc.ref.name : reading.title;
  }

  // ------------------------------------------------------------ marks

  ReadingTheme get _theme => readingThemeOf(context, ref.read(readingPrefsProvider), ref.read(settingsProvider));

  (int, int)? _range(Annotation a) {
    final Locator l = Locator.fromJson(a.locator);
    final (int s, int b, int o) = l.resolveIn(reading);
    final int from = reading.sections[s].blocks[b].start + o;
    final int len = l.length > 0 ? l.length : math.max(1, l.exact.length);
    return (from, math.min(from + len, reading.plainText.length));
  }

  void _refreshMarks() {
    if (!mounted) return;
    final ReadingTheme theme = _theme;
    final List<Mark> marks = <Mark>[
      for (final Annotation a in _annotations)
        if (a.kind == 'highlight')
          if (_range(a) case final (int, int) r)
            Mark(
              id: a.id,
              from: r.$1,
              to: r.$2,
              color: theme.highlights[(a.color ?? 0).clamp(0, 3)],
              note: a.note != null,
            ),
      if (_searching)
        for (int i = 0; i < _hits.length; i++)
          Mark(
            id: -1 - i,
            from: _hits[i],
            to: _hits[i] + _query.length,
            color: theme.handle.withValues(alpha: i == _hit ? 0.55 : 0.25),
          ),
    ];
    controller.setMarks(marks);
    setState(() {});
  }

  Annotation? _highlightOver((int, int) sel) {
    for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'highlight')) {
      final (int, int)? r = _range(a);
      if (r != null && r.$1 < sel.$2 && r.$2 > sel.$1) return a;
    }
    return null;
  }

  String _labelFor(int global) {
    final (int s, int b, int o) = reading.positionOfIndex(global);
    final String pct = '${(_progressOf((s, b, o)) * 100).round()}%';
    final String? page = _labelAt(s, b, o);
    if (page != null) return page;
    final int c = reading.chapterAt(global);
    final String title = reading.chapters[c].title;
    final String short = title.replaceFirst(RegExp('^${reading.unitLabel} ', caseSensitive: false), '');
    return '${title.isEmpty ? '${reading.unitLabel.substring(0, math.min(3, reading.unitLabel.length))}. ${c + 1}' : (short.length < 6 ? 'Ch. $short' : title)} · $pct';
  }

  Future<int> _addHighlight((int, int) sel, int color) async {
    final (int s, int b, int o) = reading.positionOfIndex(sel.$1);
    final Locator l = Locator.inDocument(reading, s, b, o, length: sel.$2 - sel.$1);
    return ref
        .read(libraryProvider)
        .addAnnotation(
          AnnotationsCompanion.insert(
            fingerprint: doc.fingerprint,
            kind: 'highlight',
            color: Value<int?>(color),
            locator: l.toJson(),
            quote: Value<String>(reading.plainText.substring(sel.$1, sel.$2).trim()),
            label: Value<String>(_labelFor(sel.$1)),
            progress: Value<double>(_progressOf((s, b, o))),
            mode: const Value<String>('reader'),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<void> _highlight(int color) async {
    final (int, int)? sel = controller.selection;
    if (sel == null) return;
    final Annotation? over = _highlightOver(sel);
    if (over != null) {
      await ref.read(libraryProvider).updateAnnotation(over.id, color: color);
    } else {
      await _addHighlight(sel, color);
    }
    if (mounted) setState(() {});
  }

  Future<void> _note() async {
    final (int, int)? sel = controller.selection;
    if (sel == null) return;
    final Annotation? over = _highlightOver(sel);
    final int id = over?.id ?? await _addHighlight(sel, 0);
    if (!mounted) return;
    _clearSelection();
    await _editNote(id);
  }

  Future<void> _editNote(int id) async {
    final AppDatabase db = ref.read(databaseProvider);
    final Annotation? a = await (db.select(db.annotations)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (a == null || !mounted) return;
    final String? text = await showNoteSheet(
      context,
      quote: a.quote,
      color: _theme.highlights[(a.color ?? 0).clamp(0, 3)],
      initial: a.note,
      onDelete: () async {
        await ref.read(libraryProvider).deleteAnnotation(a.id);
        if (mounted) {
          AppSnackbar.undo(context, 'Highlight removed', () => ref.read(libraryProvider).restoreAnnotation(a));
        }
      },
    );
    if (text == null) return;
    await ref.read(libraryProvider).updateAnnotation(a.id, note: text.isEmpty ? null : text, clearNote: text.isEmpty);
  }

  /// Board 6, V5: a highlight tapped. Note, colour, copy, share as card, delete.
  Future<void> _highlightMenu(int id, Offset at) async {
    final Annotation? a = _annotations.where((Annotation x) => x.id == id).firstOrNull;
    if (a == null) return;
    final String? v = await showAppMenu<String>(
      context: context,
      at: at,
      entries: <AppMenuEntry<String>>[
        AppMenuEntry<String>(value: 'note', label: a.note == null ? 'Add note' : 'Edit note', icon: AppIcons.editNote),
        const AppMenuEntry<String>(value: 'colour', label: 'Change colour', icon: AppIcons.palette),
        const AppMenuEntry<String>(value: 'copy', label: 'Copy', icon: AppIcons.copy),
        const AppMenuEntry<String>(value: 'card', label: 'Share as card', icon: AppIcons.image),
        const AppMenuEntry<String>.divider(),
        const AppMenuEntry<String>(value: 'delete', label: 'Delete highlight', icon: AppIcons.delete, danger: true),
      ],
    );
    if (!mounted) return;
    switch (v) {
      case 'note':
        await _editNote(a.id);
      case 'colour':
        final int? colour = await showAppMenu<int>(
          context: context,
          at: at,
          entries: <AppMenuEntry<int>>[
            for (final HighlightColor h in HighlightColor.values)
              AppMenuEntry<int>(value: h.index, label: h.label, icon: AppIcons.palette, selected: a.color == h.index),
          ],
        );
        if (colour != null) await ref.read(libraryProvider).updateAnnotation(a.id, color: colour);
      case 'copy':
        await copyText(a.quote);
        if (mounted) AppSnackbar.info(context, 'Copied');
      case 'card':
        await _shareCard(a.quote, a.label);
      case 'delete':
        await ref.read(libraryProvider).deleteAnnotation(a.id);
        if (mounted) {
          AppSnackbar.undo(context, 'Highlight removed', () => ref.read(libraryProvider).restoreAnnotation(a));
        }
    }
  }

  Future<void> _shareCard(String quote, String location) => showCardEditor(
    context,
    CardContent(
      quote: quote.trim(),
      title: reading.title.isEmpty ? doc.ref.name : reading.title,
      author: reading.author,
      location: location,
      fingerprint: doc.fingerprint,
      format: format,
    ),
  );

  /// The selection toolbar's More: Share as card, Read aloud from here,
  /// Search in book.
  Future<void> _selectionMore(BuildContext anchor, (int, int) sel) async {
    final String text = controller.selectedText;
    final String? v = await showAppMenu<String>(
      context: context,
      anchorContext: anchor,
      entries: <AppMenuEntry<String>>[
        const AppMenuEntry<String>(value: 'card', label: 'Share as card', icon: AppIcons.image),
        if (format.tts)
          const AppMenuEntry<String>(value: 'aloud', label: 'Read aloud from here', icon: AppIcons.readAloud),
        if (format.search) const AppMenuEntry<String>(value: 'search', label: 'Search in book', icon: AppIcons.search),
      ],
    );
    if (!mounted) return;
    switch (v) {
      case 'card':
        _clearSelection();
        await _shareCard(text, _labelFor(sel.$1));
      case 'aloud':
        await _readAloud(from: sel.$1);
      case 'search':
        _clearSelection();
        _openSearch();
        _searchText.text = text;
        _search(text);
    }
  }

  void _clearSelection() {
    controller.clearSelection();
    setState(() => _selectionRects = const <Rect>[]);
  }

  // ------------------------------------------------------------ bookmarks

  Annotation? get _bookmarkHere {
    final int a = controller.globalIndex;
    final (int, int, int) l = controller.lastVisible;
    final int b = l.$1 < reading.sections.length && l.$2 < reading.sections[l.$1].blocks.length
        ? reading.sections[l.$1].blocks[l.$2].start + l.$3
        : a;
    for (final Annotation x in _annotations.where((Annotation x) => x.kind == 'bookmark')) {
      final (int, int)? r = _range(x);
      if (r != null && r.$1 >= a && r.$1 <= math.max(a, b)) return x;
    }
    return null;
  }

  Future<void> _toggleBookmark() async {
    final Annotation? existing = _bookmarkHere;
    if (existing != null) {
      await ref.read(libraryProvider).deleteAnnotation(existing.id);
      if (mounted) {
        AppSnackbar.undo(context, 'Bookmark removed', () => ref.read(libraryProvider).restoreAnnotation(existing));
      }
      return;
    }
    final Locator l = here;
    await ref
        .read(libraryProvider)
        .addAnnotation(
          AnnotationsCompanion.insert(
            fingerprint: doc.fingerprint,
            kind: 'bookmark',
            locator: l.toJson(),
            quote: Value<String>(_snippet(controller.globalIndex)),
            label: Value<String>(_where),
            progress: Value<double>(_progressOf(controller.position)),
            mode: const Value<String>('reader'),
            createdAt: DateTime.now(),
          ),
        );
    if (mounted) AppSnackbar.info(context, 'Bookmarked $_where');
  }

  String _snippet(int global) {
    final String t = reading.plainText;
    final int end = math.min(t.length, global + 60);
    return '${t.substring(global.clamp(0, t.length), end).replaceAll('\n', ' ').trim()}…';
  }

  // ------------------------------------------------------------ chrome

  void _toggleChrome() {
    if (_searching) return;
    setState(() => _chrome = !_chrome);
    unawaited(SystemChrome.setEnabledSystemUIMode(_chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky));
    _armAutoHide();
  }

  /// Chrome auto-hides after 4s only while read aloud plays.
  void _armAutoHide() {
    _hideTimer?.cancel();
    if (_chrome && (_tts?.playing ?? false)) {
      _hideTimer = Timer(Motion.chromeAutoHide, () {
        if (mounted && _chrome) _toggleChrome();
      });
    }
  }

  void _onLink(String href) {
    if (RegExp(r'^[a-z]+:', caseSensitive: false).hasMatch(href)) {
      unawaited(Platform.openUrl(href));
      return;
    }
    final (int, int)? target = reading.anchors[href] ?? reading.anchors[href.split('#').first];
    if (target == null) return;
    _jumpWithBack((target.$1, target.$2, 0));
  }

  String _backText((int, int, int) from) {
    final int? page = reading.sections[from.$1].blocks[from.$2].source?.page;
    return page == null ? 'Go back' : 'Go back to page $page';
  }

  void _jumpWithBack((int, int, int) to) {
    // While the chip shows (a scrubber drag jumps on every tick), "back" stays the place the jump began from.
    final (int, int, int) from = _backChip != null ? (_backTo ?? controller.position) : controller.position;
    _jump(to);
    setState(() {
      _backAhead = _global(from) > _global(to);
      _backTo = from;
      _backChip = _backText(from);
      _backSeq++;
    });
  }

  /// Each source page's text, as global character offsets (start, end), from the blocks that begin on it.
  late final Map<int, (int, int)> _pageSpans = () {
    final Map<int, (int, int)> m = <int, (int, int)>{};
    for (final Section s in reading.sections) {
      for (final Block b in s.blocks) {
        final int? p = b.source?.page;
        if (p == null) continue;
        final (int, int)? o = m[p];
        m[p] = (o == null ? b.start : math.min(o.$1, b.start), math.max(o?.$2 ?? 0, b.start + b.text.length));
      }
    }
    return m;
  }();

  /// Reading progress at [at]: from the source page when the document has pages (the same formula as Page view,
  /// so one place is one percent in both modes), else the share of the text before it.
  double _progressOf((int, int, int) at) {
    final double text = reading.progressAt(at.$1, at.$2, at.$3);
    final int? pages = _sourcePages;
    final Block block = reading.sections[at.$1].blocks[at.$2];
    final SourceRef? src = block.source;
    if (pages == null || src == null) return text;
    final int page = src.locate(at.$3).$1;
    final (int, int)? span = _pageSpans[page];
    final double within = span == null || span.$2 <= span.$1
        ? 0
        : ((block.start + at.$3 - span.$1) / (span.$2 - span.$1)).clamp(0.0, 1.0);
    return pageProgress(page, pages, within, atEnd: text >= 0.999 || (at == controller.position && _endOnScreen));
  }

  /// The last block of the book is on screen, and nothing of it is left to turn to.
  bool get _endOnScreen {
    final ReaderController c = controller;
    final int lastS = reading.sections.length - 1;
    final (int, int, int) lv = c.lastVisible;
    final int lastB = reading.sections[lastS].blocks.length - 1;
    if (lv.$1 != lastS || lv.$2 != lastB) return false;
    return c.position.$1 == lastS && c.position.$2 == lastB ||
        (c.layoutComplete && c.totalPages > 1 && c.globalPage >= c.totalPages - 1);
  }

  /// The place at scrubber fraction [v]: the start of a page when there are pages.
  (int, int, int) _atFraction(double v) {
    final int? pages = _sourcePages;
    if (pages == null) return reading.positionAt(v);
    return Locator.fromPage(reading, (v * pages).floor().clamp(0, pages - 1) + 1, 0) ?? reading.positionAt(v);
  }

  /// The last source page, when the format has pages to name; null otherwise.
  late final int? _sourcePages = () {
    final String? Function(SourceRef)? label = widget.pageLabel;
    if (label == null) return null;
    int? last;
    for (final Section s in reading.sections) {
      for (final Block b in s.blocks) {
        final SourceRef? src = b.source;
        if (src != null && label(src) != null) last = math.max(last ?? 0, src.lastPage);
      }
    }
    return last;
  }();

  /// "Go to": a source page when there are pages, else a percent.
  Future<void> _goTo() async {
    final int? pages = _sourcePages;
    final int? here = pages == null
        ? (controller.progress * 100).round()
        : _screenPage(controller.position, controller.lastVisible);
    final int? v = await showGoToSheet(context, pages: pages, current: here, noun: _pageNoun.toLowerCase());
    if (v == null || !mounted) return;
    final (int, int, int) to = pages == null
        ? reading.positionAt(v / 100)
        : Locator.fromPage(reading, v, 0) ?? reading.positionAt((v - 1) / pages);
    _jumpWithBack(to);
  }

  /// The page label under character [o] of a block: a paragraph that runs onto the next page is on that page
  /// there (Go to 100 lands mid-paragraph, and the label said 99).
  String? _labelAt(int s, int b, int o) {
    final SourceRef? src = reading.sections[s].blocks[b].source;
    final String? Function(SourceRef)? label = widget.pageLabel;
    if (src == null || label == null) return null;
    final int page = src.locate(o).$1;
    return label(page == src.page ? src : SourceRef(page: page));
  }

  /// A screen's page label: the first PDF page that starts on it, else the page its first line is on. Go to 16
  /// lands on the screen where p. 16 begins, often under the last line of p. 15: that screen is p. 16.
  String? _labelOn((int, int, int) first, (int, int, int) last) {
    final int? p = _screenPage(first, last);
    if (p == null || p == _pageAt(first)) return _labelAt(first.$1, first.$2, first.$3);
    return widget.pageLabel?.call(SourceRef(page: p));
  }

  /// The source page a screen from [first] to [last] counts as (see [_labelOn]).
  int? _screenPage((int, int, int) first, (int, int, int) last) {
    final int? p0 = _pageAt(first), p1 = _pageAt(last);
    if (p0 == null || p1 == null || p1 <= p0 || _startsPage(first, p0)) return p0;
    return p0 + 1;
  }

  /// "Page" or "Slide", from the format's own label.
  String get _pageNoun {
    final String? sample = widget.pageLabel?.call(const SourceRef(page: 1));
    return sample != null && sample.toLowerCase().startsWith('slide') ? 'Slide' : 'Page';
  }

  int? _pageAt((int, int, int) at) => reading.sections[at.$1].blocks[at.$2].source?.locate(at.$3).$1;

  /// Whether the character at [at] is the first of source page [page] (the one before it is on another page).
  bool _startsPage((int, int, int) at, int page) {
    final (int s, int b, int o) = at;
    if (o > 0) return _pageAt((s, b, o - 1)) != page;
    final (int, int)? prev = b > 0
        ? (s, b - 1)
        : s > 0 && reading.sections[s - 1].blocks.isNotEmpty
        ? (s - 1, reading.sections[s - 1].blocks.length - 1)
        : null;
    if (prev == null) return true;
    final int len = reading.sections[prev.$1].blocks[prev.$2].text.length;
    return _pageAt((prev.$1, prev.$2, len == 0 ? 0 : len - 1)) != page;
  }

  void _fontStep(int step) {
    final ReadingPrefs p = ref.read(readingPrefsProvider);
    final int i = (ReadingPrefs.sizes.indexOf(p.size) + step).clamp(0, ReadingPrefs.sizes.length - 1);
    ref.read(readingPrefsProvider.notifier).update((ReadingPrefs x) => x.copyWith(size: ReadingPrefs.sizes[i]));
    setState(() => _sizeChip = ReadingPrefs.sizes[i].round());
  }

  // ------------------------------------------------------------ read aloud

  // ------------------------------------------------------------ comfort

  /// Paged: a page turn. Scrolling: 90% of a screen over 280 ms. Inverted
  /// in Settings › Controls.
  void _onVolumeKey(int d) {
    final ReadingPrefs p = ref.read(readingPrefsProvider);
    final int dir = p.volumeInvert ? -d : d;
    p.layout == ReaderLayout.scroll
        ? controller.scrollScreen(ComfortSpec.volumeScrollFraction * dir)
        : controller.turn(dir);
    _tracker.activity();
  }

  void _sleepExpired() {
    if (_tts?.playing ?? false) unawaited(_tts!.toggle());
    if (_auto.running) _auto.pause();
  }

  void _onSleep() {
    if (!_sleep.chapter) {
      _sleepChapter = null;
    } else {
      final (int, int)? spoken = _tts?.current;
      _sleepChapter ??= reading.chapterAt(spoken == null ? controller.globalIndex : spoken.$1);
    }
  }

  void _onAuto() {
    final SharedPreferences p = ref.read(prefsProvider);
    unawaited(ComfortPrefs.setLevel(p, 'reader', _auto.level));
    unawaited(ComfortPrefs.setSeconds(p, _auto.seconds));
    // The screen stays on while it runs, even with Keep screen on off.
    if (!ref.read(readingPrefsProvider).keepScreenOn) unawaited(Platform.keepScreenOn(on: _auto.running));
    if (mounted) setState(() {});
  }

  /// "Chapter 3 · about 6 min left", at read-aloud pace if it is playing.
  String _chapterLeft() {
    final int from = controller.globalIndex;
    final int c = reading.chapterAt(from);
    final int words = reading.wordsToChapterEnd(from);
    final double wpm = (_tts?.active ?? false) ? 160 * (_tts?.rate ?? 1) : (_wpm ?? 230);
    final String title = reading.chapters[c].title;
    final String name = title.isEmpty ? '${reading.unitLabel} ${c + 1}' : title;
    return '$name · about ${math.max(1, (words / wpm).ceil())} min left';
  }

  Future<void> _openSleep() => showSleepTimerSheet(
    context,
    _sleep,
    chapterLeft: _chapterLeft(),
    readAloud: !_auto.enabled || (_tts?.active ?? false),
  );

  Future<void> _openComfort() =>
      showComfortSheet(context, auto: _auto, timer: _sleep, onSleep: () => unawaited(_openSleep()));

  /// The headphones button: asks first (unless already reading aloud), so a
  /// book never starts out loud by surprise.
  Future<void> _confirmReadAloud() async {
    if (!(_tts?.active ?? false) && !await confirmReadAloud(context)) return;
    if (mounted) await _readAloud();
  }

  Future<void> _readAloud({int? from}) async {
    final ReadAloud tts = _tts ??= ReadAloud(reading, volume: () => _sleep.volume)..addListener(_onTts);
    final ReadingPrefs p = ref.read(readingPrefsProvider);
    if (p.ttsVoice != null) await Platform.setVoice(p.ttsVoice);
    await tts.start(from ?? controller.globalIndex, speed: p.ttsRate);
    if (!mounted) return;
    _clearSelection();
    _armAutoHide();
  }

  void _onTts() {
    final ReadAloud? t = _tts;
    if (t == null) return;
    controller.setSpoken(t.active ? t.current : null);
    _tracker.listening(on: t.playing);
    // While read aloud plays, the volume keys set the volume.
    unawaited(Platform.volumeKeys(on: ref.read(readingPrefsProvider).volumeKeys && !t.playing));
    final (int, int)? spoken = t.current;
    final int? sleepChapter = _sleepChapter;
    if (sleepChapter != null && spoken != null && reading.chapterAt(spoken.$1) > sleepChapter) {
      _sleep.chapterEnded();
    }
    if (t.error != null && mounted) {
      AppSnackbar.error(context, t.error!);
      t.error = null;
    }
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------ search

  Timer? _searchTimer;

  static const int _maxHits = 500;

  /// '500+' once the scan stopped at its cap.
  String get _hitCount => _hits.length >= _maxHits ? '$_maxHits+' : '${_hits.length}';

  /// Typing: the scan waits for a pause (the first query lower-cases the text
  /// once; after that a scan is an indexOf loop, capped at 500 hits).
  void _searchTyped(String q) {
    _searchTimer?.cancel();
    _searchTimer = Timer(Motion.searchDelay, () => _search(q));
  }

  void _search(String q) {
    _searchTimer?.cancel();
    final String needle = foldCase(q.trim());
    final String hay = reading.lowerText;
    final List<int> hits = <int>[];
    if (needle.length >= 2) {
      int from = 0;
      while (hits.length < _maxHits) {
        final int at = hay.indexOf(needle, from);
        if (at < 0) break;
        hits.add(at);
        from = at + needle.length;
      }
    }
    final int here0 = controller.globalIndex;
    setState(() {
      _query = needle;
      _hits = hits;
      // The hit nearest the place: the first one from here on, else the last one before it.
      _searchSeq++;
      final int next = hits.indexWhere((int h) => h >= here0);
      _hit = hits.isEmpty ? 0 : (next < 0 ? hits.length - 1 : next);
    });
    _refreshMarks();
    if (hits.isNotEmpty) {
      _jumping = true;
      controller.goToIndex(hits[_hit]);
    }
  }

  void _step(int d) {
    if (_hits.isEmpty) return;
    setState(() => _hit = (_hit + d) % _hits.length);
    _refreshMarks();
    _jumping = true;
    controller.goToIndex(_hits[_hit]);
  }

  /// The keyboard opens once, here: the field has no autofocus, so nothing else can bring it back.
  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _searchTimer?.cancel();
    dismissKeyboard();
    _searchText.clear();
    setState(() {
      _searching = false;
      _hits = const <int>[];
      _query = '';
    });
    _refreshMarks();
  }

  // ------------------------------------------------------------ sheets

  Future<void> _contents({int tab = 0}) async {
    final List<Annotation> marks = _annotations;
    final (int, int, int) at = controller.position;
    // One contents for the document, whichever mode shows it.
    final List<(String, int, (int, int, int))> entries = <(String, int, (int, int, int))>[
      if (widget.contents != null)
        for (final (String t, int level, Locator l) in widget.contents!) (t, level, l.resolveIn(reading))
      else
        for (final TocEntry t in reading.toc) (t.title, t.level, (t.section, t.block, 0)),
    ];
    int current = -1;
    for (int i = 0; i < entries.length; i++) {
      final (int s, int b, int _) = entries[i].$3;
      if (s < at.$1 || (s == at.$1 && b <= at.$2)) current = i;
    }
    await showReaderSheet<void>(context, heightFactor: 0.9, (BuildContext ctx) {
      void go((int, int, int) to) {
        Navigator.of(ctx).pop();
        _jump(to);
      }

      MarkRow row(Annotation a) => MarkRow(
        annotation: a,
        label: a.label.split(' · ').first,
        where: a.kind == 'bookmark' ? '${(a.progress * 100).round()}%' : a.label,
        onTap: () {
          final Locator l = Locator.fromJson(a.locator);
          go(l.resolveIn(reading));
        },
      );
      return ContentsSheet(
        title: reading.title.isEmpty ? doc.ref.name : reading.title,
        theme: _theme,
        initialTab: tab,
        toc: <TocRow>[
          for (int i = 0; i < entries.length; i++)
            TocRow(
              title: entries[i].$1,
              level: entries[i].$2,
              where: _whereOf(entries[i].$3),
              current: i == current,
              onTap: () => go(entries[i].$3),
            ),
        ],
        bookmarks: <MarkRow>[for (final Annotation a in marks.where((Annotation a) => a.kind == 'bookmark')) row(a)],
        highlights: <MarkRow>[for (final Annotation a in marks.where((Annotation a) => a.kind == 'highlight')) row(a)],
      );
    });
  }

  /// "p. 12" where the document has pages, else "34%".
  String _whereOf((int, int, int) at) {
    final String? page = _labelAt(at.$1, at.$2, at.$3);
    return page ?? '${(_progressOf(at) * 100).round()}%';
  }

  Future<void> exportHighlights() async {
    final List<Annotation> hl = _annotations.where((Annotation a) => a.kind == 'highlight').toList()
      ..sort((Annotation a, Annotation b) => a.progress.compareTo(b.progress));
    final String title = reading.title.isEmpty ? doc.ref.name : reading.title;
    final StringBuffer md = StringBuffer('# $title\n');
    if (reading.author != null) md.write('\n*${reading.author}*\n');
    for (final Annotation a in hl) {
      md.write('\n> ${a.quote.replaceAll('\n', '\n> ')}\n\n${a.label}\n');
      if (a.note != null) md.write('\n${a.note}\n');
    }
    await Platform.shareText(md.toString(), subject: 'Highlights from $title');
  }

  Future<void> bookInfo() async {
    final List<Annotation> hl = _annotations.where((Annotation a) => a.kind == 'highlight').toList();
    final int notes = hl.where((Annotation a) => a.note != null).length;
    final String title = reading.title.isEmpty ? doc.ref.name : reading.title;
    await showBookInfo(
      context,
      cover: CoverArt(
        title: title,
        author: reading.author,
        fingerprint: doc.fingerprint,
        format: format,
        width: 64,
        height: 92,
      ),
      title: title,
      author: reading.author,
      facts: <(String, String)>[
        ('Location', ''),
        ('Size', '${Files.size(doc.ref.size)} · ${Formats.labelOf(doc.ref.name)}'),
        ('${reading.unitLabel}s', '${reading.chapters.length}'),
        ('Progress', '${(_progressOf(controller.position) * 100).round()}% · $_where'),
        ('Highlights', '${hl.length}${notes > 0 ? ' · $notes ${notes == 1 ? 'note' : 'notes'}' : ''}'),
        ('Added', Files.when(doc.record.addedAt.millisecondsSinceEpoch)),
      ],
      highlights: hl.length,
      ref: doc.ref,
      onExport: exportHighlights,
    );
  }

  Future<void> _overflow(BuildContext anchor) async {
    final String? choice = await showAppMenu<String>(
      context: context,
      anchorContext: anchor,
      entries: <AppMenuEntry<String>>[
        if (format.search) const AppMenuEntry<String>(value: 'search', label: 'Search in book', icon: AppIcons.search),
        const AppMenuEntry<String>(value: 'info', label: 'Book info', icon: AppIcons.info),
        const AppMenuEntry<String>(value: 'goto', label: 'Go to…', icon: AppIcons.pinDrop),
        if (format.annotations)
          const AppMenuEntry<String>(value: 'export', label: 'Export highlights', icon: AppIcons.fileExport),
        kInsightsEntry,
        const AppMenuEntry<String>(value: 'sleep', label: 'Sleep timer', icon: AppIcons.bedtime),
        AppMenuEntry<String>(
          value: 'auto',
          label: ref.read(readingPrefsProvider).layout == ReaderLayout.paged ? 'Auto page turn' : 'Auto-scroll',
          icon: AppIcons.autoplay,
          switchValue: _auto.enabled,
        ),
        const AppMenuEntry<String>(value: 'share', label: 'Share file', icon: AppIcons.share),
        const AppMenuEntry<String>.divider(),
        AppMenuEntry<String>(
          value: 'other',
          label: 'Open in another app',
          icon: AppIcons.openInNew,
          subtitle: widget.approximate ? 'Rendered approximately' : null,
        ),
      ],
    );
    switch (choice) {
      case 'search':
        _openSearch();
      case 'info':
        await bookInfo();
      case 'goto':
        await _goTo();
      case 'export':
        await exportHighlights();
      case 'insights':
        if (mounted) await showDocInsights(context, doc);
      case 'sleep':
        await _openSleep();
      case 'auto':
        await _openComfort();
      case 'share':
        await Platform.shareFile(doc.ref.uri, doc.ref.mime);
      case 'other':
        await Platform.openWith(doc.ref.uri, doc.ref.mime);
    }
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    // Only what the page is built from: a voice or brightness change does not
    // rebuild the reader.
    ref.watch(
      readingPrefsProvider.select(
        (ReadingPrefs p) =>
            (p.theme, p.font, p.size, p.lineHeight, p.margin, p.justify, p.hyphenate, p.layout, p.pageTurn),
      ),
    );
    ref.watch(settingsProvider.select((AppSettings s) => s.family));
    final ReadingPrefs prefs = ref.read(readingPrefsProvider);
    final ReadingTheme theme = readingThemeOf(context, prefs, ref.read(settingsProvider));
    ref.listen<ReadingPrefs>(readingPrefsProvider, (ReadingPrefs? a, ReadingPrefs b) {
      if (a?.theme != b.theme) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _refreshMarks());
      }
      if (a?.volumeKeys != b.volumeKeys) {
        unawaited(Platform.volumeKeys(on: b.volumeKeys));
      }
      if (a?.keepScreenOn != b.keepScreenOn) {
        unawaited(Platform.keepScreenOn(on: b.keepScreenOn));
      }
      if (a?.layout != b.layout) {
        // Paged turns on a timer; scrolling moves continuously.
        _auto
          ..pause()
          ..paged = b.layout == ReaderLayout.paged;
        if (_auto.enabled) _auto.play();
      }
    });
    // Spreads on tablets in landscape only; reflowable text stays one page
    // on phones, even turned sideways (board 6, V7).
    final bool wide = SizeClass.of(context) == SizeClass.expanded && MediaQuery.sizeOf(context).shortestSide >= 600;
    final ReaderStyle style = ReaderStyle.of(
      prefs,
      theme,
      book: format == Formats.epub || format == Formats.pdf,
      mono: reading.mono,
    );
    final ReadAloud? tts = _tts;
    final bool selecting = controller.selection != null && _selectionRects.isNotEmpty;

    return PopScope(
      // Back closes a selection or search first, then leaves the book.
      canPop: !selecting && !_searching,
      onPopInvokedWithResult: (bool did, Object? _) {
        if (did) return;
        if (selecting) return _clearSelection();
        if (_searching) return searchBack(context, _closeSearch);
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: theme.paper.computeLuminance() > 0.4 && !_chrome || (!c.isDark && _chrome)
            ? SystemUiOverlayStyle.dark
            : SystemUiOverlayStyle.light,
        child: Scaffold(
          // The page keeps its size under the keyboard: a shorter body would re-paginate the book under a
          // sheet (Go to, notes), and again when the keyboard closes. Sheets lift themselves over it.
          resizeToAvoidBottomInset: false,
          backgroundColor: theme.paper,
          body: Stack(
            children: <Widget>[
              Positioned.fill(
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.background),
                  color: theme.paper,
                  child: RepaintBoundary(
                    child: Listener(
                      // A touch on the page pauses auto-scroll (with a hint)
                      // and restarts a fading sleep timer.
                      onPointerDown: (_) {
                        if (_auto.running) _auto.pause(byTouch: true);
                        _sleep.touched();
                      },
                      child: TrackActivity(
                        child: ReaderView(
                          controller: controller,
                          style: style,
                          layoutMode: prefs.layout,
                          pageTurn: prefs.pageTurn.effective(reduced: Motion.reduced(context)),
                          columns: wide && prefs.layout == ReaderLayout.paged ? 2 : 1,
                          layoutCache: widget.layoutCache,
                          onCentreTap: _toggleChrome,
                          onLink: _onLink,
                          onMarkTap: (int id, Offset at) => id >= 0 ? _highlightMenu(id, at) : null,
                          onSelection: (List<Rect> r) => setState(() => _selectionRects = r),
                          onFontStep: _fontStep,
                          runningHead: _runningHead,
                          footer: ((int, int, int) at, (int, int, int) last) {
                            final String? page = _labelOn(at, last);
                            final String pct = '${(_progressOf(at) * 100).round()}%';
                            return (page == null ? pct : '$page · $pct', _timeLeft(at, last));
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // A note rides with the chrome, under the top bar, so it never
              // sits on the text while reading.
              if (widget.overlay != null)
                Positioned(
                  top: MediaQuery.paddingOf(context).top + 64 + Space.sm,
                  left: Space.screen,
                  right: Space.screen,
                  child: IgnorePointer(
                    ignoring: !_chrome,
                    child: AnimatedSlide(
                      offset: _chrome ? Offset.zero : const Offset(0, -0.25),
                      duration: Motion.of(context, Motion.chromeToggle),
                      curve: Motion.decelerate,
                      child: AnimatedOpacity(
                        opacity: _chrome ? 1 : 0,
                        duration: Motion.of(context, Motion.chromeToggle),
                        curve: Motion.decelerate,
                        child: widget.overlay,
                      ),
                    ),
                  ),
                ),
              SearchStepper(
                visible: _searching && _hits.isNotEmpty,
                onPrevious: () => _step(-1),
                onNext: () => _step(1),
              ),
              SearchResultsPanel(
                visible: _searching && _query.length >= 2,
                summary: _summary,
                count: _hits.length,
                current: _hit,
                session: _searchSeq,
                open: _resultsOpen,
                onToggle: () => setState(() => _resultsOpen = !_resultsOpen),
                itemBuilder: _hitRow,
              ),
              // Top chrome, or the search bar.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ChromeSwitch(
                  showAlternate: _searching,
                  alternate: SearchHeader(
                    hint: 'Search in book',
                    controller: _searchText,
                    focusNode: _searchFocus,
                    onChanged: _searchTyped,
                    onClose: _closeSearch,
                  ),
                  primary: ChromeSlide(
                    visible: _chrome,
                    child: ListenableBuilder(
                      listenable: controller,
                      builder: (BuildContext context, Widget? _) {
                        final Annotation? bookmark = _bookmarkHere;
                        return ReaderTopBar(
                          title: reading.title.isEmpty ? doc.ref.name : reading.title,
                          onBack: () => Navigator.of(context).maybePop(),
                          toggle: widget.onPageMode == null
                              ? null
                              : ModeToggle(
                                  reader: true,
                                  pageIcon: widget.pageIcon,
                                  onChanged: (bool r) => r ? null : _toPageMode(),
                                ),
                          actions: <Widget>[
                            if (format.annotations && widget.onPageMode == null)
                              AppIconButton(
                                icon: bookmark != null ? AppIcons.bookmark : AppIcons.bookmarkAdd,
                                fill: bookmark != null,
                                active: bookmark != null,
                                semanticLabel: bookmark != null ? 'Remove bookmark' : 'Bookmark this page',
                                onPressed: _toggleBookmark,
                              ),
                            Builder(
                              builder: (BuildContext b) => AppIconButton(
                                icon: AppIcons.moreHoriz,
                                semanticLabel: 'More options',
                                onPressed: () => _overflow(b),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              // Bottom chrome.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ChromeSwitch(
                  showAlternate: _searching,
                  fromTop: false,
                  alternate: const SizedBox.shrink(),
                  primary: ChromeSlide(
                    visible: _chrome && !(tts?.active ?? false),
                    fromTop: false,
                    child: ListenableBuilder(
                      listenable: controller,
                      builder: (BuildContext context, Widget? _) {
                        final Annotation? bookmark = _bookmarkHere;
                        final int chapter = reading.chapterAt(controller.globalIndex);
                        return ReaderBottomBar(
                          // The label line and the icon row are 48 dp targets with their own air: little padding
                          // above and none below (the bar still clears the system navigation).
                          padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 0),
                          children: <Widget>[
                            BarLabels(
                              onTap: _goTo,
                              page: _sourcePages == null
                                  ? null
                                  : _screenPage(controller.position, controller.lastVisible),
                              pages: _sourcePages,
                              noun: _pageNoun,
                              percent: (_progressOf(controller.position) * 100).round(),
                              unit: reading.unitLabel,
                              chapter: chapter + 1,
                              chapters: reading.chapters.length,
                            ),
                            PageScrubber(
                              value: _progressOf(controller.position),
                              tick: _progressOf(controller.position),
                              label: (double v) {
                                // At rest the bubble names the screen's page, as the bar does; a drag names the
                                // page it would land on.
                                final bool here = v == _progressOf(controller.position);
                                final (int ss, int sb, int so) = here ? controller.position : _atFraction(v);
                                final int at = reading.chapterAt(_global((ss, sb, so)));
                                final String t = reading.chapters[at].title;
                                final String title = t.isEmpty ? '${reading.unitLabel} ${at + 1}' : t;
                                final String? page = here
                                    ? _labelOn(controller.position, controller.lastVisible)
                                    : _labelAt(ss, sb, so);
                                return page == null ? title : '$page · $title';
                              },
                              onChanged: (double v) => _jumpWithBack(_atFraction(v)),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: <Widget>[
                                AppIconButton(icon: AppIcons.toc, semanticLabel: 'Contents', onPressed: _contents),
                                AppIconButton(
                                  icon: AppIcons.textFields,
                                  semanticLabel: 'Reading settings',
                                  onPressed: () => showReadingSettings(context),
                                ),
                                if (format.tts)
                                  AppIconButton(
                                    icon: AppIcons.headphones,
                                    semanticLabel: 'Read aloud',
                                    onPressed: _confirmReadAloud,
                                  ),
                                if (format.annotations && widget.onPageMode != null)
                                  AppIconButton(
                                    icon: bookmark != null ? AppIcons.bookmark : AppIcons.bookmarkAdd,
                                    fill: bookmark != null,
                                    active: bookmark != null,
                                    semanticLabel: bookmark != null ? 'Remove bookmark' : 'Bookmark this page',
                                    onPressed: _toggleBookmark,
                                  ),
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              // Read aloud.
              if (tts != null)
                AnimatedPositioned(
                  duration: Motion.of(context, Motion.sheet),
                  curve: Motion.decelerate,
                  left: 12,
                  right: 12,
                  bottom: tts.active ? MediaQuery.paddingOf(context).bottom + 16 : -120,
                  child: MiniPlayer(
                    playing: tts.playing,
                    rate: tts.rate,
                    onToggle: () => unawaited(tts.toggle()),
                    onPrevious: () => unawaited(tts.skip(-1)),
                    onNext: () => unawaited(tts.skip(1)),
                    onClose: () => unawaited(tts.stop()),
                    onSpeed: () =>
                        showVoiceSheet(context, rate: tts.rate, onRate: (double r) => unawaited(tts.setRate(r))),
                    sleep: SleepChip(timer: _sleep, onTap: () => unawaited(_openSleep())),
                  ),
                ),
              // Auto-scroll or auto page turn (board 6, V6).
              if (_auto.enabled)
                Positioned(
                  right: Space.lg,
                  bottom: MediaQuery.paddingOf(context).bottom + ((tts?.active ?? false) ? 100 : 28),
                  child: AutoControl(auto: _auto),
                ),
              // Back chip and size chip.
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.paddingOf(context).bottom + (_chrome ? 168 : 72),
                child: Center(
                  child: _sizeChip != null
                      ? TimedChip(
                          key: ValueKey<int>(_sizeChip!),
                          text: '${_sizeChip}px',
                          duration: Motion.chipSize,
                          onDone: () => setState(() => _sizeChip = null),
                        )
                      : _backChip != null
                      ? TimedChip(
                          key: ValueKey<int>(_backSeq),
                          text: _backChip!,
                          icon: _backAhead ? AppIcons.arrowForward : AppIcons.back,
                          iconAfter: _backAhead,
                          duration: Motion.chipLinkBack,
                          onDone: () => setState(() => _backChip = null),
                          onTap: () {
                            final (int, int, int)? to = _backTo;
                            setState(() => _backChip = null);
                            if (to != null) _jump(to);
                          },
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              if (selecting) _toolbar(theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbar(ReadingTheme theme) {
    final Rect first = _selectionRects.first;
    final Rect last = _selectionRects.last;
    final double h = MediaQuery.sizeOf(context).height;
    final bool above = first.top > SelectionToolbar.clearance;
    final (int, int) sel = controller.selection!;
    // Above: pinned by its bottom edge, whatever its height at this text size.
    return Positioned(
      left: 14,
      right: 14,
      top: above ? null : math.min(h - SelectionToolbar.clearance, last.bottom + 28),
      bottom: above ? h - first.top + 8 : null,
      child: Reveal(
        child: SelectionToolbar(
          centre: (first.left + last.right) / 2 - 14,
          theme: theme,
          selectedColor: _highlightOver(sel)?.color,
          onCopy: () {
            unawaited(copyText(controller.selectedText));
            _clearSelection();
            AppSnackbar.info(context, 'Copied');
          },
          onHighlight: (int i) => unawaited(_highlight(i)),
          onNote: () => unawaited(_note()),
          onReadAloud: format.tts ? () => unawaited(_readAloud(from: sel.$1)) : null,
          onMore: (BuildContext anchor) => unawaited(_selectionMore(anchor, sel)),
          onDefine: () {
            final String word = controller.selectedText;
            _clearSelection();
            unawaited(defineInMull(context, word));
          },
        ),
      ),
    );
  }

  /// "91 of 500+ results": the sheet's line, also the one that rides on the keyboard.
  String get _summary => _hits.isEmpty
      ? 'No results'
      : _hits.length == 1
      ? '1 result'
      : '${_hit + 1} of $_hitCount results';

  Widget _hitRow(BuildContext context, int i, bool current) {
    final UnfurlColors c = context.colors;
    final String t = reading.plainText;
    final int h = _hits[i];
    final int a = math.max(0, h - 28), b = math.min(t.length, h + _query.length + 40);
    return ColoredBox(
      color: c.primaryContainer.withValues(alpha: current ? 1 : 0),
      child: PressableRow(
        onTap: () {
          setState(() => _hit = i);
          _refreshMarks();
          _jumping = true;
          controller.goToIndex(h);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.screen, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Space.md,
            children: <Widget>[
              SizedBox(
                width: 64,
                child: Text(
                  _labelFor(h).split(' · ').first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UnfurlType.monoLabel.copyWith(color: current ? c.onPrimaryContainer : c.onSurfaceVariant),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: <TextSpan>[
                      TextSpan(text: '…${t.substring(a, h).replaceAll('\n', ' ')}'),
                      TextSpan(
                        text: t.substring(h, math.min(t.length, h + _query.length)),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontVariations: <FontVariation>[FontVariation('wght', 700)],
                        ),
                      ),
                      TextSpan(text: '${t.substring(math.min(t.length, h + _query.length), b).replaceAll('\n', ' ')}…'),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: UnfurlType.note.copyWith(height: 1.4, color: current ? c.onPrimaryContainer : c.onSurface),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
