import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../core/db/database.dart';
import '../../core/files.dart';
import '../../core/library/access.dart';
import '../../core/library/enrich.dart';
import '../../core/reflow_cache.dart';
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
import '../../design_system/chips.dart';
import '../../design_system/containers.dart';
import '../../design_system/covers.dart';
import '../../design_system/search_field.dart';
import '../../design_system/selection_handle.dart';
import '../../design_system/sheets.dart';
import '../../design_system/states.dart';
import '../../formats/pdf/pdf_reflow.dart';
import '../../formats/reading_document.dart';
import '../reader/chrome.dart';
import '../reader/reader_scaffold.dart';
import '../reader/comfort.dart';
import '../reader/engine/layout.dart' show ReaderLayoutCache;
import '../reader/reading_prefs.dart';
import '../reader/sheets.dart';
import '../reader/unfurl_transition.dart';
import '../settings/settings_controller.dart';
import '../insights/book_insights.dart';
import '../viewer/access_view.dart';
import '../viewer/document_screen.dart';
import 'pdf_pages.dart';
import 'pdf_render.dart';
import 'pdf_text.dart';

/// Reflowed PDFs, by fingerprint, for the session: the two most recently
/// read (a reflow with its figures can be tens of megabytes). On disk,
/// [ReflowCache] keeps more.
final Map<String, ReadingDocument> _reflowCache = <String, ReadingDocument>{};

ReadingDocument? _recentReflow(String fingerprint) {
  final ReadingDocument? r = _reflowCache.remove(fingerprint);
  if (r != null) _reflowCache[fingerprint] = r;
  return r;
}

void _keepReflow(String fingerprint, ReadingDocument r) {
  _reflowCache
    ..remove(fingerprint)
    ..[fingerprint] = r;
  while (_reflowCache.length > 2) {
    _reflowCache.remove(_reflowCache.keys.first);
  }
}

/// Where [needle] occurs in [hay], ignoring case, as (start, end) offsets into [hay] itself (lower-casing first
/// can change a text's length, as "İ" does). Whitespace in the needle matches any run of whitespace, so a phrase
/// found across a line break matches, and a hyphen at a line end ("hyph-\nenation") is let through when the needle
/// has none. Hits don't overlap: "aa" in "aaaa" is found twice.
@visibleForTesting
List<(int, int)> searchRanges(String hay, String needle) {
  final List<String> words = needle.trim().split(RegExp(r'\s+'));
  if (needle.trim().isEmpty) return const <(int, int)>[];
  // Between the letters of a word: nothing, or a hyphen and a line break.
  final String word = words.map((String w) => w.split('').map(RegExp.escape).join(r'(?:-[\r\n]+\s*)?')).join(r'\s+');
  return <(int, int)>[for (final Match m in RegExp(word, caseSensitive: false).allMatches(hay)) (m.start, m.end)];
}

/// The starts of [searchRanges].
@visibleForTesting
List<int> searchMatches(String hay, String needle) => <int>[for (final (int s, int _) in searchRanges(hay, needle)) s];

/// Reading progress, 0..1: the line at the top of the view, or 1 once the end of the document is on screen.
@visibleForTesting
double pdfProgress(int page, int pages, double offset, {bool atEnd = false}) =>
    pageProgress(page, pages, offset, atEnd: atEnd);

/// PDF: faithful Page view by default (or Reader, per Settings), with the
/// Page ⇄ Reader toggle (R1 to R6).
class PdfScreen extends ConsumerStatefulWidget {
  const PdfScreen({required this.doc, super.key});

  final OpenedDoc doc;

  @override
  ConsumerState<PdfScreen> createState() => _PdfScreenState();
}

class _PdfScreenState extends ConsumerState<PdfScreen> with WidgetsBindingObserver, TickerProviderStateMixin {
  int? _fd;
  PdfDocument? _pdf;
  PageRenderer? _renderer;
  bool _failed = false;
  AccessProblem? _access;
  bool _cancelled = false;
  List<PdfOutlineNode> _outline = const <PdfOutlineNode>[];

  /// The outline load in flight: Contents waits for it, so a tap before it lands is not taken for a PDF with
  /// no outline (which would start Reader mode's whole preparation to find headings).
  Future<List<PdfOutlineNode>>? _outlineLoad;
  final Map<int, PageText> _texts = <int, PageText>{};
  final Map<int, List<PdfLink>> _links = <int, List<PdfLink>>{};
  final Map<int, Rect> _crops = <int, Rect>{};

  bool _reader = false;
  ReadingDocument? _reflow;
  bool _reflowing = false;
  bool _reflowFailed = false;

  /// Reader mode's preparation, 0..1: reading each page's text, then laying it out.
  final ValueNotifier<double> _reflowProgress = ValueNotifier<double>(0);
  int _lastPercent = -1;
  Locator? _readerStart;
  bool _simplifiedSeen = false;
  final GlobalKey<ReaderScaffoldState> _readerKey = GlobalKey<ReaderScaffoldState>();

  /// Reader mode's laid-out pages, kept while Page view shows.
  final ReaderLayoutCache _layouts = ReaderLayoutCache();

  final GlobalKey<PdfPagesState> _pagesKey = GlobalKey<PdfPagesState>();
  final GlobalKey _bodyKey = GlobalKey();
  bool _chrome = false;

  /// The page on screen. A notifier: only the chip, scrubber, subtitle and bookmark button listen, so a scroll
  /// across pages does not rebuild the screen.
  final ValueNotifier<int> _pageN = ValueNotifier<int>(1);
  int get _page => _pageN.value;
  set _page(int v) => _pageN.value = v;

  /// Search results changed (hits, index progress, current hit): only the search bar and results panel listen.
  final ValueNotifier<int> _searchTick = ValueNotifier<int>(0);
  Timer? _searchTimer;
  Stopwatch _hitsClock = Stopwatch();

  // V3-COMFORT: auto-scroll (continuous) or auto page turn (paged), and the
  // sleep timer that stops it.
  late final AutoAdvance _auto;
  late final SleepTimer _sleep = SleepTimer(onExpire: () => _auto.pause());
  double _pageOffset = 0;
  bool _atEnd = false;

  /// Page view shows the saved place. Until then the view reports whatever page the layout starts on:
  /// that is not the reader's place, and nothing is saved from it.
  bool _placed = false;
  int? _lastPage;
  String? _backChip;
  int? _backTo;

  /// The place the chip returns to is later than where the jump landed (arrow after the label).
  bool _backAhead = false;
  int _backSeq = 0;
  List<Annotation> _annotations = const <Annotation>[];
  StreamSubscription<List<Annotation>>? _annSub;
  StreamSubscription<int>? _volSub;
  Timer? _saveTimer;

  /// Held so the position can still be saved from dispose().
  late final Library _library;

  // Selection: page and character range [from, to), the word the long press
  // took (dragging extends from it), and whether a finger or handle is
  // dragging it (the toolbar waits until it lets go; handles hide under the
  // finger's drag only).
  (int, int, int)? _selection;
  (int, int)? _anchor;
  bool _selectDragging = false;
  bool _handleDragging = false;

  // Search.
  bool _searching = false;
  final TextEditingController _searchText = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _query = '';
  List<(int, int, int)> _hits = const <(int, int, int)>[];
  int _hit = 0;
  int _indexed = 0;
  bool _resultsOpen = true;

  OpenedDoc get doc => widget.doc;
  int get _pages => _pdf?.pages.length ?? 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final Locator? at = doc.resume;
    final String mode =
        doc.mode ?? doc.record.mode ?? (ref.read(readingPrefsProvider).pdfOpensReader ? 'reader' : 'page');
    _reader = mode == 'reader';
    _readerStart = at;
    _page = at?.page ?? 1;
    _library = ref.read(libraryProvider);
    _simplifiedSeen = ref.read(prefsProvider).getBool('pdf.simplified.${doc.fingerprint}') ?? false;
    _annSub = ref.read(libraryProvider).watchAnnotations(doc.fingerprint).listen((List<Annotation> a) {
      if (mounted) setState(() => _annotations = a);
    });
    _volSub = Platform.volumeKeyPresses.listen((int d) {
      if (_reader) return;
      final ReadingPrefs p = ref.read(readingPrefsProvider);
      final int dir = p.volumeInvert ? -d : d;
      // Paged: the next or previous page. Continuous: 90% of a screen.
      p.pdfLayout == PdfLayout.paged
          ? _goToPage(_page + dir * _step, animate: true)
          : _pagesKey.currentState?.scrollScreen(ComfortSpec.volumeScrollFraction * dir);
    });
    _auto = AutoAdvance(
      vsync: this,
      paged: ref.read(readingPrefsProvider).pdfLayout == PdfLayout.paged,
      scrollBy: (double px) => _pagesKey.currentState?.scrollByPixels(px) ?? false,
      turn: () {
        if (_page >= _pages) return false;
        _goToPage(_page + _step, animate: true);
        return true;
      },
      level: ComfortPrefs.level(ref.read(prefsProvider), 'pdf'),
      seconds: ComfortPrefs.seconds(ref.read(prefsProvider)),
      onTick: ref.read(trackerProvider).activity,
    )..addListener(_onAuto);
    final ReadingPrefs prefs = ref.read(readingPrefsProvider);
    if (prefs.keepScreenOn) unawaited(Platform.keepScreenOn(on: true));
    if (prefs.volumeKeys) unawaited(Platform.volumeKeys(on: true));
    if (prefs.brightness != null) {
      unawaited(Platform.setBrightness(prefs.brightness));
    }
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The document closes below, so the last position is taken from text
    // already read for this page, or the page alone.
    if (!_reader && _pdf != null && _placed) unawaited(_save(locator: _pageLocatorNow()));
    _saveTimer?.cancel();
    _auto.dispose();
    _sleep.dispose();
    unawaited(_annSub?.cancel());
    unawaited(_volSub?.cancel());
    _renderer?.dispose();
    _layouts.dispose();
    _reflowProgress.dispose();
    _pageN.dispose();
    _searchTick.dispose();
    _searchTimer?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    // PDFium finishes with the descriptor before it is closed.
    final int? fd = _fd;
    final Future<void>? closing = _pdf?.dispose();
    unawaited((closing ?? Future<void>.value()).whenComplete(() => fd == null ? null : Platform.closeFd(fd)));
    unawaited(Platform.keepScreenOn(on: false));
    unawaited(Platform.volumeKeys(on: false));
    unawaited(Platform.setBrightness(null));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !_reader) unawaited(_save());
  }

  // ------------------------------------------------------------ open

  Future<void> _open() async {
    final int? fd = await () async {
      try {
        await pdfrxFlutterInitialize();
        return await Platform.openFd(doc.ref.uri);
      } catch (_) {
        return null;
      }
    }();
    if (!mounted) {
      if (fd != null) unawaited(Platform.closeFd(fd));
      return;
    }
    _fd = fd;
    if (fd == null) return unawaited(_noAccess());
    int attempts = 0;
    PdfDocument? opened;
    try {
      final PdfDocument pdf = opened = await Files.openPdf(
        Fd(_fd!),
        name: doc.ref.name,
        passwordProvider: () async {
          if (!mounted) return null;
          final String? pw = await _askPassword(wrong: attempts++ > 0);
          if (pw == null) _cancelled = true;
          return pw;
        },
      );
      if (!mounted) {
        _fd = null;
        unawaited(pdf.dispose().whenComplete(() => Platform.closeFd(fd)));
        return;
      }
      final int dpr = (MediaQuery.devicePixelRatioOf(context) * 10).round();
      _pdf = pdf;
      // A file opened from outside the library gets its cover here.
      if (!Covers.tried(doc.fingerprint)) {
        unawaited(
          Covers.renderFirstPage(pdf).then((Uint8List? png) => Covers.write(doc.fingerprint, png ?? Uint8List(0))),
        );
      }
      _renderer = PageRenderer(pdf, budgetBytes: dpr > 30 ? 128 * 1024 * 1024 : 80 * 1024 * 1024);
      _page = _page.clamp(1, pdf.pages.length);
      await ref.read(libraryProvider).touch(doc.fingerprint, doc.ref, units: pdf.pages.length);
      if (!mounted) return;
      setState(() {});
      _outlineLoad = pdf.loadOutline().catchError((Object _) => const <PdfOutlineNode>[]);
      unawaited(
        _outlineLoad!.then((List<PdfOutlineNode> o) {
          if (mounted) setState(() => _outline = o);
        }),
      );
      if (_reader) {
        unawaited(_ensureReflow());
      } else {
        if (_readerStart?.page != null) {
          unawaited(_restorePagePosition(_readerStart!));
        } else {
          _placed = true;
        }
        unawaited(_warmReflow());
      }
    } catch (_) {
      if (!mounted) {
        // Dispose has not seen a document: release what this call opened.
        if (_pdf == null) {
          _fd = null;
          unawaited((opened?.dispose() ?? Future<void>.value()).whenComplete(() => Platform.closeFd(fd)));
        }
        return;
      }
      if (_cancelled) {
        Navigator.of(context).maybePop();
      } else {
        // Damaged or locked beyond opening (data rule 8): off Home and Recents, unless it has a saved place.
        if (opened == null) unawaited(_library.unreadable(doc.fingerprint));
        setState(() => _failed = true);
      }
    }
  }

  /// No descriptor: an access problem, not damage, so the file stays in the library.
  Future<void> _noAccess() async {
    AccessProblem? problem;
    try {
      problem = (await _library.locate(doc.ref)).$2;
    } catch (_) {}
    if (mounted) setState(() => _access = problem ?? AccessProblem(state: FileAccess.unknown, ref: doc.ref));
  }

  Future<void> _restorePagePosition(Locator at) async {
    try {
      final int p = (at.page ?? 1).clamp(1, _pages);
      final PageText t = await _text(p);
      final int index =
          at.pageStart != null &&
              at.exact.isNotEmpty &&
              at.pageStart! + at.exact.length <= t.text.length &&
              t.text.substring(at.pageStart!, at.pageStart! + at.exact.length) == at.exact
          ? at.pageStart!
          : (at.quoteSearch(t.text) ?? at.pageStart ?? 0);
      final double y = index < t.rects.length ? t.rects[index].top : 0;
      if (mounted) _pagesKey.currentState?.goTo(p, fraction: y, animate: false);
    } finally {
      // The jump's own page reports arrive with the next frame: they are not a move of the reader's.
      WidgetsBinding.instance.addPostFrameCallback((_) => _placed = true);
    }
  }

  Future<String?> _askPassword({required bool wrong}) {
    bool hidden = true;
    return showAppBottomSheet<String>(
      context: context,
      icon: AppIcons.lock,
      title: 'This PDF is locked',
      description: wrong
          ? 'That password didn’t work. Try again.'
          : 'Enter its password to open it. Unfurl does not save it.',
      builder: (BuildContext ctx) => TextControllerScope(
        builder: (BuildContext ctx, TextEditingController field) => StatefulBuilder(
          builder: (BuildContext ctx, StateSetter set) {
            final UnfurlColors c = ctx.colors;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Space.lg,
              children: <Widget>[
                Container(
                  height: 56,
                  padding: const EdgeInsets.only(left: 18, right: 6),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(Space.lg),
                    border: Border.all(color: c.primary, width: 1.5),
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: field,
                          autofocus: true,
                          obscureText: hidden,
                          onSubmitted: (String v) => Navigator.of(ctx).pop(v),
                          style: UnfurlType.monoTabular.copyWith(
                            fontSize: 16,
                            letterSpacing: hidden ? 3.2 : 0,
                            color: c.onSurface,
                          ),
                          decoration: const InputDecoration.collapsed(hintText: ''),
                        ),
                      ),
                      AppIconButton(
                        icon: hidden ? AppIcons.visibility : AppIcons.visibilityOff,
                        filled: false,
                        semanticLabel: hidden ? 'Show password' : 'Hide password',
                        onPressed: () => set(() => hidden = !hidden),
                      ),
                    ],
                  ),
                ),
                Row(
                  spacing: 10,
                  children: <Widget>[
                    Expanded(
                      child: AppButton(
                        label: 'Cancel',
                        type: AppButtonType.secondary,
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ),
                    Expanded(
                      child: AppButton(label: 'Open', onPressed: () => Navigator.of(ctx).pop(field.text)),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Pages whose rectangles are kept: the ones near the reader, the selection, the hit on show.
  static const int _textCap = 32;

  Future<PageText> _text(int page) async {
    final PageText? t = _texts[page];
    if (t != null) return t;
    final PageText loaded = await PageText.load(_pdf!.pages[page - 1]);
    _texts[page] = loaded;
    _trimTexts(page);
    if (mounted) setState(() {});
    return loaded;
  }

  /// Drops the pages farthest from the one on screen once [_textCap] is passed, never [keep] or the selection's.
  void _trimTexts(int keep) {
    if (_texts.length <= _textCap) return;
    final int? selected = _selection?.$1;
    final List<int> far = _texts.keys.where((int p) => p != keep && p != _page && p != selected).toList()
      ..sort((int a, int b) => (b - _page).abs().compareTo((a - _page).abs()));
    for (final int p in far.take(_texts.length - _textCap)) {
      _texts.remove(p);
    }
  }

  /// Search's index: each page's plain text, no rectangles.
  final Map<int, String> _plain = <int, String>{};

  Future<String> _plainText(int page) async {
    final String? known = _texts[page]?.text ?? _plain[page];
    if (known != null) return known;
    final PdfPageRawText? raw = await _pdf!.pages[page - 1].loadText();
    return _plain[page] = raw?.fullText ?? '';
  }

  Future<List<PdfLink>> _linksOf(int page) async =>
      _links[page] ??= await _pdf!.pages[page - 1].loadLinks(compact: true);

  // ------------------------------------------------------------ reader mode

  Future<void> _ensureReflow() async {
    final ReadingDocument? cached = _recentReflow(doc.fingerprint);
    if (cached != null) return setState(() => _reflow = cached);
    if (_reflowing || _pdf == null) return;
    setState(() {
      _reflowing = true;
      _reflowFailed = false;
    });
    // Prepared before, on this or an earlier visit: read back from disk.
    final ReadingDocument? kept = await ReflowCache.read(doc.fingerprint, producer: 'pdf', version: PdfReflow.version);
    if (kept != null) {
      _keepReflow(doc.fingerprint, kept);
      if (mounted) {
        setState(() {
          _reflow = kept;
          _reflowing = false;
        });
      }
      return;
    }
    try {
      await _prepareReflow();
    } catch (_) {
      if (mounted) {
        setState(() {
          _reflowing = false;
          _reflowFailed = true;
        });
      }
    }
  }

  Future<void> _prepareReflow() async {
    final List<PdfPageInput> inputs = <PdfPageInput>[];
    final Map<String, Uint8List> images = <String, Uint8List>{};
    final List<PdfPage> pages = _pdf!.pages;
    _lastPercent = -1;
    _setReflowProgress(0);
    // Pass 1: every page's text (cheap).
    final List<PdfPageInput> texts = <PdfPageInput>[];
    for (final PdfPage p in pages) {
      if (!mounted) return;
      final PdfPageRawText? raw = await p.loadText();
      texts.add(
        PdfPageInput(
          text: raw?.fullText ?? '',
          rects: <double>[
            for (final PdfRect r in raw?.charRects ?? const <PdfRect>[]) ...<double>[r.left, r.top, r.right, r.bottom],
          ],
          width: p.width,
          height: p.height,
        ),
      );
      _setReflowProgress(0.1 * texts.length / pages.length);
    }
    // Pass 2: the text decides which pages need pixels at all; the rest get
    // their text grids found in one isolate.
    final List<(List<double>, List<PdfTable>)?> skipped = await _planPages(texts);
    // Pages that need pixels: PDFium renders one after another while earlier pages are searched on their own
    // isolates, at most three at a time (each holds its page's pixels).
    final List<Future<(List<double>, List<PdfTable>)>?> scans = List<Future<(List<double>, List<PdfTable>)>?>.filled(
      pages.length,
      null,
    );
    final List<Future<(List<double>, List<PdfTable>)>> inFlight = <Future<(List<double>, List<PdfTable>)>>[];
    for (int i = 0; i < pages.length; i++) {
      if (skipped[i] != null) continue;
      if (!mounted) return;
      // Errors surface where the scan is awaited below.
      inFlight.add(scans[i] = _scan(pages[i], texts[i], images)..ignore());
      if (inFlight.length >= 3) await inFlight.removeAt(0);
      _setReflowProgress(0.1 + 0.7 * (i + 1) / pages.length);
    }
    // Tables become text; figures stay pictures, kept as sharp crops.
    for (int i = 0; i < pages.length; i++) {
      if (!mounted) return;
      final PdfPage p = pages[i];
      final PdfPageInput text = texts[i];
      final (List<double> regions, List<PdfTable> tables) = skipped[i] ?? await scans[i]!;
      if (!mounted) return;
      _setReflowProgress(0.8 + 0.1 * (i + 1) / pages.length);
      // Links without auto-detection (Page view's own are kept apart): the file's own links.
      final List<PdfLink> links = await p.loadLinks(compact: true, enableAutoLinkDetection: false);
      inputs.add(
        PdfPageInput(
          text: text.text,
          rects: text.rects,
          width: text.width,
          height: text.height,
          regions: regions,
          tables: tables,
          links: <PdfLinkInput>[
            for (final PdfLink l in links)
              if (l.dest != null || l.url != null)
                PdfLinkInput(
                  rects: <double>[
                    for (final PdfRect r in l.rects) ...<double>[r.left, r.top, r.right, r.bottom],
                  ],
                  page: l.dest?.pageNumber,
                  url: l.url?.toString(),
                ),
          ],
        ),
      );
    }
    // The file's own outline decides the chapters, as plain data.
    final List<PdfOutlineInput> outline = <PdfOutlineInput>[];
    void walk(List<PdfOutlineNode> nodes, int level) {
      for (final PdfOutlineNode n in nodes) {
        if (n.dest != null) outline.add(PdfOutlineInput(n.title, n.dest!.pageNumber, level));
        walk(n.children, level + 1);
      }
    }

    walk(await _pdf!.loadOutline(), 0);
    final ReadingDocument r = await _analyse(inputs, doc.record.title ?? _stem(doc.ref.name), images, outline);
    _keepReflow(doc.fingerprint, r);
    unawaited(ReflowCache.write(doc.fingerprint, r, producer: 'pdf', version: PdfReflow.version));
    if (!mounted) return;
    setState(() {
      _reflow = r;
      _reflowing = false;
    });
    // Preparation outlives the loading card: back in Page view, say when it is ready.
    if (!_reader) {
      AppSnackbar.show(
        context,
        SnackMessage(text: 'Reader mode is ready', actionLabel: 'Open', onAction: () => unawaited(_toReader())),
      );
    }
  }

  /// At most one update per whole percent: each starts a short tween and frames.
  void _setReflowProgress(double v) {
    final int pct = (v * 100).floor();
    if (pct == _lastPercent) return;
    _lastPercent = pct;
    _reflowProgress.value = pct / 100;
  }

  /// Reader mode prepared on an earlier visit is read back in the background,
  /// so the first switch to it is immediate. Nothing is prepared here: that
  /// would hold PDFium while the pages are being drawn.
  Future<void> _warmReflow() async {
    if (_reflow != null || _reflowing) return;
    final ReadingDocument? r =
        _recentReflow(doc.fingerprint) ??
        await ReflowCache.read(doc.fingerprint, producer: 'pdf', version: PdfReflow.version);
    if (r == null || !mounted || _reflow != null) return;
    _keepReflow(doc.fingerprint, r);
    setState(() => _reflow = r);
  }

  /// Static, so the isolate's closure carries only the page text.
  static Future<ReadingDocument> _analyse(
    List<PdfPageInput> inputs,
    String title,
    Map<String, Uint8List> images,
    List<PdfOutlineInput> outline,
  ) => Isolate.run(() => PdfReflow.analyse(inputs, title: title, images: images, outline: outline));

  /// A page's regions, and its figures cropped into [images] as soon as they are known, so the crops overlap the
  /// scans of the pages after it.
  static Future<(List<double>, List<PdfTable>)> _scan(
    PdfPage page,
    PdfPageInput text,
    Map<String, Uint8List> images,
  ) async {
    final (List<double> regions, List<PdfTable> tables) found = await _regions(page, text);
    for (int k = 0; k + 3 < found.$1.length; k += 4) {
      final Uint8List? png = await _crop(page, found.$1.sublist(k, k + 4));
      if (png != null) images[PdfReflow.regionKey(page.pageNumber, k ~/ 4)] = png;
    }
    return found;
  }

  /// The page drawn 720px wide (rules a point thick still show), searched
  /// off the UI isolate: figures (l, t, r, b each) and tables.
  static Future<(List<double>, List<PdfTable>)> _regions(PdfPage page, PdfPageInput text) async {
    const int w = 720;
    final PdfImage? img = await page.render(
      fullWidth: w.toDouble(),
      fullHeight: w * page.height / page.width,
      backgroundColor: 0xFFFFFFFF,
    );
    if (img == null) return Isolate.run(() => _split(text, null, 0, 0));
    // One copy, straight from PDFium's buffer.
    final TransferableTypedData px = TransferableTypedData.fromList(<Uint8List>[img.pixels]);
    final int iw = img.width, ih = img.height;
    img.dispose();
    return Isolate.run(() => _split(text, px.materialize().asUint8List(), iw, ih));
  }

  /// For each page, null when it needs a render, else the regions found from its text alone. One isolate for all
  /// of them; static, so the closure carries only the pages' text.
  static Future<List<(List<double>, List<PdfTable>)?>> _planPages(List<PdfPageInput> texts) => Isolate.run(() {
    final PdfBody body = PdfBody.of(texts);
    return <(List<double>, List<PdfTable>)?>[
      for (final PdfPageInput t in texts) PdfReflow.needsPixels(t, body) ? null : _split(t, null, 0, 0),
    ];
  });

  static (List<double>, List<PdfTable>) _split(PdfPageInput text, Uint8List? px, int w, int h) {
    final List<double> found = PdfReflow.findRegions(text, px, w, h);
    final List<double> pictures = <double>[];
    final List<PdfTable> tables = <PdfTable>[];
    for (int k = 0; k + 3 < found.length; k += 4) {
      final List<double> box = found.sublist(k, k + 4);
      final PdfTable? t = PdfReflow.tableGrid(text, box, px, w, h);
      t == null ? pictures.addAll(box) : tables.add(t);
    }
    return (pictures, tables);
  }

  /// One region (l, t, r, b in PDF units) as a PNG, at one scale per page
  /// (the page about 1100px wide), so regions keep their relative sizes.
  static Future<Uint8List?> _crop(PdfPage page, List<double> r) async {
    final double k = (1100 / math.max(1, page.width)).clamp(1.5, 3.0);
    final PdfImage? img = await page.render(
      x: (r[0] * k).round(),
      y: ((page.height - r[1]) * k).round(),
      width: ((r[2] - r[0]) * k).round(),
      height: ((r[1] - r[3]) * k).round(),
      fullWidth: page.width * k,
      fullHeight: page.height * k,
      backgroundColor: 0xFFFFFFFF,
    );
    if (img == null) return null;
    // Encoded on an isolate: the engine's encoder is one thread, and a book of figures waited on it.
    final TransferableTypedData px = TransferableTypedData.fromList(<Uint8List>[img.pixels]);
    final int w = img.width, h = img.height;
    img.dispose();
    return Isolate.run(() => encodePng(px.materialize().asUint8List(), w, h));
  }

  static String _stem(String n) => n.contains('.') ? n.substring(0, n.lastIndexOf('.')) : n;

  Future<void> _toReader() async {
    // Where the eye is, not the top line: a table mid-screen opens on the
    // reader page that holds it. No quote, so the page hints decide (a
    // table's own words aren't in the reflow).
    final (int page, double y) = _pagesKey.currentState?.focus() ?? (_page, _pageOffset);
    final PageText t = await _text(page);
    final Locator here = Locator(page: page, pageStart: t.firstAtOrBelow(y), progress: (page - 1 + y) / _pages);
    if (!mounted) return;
    // The place is known before Reader mode can exist, and the reader reads
    // its start once, when it is built: so the switch (and the reflow that may
    // already be waiting) happens only now, with the place in the same step.
    _saveTimer?.cancel();
    unawaited(_save(locator: here));
    setState(() {
      _readerStart = here;
      _reader = true;
      _selection = null;
      _searching = false;
      _searchGen++;
      _plain.clear();
    });
    _searchText.clear();
    await _ensureReflow();
  }

  void _toPage(Locator at) {
    // The page view isn't mounted while Reader mode fills the screen: it
    // comes back on the right page, then settles on the exact line once it
    // exists (next frame).
    setState(() {
      _reader = false;
      _readerStart = at;
      _page = (at.page ?? _page).clamp(1, _pages);
      _pageOffset = 0;
      _atEnd = false;
      _placed = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_restorePagePosition(at));
    });
    unawaited(_save(locator: at));
  }

  // ------------------------------------------------------------ position

  Locator _pageLocatorNow() {
    final PageText? t = _texts[_page];
    return t == null
        ? Locator.inPage(_page, '', 0, progress: pdfProgress(_page, _pages, _pageOffset, atEnd: _atEnd))
        : _locatorIn(t);
  }

  Locator _locatorIn(PageText t) {
    final int i = t.firstAtOrBelow(_pageOffset);
    return Locator.inPage(
      _page,
      t.text,
      i,
      length: math.min(24, math.max(0, t.text.length - i)),
      progress: pdfProgress(_page, _pages, _pageOffset, atEnd: _atEnd),
    );
  }

  Future<Locator> _pageLocator() async {
    final PageText t = await _text(_page);
    final int i = t.firstAtOrBelow(_pageOffset);
    return Locator.inPage(
      _page,
      t.text,
      i,
      length: math.min(24, math.max(0, t.text.length - i)),
      progress: pdfProgress(_page, _pages, _pageOffset, atEnd: _atEnd),
    );
  }

  void _onPageChanged(int page, double offset) {
    final bool changed = page != _page;
    _page = page;
    _pageOffset = offset;
    _atEnd = _pagesKey.currentState?.atEnd ?? false;
    if (changed) {
      // A turned page takes its selection with it (continuous keeps it:
      // the page is still there to scroll back to).
      if (_selection != null && ref.read(readingPrefsProvider).pdfLayout == PdfLayout.paged) {
        setState(() {
          _selection = null;
          _anchor = null;
        });
      }
      if (ref.read(readingPrefsProvider).pdfCrop) _ensureCrops();
      unawaited(_text(page));
    }
    if (!_placed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(Motion.saveDelay, _save);
  }

  Future<void> _save({Locator? locator}) async {
    if (_pdf == null || (locator == null && !_placed)) return;
    final Locator l = locator ?? await _pageLocator();
    await _library.savePosition(
      doc.fingerprint,
      locator: l.toJson(),
      progress: pdfProgress(_page, _pages, _pageOffset, atEnd: _atEnd),
      where: 'Page ${l.page ?? _page} of $_pages',
      mode: _reader ? 'reader' : 'page',
    );
  }

  /// Pages per turn: two in a tablet spread.
  int get _step => (_pagesKey.currentState?.spread ?? false) ? 2 : 1;

  void _goToPage(int page, {bool animate = false, double fraction = 0}) {
    final int p = page.clamp(1, _pages);
    _pagesKey.currentState?.goTo(p, fraction: fraction, animate: animate);
  }

  void _jumpWithBack(int page) {
    // While the chip shows (a scrubber drag jumps on every tick), "back" stays where the jump began.
    final int from = _backChip != null ? (_backTo ?? _page) : _page;
    _goToPage(page);
    setState(() {
      _backAhead = from > page;
      _backTo = from;
      _backChip = 'Go back to page $from';
      _backSeq++;
    });
  }

  // ------------------------------------------------------------ annotations

  ReadingTheme get _theme => readingThemeOf(context, ref.read(readingPrefsProvider), ref.read(settingsProvider));

  /// Highlights, search hits and the selection to draw on a page, as page
  /// fractions.
  List<(Rect, Color)> _paintFor(int page) {
    final PageText? t = _texts[page];
    if (t == null) return const <(Rect, Color)>[];
    final ReadingTheme theme = _theme;
    final List<(Rect, Color)> out = <(Rect, Color)>[];
    for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'highlight')) {
      final Locator l = Locator.fromJson(a.locator);
      if (l.page != page) continue;
      final int start =
          (l.pageStart != null &&
              l.pageStart! + l.exact.length <= t.text.length &&
              t.text.substring(l.pageStart!, l.pageStart! + l.exact.length) == l.exact)
          ? l.pageStart!
          : (l.quoteSearch(t.text) ?? -1);
      if (start < 0) continue;
      for (final Rect r in t.boxes(start, start + math.max(l.length, l.exact.length))) {
        out.add((r, theme.highlights[(a.color ?? 0).clamp(0, 3)]));
      }
    }
    for (int i = 0; i < _hits.length; i++) {
      if (_hits[i].$1 != page) continue;
      for (final Rect r in t.boxes(_hits[i].$2, _hits[i].$2 + _hits[i].$3)) {
        out.add((r, theme.handle.withValues(alpha: i == _hit ? 0.55 : 0.28)));
      }
    }
    final (int, int, int)? s = _selection;
    if (s != null && s.$1 == page) {
      for (final Rect r in t.boxes(s.$2, s.$3)) {
        out.add((r, theme.handle.withValues(alpha: 0.30)));
      }
    }
    return out;
  }

  /// Long press: the word under the finger.
  void _onLongPress(int page, Offset fraction) {
    final PageText? t = _texts[page];
    if (t == null) return;
    final int? i = t.indexAt(fraction);
    if (i == null) return;
    final (int a, int b) = t.wordAt(i);
    Haptics.longPress();
    setState(() {
      _selection = (page, a, b);
      _anchor = (a, b);
      _selectDragging = true;
    });
  }

  /// The finger, still down, moves: the selection runs from the word it took
  /// to the character under the finger, forwards or back.
  void _extendSelection(int page, Offset fraction) {
    final (int, int, int)? s = _selection;
    final (int, int)? word = _anchor;
    final PageText? t = _texts[page];
    if (s == null || word == null || s.$1 != page || t == null) return;
    final int i = t.nearest(fraction);
    if (i < 0) return;
    final (int a, int b) = PageText.extend(word, i);
    final (int, int, int) next = (page, a, b);
    if (next != s) setState(() => _selection = next);
  }

  void _endSelectionDrag() {
    if (_selectDragging) setState(() => _selectDragging = false);
  }

  /// A handle moved: [edge] is where its corner (the foot of the line) went,
  /// in global coordinates. The selection keeps at least one character.
  void _dragHandle(Offset edge, {required bool start}) {
    final (int, int, int)? s = _selection;
    final PageText? t = s == null ? null : _texts[s.$1];
    final PdfPagesState? pages = _pagesKey.currentState;
    if (s == null || t == null || pages == null) return;
    // Half a line up, so the point is on the line, not under it.
    final List<Rect> lines = t.boxes(s.$2, s.$3);
    final Rect? page = pages.pageRect(s.$1);
    final Rect crop = _cropOf(s.$1);
    final double half = lines.isEmpty || page == null
        ? 0
        : (start ? lines.first : lines.last).height / crop.height * page.height / 2;
    final Offset? f = pages.fractionAt(s.$1, edge - Offset(0, half));
    if (f == null) return;
    final int i = t.nearest(f);
    if (i < 0) return;
    final (int, int, int) next = start ? (s.$1, math.min(i, s.$3 - 1), s.$3) : (s.$1, s.$2, math.max(i + 1, s.$2 + 1));
    if (next != s) setState(() => _selection = next);
  }

  Rect _cropOf(int page) =>
      (ref.read(readingPrefsProvider).pdfCrop ? _crops[page] : null) ?? const Rect.fromLTRB(0, 0, 1, 1);

  void _clearSelection() => setState(() {
    _selection = null;
    _anchor = null;
    _selectDragging = false;
    _handleDragging = false;
  });

  /// The selection's line boxes on screen, in the page view's coordinates.
  List<Rect> _selectionBoxes() {
    final (int, int, int)? s = _selection;
    final PageText? t = s == null ? null : _texts[s.$1];
    final Rect? page = s == null ? null : _pagesKey.currentState?.pageRect(s.$1);
    final RenderObject? body = _bodyKey.currentContext?.findRenderObject();
    if (s == null || t == null || page == null || body is! RenderBox || !body.attached) return const <Rect>[];
    final Offset origin = body.localToGlobal(Offset.zero);
    final Rect crop = _cropOf(s.$1);
    return <Rect>[
      for (final Rect r in t.boxes(s.$2, s.$3))
        Rect.fromLTRB(
          page.left + (r.left - crop.left) / crop.width * page.width,
          page.top + (r.top - crop.top) / crop.height * page.height,
          page.left + (r.right - crop.left) / crop.width * page.width,
          page.top + (r.bottom - crop.top) / crop.height * page.height,
        ).shift(-origin),
    ];
  }

  String get _selectedText {
    final (int, int, int)? s = _selection;
    final PageText? t = s == null ? null : _texts[s.$1];
    return t == null ? '' : t.text.substring(s!.$2, math.min(s.$3, t.text.length));
  }

  Annotation? _highlightOver((int, int, int) s) {
    for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'highlight')) {
      final Locator l = Locator.fromJson(a.locator);
      if (l.page == s.$1 && l.pageStart != null && l.pageStart! < s.$3 && l.pageStart! + l.length > s.$2) {
        return a;
      }
    }
    return null;
  }

  Future<int> _addHighlight((int, int, int) s, int color) async {
    final PageText t = await _text(s.$1);
    final Locator l = Locator.inPage(s.$1, t.text, s.$2, length: s.$3 - s.$2, progress: (s.$1 - 1) / _pages);
    return ref
        .read(libraryProvider)
        .addAnnotation(
          AnnotationsCompanion.insert(
            fingerprint: doc.fingerprint,
            kind: 'highlight',
            color: Value<int?>(color),
            locator: l.toJson(),
            quote: Value<String>(_selectedText.replaceAll('\r\n', ' ').replaceAll('\n', ' ').trim()),
            label: Value<String>('p. ${s.$1}'),
            progress: Value<double>(l.progress),
            mode: const Value<String>('page'),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<void> _highlight(int color) async {
    final (int, int, int)? s = _selection;
    if (s == null) return;
    final Annotation? over = _highlightOver(s);
    if (over != null) {
      await ref.read(libraryProvider).updateAnnotation(over.id, color: color);
    } else {
      await _addHighlight(s, color);
    }
  }

  Future<void> _note() async {
    final (int, int, int)? s = _selection;
    if (s == null) return;
    final String quote = _selectedText;
    final Annotation? over = _highlightOver(s);
    final int id = over?.id ?? await _addHighlight(s, 0);
    if (!mounted) return;
    _clearSelection();
    final String? text = await showNoteSheet(
      context,
      quote: quote,
      color: _theme.highlights[over?.color ?? 0],
      initial: over?.note,
    );
    if (text != null) {
      await ref.read(libraryProvider).updateAnnotation(id, note: text.isEmpty ? null : text, clearNote: text.isEmpty);
    }
  }

  Future<void> _tapHighlight(int page, Offset fraction) async {
    final PageText? t = _texts[page];
    if (t == null) return;
    final int? i = t.indexAt(fraction);
    if (i == null) return;
    for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'highlight')) {
      final Locator l = Locator.fromJson(a.locator);
      if (l.page == page && l.pageStart != null && i >= l.pageStart! && i < l.pageStart! + l.length) {
        final String? text = await showNoteSheet(
          context,
          quote: a.quote,
          color: _theme.highlights[a.color ?? 0],
          initial: a.note,
          onDelete: () async {
            await ref.read(libraryProvider).deleteAnnotation(a.id);
            if (mounted) {
              AppSnackbar.undo(context, 'Highlight removed', () => ref.read(libraryProvider).restoreAnnotation(a));
            }
          },
        );
        if (text != null) {
          await ref
              .read(libraryProvider)
              .updateAnnotation(a.id, note: text.isEmpty ? null : text, clearNote: text.isEmpty);
        }
        return;
      }
    }
  }

  Annotation? get _bookmarkHere => _annotations
      .where((Annotation a) => a.kind == 'bookmark' && Locator.fromJson(a.locator).page == _page)
      .firstOrNull;

  Future<void> _toggleBookmark() async {
    final Annotation? b = _bookmarkHere;
    if (b != null) {
      await ref.read(libraryProvider).deleteAnnotation(b.id);
      if (mounted) {
        AppSnackbar.undo(context, 'Bookmark removed', () => ref.read(libraryProvider).restoreAnnotation(b));
      }
      return;
    }
    final PageText t = await _text(_page);
    if (!mounted) return;
    final Locator l = Locator.inPage(
      _page,
      t.text,
      0,
      length: math.min(24, t.text.length),
      progress: (_page - 1) / _pages,
    );
    final String flat = t.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    await ref
        .read(libraryProvider)
        .addAnnotation(
          AnnotationsCompanion.insert(
            fingerprint: doc.fingerprint,
            kind: 'bookmark',
            locator: l.toJson(),
            quote: Value<String>('${flat.substring(0, math.min(60, flat.length))}…'),
            label: Value<String>('Page $_page'),
            progress: Value<double>(l.progress),
            mode: const Value<String>('page'),
            createdAt: DateTime.now(),
          ),
        );
    if (mounted) AppSnackbar.info(context, 'Bookmarked page $_page');
  }

  // ------------------------------------------------------------ search

  /// A keystroke: wait [Motion.searchDelay] for the next one before scanning.
  void _searchSoon(String q) {
    _searchTimer?.cancel();
    _searchTimer = Timer(Motion.searchDelay, () => unawaited(_search(q)));
  }

  /// Which search is current: a newer one stops an older one's loop.
  int _searchGen = 0;

  Future<void> _search(String q) async {
    final String needle = q.trim();
    final int gen = ++_searchGen;
    // One rebuild clears the old hits drawn on the pages.
    setState(() {
      _query = needle;
      _hits = const <(int, int, int)>[];
      _hit = 0;
      _indexed = 0;
    });
    _searchTick.value++;
    if (needle.length < 2) return;
    final List<(int, int, int)> hits = <(int, int, int)>[];
    _hitsClock = Stopwatch()..start();
    bool went = false;
    final int here = _page;
    for (int p = 1; p <= _pages; p++) {
      if (gen != _searchGen || !mounted) return;
      final String hay = await _plainText(p);
      if (gen != _searchGen || !mounted) return;
      for (final (int at, int end) in searchRanges(hay, needle)) {
        hits.add((p, at, end - at));
      }
      // The count updates as the index builds, at most every [Motion.coalesce], and
      // only the search bar and results panel rebuild.
      _indexed = p;
      if (_hitsClock.elapsed >= Motion.coalesce || p == _pages) {
        _hitsClock.reset();
        _hits = List<(int, int, int)>.of(hits);
        _searchTick.value++;
        // The pages draw the final set of hits once, not once per page indexed.
        if (p == _pages && mounted) setState(() {});
      }
      // The hit nearest the page in front: the first one from here on.
      if (!went && hits.isNotEmpty && hits.last.$1 >= here) {
        went = true;
        _hits = List<(int, int, int)>.of(hits);
        unawaited(_goToHit(hits.indexWhere(((int, int, int) h) => h.$1 >= here)));
      }
    }
    // Nothing from here on: the last one before it.
    if (!went && hits.isNotEmpty && gen == _searchGen && mounted) {
      _hits = List<(int, int, int)>.of(hits);
      unawaited(_goToHit(hits.length - 1));
    }
  }

  /// Closing search stops a scan in flight, lets go of the index and puts the keyboard away.
  /// The keyboard opens once, here: the field has no autofocus, so nothing else can bring it back.
  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _searchGen++;
    _searchTimer?.cancel();
    _plain.clear();
    dismissKeyboard();
    _searchText.clear();
    setState(() {
      _searching = false;
      _hits = const <(int, int, int)>[];
      _query = '';
    });
    _searchTick.value++;
  }

  Future<void> _goToHit(int i) async {
    if (_hits.isEmpty) return;
    final int gen = _searchGen;
    setState(() => _hit = i % _hits.length);
    _searchTick.value++;
    final (int p, int idx, int _) = _hits[_hit];
    // Rectangles only for the page of this hit.
    final PageText t = await _text(p);
    if (!mounted || gen != _searchGen) return;
    _goToPage(p, fraction: idx < t.rects.length ? math.max(0, t.rects[idx].top - 0.1) : 0);
  }

  // ------------------------------------------------------------ chrome

  void _toggleChrome() {
    if (_searching) return;
    setState(() => _chrome = !_chrome);
    unawaited(SystemChrome.setEnabledSystemUIMode(_chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky));
  }

  /// The PDF's contents as (title, page, level): its own outline when it has
  /// one, else the headings Reader mode found. Page and Reader mode show the
  /// same list.
  List<(String, int, int)> get _toc {
    final List<(String, int, int)> toc = <(String, int, int)>[];
    void walk(List<PdfOutlineNode> nodes, int level) {
      for (final PdfOutlineNode n in nodes) {
        if (n.dest != null) toc.add((n.title, n.dest!.pageNumber, level));
        walk(n.children, level + 1);
      }
    }

    walk(_outline, 0);
    final ReadingDocument? r = _reflow;
    if (toc.isEmpty && r != null) {
      for (final TocEntry t in r.toc) {
        final SourceRef? src = r.sections[t.section].blocks[t.block].source;
        if (src != null) toc.add((t.title, src.locate(0).$1, t.level));
      }
    }
    return toc;
  }

  Future<void> _contents() async {
    if (_outline.isEmpty) {
      final List<PdfOutlineNode>? o = await _outlineLoad;
      if (!mounted) return;
      if (o != null && _outline.isEmpty) _outline = o;
    }
    // Headings come from the reflow; prepare it if the PDF has no outline.
    if (_outline.isEmpty && _reflow == null) await _ensureReflow();
    if (!mounted) return;
    final List<(String, int, int)> toc = _toc;
    int current = -1;
    for (int i = 0; i < toc.length; i++) {
      if (toc[i].$2 <= _page) current = i;
    }
    await showReaderSheet<void>(context, heightFactor: 0.9, (BuildContext ctx) {
      void go(int page) {
        Navigator.of(ctx).pop();
        _goToPage(page);
      }

      MarkRow row(Annotation a) {
        final Locator l = Locator.fromJson(a.locator);
        return MarkRow(annotation: a, label: a.label, where: 'p. ${l.page ?? 1}', onTap: () => go(l.page ?? 1));
      }

      return ContentsSheet(
        title: doc.record.title ?? _stem(doc.ref.name),
        theme: _theme,
        toc: <TocRow>[
          for (int i = 0; i < toc.length; i++)
            TocRow(
              title: toc[i].$1,
              level: toc[i].$3,
              where: 'p. ${toc[i].$2}',
              current: i == current,
              onTap: () => go(toc[i].$2),
            ),
        ],
        bookmarks: <MarkRow>[
          for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'bookmark')) row(a),
        ],
        highlights: <MarkRow>[
          for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'highlight')) row(a),
        ],
      );
    });
  }

  Future<void> _thumbnails() async {
    final int? page = await Navigator.of(context).push<int>(
      PageRouteBuilder<int>(
        transitionDuration: Motion.of(context, Motion.containerTransform),
        reverseTransitionDuration: Motion.of(context, Motion.containerTransform),
        pageBuilder: (BuildContext ctx, Animation<double> a, Animation<double> b) => _Thumbnails(
          renderer: _renderer!,
          pages: _pages,
          current: _page,
          bookmarked: <int>{
            for (final Annotation a in _annotations.where((Annotation a) => a.kind == 'bookmark'))
              Locator.fromJson(a.locator).page ?? 0,
          },
          look: _look(),
          aspect: (int p) => _pdf!.pages[p - 1].width / _pdf!.pages[p - 1].height,
        ),
        transitionsBuilder: (BuildContext ctx, Animation<double> a, Animation<double> b, Widget child) =>
            FadeTransition(
              opacity: CurvedAnimation(parent: a, curve: Motion.decelerate),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.96, end: 1).animate(CurvedAnimation(parent: a, curve: Motion.spring)),
                child: child,
              ),
            ),
      ),
    );
    if (page != null) _jumpWithBack(page);
  }

  Future<void> _toggleCrop() async {
    final ReadingPrefsController ctl = ref.read(readingPrefsProvider.notifier);
    final bool on = !ref.read(readingPrefsProvider).pdfCrop;
    ctl.update((ReadingPrefs p) => p.copyWith(pdfCrop: on));
    if (on && mounted) {
      AppSnackbar.undo(context, 'Margins cropped', () => ctl.update((ReadingPrefs p) => p.copyWith(pdfCrop: false)));
    }
  }

  PageLook _look({int? page}) {
    final ReadingPrefs prefs = ref.read(readingPrefsProvider);
    final ReadingTheme t = _theme;
    final bool recolour = prefs.pdfRecolour && t.id != ReadingThemeId.light;
    return PageLook(
      paper: recolour ? t.paper.toARGB32() : null,
      ink: recolour ? t.ink.toARGB32() : null,
      crop: page != null && prefs.pdfCrop ? _crops[page] : null,
    );
  }

  Future<void> _bookInfo() async {
    final List<Annotation> hl = _annotations.where((Annotation a) => a.kind == 'highlight').toList();
    final int notes = hl.where((Annotation a) => a.note != null).length;
    final String title = doc.record.title ?? _stem(doc.ref.name);
    await showBookInfo(
      context,
      cover: CoverArt(
        title: title,
        author: doc.record.author,
        fingerprint: doc.fingerprint,
        format: doc.format,
        width: 64,
        height: 92,
      ),
      title: title,
      author: doc.record.author,
      facts: <(String, String)>[
        ('Location', ''),
        ('Size', '${Files.size(doc.ref.size)} · PDF'),
        ('Pages', '$_pages'),
        ('Progress', '${(pdfProgress(_page, _pages, _pageOffset, atEnd: _atEnd) * 100).round()}% · Page $_page'),
        ('Highlights', '${hl.length}${notes > 0 ? ' · $notes ${notes == 1 ? 'note' : 'notes'}' : ''}'),
        ('Added', Files.when(doc.record.addedAt.millisecondsSinceEpoch)),
      ],
      highlights: hl.length,
      ref: doc.ref,
      onExport: () async {
        final StringBuffer md = StringBuffer('# $title\n');
        for (final Annotation a in hl..sort((Annotation a, Annotation b) => a.progress.compareTo(b.progress))) {
          md.write('\n> ${a.quote}\n\n${a.label}\n');
          if (a.note != null) md.write('\n${a.note}\n');
        }
        await Platform.shareText(md.toString(), subject: 'Highlights from $title');
      },
    );
  }

  void _onAuto() {
    final SharedPreferences p = ref.read(prefsProvider);
    unawaited(ComfortPrefs.setLevel(p, 'pdf', _auto.level));
    unawaited(ComfortPrefs.setSeconds(p, _auto.seconds));
    if (!ref.read(readingPrefsProvider).keepScreenOn) unawaited(Platform.keepScreenOn(on: _auto.running));
    if (mounted) setState(() {});
  }

  Future<void> _openSleep() => showSleepTimerSheet(context, _sleep, readAloud: false);

  Future<void> _openComfort() {
    final bool paged = ref.read(readingPrefsProvider).pdfLayout == PdfLayout.paged;
    if (_auto.paged != paged) {
      _auto
        ..pause()
        ..paged = paged;
    }
    return showComfortSheet(context, auto: _auto, timer: _sleep, onSleep: () => unawaited(_openSleep()));
  }

  Future<void> _goToSheet() async {
    if (!mounted) return;
    final int? page = await showGoToSheet(context, current: _page, pages: _pages);
    if (page != null && page != _page) _jumpWithBack(page);
  }

  Future<void> _overflow(BuildContext anchor) async {
    final String? choice = await showAppMenu<String>(
      context: context,
      anchorContext: anchor,
      entries: const <AppMenuEntry<String>>[
        AppMenuEntry<String>(value: 'search', label: 'Search in PDF', icon: AppIcons.search),
        kReaderModeEntry,
        AppMenuEntry<String>(value: 'goto', label: 'Go to page', icon: AppIcons.arrowForward),
        AppMenuEntry<String>(value: 'info', label: 'Book info', icon: AppIcons.info),
        kInsightsEntry,
        AppMenuEntry<String>(value: 'auto', label: 'Auto-scroll or page turn', icon: AppIcons.autoplay),
        AppMenuEntry<String>(value: 'share', label: 'Share file', icon: AppIcons.share),
        AppMenuEntry<String>.divider(),
        AppMenuEntry<String>(value: 'other', label: 'Open in another app', icon: AppIcons.openInNew),
      ],
    );
    switch (choice) {
      case 'search':
        _openSearch();
      case 'reader':
        await _toReader();
      case 'goto':
        await _goToSheet();
      case 'info':
        await _bookInfo();
      case 'insights':
        if (mounted) await showDocInsights(context, doc);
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
    // Page settings' switch applies at once (Auto-scroll keeps it lit anyway).
    ref.listen<bool>(readingPrefsProvider.select((ReadingPrefs p) => p.keepScreenOn), (bool? _, bool on) {
      unawaited(Platform.keepScreenOn(on: on || _auto.running));
    });
    if (_failed) return corruptState(context, doc.ref);
    final AccessProblem? access = _access;
    if (access != null) {
      return AccessView(
        problem: access,
        onRelink: (DocRef to) async {
          if (mounted) Navigator.of(context).maybePop();
        },
        onGone: () => setState(
          () => _access = AccessProblem(
            state: FileAccess.gone,
            ref: doc.ref,
            docId: access.docId,
            sender: access.sender,
            exists: false,
            folderApp: access.folderApp,
            sdk: access.sdk,
          ),
        ),
      );
    }
    final UnfurlColors c = context.colors;
    final PdfDocument? pdf = _pdf;
    if (pdf == null) return OpeningCard(ref: doc.ref);
    // Only what the page view reads: layout, crop, and what decides the recolour look.
    final (PdfLayout, bool, bool, ReadingThemeId) prefs = ref.watch(
      readingPrefsProvider.select(
        (ReadingPrefs p) => (
          p.pdfLayout,
          p.pdfCrop,
          p.pdfRecolour,
          p.themeFor(darkChrome: c.isDark, amoledChrome: c.tone == Tone.amoled),
        ),
      ),
    );
    ref.watch(settingsProvider.select((AppSettings s) => s.family));
    if (prefs.$2) _ensureCrops();
    final Widget page = _pageView(c, prefs.$1, prefs.$2);
    final Widget? reader = !_reader && _reflow == null
        ? null
        : AnimatedSwitcher(
            duration: Motion.of(context, Motion.fast),
            child: KeyedSubtree(
              key: ValueKey<bool>(_reflow == null),
              child: _reflow == null && _reflowFailed
                  ? _reflowFailedState()
                  : _reflow == null
                  ? OpeningCard(
                      ref: doc.ref,
                      label: 'Preparing Reader mode',
                      immediate: true,
                      progress: _reflowProgress,
                      onClose: () => _toPage(_readerStart ?? Locator(page: _page)),
                      pages: _pages,
                      onKeepReading: () => _toPage(_readerStart ?? Locator(page: _page)),
                    )
                  : _readerView(),
            ),
          );
    return UnfurlSwitcher(
      reader: _reader,
      anchorY: MediaQuery.paddingOf(context).top + 64,
      page: page,
      readerChild: reader,
    );
  }

  void _ensureCrops() {
    for (int p = math.max(1, _page - 2); p <= math.min(_pages, _page + 3); p++) {
      if (_crops.containsKey(p)) continue;
      _crops[p] = const Rect.fromLTRB(0, 0, 1, 1);
      unawaited(
        _renderer!.contentBox(p).then((Rect r) {
          if (mounted) setState(() => _crops[p] = r);
        }),
      );
    }
  }

  Widget _reflowFailedState() => DocStateScaffoldWithToggle(
    title: doc.record.title ?? _stem(doc.ref.name),
    onPage: () => _toPage(_readerStart ?? Locator(page: _page)),
    state: EmptyState(
      icon: AppIcons.documentScanner,
      tone: EmptyTone.neutral,
      small: true,
      title: 'Reader mode couldn’t be prepared',
      message: 'Something in this file stopped it. Page view still shows every page as it is.',
      actions: <Widget>[
        AppButton(
          label: 'Back to Page view',
          icon: AppIcons.article,
          onPressed: () => _toPage(_readerStart ?? Locator(page: _page)),
        ),
      ],
    ),
  );

  Widget _readerView() {
    final ReadingDocument r = _reflow!;
    final String title = doc.record.title ?? _stem(doc.ref.name);
    if (r.scanned) {
      return DocStateScaffoldWithToggle(
        title: title,
        onPage: () => _toPage(_readerStart ?? Locator(page: _page)),
        state: EmptyState(
          icon: AppIcons.documentScanner,
          tone: EmptyTone.neutral,
          small: true,
          title: 'Reader mode isn’t available for this file yet',
          message: 'Its pages are scanned images with no text to reflow. Page view shows them exactly as they are.',
          actions: <Widget>[
            AppButton(
              label: 'Back to Page view',
              icon: AppIcons.article,
              onPressed: () => _toPage(_readerStart ?? Locator(page: _page)),
            ),
          ],
        ),
      );
    }
    return ReaderScaffold(
      key: _readerKey,
      ownsWindow: false,
      doc: doc,
      reading: r,
      layoutCache: _layouts,
      start: _readerStart,
      onPageMode: _toPage,
      contents: _outline.isEmpty
          ? null
          : <(String, int, Locator)>[
              for (final (String t, int page, int level) in _toc) (t, level, Locator(page: page, pageStart: 0)),
            ],
      pageLabel: (SourceRef src) => 'p. ${src.page}',
      overlay: r.simplified && !_simplifiedSeen
          ? _Note(
              text: 'Some layout may be simplified',
              onClose: () {
                setState(() => _simplifiedSeen = true);
                unawaited(ref.read(prefsProvider).setBool('pdf.simplified.${doc.fingerprint}', true));
              },
            )
          : null,
    );
  }

  Widget _pageView(UnfurlColors c, PdfLayout layout, bool crop) {
    final bool selecting = _selection != null;
    final String title = doc.record.title ?? _stem(doc.ref.name);
    return PopScope(
      // Back closes a selection or search first, then leaves the book.
      canPop: !selecting && !_searching,
      onPopInvokedWithResult: (bool did, Object? _) {
        if (did) return;
        if (selecting) return _clearSelection();
        if (_searching) return searchBack(context, _closeSearch);
      },
      child: Scaffold(
        // As in the reader: the keyboard over a sheet must not resize the pages (each resize re-lays them out).
        resizeToAvoidBottomInset: false,
        backgroundColor: c.surfaceContainer,
        body: Stack(
          key: _bodyKey,
          children: <Widget>[
            Positioned.fill(
              child: ValueListenableBuilder<int>(
                valueListenable: _pageN,
                // The tracker only needs the page number; the child (the page surface) is built once.
                builder: (BuildContext context, int page, Widget? child) =>
                    TrackedPages(fingerprint: doc.fingerprint, format: doc.format.id, page: page - 1, child: child!),
                child: Listener(
                  onPointerDown: (_) {
                    if (_auto.running) _auto.pause(byTouch: true);
                    _sleep.touched();
                  },
                  child: PdfPages(
                    key: _pagesKey,
                    pdf: _pdf!,
                    renderer: _renderer!,
                    initialPage: _page,
                    paged: layout == PdfLayout.paged,
                    topInset: MediaQuery.paddingOf(context).top + (_chrome ? 64 : 0) + Space.md,
                    lookFor: (int p) => _look(page: p),
                    paintFor: _paintFor,
                    pageAspect: (int p) {
                      final PdfPage pg = _pdf!.pages[p - 1];
                      final Rect box = (crop ? _crops[p] : null) ?? const Rect.fromLTRB(0, 0, 1, 1);
                      return (pg.width * box.width) / (pg.height * box.height);
                    },
                    cropFor: (int p) => crop ? _crops[p] : null,
                    needText: (int p) => unawaited(_text(p)),
                    onPage: _onPageChanged,
                    onTap: (int page, Offset fraction, double x) async {
                      if (_selection != null) return _clearSelection();
                      for (final PdfLink l in await _linksOf(page)) {
                        final PdfPage pg = _pdf!.pages[page - 1];
                        for (final PdfRect r in l.rects) {
                          final Rect f = Rect.fromLTRB(
                            r.left / pg.width,
                            1 - r.top / pg.height,
                            r.right / pg.width,
                            1 - r.bottom / pg.height,
                          );
                          if (f.contains(fraction)) {
                            if (l.dest != null) {
                              return _jumpWithBack(l.dest!.pageNumber);
                            }
                            if (l.url != null) {
                              return Platform.openUrl(l.url.toString());
                            }
                          }
                        }
                      }
                      final PageText? t = _texts[page];
                      if (t != null) {
                        final int? i = t.indexAt(fraction);
                        if (i != null &&
                            _annotations.any((Annotation a) {
                              final Locator l = Locator.fromJson(a.locator);
                              return a.kind == 'highlight' &&
                                  l.page == page &&
                                  l.pageStart != null &&
                                  i >= l.pageStart! &&
                                  i < l.pageStart! + l.length;
                            })) {
                          return _tapHighlight(page, fraction);
                        }
                      }
                      if (layout == PdfLayout.paged && x < 0.25) {
                        return _goToPage(_page - _step, animate: true);
                      }
                      if (layout == PdfLayout.paged && x > 0.75) {
                        return _goToPage(_page + _step, animate: true);
                      }
                      _toggleChrome();
                    },
                    onLongPressStart: _onLongPress,
                    onLongPressMove: _extendSelection,
                    onLongPressEnd: _endSelectionDrag,
                  ),
                ),
              ),
            ),
            // The page chip in immersive.
            if (!_chrome && !_searching)
              Positioned(
                bottom: MediaQuery.paddingOf(context).bottom + 28,
                left: 0,
                right: 0,
                child: Center(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _pageN,
                    builder: (BuildContext context, int page, Widget? _) =>
                        TimedChip(key: ValueKey<int>(page), text: '$page / $_pages', duration: Motion.chipPage),
                  ),
                ),
              ),
            _searchOverlay(),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ChromeSwitch(
                showAlternate: _searching,
                alternate: SearchHeader(
                  hint: 'Search in PDF',
                  controller: _searchText,
                  focusNode: _searchFocus,
                  onChanged: _searchSoon,
                  onClose: _closeSearch,
                ),
                primary: ChromeSlide(
                  visible: _chrome,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _pageN,
                    builder: (BuildContext context, int page, Widget? _) => ReaderTopBar(
                      title: title,
                      onBack: () => Navigator.of(context).maybePop(),
                      toggle: ModeToggle(reader: false, onChanged: (bool r) => r ? _toReader() : null),
                      actions: <Widget>[
                        Builder(
                          builder: (BuildContext b) => AppIconButton(
                            icon: AppIcons.moreVert,
                            semanticLabel: 'More options',
                            onPressed: () => _overflow(b),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ChromeSwitch(
                showAlternate: _searching,
                fromTop: false,
                alternate: const SizedBox.shrink(),
                primary: ChromeSlide(
                  visible: _chrome,
                  fromTop: false,
                  child: ReaderBottomBar(
                    children: <Widget>[
                      ValueListenableBuilder<int>(
                        valueListenable: _pageN,
                        builder: (BuildContext context, int page, Widget? _) => BarLabels(
                          onTap: () => unawaited(_goToSheet()),
                          page: page,
                          pages: _pages,
                          noun: 'Page',
                          percent: (_pages <= 1 ? 0 : (page - 1) / (_pages - 1) * 100).round(),
                          chapterTitle: _chapterLabel(page),
                        ),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: _pageN,
                        builder: (BuildContext context, int page, Widget? _) => PageScrubber(
                          value: _pages <= 1 ? 0 : (page - 1) / (_pages - 1),
                          tick: _lastPage == null ? null : (_lastPage! - 1) / math.max(1, _pages - 1),
                          label: (double v) {
                            final int p = (v * (_pages - 1)).round() + 1;
                            final String? section = _sectionTitle(p);
                            return section == null ? 'p. $p' : 'p. $p · $section';
                          },
                          preview: (double v) {
                            final int p = (v * (_pages - 1)).round() + 1;
                            return _Thumb(renderer: _renderer!, page: p, look: _look(), width: 96);
                          },
                          onDragging: (bool d) {
                            if (d) _lastPage = _page;
                            setState(() {});
                          },
                          onChanged: (double v) => _jumpWithBack((v * (_pages - 1)).round() + 1),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          AppIconButton(icon: AppIcons.toc, semanticLabel: 'Contents', onPressed: _contents),
                          AppIconButton(icon: AppIcons.gridView, semanticLabel: 'Pages', onPressed: _thumbnails),
                          AppIconButton(
                            icon: AppIcons.crop,
                            active: crop,
                            semanticLabel: crop ? 'Show margins' : 'Crop margins',
                            onPressed: _toggleCrop,
                          ),
                          AppIconButton(
                            icon: AppIcons.displaySettings,
                            semanticLabel: 'Page settings',
                            onPressed: () => showReadingSettings(context, pdf: true),
                          ),
                          ValueListenableBuilder<int>(
                            valueListenable: _pageN,
                            builder: (BuildContext context, int page, Widget? _) {
                              final Annotation? bookmark = _bookmarkHere;
                              return AppIconButton(
                                icon: bookmark != null ? AppIcons.bookmark : AppIcons.bookmarkAdd,
                                fill: bookmark != null,
                                active: bookmark != null,
                                semanticLabel: bookmark != null ? 'Remove bookmark' : 'Bookmark this page',
                                onPressed: _toggleBookmark,
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_backChip != null)
              Positioned(
                bottom: MediaQuery.paddingOf(context).bottom + (_chrome ? 168 : 72),
                left: 0,
                right: 0,
                child: Center(
                  child: TimedChip(
                    key: ValueKey<int>(_backSeq),
                    text: _backChip!,
                    onDone: () => setState(() => _backChip = null),
                    icon: _backAhead ? AppIcons.arrowForward : AppIcons.back,
                    iconAfter: _backAhead,
                    duration: Motion.chipScrubBack,
                    onTap: () {
                      final int? to = _backTo;
                      setState(() => _backChip = null);
                      if (to != null) _goToPage(to);
                    },
                  ),
                ),
              ),
            if (_auto.enabled && !_reader)
              Positioned(
                right: Space.lg,
                bottom: MediaQuery.paddingOf(context).bottom + 28,
                child: AutoControl(auto: _auto),
              ),
            if (selecting) Positioned.fill(child: _selectionLayer()),
          ],
        ),
      ),
    );
  }

  /// The outline entry the page falls under, as the file names it.
  String? _outlineTitle(int page) {
    String? best;
    void walk(List<PdfOutlineNode> nodes) {
      for (final PdfOutlineNode n in nodes) {
        if (n.dest != null && n.dest!.pageNumber <= page) best = n.title;
        walk(n.children);
      }
    }

    walk(_outline);
    return best;
  }

  static final RegExp _chapterWord = RegExp(r'^CHAPTER ([IVXLC\d]+)', caseSensitive: false);

  String? _sectionTitle(int page) {
    final String? best = _outlineTitle(page);
    if (best == null) return null;
    final RegExpMatch? m = _chapterWord.firstMatch(best);
    return m == null ? (best.length > 18 ? '${best.substring(0, 18)}…' : best) : 'Ch. ${m[1]}';
  }

  /// The footer's right label: "Chapter 7", or the entry's title, which the label shortens by fit.
  String? _chapterLabel(int page) {
    final String? best = _outlineTitle(page);
    if (best == null) return null;
    final RegExpMatch? m = _chapterWord.firstMatch(best);
    return m == null ? best : 'Chapter ${m[1]}';
  }

  /// The selection's handles and toolbar, following the page as it scrolls
  /// or zooms. The toolbar steps aside while a finger or handle drags.
  Widget _selectionLayer() => ListenableBuilder(
    listenable: _pagesKey.currentState?.geometry ?? const AlwaysStoppedAnimation<double>(0),
    builder: (BuildContext context, Widget? _) {
      final List<Rect> boxes = _selectionBoxes();
      if (boxes.isEmpty) return const SizedBox.shrink();
      final Size screen = MediaQuery.sizeOf(context);
      final Rect bounds = Offset.zero & screen;
      final Rect all = boxes.reduce((Rect a, Rect b) => a.expandToInclude(b));
      final Color colour = _theme.handle;
      final Offset startEdge = boxes.first.bottomLeft, endEdge = boxes.last.bottomRight;
      Widget handle({required bool start}) {
        final Offset at = SelectionHandle.topLeft(start ? startEdge : endEdge, start: start);
        return Positioned(
          key: ValueKey<bool>(start),
          left: at.dx,
          top: at.dy,
          child: SelectionHandle(
            key: ValueKey<bool>(start),
            start: start,
            colour: colour,
            onDragStart: () => setState(() => _handleDragging = true),
            onDrag: (Offset edge) => _dragHandle(edge, start: start),
            onDragEnd: () => setState(() => _handleDragging = false),
          ),
        );
      }

      return Stack(
        children: <Widget>[
          if (!_selectDragging) ...<Widget>[
            if (bounds.contains(startEdge)) handle(start: true),
            if (bounds.contains(endEdge)) handle(start: false),
          ],
          if (!_selectDragging && !_handleDragging && all.overlaps(bounds)) _toolbar(all, screen.height),
        ],
      );
    },
  );

  Widget _toolbar(Rect r, double h) {
    final bool above = r.top > SelectionToolbar.clearance;
    final (int, int, int) s = _selection!;
    // Above: pinned by its bottom edge, whatever its height at this text size.
    // Below, it clears the end handle.
    return Positioned(
      left: 14,
      right: 14,
      top: above ? null : math.min(h - SelectionToolbar.clearance, r.bottom + SelectionHandle.target),
      bottom: above ? h - r.top + 8 : null,
      child: Reveal(
        child: SelectionToolbar(
          centre: r.center.dx - 14,
          theme: _theme,
          selectedColor: _highlightOver(s)?.color,
          onCopy: () {
            unawaited(copyText(_selectedText));
            _clearSelection();
            AppSnackbar.info(context, 'Copied');
          },
          onHighlight: (int i) => unawaited(_highlight(i)),
          onNote: () => unawaited(_note()),
          onReadAloud: null,
          onDefine: () {
            final String w = _selectedText;
            _clearSelection();
            unawaited(defineInMull(context, w));
          },
        ),
      ),
    );
  }

  /// The sheet's line: the count grows while the index builds.
  String get _summary {
    final bool more = _indexed < _pages;
    if (_hits.isEmpty) return more ? 'Searching…' : 'No results';
    if (_hits.length == 1 && !more) return '1 result';
    return '${_hit + 1} of ${_hits.length} ${_hits.length == 1 ? 'result' : 'results'}${more ? '…' : ''}';
  }

  /// The stepper and the results sheet: only they listen to [_searchTick].
  Widget _searchOverlay() => ListenableBuilder(
    listenable: _searchTick,
    builder: (BuildContext context, Widget? _) => Stack(
      children: <Widget>[
        SearchStepper(
          visible: _searching && _hits.isNotEmpty,
          onPrevious: () => unawaited(_goToHit(_hit - 1 + _hits.length)),
          onNext: () => unawaited(_goToHit(_hit + 1)),
        ),
        SearchResultsPanel(
          visible: _searching && _query.length >= 2,
          summary: _summary,
          count: _hits.length,
          current: _hit,
          session: _searchGen,
          open: _resultsOpen,
          onToggle: () {
            _resultsOpen = !_resultsOpen;
            _searchTick.value++;
          },
          itemBuilder: _hitRow,
        ),
      ],
    ),
  );

  Widget _hitRow(BuildContext context, int i, bool cur) {
    final UnfurlColors c = context.colors;
    final (int p, int at, int len) = _hits[i];
    final String t = (_texts[p]?.text ?? _plain[p] ?? '').replaceAll(RegExp(r'\s'), ' ');
    final int a = math.max(0, at - 24), b = math.min(t.length, at + len + 36);
    return ColoredBox(
      color: c.primaryContainer.withValues(alpha: cur ? 1 : 0),
      child: PressableRow(
        onTap: () => unawaited(_goToHit(i)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.screen, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Space.md,
            children: <Widget>[
              SizedBox(
                width: 40,
                child: Text(
                  'p. $p',
                  style: UnfurlType.monoLabel.copyWith(color: cur ? c.onPrimaryContainer : c.onSurfaceVariant),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: <TextSpan>[
                      TextSpan(text: '…${t.substring(a, at)}'),
                      TextSpan(
                        text: t.substring(at, math.min(t.length, at + len)),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontVariations: <FontVariation>[FontVariation('wght', 700)],
                        ),
                      ),
                      TextSpan(text: '${t.substring(math.min(t.length, at + len), b)}…'),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: UnfurlType.note.copyWith(height: 1.4, color: cur ? c.onPrimaryContainer : c.onSurface),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A blocking state with the reader's top bar and the mode toggle (the
/// scanned PDF, R5).
class DocStateScaffoldWithToggle extends StatelessWidget {
  const DocStateScaffoldWithToggle({required this.title, required this.onPage, required this.state, super.key});

  final String title;
  final VoidCallback onPage;
  final Widget state;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: <Widget>[
        ReaderTopBar(
          title: title,
          onBack: () => Navigator.of(context).maybePop(),
          toggle: ModeToggle(reader: true, onChanged: (bool r) => r ? null : onPage()),
        ),
        Expanded(child: state),
      ],
    ),
  );
}

/// "Some layout may be simplified": a quiet card with a close button.
class _Note extends StatelessWidget {
  const _Note({required this.text, required this.onClose});

  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      decoration: BoxDecoration(
        color: c.surfaceContainer,
        borderRadius: BorderRadius.circular(Space.lg),
        border: Border.all(color: c.outline),
      ),
      child: Row(
        spacing: 10,
        children: <Widget>[
          AppIcon(AppIcons.info, size: 20, color: c.icon),
          Expanded(
            child: Text(text, style: UnfurlType.note.copyWith(height: 1.4, color: c.onSurface)),
          ),
          AppIconButton(icon: AppIcons.close, filled: false, semanticLabel: 'Dismiss', onPressed: onClose),
        ],
      ),
    );
  }
}

const int _thumbColumns = 3;
const double _thumbGap = 14;

double _thumbRatio(double a) => a / (1 + 0.16 / a * 0.71);

/// The row to show: the current page's, or in a filtered list the first entry at or after it (else the last).
@visibleForTesting
int thumbnailIndex(List<int> pages, int current) {
  if (pages.isEmpty) return 0;
  final int i = pages.indexWhere((int p) => p >= current);
  return i < 0 ? pages.length - 1 : i;
}

/// Scroll offset that centres grid item [index] (clamped at the top; the scrollable clamps the end).
@visibleForTesting
double thumbnailOffset({
  required int index,
  required double gridWidth,
  required double aspect,
  required double viewport,
}) {
  final double cellW = (gridWidth - (_thumbColumns - 1) * _thumbGap) / _thumbColumns;
  final double cellH = cellW / _thumbRatio(aspect);
  final double top = (index ~/ _thumbColumns) * (cellH + Space.lg);
  return math.max(0, top - (viewport - cellH) / 2);
}

/// A rendered page thumbnail.
class _Thumb extends StatefulWidget {
  const _Thumb({required this.renderer, required this.page, required this.look, required this.width});

  final PageRenderer renderer;
  final int page;
  final PageLook look;
  final double width;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  @override
  Widget build(BuildContext context) {
    final int px = (widget.width * MediaQuery.devicePixelRatioOf(context)).round();
    final ui.Image? img = widget.renderer.cached(widget.page, px, widget.look);
    if (img == null || img.width < px) {
      unawaited(
        widget.renderer.render(widget.page, px, widget.look).then((ui.Image? done) {
          // A page that failed to render gives null: nothing new to draw.
          if (done != null && mounted) setState(() {});
        }),
      );
    }
    return Container(
      color: widget.look.paper == null ? Colors.white : Color(widget.look.paper!),
      child: img == null ? null : RawImage(image: img, fit: BoxFit.contain),
    );
  }
}

/// Thumbnails (R3): "Pages", All or Bookmarked, a three-column grid with
/// the current page ringed.
class _Thumbnails extends StatefulWidget {
  const _Thumbnails({
    required this.renderer,
    required this.pages,
    required this.current,
    required this.bookmarked,
    required this.look,
    required this.aspect,
  });

  final PageRenderer renderer;
  final int pages;
  final int current;
  final Set<int> bookmarked;
  final PageLook look;
  final double Function(int page) aspect;

  @override
  State<_Thumbnails> createState() => _ThumbnailsState();
}

class _ThumbnailsState extends State<_Thumbnails> {
  bool _bookmarkedOnly = false;
  ScrollController? _scroll;

  List<int> get _list => <int>[
    for (int p = 1; p <= widget.pages; p++)
      if (!_bookmarkedOnly || widget.bookmarked.contains(p)) p,
  ];

  /// Built in the first layout (it needs the grid's size), and again when the tab changes, already at the right place.
  ScrollController _controller(BoxConstraints box, List<int> pages) => _scroll ??= ScrollController(
    initialScrollOffset: thumbnailOffset(
      index: thumbnailIndex(pages, widget.current),
      gridWidth: box.maxWidth - 2 * Space.screen,
      aspect: widget.aspect(1),
      viewport: box.maxHeight,
    ),
  );

  void _setTab(bool bookmarked) {
    if (bookmarked == _bookmarkedOnly) return;
    setState(() {
      _bookmarkedOnly = bookmarked;
      _scroll?.dispose();
      _scroll = null;
    });
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final List<int> pages = _list;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.screen, Space.sm),
              child: Row(
                spacing: Space.sm,
                children: <Widget>[
                  AppIconButton(
                    icon: AppIcons.close,
                    semanticLabel: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text('Pages', style: UnfurlType.headerTitle.copyWith(color: c.onSurface)),
                  ),
                  Text('${widget.pages}', style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.screen, Space.xs, Space.screen, Space.lg),
              child: Row(
                spacing: Space.sm,
                children: <Widget>[
                  PillChip(label: 'All', selected: !_bookmarkedOnly, onTap: () => _setTab(false)),
                  PillChip(
                    label: 'Bookmarked',
                    selected: _bookmarkedOnly,
                    leading: const AppIcon(AppIcons.bookmark, size: 18),
                    onTap: () => _setTab(true),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints box) => GridView.builder(
                  controller: _controller(box, pages),
                  padding: const EdgeInsets.fromLTRB(Space.screen, 0, Space.screen, Space.bottomSafe),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _thumbColumns,
                    mainAxisSpacing: Space.lg,
                    crossAxisSpacing: _thumbGap,
                    childAspectRatio: _thumbRatio(widget.aspect(1)),
                  ),
                  itemCount: pages.length,
                  itemBuilder: (BuildContext context, int i) {
                    final int p = pages[i];
                    final bool cur = p == widget.current;
                    return Semantics(
                      button: true,
                      label: 'Page $p${cur ? ', current' : ''}',
                      child: Pressable(
                        kind: PressKind.card,
                        child: GestureDetector(
                          onTap: () => Navigator.of(context).pop(p),
                          child: Column(
                            spacing: 6,
                            children: <Widget>[
                              Expanded(
                                child: AspectRatio(
                                  aspectRatio: widget.aspect(p),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      border: Border.all(color: cur ? c.primary : c.outline, width: cur ? 3 : 1),
                                    ),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: <Widget>[
                                        _Thumb(renderer: widget.renderer, page: p, look: widget.look, width: 110),
                                        if (widget.bookmarked.contains(p))
                                          Positioned(
                                            top: -2,
                                            right: 4,
                                            child: AppIcon(AppIcons.bookmark, fill: true, size: 20, color: c.primary),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Text(
                                '$p',
                                style: UnfurlType.monoLabel
                                    .copyWith(color: cur ? c.accent : c.onSurfaceVariant)
                                    .copyWith(fontWeight: cur ? FontWeight.w700 : FontWeight.w500),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
