import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/files.dart';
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
import '../../design_system/search_field.dart';
import '../../formats/format_problem.dart';
import '../../formats/format_registry.dart';
import '../../formats/office/docx.dart';
import '../../formats/office/pptx.dart';
import '../../formats/reading_document.dart';
import '../reader/chrome.dart';
import '../reader/reader_scaffold.dart';
import '../reader/engine/layout.dart' show ReaderLayoutCache;
import '../reader/sheets.dart';
import '../reader/unfurl_transition.dart';
import '../settings/settings_controller.dart';
import '../insights/book_insights.dart';
import '../viewer/document_screen.dart';

/// The overflow every Office viewer shares (board 4, V1): copy, share, file
/// info, and "Open in another app" with "Rendered approximately" under it.
Future<void> officeOverflow(
  BuildContext context,
  BuildContext anchor,
  OpenedDoc doc, {
  required String text,
  required List<(String, String)> facts,
  VoidCallback? onReader,
  VoidCallback? onSearch,
  String searchLabel = 'Search in document',
}) async {
  final String? choice = await showAppMenu<String>(
    context: context,
    anchorContext: anchor,
    entries: <AppMenuEntry<String>>[
      if (onSearch != null) AppMenuEntry<String>(value: 'search', label: searchLabel, icon: AppIcons.search),
      if (onReader != null) kReaderModeEntry,
      const AppMenuEntry<String>(value: 'copy', label: 'Copy all text', icon: AppIcons.copy),
      const AppMenuEntry<String>(value: 'share', label: 'Share file', icon: AppIcons.share),
      kInsightsEntry,
      const AppMenuEntry<String>(value: 'info', label: 'File info', icon: AppIcons.info),
      const AppMenuEntry<String>.divider(),
      const AppMenuEntry<String>(
        value: 'other',
        label: 'Open in another app',
        icon: AppIcons.openInNew,
        subtitle: 'Rendered approximately',
      ),
    ],
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'search':
      onSearch?.call();
    case 'reader':
      onReader?.call();
    case 'copy':
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) AppSnackbar.info(context, 'Copied all text');
    case 'share':
      await Platform.shareFile(doc.ref.uri, doc.ref.mime);
    case 'insights':
      await showDocInsights(context, doc);
    case 'info':
      await showBookInfo(
        context,
        cover: const SizedBox.shrink(),
        title: doc.ref.name,
        author: null,
        facts: facts,
        highlights: 0,
        ref: doc.ref,
        onExport: null,
      );
    case 'other':
      await Platform.openWith(doc.ref.uri, doc.ref.mime);
  }
}

// ------------------------------------------------------------ DOCX

/// DOCX (V1): Page view by default, the document's own sizes and alignment
/// on paper-sized pages; Reader mode reflows it into the reader, where it
/// gains highlights, notes and read aloud.
class DocxScreen extends ConsumerStatefulWidget {
  const DocxScreen({required this.doc, super.key});

  final OpenedDoc doc;

  @override
  ConsumerState<DocxScreen> createState() => _DocxScreenState();
}

class _DocxScreenState extends ConsumerState<DocxScreen> with WidgetsBindingObserver {
  Docx? _docx;
  ReadingDocument? _reading;
  bool _failed = false;
  FormatProblem? _problem;
  bool _reader = false;
  bool _chrome = true;
  Locator? _readerStart;
  List<List<int>> _pages = const <List<int>>[];
  double _laidWidth = 0;
  final ScrollController _scroll = ScrollController();
  Timer? _saveTimer;

  /// Held so the position can still be saved from dispose().
  late final Library _library;

  /// The pagination run in progress (null once done or cached), one slice per frame.
  DocxPaginator? _pager;
  Timer? _sliceTimer;
  final Stopwatch _shown = Stopwatch()..start();

  /// Finished page lists by page width: a rotation back, or a rebuild, costs nothing. Page heights do not
  /// depend on the system text scale (the page is the document's own layout) or on the colours.
  final Map<double, List<List<int>>> _paged = <double, List<List<int>>>{};

  /// Time one frame gives to pagination, and the first, synchronous slice (the first pages show at once).
  /// Work, then at least [_gap] free for frames.
  static const Duration _slice = Motion.layoutFill, _gap = Motion.layoutGap;

  /// Reader mode's laid-out pages, kept while Page view shows.
  final ReaderLayoutCache _layouts = ReaderLayoutCache();
  final ValueNotifier<int> _pageN = ValueNotifier<int>(0);
  int get _page => _pageN.value;
  set _page(int v) => _pageN.value = v;
  bool _searching = false;
  List<int> _hits = const <int>[];
  int _hit = 0;
  String _query = '';
  int _session = 0;
  bool _resultsOpen = false;
  Timer? _searchTimer;
  final TextEditingController _searchText = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider);
    WidgetsBinding.instance.addObserver(this);
    _reader = (widget.doc.mode ?? widget.doc.record.mode) == 'reader';
    _readerStart = widget.doc.resume;
    _scroll.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushSave();
    _sliceTimer?.cancel();
    _searchTimer?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    _pageN.dispose();
    _layouts.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final Uint8List? bytes = await Files.readAll(widget.doc.ref.uri);
      if (bytes == null) return _fail();
      final Docx d = await _parseDocx(bytes);
      final String name = widget.doc.ref.name;
      final ReadingDocument r = d.toReading(name);
      if (mounted) {
        setState(() {
          _docx = d;
          _reading = r;
        });
      }
    } on FormatProblem catch (p) {
      _fail(p);
    } catch (_) {
      _fail(null, true);
    }
  }

  /// Damaged or too large leaves Home and Recents unless read before (`Library.unreadable`);
  /// lost access (no [damaged], no problem) only shows the state.
  void _fail([FormatProblem? p, bool damaged = false]) {
    if (p != null || damaged) unawaited(_library.unreadable(widget.doc.fingerprint));
    if (mounted) {
      setState(() {
        _problem = p;
        _failed = true;
      });
    }
  }

  void _onScroll() {
    if (_pages.isEmpty || !_scroll.hasClients) return;
    final double pageH = _pageHeight + 16;
    final int p = (_scroll.offset / pageH).floor().clamp(0, _pages.length - 1);
    if (p != _page) {
      // Only the subtitle and the tracker listen: no rebuild of the screen.
      _page = p;
      _saveTimer?.cancel();
      _saveTimer = Timer(Motion.saveDelay, _flushSave);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _flushSave();
  }

  /// Saves the page now if a save is waiting (pause, dispose, or the debounce).
  void _flushSave() {
    if (_saveTimer?.isActive != true) return;
    _saveTimer!.cancel();
    final int p = _page;
    if (_pages.isEmpty || p >= _pages.length) return;
    unawaited(
      _library.savePosition(
        widget.doc.fingerprint,
        locator: Locator(page: (_pages[p].firstOrNull ?? 0) + 1, progress: p / math.max(1, _pages.length)).toJson(),
        // Finished only at the end of a document with more than one page.
        progress: _pages.length <= 1 ? 0 : p / (_pages.length - 1),
        where: 'Page ${p + 1} of ${_pages.length}',
        mode: 'page',
      ),
    );
  }

  double _scale = 1;
  double get _pageHeight => (_docx?.pageHeight ?? 842) * _scale;

  /// Lays the body out on pages: whole paragraphs, measured at the page's text width in the document's own
  /// sizes. The first slice runs now (called from layout, so no setState); the rest follows a slice per frame.
  void _paginate(double width, ReadingTheme theme) {
    final Docx d = _docx!;
    _sliceTimer?.cancel();
    _pager = null;
    _laidWidth = width;
    _scale = width / d.pageWidth;
    final List<List<int>>? cached = _paged[width];
    if (cached != null) {
      _pages = cached;
      return;
    }
    final double textW = (d.pageWidth - d.margins.left - d.margins.right) * _scale;
    final double textH = (d.pageHeight - d.margins.top - d.margins.bottom) * _scale;
    final DocxPaginator pager = DocxPaginator(
      d,
      textH,
      (DocxItem it) => _measure(it, textW, theme) + (it.spaceBefore + it.spaceAfter) * _scale,
    );
    _pages = pager.pages;
    if (pager.run(_slice)) {
      _paged[width] = pager.pages;
    } else {
      _pager = pager;
      _scheduleSlice(theme);
    }
  }

  void _scheduleSlice(ReadingTheme theme) {
    // Between frames and never while something moves; the page count catches
    // up a few times a second.
    _sliceTimer = Timer(_gap, () {
      final DocxPaginator? p = _pager;
      if (!mounted || p == null) return;
      if (SchedulerBinding.instance.transientCallbackCount > 0 || Haptics.scrolling) {
        _sliceTimer = Timer(Motion.warmRetry, () => _scheduleSlice(theme));
        return;
      }
      final bool done = p.run(_slice);
      if (done) {
        _paged[_laidWidth] = p.pages;
        _pager = null;
      } else {
        _scheduleSlice(theme);
      }
      if (done || _shown.elapsed >= Motion.coalesce) {
        _shown.reset();
        setState(() {});
      }
    });
  }

  /// The page holding an item, laying pages out as far as it if they aren't yet.
  int _pageOfItem(int item) {
    final DocxPaginator? p = _pager;
    if (p != null && p.laid <= item && p.run(null, until: item)) {
      _paged[_laidWidth] = p.pages;
      _pager = null;
    }
    return math.max(0, _pages.indexWhere((List<int> ids) => ids.contains(item)));
  }

  /// "12" when the count is final, "12+" while pages are still being laid out.
  String get _pageCount => '${_pages.length}${_pager == null ? '' : '+'}';

  /// Heights as `_DocxPage` draws them: the page is the document's own
  /// layout, so neither side applies the system font scale.
  double _measure(DocxItem it, double width, ReadingTheme theme) {
    if (it.rows != null) return _tableHeight(it.rows!, width - it.indent * _scale, theme);
    if (it.image != null) return 160 * _scale;
    final TextPainter tp = TextPainter(text: _span(it, theme), textDirection: TextDirection.ltr)
      ..layout(maxWidth: math.max(1, width - it.indent * _scale));
    final double h = tp.height;
    tp.dispose();
    return h;
  }

  double _tableHeight(List<List<String>> rows, double width, ReadingTheme theme) {
    final int cols = rows.fold<int>(1, (int m, List<String> r) => math.max(m, r.length));
    final double cellW = math.max(1, width / cols - 4 * _scale);
    double h = 2; // the top and bottom rules
    for (int r = 0; r < rows.length; r++) {
      double row = 0;
      for (final String cell in rows[r]) {
        final TextPainter tp = TextPainter(
          text: TextSpan(
            text: cell,
            style: _DocxPage.cellStyle(_scale, theme, header: r == 0),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: cellW);
        row = math.max(row, tp.height);
        tp.dispose();
      }
      h += row + 6 * _scale + (r > 0 ? 1 : 0);
    }
    return h;
  }

  InlineSpan _span(DocxItem it, ReadingTheme theme) {
    final double base =
        (it.heading == 1 && it.size <= 12 ? 20 : (it.heading == 2 && it.size <= 12 ? 15 : it.size)) * _scale;
    final String? bullet = it.listLevel == null ? null : (it.ordinal != null ? '${it.ordinal}.  ' : '•  ');
    return TextSpan(
      style: TextStyle(
        fontFamily: UnfurlType.sans,
        fontSize: base,
        height: it.line.heightFor(base / _scale),
        color: theme.ink,
        fontWeight: it.heading > 0 ? FontWeight.w600 : FontWeight.w400,
        fontVariations: <FontVariation>[FontVariation('wght', it.heading > 0 ? 600 : 400)],
      ),
      children: <InlineSpan>[
        if (bullet != null) TextSpan(text: bullet),
        for (final DocxRun r in it.runs)
          TextSpan(
            text: r.text,
            style: TextStyle(
              fontSize: r.size == null ? null : r.size! * _scale,
              fontWeight: r.bold ? FontWeight.w700 : null,
              fontVariations: r.bold ? const <FontVariation>[FontVariation('wght', 700)] : null,
              fontStyle: r.italic ? FontStyle.italic : null,
              decoration: r.underline || r.href != null ? TextDecoration.underline : null,
              color: r.href != null ? theme.accentText : null,
            ),
          ),
      ],
    );
  }

  void _toReader() {
    final int item = _page >= _pages.length ? 0 : (_pages[_page].firstOrNull ?? 0);
    setState(() {
      _readerStart = Locator(page: item + 1, pageStart: 0);
      _reader = true;
    });
  }

  void _toPage(Locator at) {
    setState(() {
      _reader = false;
      _readerStart = at;
    });
    final int item = (at.page ?? 1) - 1;
    final int p = _pageOfItem(item);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(p * (_pageHeight + 16));
    });
  }

  void _searchSoon(String q) {
    _searchTimer?.cancel();
    _searchTimer = Timer(Motion.searchDelay, () {
      if (mounted) _search(q);
    });
  }

  /// The keyboard opens once, here: the field has no autofocus.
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
      _resultsOpen = false;
    });
  }

  void _step(int d) {
    if (_hits.isEmpty) return;
    setState(() => _hit = (_hit + d) % _hits.length);
    _goToItem(_hits[_hit]);
  }

  String get _summary {
    if (_hits.isEmpty) return 'No results';
    return _hits.length == 1 ? '1 result' : '${_hit + 1} of ${_hits.length} results';
  }

  void _search(String q) {
    final String n = q.trim().toLowerCase();
    final List<int> hits = <int>[
      if (n.length >= 2)
        for (int i = 0; i < _docx!.items.length; i++)
          if (_docx!.items[i].text.toLowerCase().contains(n)) i,
    ];
    setState(() {
      _query = n;
      _hits = hits;
      _hit = 0;
      _session++;
    });
    if (hits.isNotEmpty) _goToItem(hits.first);
  }

  Future<void> _goToSheet() async {
    final int? to = await showGoToSheet(context, current: _page + 1, pages: _pages.length);
    if (to == null || !mounted || !_scroll.hasClients) return;
    unawaited(
      _scroll.animateTo(
        (to - 1) * (_pageHeight + 16),
        duration: Motion.of(context, Motion.pageTurn),
        curve: Motion.decelerate,
      ),
    );
  }

  void _goToItem(int item) {
    final int p = _pageOfItem(item);
    unawaited(
      _scroll.animateTo(
        p * (_pageHeight + 16),
        duration: Motion.of(context, Motion.pageTurn),
        curve: Motion.decelerate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_problem != null) return problemState(context, widget.doc.ref, _problem!);
    if (_failed) return corruptState(context, widget.doc.ref);
    final UnfurlColors c = context.colors;
    final Docx? d = _docx;
    if (d == null) return OpeningCard(ref: widget.doc.ref);
    // The page keeps the document's own look (paper and ink) in every app
    // theme; Reader mode takes the reading colours.
    final ReadingTheme theme = ReadingTheme.of(
      ref.watch(settingsProvider.select((AppSettings s) => s.family)),
      ReadingThemeId.light,
    );
    return UnfurlSwitcher(
      reader: _reader,
      anchorY: MediaQuery.paddingOf(context).top + 64,
      page: ValueListenableBuilder<int>(
        valueListenable: _pageN,
        builder: (BuildContext context, int page, Widget? child) =>
            TrackedPages(fingerprint: widget.doc.fingerprint, format: widget.doc.format.id, page: page, child: child!),
        child: _pageView(c, d, theme),
      ),
      readerChild: _reading == null
          ? null
          : ReaderScaffold(
              doc: widget.doc,
              layoutCache: _layouts,
              reading: _reading!,
              start: _readerStart,
              onPageMode: _toPage,
              approximate: true,
              pageLabel: (SourceRef s) => null,
            ),
    );
  }

  Widget _pageView(UnfurlColors c, Docx d, ReadingTheme theme) => PopScope(
    canPop: !_searching,
    onPopInvokedWithResult: (bool did, Object? _) {
      if (!did) searchBack(context, _closeSearch);
    },
    child: Scaffold(
      // The keyboard rides over the pages: no resize, no re-layout.
      resizeToAvoidBottomInset: false,
      backgroundColor: c.surfaceContainer,
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final double w = box.maxWidth - 24;
          if (_laidWidth != w) _paginate(w, theme);
          final Set<int> hitSet = _hits.toSet();
          final double top = MediaQuery.paddingOf(context).top + 64 + Space.lg;
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => setState(() => _chrome = !_chrome),
                  child: ListView.builder(
                    controller: _scroll,
                    padding: EdgeInsets.fromLTRB(12, top, 12, Space.bottomSafe),
                    itemCount: _pages.length,
                    itemExtent: _pageHeight + 16,
                    itemBuilder: (BuildContext context, int p) => Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: _DocxPage(
                        docx: d,
                        items: _pages[p],
                        number: p + 1,
                        scale: _scale,
                        theme: theme,
                        span: (DocxItem it) => _span(it, theme),
                        hits: hitSet,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ChromeSlide(
                  visible: _chrome,
                  child: ReaderTopBar(
                    title: widget.doc.ref.name,
                    onBack: () => Navigator.of(context).maybePop(),
                    toggle: ModeToggle(reader: false, onChanged: (bool r) => r ? _toReader() : null),
                    actions: <Widget>[
                      Builder(
                        builder: (BuildContext b) => AppIconButton(
                          icon: AppIcons.moreVert,
                          semanticLabel: 'More options',
                          onPressed: () => officeOverflow(
                            context,
                            b,
                            widget.doc,
                            onReader: _toReader,
                            onSearch: _openSearch,
                            text: d.items.map((DocxItem i) => i.text).join('\n'),
                            facts: <(String, String)>[
                              ('Name', widget.doc.ref.name),
                              ('Size', '${Files.size(widget.doc.ref.size)} · DOCX'),
                              ('Pages', _pageCount),
                              if (d.author != null) ('Author', d.author!),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ChromeSwitch(
                  showAlternate: _searching,
                  primary: const SizedBox.shrink(),
                  alternate: SearchHeader(
                    hint: 'Search in document',
                    controller: _searchText,
                    focusNode: _searchFocus,
                    onChanged: _searchSoon,
                    onClose: _closeSearch,
                  ),
                ),
              ),
              SearchStepper(
                visible: _searching && _hits.isNotEmpty,
                onPrevious: () => _step(-1),
                onNext: () => _step(1),
              ),
              SearchResultsPanel(
                visible: _searching && _query.isNotEmpty,
                summary: _summary,
                count: _hits.length,
                current: _hit,
                session: _session,
                open: _resultsOpen,
                onToggle: () => setState(() => _resultsOpen = !_resultsOpen),
                itemBuilder: (BuildContext context, int i, bool cur) {
                  final String t = d.items[_hits[i]].text;
                  return SearchHitRow(
                    label: 'p. ${_pageOfItem(_hits[i]) + 1}',
                    text: t,
                    at: math.max(0, t.toLowerCase().indexOf(_query)),
                    length: _query.length,
                    current: cur,
                    onTap: () {
                      setState(() => _hit = i);
                      _goToItem(_hits[i]);
                    },
                  );
                },
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ChromeSlide(
                  visible: _chrome && !_searching,
                  fromTop: false,
                  child: ReaderBottomBar(
                    children: <Widget>[
                      ValueListenableBuilder<int>(
                        valueListenable: _pageN,
                        builder: (BuildContext context, int page, Widget? _) => BarLabels(
                          onTap: () => unawaited(_goToSheet()),
                          page: page + 1,
                          pages: _pages.length,
                          more: _pager != null,
                          noun: 'Page',
                          percent: (_pages.length <= 1 ? 0 : page / (_pages.length - 1) * 100).round(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _DocxPage extends StatelessWidget {
  const _DocxPage({
    required this.docx,
    required this.items,
    required this.number,
    required this.scale,
    required this.theme,
    required this.span,
    required this.hits,
  });

  final Docx docx;
  final List<int> items;
  final int number;
  final double scale;
  final ReadingTheme theme;
  final InlineSpan Function(DocxItem) span;
  final Set<int> hits;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final EdgeInsetsPt m = docx.margins;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.paper,
        border: Border.all(color: c.outline, width: 0.5),
      ),
      // The page is the document's own layout, at its own sizes.
      child: Padding(
        padding: EdgeInsets.fromLTRB(m.left * scale, m.top * scale, m.right * scale, m.bottom * scale * 0.5),
        // Nothing inherited (the theme's tracking, height or features): the
        // page draws exactly what `_measure` measured.
        child: DefaultTextStyle(
          style: const TextStyle(),
          child: MediaQuery.withNoTextScaling(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  // ponytail: a single paragraph taller than a page is clipped at
                  // the page foot; split items across pages if real files need it.
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      maxHeight: double.infinity,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[for (final int i in items) _item(docx.items[i], hits.contains(i))],
                      ),
                    ),
                  ),
                ),
                Text(
                  '$number',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontFamily: UnfurlType.sans, fontSize: 7.5 * scale * 1.3, color: theme.inkMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static TextStyle cellStyle(double scale, ReadingTheme theme, {required bool header}) => TextStyle(
    fontFamily: UnfurlType.sans,
    fontSize: 7.5 * scale * 1.2,
    height: 1.3,
    color: theme.ink,
    fontWeight: header ? FontWeight.w600 : null,
  );

  Widget _item(DocxItem it, bool hit) {
    final EdgeInsets pad = EdgeInsets.only(
      top: it.spaceBefore * scale,
      bottom: it.spaceAfter * scale,
      left: it.indent * scale,
    );
    if (it.image != null && docx.images[it.image] != null) {
      return Padding(
        padding: pad,
        child: SizedBox(
          height: 160 * scale,
          child: Image.memory(docx.images[it.image]!, fit: BoxFit.contain, cacheWidth: 600),
        ),
      );
    }
    if (it.rows != null) {
      return Padding(
        padding: pad,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: theme.ink),
              bottom: BorderSide(color: theme.ink),
            ),
          ),
          child: Table(
            border: TableBorder(horizontalInside: BorderSide(color: theme.rule)),
            children: <TableRow>[
              for (int r = 0; r < it.rows!.length; r++)
                TableRow(
                  children: <Widget>[
                    for (final String cell in it.rows![r])
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 3 * scale, horizontal: 2 * scale),
                        child: Text(cell, style: cellStyle(scale, theme, header: r == 0)),
                      ),
                  ],
                ),
            ],
          ),
        ),
      );
    }
    final TextAlign align = switch (it.align) {
      DocxAlign.center => TextAlign.center,
      DocxAlign.end => TextAlign.end,
      DocxAlign.justify => TextAlign.justify,
      DocxAlign.start => TextAlign.start,
    };
    return Padding(
      padding: pad,
      child: DecoratedBox(
        decoration: BoxDecoration(color: hit ? theme.handle.withValues(alpha: 0.18) : null),
        // The span's own style is the paragraph's: an empty paragraph then
        // draws the line height `_measure` measured, not the default one.
        child: Builder(
          builder: (BuildContext context) {
            final InlineSpan text = span(it);
            return Text.rich(text, style: text.style, textAlign: align);
          },
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ PPTX

/// PPTX (V2): slides, landscape-first with a filmstrip, portrait stacked
/// with speaker notes; Reader mode is the outline.
class PptxScreen extends ConsumerStatefulWidget {
  const PptxScreen({required this.doc, super.key});

  final OpenedDoc doc;

  @override
  ConsumerState<PptxScreen> createState() => _PptxScreenState();
}

class _PptxScreenState extends ConsumerState<PptxScreen> with WidgetsBindingObserver {
  Pptx? _deck;
  ReadingDocument? _outline;
  bool _failed = false;
  FormatProblem? _problem;
  bool _reader = false;
  bool _chrome = true;
  int _slide = 0;
  Locator? _readerStart;
  final PageController _pages = PageController();
  final ScrollController _list = ScrollController();
  Timer? _saveTimer;

  /// Held so the position can still be saved from dispose().
  late final Library _library;

  /// Reader mode's laid-out pages, kept while the slides show.
  final ReaderLayoutCache _layouts = ReaderLayoutCache();

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider);
    WidgetsBinding.instance.addObserver(this);
    _reader = (widget.doc.mode ?? widget.doc.record.mode) == 'reader';
    _readerStart = widget.doc.resume;
    _slide = ((widget.doc.resume?.page ?? 1) - 1).clamp(0, 9999);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushSave();
    _pages.dispose();
    _list.dispose();
    _layouts.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final Uint8List? bytes = await Files.readAll(widget.doc.ref.uri);
      if (bytes == null) return _fail();
      final Pptx p = await _parsePptx(bytes);
      if (mounted) {
        setState(() {
          _deck = p;
          if (Formats.pptx.hasModeToggle) _outline = p.toReading(widget.doc.ref.name);
          _slide = _slide.clamp(0, math.max(0, p.slides.length - 1));
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _goTo(_slide, animate: false));
    } on FormatProblem catch (p) {
      _fail(p);
    } catch (_) {
      _fail(null, true);
    }
  }

  /// Damaged or too large leaves Home and Recents unless read before (`Library.unreadable`);
  /// lost access (no [damaged], no problem) only shows the state.
  void _fail([FormatProblem? p, bool damaged = false]) {
    if (p != null || damaged) unawaited(_library.unreadable(widget.doc.fingerprint));
    if (mounted) {
      setState(() {
        _problem = p;
        _failed = true;
      });
    }
  }

  void _goTo(int i, {bool animate = true}) {
    final Pptx? d = _deck;
    if (d == null || d.slides.isEmpty || !mounted) return;
    final int s = i.clamp(0, d.slides.length - 1);
    final bool moved = s != _slide;
    setState(() => _slide = s);
    if (_pages.hasClients) {
      animate
          ? unawaited(_pages.animateToPage(s, duration: Motion.of(context, Motion.pageTurn), curve: Motion.spring))
          : _pages.jumpToPage(s);
    }
    // Restoring the place on open is not a move: nothing to save.
    if (moved) {
      _saveTimer?.cancel();
      _saveTimer = Timer(Motion.saveDelay, _flushSave);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _flushSave();
  }

  /// Saves the slide now if a save is waiting (pause, dispose, or the debounce).
  void _flushSave() {
    if (_saveTimer?.isActive != true) return;
    _saveTimer!.cancel();
    final int? n = _deck?.slides.length;
    if (n == null || n == 0) return;
    final int s = _slide.clamp(0, n - 1);
    unawaited(
      _library.savePosition(
        widget.doc.fingerprint,
        locator: Locator(page: s + 1, progress: s / math.max(1, n)).toJson(),
        // Finished only at the last slide of a deck with more than one.
        progress: n <= 1 ? 0 : s / (n - 1),
        where: 'Slide ${s + 1} of $n',
        mode: 'page',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_problem != null) return problemState(context, widget.doc.ref, _problem!);
    if (_failed) return corruptState(context, widget.doc.ref);
    final UnfurlColors c = context.colors;
    final Pptx? d = _deck;
    if (d == null) return OpeningCard(ref: widget.doc.ref);
    return UnfurlSwitcher(
      reader: _reader,
      anchorY: MediaQuery.paddingOf(context).top + 64,
      page: TrackedPages(
        fingerprint: widget.doc.fingerprint,
        format: widget.doc.format.id,
        page: _slide,
        child: _slides(c, d),
      ),
      readerChild: _outline == null
          ? null
          : ReaderScaffold(
              doc: widget.doc,
              layoutCache: _layouts,
              reading: _outline!,
              start: _readerStart ?? Locator(page: _slide + 1),
              pageIcon: AppIcons.slideshow,
              approximate: true,
              pageLabel: (SourceRef s) => 'Slide ${s.page}',
              onPageMode: (Locator at) {
                setState(() => _reader = false);
                WidgetsBinding.instance.addPostFrameCallback((_) => _goTo((at.page ?? 1) - 1, animate: false));
              },
            ),
    );
  }

  Future<void> _goToSheet(int slides) async {
    final int? to = await showGoToSheet(context, current: _slide + 1, pages: slides, noun: 'slide');
    if (to != null) _goTo(to - 1);
  }

  /// The footer: where you are, and in landscape the strip of slides under it.
  Widget _slideBar(UnfurlColors c, Pptx d, {required bool strip}) => ReaderBottomBar(
    children: <Widget>[
      BarLabels(
        onTap: () => unawaited(_goToSheet(d.slides.length)),
        page: _slide + 1,
        pages: d.slides.length,
        noun: 'Slide',
        percent: (d.slides.length <= 1 ? 0 : _slide / (d.slides.length - 1) * 100).round(),
      ),
      if (strip)
        SizedBox(
          height: 56,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 10),
            itemCount: d.slides.length,
            separatorBuilder: (BuildContext context, int i) => const SizedBox(width: Space.sm),
            itemBuilder: (BuildContext context, int i) => Pressable(
              kind: PressKind.card,
              semanticLabel: 'Slide ${i + 1}',
              onTap: () => _goTo(i),
              child: Container(
                width: 64,
                decoration: BoxDecoration(
                  border: Border.all(color: i == _slide ? c.primary : c.outline, width: i == _slide ? 2 : 1),
                ),
                child: RepaintBoundary(
                  child: SlideView(deck: d, slide: d.slides[i]),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _slides(UnfurlColors c, Pptx d) {
    final bool landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    // The whole deck's text, only when copy is chosen.
    String all() => d.slides
        .expand((Slide s) => s.shapes)
        .expand((SlideShape s) => s.paragraphs)
        .map((SlideParagraph p) => p.text)
        .join('\n');
    final Widget bar = ReaderTopBar(
      title: widget.doc.ref.name,
      onBack: () => Navigator.of(context).maybePop(),
      // Slides only unless the registry gives PPTX a Reader mode again.
      toggle: Formats.pptx.hasModeToggle
          ? ModeToggle(
              reader: false,
              pageIcon: AppIcons.slideshow,
              onChanged: (bool r) {
                if (r) {
                  setState(() {
                    _readerStart = Locator(page: _slide + 1);
                    _reader = true;
                  });
                }
              },
            )
          : null,
      actions: <Widget>[
        Builder(
          builder: (BuildContext b) => AppIconButton(
            icon: AppIcons.moreVert,
            semanticLabel: 'More options',
            onPressed: () => officeOverflow(
              context,
              b,
              widget.doc,
              text: all(),
              facts: <(String, String)>[
                ('Name', widget.doc.ref.name),
                ('Size', '${Files.size(widget.doc.ref.size)} · PPTX'),
                ('Slides', '${d.slides.length}'),
              ],
            ),
          ),
        ),
      ],
    );
    if (!landscape) {
      return Scaffold(
        backgroundColor: c.surfaceContainer,
        body: Stack(
          children: <Widget>[
            Positioned.fill(
              child: NotificationListener<ScrollNotification>(
                onNotification: (ScrollNotification n) {
                  final double item = (MediaQuery.sizeOf(context).width - 24) / d.aspect + 60;
                  final int s = (n.metrics.pixels / item).round().clamp(0, d.slides.length - 1);
                  if (s != _slide) setState(() => _slide = s);
                  return false;
                },
                child: ListView.builder(
                  controller: _list,
                  padding: EdgeInsets.fromLTRB(
                    12,
                    MediaQuery.paddingOf(context).top + 64 + Space.lg,
                    12,
                    Space.bottomSafe + 56,
                  ),
                  itemCount: d.slides.length,
                  itemBuilder: (BuildContext context, int i) => Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: Space.sm,
                      children: <Widget>[
                        SlideView(deck: d, slide: d.slides[i]),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 10,
                            children: <Widget>[
                              Text('${i + 1}', style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant)),
                              Expanded(
                                child: Text(
                                  d.slides[i].notes,
                                  style: UnfurlType.bodySmall.copyWith(color: c.onSurfaceVariant),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(top: 0, left: 0, right: 0, child: bar),
            Positioned(left: 0, right: 0, bottom: 0, child: _slideBar(c, d, strip: false)),
          ],
        ),
      );
    }
    return Scaffold(
      backgroundColor: c.surfaceContainer,
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _chrome = !_chrome),
              child: PageView.builder(
                controller: _pages,
                itemCount: d.slides.length,
                onPageChanged: (int i) => _goTo(i, animate: false),
                itemBuilder: (BuildContext context, int i) => Padding(
                  padding: const EdgeInsets.fromLTRB(Space.xxl, 60, Space.xxl, 140),
                  child: Center(
                    child: SlideView(deck: d, slide: d.slides[i]),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ChromeSlide(visible: _chrome, child: bar),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ChromeSlide(visible: _chrome, fromTop: false, child: _slideBar(c, d, strip: true)),
          ),
        ],
      ),
    );
  }
}

/// A slide drawn from its shapes on a 960-wide canvas, scaled to fit. The
/// slide keeps its own colours (white unless it says otherwise).
class SlideView extends ConsumerWidget {
  const SlideView({required this.deck, required this.slide, super.key});

  final Pptx deck;
  final Slide slide;

  static const double _w = 960;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Paper and ink come from the Light reading theme, whatever the app theme is.
    final ReadingTheme paper = ReadingTheme.of(
      ref.watch(settingsProvider.select((AppSettings s) => s.family)),
      ReadingThemeId.light,
    );
    final double h = _w / deck.aspect;
    // Points to canvas units: the slide is cx EMU wide, 12700 EMU a point.
    final double pt = _w / (deck.aspect * 7.5 * 72);
    final Color ink = paper.ink;
    return AspectRatio(
      aspectRatio: deck.aspect,
      child: Container(
        decoration: BoxDecoration(
          color: slide.background == null ? paper.paper : Color(slide.background!),
          border: Border.all(color: context.colors.outline, width: 0.5),
        ),
        child: FittedBox(
          child: SizedBox(
            width: _w,
            height: h,
            child: Stack(
              children: <Widget>[
                for (final SlideShape s in slide.shapes)
                  Positioned(
                    left: s.x * _w,
                    top: s.y * h,
                    width: math.max(1, s.w * _w),
                    height: math.max(1, s.h * h),
                    child: s.image != null && deck.images[s.image] != null
                        ? Image.memory(deck.images[s.image]!, fit: BoxFit.contain, cacheWidth: 800)
                        : Container(
                            color: s.fill == null ? null : Color(s.fill!),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisAlignment: s.kind == 'title' ? MainAxisAlignment.center : MainAxisAlignment.start,
                              children: <Widget>[
                                for (final SlideParagraph p in s.paragraphs)
                                  Padding(
                                    padding: EdgeInsets.only(left: p.level * 28.0 + (p.bullet ? 4 : 0), bottom: 6),
                                    child: Text.rich(
                                      TextSpan(
                                        children: <InlineSpan>[
                                          if (p.bullet) const TextSpan(text: '•  '),
                                          for (final SlideRun r in p.runs)
                                            TextSpan(
                                              text: r.text,
                                              style: TextStyle(
                                                fontSize: (r.size ?? 20) * pt,
                                                fontWeight: r.bold || s.kind == 'title'
                                                    ? FontWeight.w700
                                                    : FontWeight.w400,
                                                fontVariations: <FontVariation>[
                                                  FontVariation('wght', r.bold || s.kind == 'title' ? 700 : 400),
                                                ],
                                                fontStyle: r.italic ? FontStyle.italic : FontStyle.normal,
                                                color: r.color == null ? ink : Color(r.color!),
                                              ),
                                            ),
                                        ],
                                      ),
                                      textAlign: p.align == 'ctr'
                                          ? TextAlign.center
                                          : (p.align == 'r' ? TextAlign.end : TextAlign.start),
                                      style: TextStyle(fontFamily: UnfurlType.sans, height: 1.2, color: ink),
                                      overflow: TextOverflow.clip,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Top-level, so the isolate's closure carries only the bytes.
Future<Docx> _parseDocx(Uint8List bytes) => Isolate.run(() => Docx.parse(bytes));
Future<Pptx> _parsePptx(Uint8List bytes) => Isolate.run(() => Pptx.parse(bytes));
