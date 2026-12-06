import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kMinFlingVelocity, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/motion/kit.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/theme/typography.dart';
import '../../../design_system/app_icon.dart';
import '../../../design_system/selection_handle.dart';
import '../../../formats/reading_document.dart';
import 'page_turn.dart';
import '../reading_prefs.dart';
import 'layout.dart';
import 'reader_style.dart';

/// A highlight (or note) on the page, by global character range.
@immutable
class Mark {
  const Mark({required this.id, required this.from, required this.to, required this.color, this.note = false});

  final int id;
  final int from;
  final int to;
  final Color color;
  final bool note;
}

/// Drives a [ReaderView] and hears back from it: where the reader is, what
/// is selected, what is being read aloud.
class ReaderController extends ChangeNotifier {
  ReaderController(this.doc, {(int, int, int)? start}) : position = start ?? (0, 0, 0);

  final ReadingDocument doc;

  /// The first position on screen.
  (int, int, int) position;

  /// The last position on screen (for "is this page bookmarked").
  (int, int, int) lastVisible = (0, 0, 0);
  List<Mark> marks = const <Mark>[];

  /// Global [from, to) of the current selection.
  (int, int)? selection;

  /// Global [from, to) of the sentence being read aloud.
  (int, int)? spoken;

  /// Page within the section and pages in it, once laid out.
  int pageInSection = 0;
  int pagesInSection = 1;
  int globalPage = 0;
  int totalPages = 1;
  bool layoutComplete = false;

  /// The start place has landed on screen (first page shown, or the scroll
  /// jump made). Until then [position] is only where the reader was asked to
  /// open, and nothing may save it as the reader's place.
  bool placed = false;

  _ReaderViewState? _view;

  int get globalIndex => doc.sections[position.$1].blocks[position.$2].start + position.$3;
  double get progress => doc.progressAt(position.$1, position.$2, position.$3);

  void goTo((int, int, int) at, {bool animate = false}) {
    position = at;
    _view?._goTo(at, animate: animate);
    notifyListeners();
  }

  void goToIndex(int global, {bool animate = false}) => goTo(doc.positionOfIndex(global), animate: animate);

  /// +1 next page, -1 previous (or a screenful in scroll layout).
  void turn(int delta) => _view?._turn(delta);

  /// Auto-scroll (scroll layout): moves by [pixels]; false at the end.
  bool scrollBy(double pixels) => _view?._scrollBy(pixels) ?? false;

  /// Volume keys (scroll layout): a [fraction] of the viewport, animated.
  void scrollScreen(double fraction) => _view?._scrollScreen(fraction);

  /// Auto page turn: past the last page there is nothing to turn to.
  bool get atEnd => progress >= 0.999;

  void setMarks(List<Mark> m) {
    marks = m;
    notifyListeners();
  }

  void setSpoken((int, int)? range) {
    spoken = range;
    if (range != null) _view?._follow(range.$1);
    notifyListeners();
  }

  void clearSelection() {
    if (selection == null) return;
    selection = null;
    notifyListeners();
  }

  /// The selected text.
  String get selectedText {
    final (int, int)? s = selection;
    if (s == null) return '';
    return doc.plainText.substring(s.$1.clamp(0, doc.plainText.length), s.$2.clamp(0, doc.plainText.length));
  }

  /// The y of the first fully visible line on screen, for the unfurl anchor.
  double? anchorLineY() => _view?._anchorY();

  void _report() => notifyListeners();
}

/// The reader surface: pages (or a scroll) of a [ReadingDocument] in a
/// [ReaderStyle], with every gesture the boards define (R12).
class ReaderView extends StatefulWidget {
  const ReaderView({
    required this.controller,
    required this.style,
    required this.layoutMode,
    required this.pageTurn,
    required this.onCentreTap,
    required this.onLink,
    required this.onMarkTap,
    required this.onSelection,
    required this.onFontStep,
    this.runningHead,
    this.footer,
    this.columns = 1,
    this.layoutCache,
    super.key,
  });

  final ReaderController controller;
  final ReaderStyle style;
  final ReaderLayout layoutMode;
  final PageTurn pageTurn;
  final VoidCallback onCentreTap;
  final void Function(String href) onLink;

  /// A highlight was tapped, at a global position.
  final void Function(int markId, Offset at) onMarkTap;

  /// The selection's rectangles in view coordinates (empty when cleared).
  final void Function(List<Rect> rects) onSelection;

  /// Pinch: +1 or -1 font step.
  final void Function(int step) onFontStep;

  /// Running head and footer for a page (paged layout). The footer gets the
  /// spread's first and last positions, so each page states its own place
  /// (a page built ahead of the reader must not show the current page's).
  final String Function((int, int, int) at)? runningHead;
  final (String, String) Function((int, int, int) first, (int, int, int) last)? footer;

  /// Two columns on a wide screen.
  final int columns;

  /// Where the laid-out pages are parked while this view is gone, so the next
  /// one for the same document, style and size starts from them (paged).
  final ReaderLayoutCache? layoutCache;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  /// The layout for the current size and style. It is shown ([_ready]) once the
  /// reader's place is laid out; until then [_stale], the one before, stays on
  /// screen (a font step or a rotation never blanks the page).
  Layout? _layout;
  Layout? _stale;
  bool _ready = false;
  late final ImageSizes _images = ImageSizes.of(widget.controller.doc);
  PageController? _pages;
  final GlobalKey<TurnPagerState> _turner = GlobalKey<TurnPagerState>();
  final ScrollController _scroll = ScrollController();
  int _index = 0;

  /// Where the reader last went (a turn, a jump, the start), kept across
  /// relayouts: a rotation or a style change shows the page holding it, so
  /// turning the window back and forth doesn't creep backwards a page at a
  /// time through each new page's first word.
  (int, int, int)? _anchor;
  bool _imagesReady = false;
  Size? _laidFor;
  ReaderStyle? _styleFor;
  int _columnsFor = 1;
  final GlobalKey _surface = GlobalKey();

  // Layout is done in slices at the start of a frame, each within a time
  // budget, so no frame waits on the rest of a long section.
  static const Duration _sliceBudget = Motion.layoutSlice;

  /// Filling in the rest of the book: 4 ms of work, then at least 4 ms free.
  static const Duration _fillBudget = Motion.layoutFill;
  static const Duration _fillGap = Motion.layoutGap;
  static const Duration _firstBudget = Motion.layoutFirst;
  static const int _publishMs = 250;
  bool _sliceQueued = false;
  final Stopwatch _lastPublish = Stopwatch()..start();

  /// A jump to a place not laid out yet: made once its page exists.
  ((int, int, int), bool)? _pendingGoTo;

  /// The layout on screen: the new one once ready, else the one it replaces.
  Layout? get _live => _ready ? _layout : _stale;

  // Selection drag state: the word a long press began on, and whether the
  // finger is dragging out from it.
  bool _dragging = false;
  (int, int) _anchorWord = (0, 0);
  Offset _pressAt = Offset.zero;

  // Pinch state (two pointers, tracked by hand so it never fights the pager).
  final Map<int, Offset> _pointers = <int, Offset>{};
  double? _pinchStart;
  int _pinchSteps = 0;

  @override
  void initState() {
    super.initState();
    widget.controller._view = this;
    widget.controller.addListener(_onController);
    final List<String> keys = <String>[
      for (final Section s in widget.controller.doc.sections)
        for (final Block b in s.blocks)
          if (b.image != null) b.image!,
    ];
    // Sizes read from the headers (or kept from an earlier view of this
    // document) are known now: the first frame is the page.
    if (_images.loadKnown(widget.controller.doc.resources, keys)) {
      _imagesReady = true;
      _openAtPlace();
    } else {
      unawaited(_loadImages(keys));
    }
  }

  Future<void> _loadImages(List<String> keys) async {
    await _images.load(widget.controller.doc.resources, keys);
    if (!mounted) return;
    setState(() => _imagesReady = true);
    _openAtPlace();
  }

  /// Paged finds its page in layout; Scroll opens at the top unless told.
  void _openAtPlace() {
    if (widget.layoutMode != ReaderLayout.scroll) return;
    if (_c.position == (0, 0, 0)) {
      _c.placed = true;
    } else {
      _goTo(_c.position, animate: false);
    }
  }

  @override
  void didUpdateWidget(ReaderView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller._view = this;
      widget.controller.addListener(_onController);
    }
    // Paged and Scroll keep the place across a switch: the passage at the
    // top of the screen is where the other layout opens.
    if (old.layoutMode != widget.layoutMode) {
      _anchor = _c.position;
      if (widget.layoutMode == ReaderLayout.scroll) {
        _goTo(_c.position, animate: false);
      } else {
        // The paged layout is kept (and is not filled while scrolling), so
        // coming back to it only finds the place again.
        _rejoin = true;
        _scheduleSlice();
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    if (widget.controller._view == this) widget.controller._view = null;
    final Layout? l = _layout;
    if (l != null) {
      final ReaderLayoutCache? cache = widget.layoutCache;
      if (cache != null) {
        cache.park(l, columns: _columnsFor);
      } else {
        l.dispose();
      }
    }
    _fillTimer?.cancel();
    _stale?.dispose();
    _pages?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  ReaderController get _c => widget.controller;
  ReadingDocument get _doc => _c.doc;

  // ------------------------------------------------------------ layout

  static const double _headH = 64, _footH = 66;

  void _ensureLayout(Size view) {
    final double w = view.width - widget.style.margin * 2;
    const double colGap = 64;
    final double colW = widget.columns == 2 ? (w - colGap) / 2 : w;
    final Size page = Size(colW, view.height - _headH - _footH);
    final bool same = _layout != null && _laidFor == page && _styleFor == widget.style && _columnsFor == widget.columns;
    if (same && !_rejoin) return;
    final (int, int, int) keep = _anchor ??= _c.position;
    if (same) {
      // Back from Continuous: the layout stands, the reader's place is found in it.
      _rejoin = false;
      _ready = false;
      _pendingGoTo = null;
      if (_layout!.advanceTo(keep.$1, keep.$2, keep.$3, _firstBudget)) {
        _arrive(notify: false);
      } else {
        _hurry();
      }
      return;
    }
    _rejoin = false;
    if (_ready) {
      _stale?.dispose();
      _stale = _layout;
    } else {
      _layout?.dispose();
    }
    _layout =
        widget.layoutCache?.take(doc: _doc, style: widget.style, pageSize: page, columns: widget.columns) ??
        Layout(doc: _doc, style: widget.style, pageSize: page, images: _images);
    _ready = false;
    _pendingGoTo = null;
    _laidFor = page;
    _styleFor = widget.style;
    _columnsFor = widget.columns;
    // The pages up to the reader's place (not the rest of the section) are
    // laid out now, within a budget; if that is not enough, the rest of the
    // way is run in slices while the old page (or paper) stays on screen.
    if (_layout!.advanceTo(keep.$1, keep.$2, keep.$3, _firstBudget)) {
      _arrive(notify: false);
    } else {
      _hurry();
    }
  }

  /// The new layout holds the reader's place: show it.
  void _arrive({required bool notify}) {
    final Layout l = _layout!;
    final (int, int, int) keep = _anchor ?? _c.position;
    _ready = true;
    _stale?.dispose();
    _stale = null;
    _index = _spreadOf(l.pageOf(keep.$1, keep.$2, keep.$3));
    _pages?.dispose();
    _pages = PageController(initialPage: _index);
    _c.layoutComplete = l.complete;
    _c.placed = true;
    _reportFor(_index, notify: notify);
    // Built inside a frame (no notifying): the bars still hear of the new
    // page count and place once it is over.
    if (!notify) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _c._report();
      });
    }
    _publishProgress();
    if (!l.complete) _scheduleSlice();
  }

  int _spreadOf(int page) => widget.columns == 2 ? page ~/ 2 : page;
  int _pageOfSpread(int spread) => widget.columns == 2 ? spread * 2 : spread;

  void _publishProgress() {
    final Layout? l = _layout;
    if (l == null) return;
    _lastPublish.reset();
    _c.layoutComplete = l.complete;
  }

  Timer? _fillTimer;

  /// Back in Paged with a layout that is still good: find the place in it.
  bool _rejoin = false;

  /// While the reader's place (or a jump's) isn't laid out yet, a slice runs
  /// at the start of every frame: there is nothing else to show. The rest of
  /// the book fills in between frames, a few ms at a time, and never while
  /// something moves (a page turn, a sheet, a fling): it asks for no frames.
  void _scheduleSlice() {
    if (_sliceQueued) return;
    _sliceQueued = true;
    if (!_ready || _pendingGoTo != null) {
      SchedulerBinding.instance.scheduleFrameCallback((Duration _) {
        _sliceQueued = false;
        if (mounted) _slice(_sliceBudget);
      });
    } else {
      _fillTimer = Timer(_fillGap, _fill);
    }
  }

  void _fill() {
    if (!mounted) return;
    if (SchedulerBinding.instance.transientCallbackCount > 0 || Haptics.scrolling) {
      _fillTimer = Timer(Motion.warmRetry, _fill);
      return;
    }
    _sliceQueued = false;
    _slice(_fillBudget);
  }

  /// Waiting for the reader's place: a fill that was queued gives way.
  void _hurry() {
    if (_fillTimer?.isActive ?? false) {
      _fillTimer!.cancel();
      _sliceQueued = false;
    }
    _scheduleSlice();
  }

  void _slice(Duration budget) {
    final Layout? l = _layout;
    // Continuous does not fill the pages (and must not move the place).
    if (l == null || widget.layoutMode != ReaderLayout.paged) return;
    final (int, int, int) keep = _anchor ?? _c.position;
    if (!_ready) {
      if (l.advanceTo(keep.$1, keep.$2, keep.$3, budget)) {
        setState(() => _arrive(notify: true));
      } else {
        _scheduleSlice();
      }
      return;
    }
    final ((int, int, int), bool)? jump = _pendingGoTo;
    if (jump != null) {
      final (int, int, int) at = jump.$1;
      if (!l.advanceTo(at.$1, at.$2, at.$3, budget)) return _scheduleSlice();
      _pendingGoTo = null;
      _goTo(at, animate: jump.$2);
      if (!l.complete) _scheduleSlice();
      return;
    }
    final bool more = l.step(keep.$1, budget);
    // Sections laid out before the reader's move the page numbers: keep the
    // reader on the same words.
    final int now = _spreadOf(l.pageOf(keep.$1, keep.$2, keep.$3));
    final bool moved = now != _index && _pages != null;
    if (moved) {
      _index = now;
      // A pager not on screen opens on _index when built (see _pager).
      if (_pages!.hasClients) _pages!.jumpToPage(now);
    }
    if (moved || !more || _lastPublish.elapsedMilliseconds >= _publishMs) {
      _reportFor(_index, notify: false);
      _publishProgress();
      setState(() {});
    }
    if (more) _scheduleSlice();
  }

  /// A pager built anew (the first, or after one that left: the page turn or
  /// the motion level changed) opens on its controller's initial page, made
  /// for the page the reader was on when it arrived, and says nothing: it
  /// showed page 3 under a header saying 200. It opens on the reader's page.
  void _pager() {
    final PageController? p = _pages;
    if (p == null || p.hasClients || p.initialPage == _index) return;
    p.dispose();
    _pages = PageController(initialPage: _index);
  }

  /// The reader turned the pager (a swipe, a slide turn passing halfway).
  void _onPagerPage(int i) {
    _anchor = null;
    _index = i;
    _c.clearSelection();
    widget.onSelection(const <Rect>[]);
    _reportFor(i, notify: true);
  }

  void _reportFor(int spread, {required bool notify}) {
    final Layout l = _live!;
    l.ahead(_pageOfSpread(spread), 2 * widget.columns + 1);
    final ReaderPage? p = l.page(_pageOfSpread(spread));
    if (p == null || p.fragments.isEmpty) return;
    _c.position = p.first;
    final ReaderPage lastPage = widget.columns == 2 ? (l.page(_pageOfSpread(spread) + 1) ?? p) : p;
    _c.lastVisible = lastPage.last;
    final (int s, int ps) = l.sectionPageOf(_pageOfSpread(spread));
    _c.pageInSection = ps;
    _c.pagesInSection = l.sections[s]?.length ?? 1;
    _c.globalPage = _pageOfSpread(spread);
    _c.totalPages = l.knownPages;
    if (notify) _c._report();
  }

  // ------------------------------------------------------------ commands

  void _goTo((int, int, int) at, {required bool animate}) {
    if (widget.layoutMode == ReaderLayout.scroll) {
      // Until the jump lands the list shows other text: not the reader's place.
      _c.placed = false;
      // The list is built around the place, at offset 0: a far jump walks no
      // blocks (a list from the top builds every block above the target).
      _anchorFlat = _flatIndex(at.$1, at.$2);
      if (_scroll.hasClients) _scroll.jumpTo(0);
      if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) setState(() {});
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _landed();
      });
      return;
    }
    final Layout? l = _layout;
    if (l == null || !_ready) {
      // Not on screen yet: the layout in progress opens at this place.
      _anchor = at;
      return;
    }
    // A far place in a long section is reached in slices; the page stays put
    // until its page exists.
    if (!l.advanceTo(at.$1, at.$2, at.$3, _firstBudget)) {
      _pendingGoTo = (at, animate);
      _hurry();
      return;
    }
    final int target = _spreadOf(l.pageOf(at.$1, at.$2, at.$3));
    _setIndex(target, animate: animate);
    _anchor = at;
  }

  bool _scrollBy(double pixels) {
    if (!_scroll.hasClients) return false;
    final ScrollPosition p = _scroll.position;
    if (p.pixels >= p.maxScrollExtent) return false;
    _scroll.jumpTo((p.pixels + pixels).clamp(p.minScrollExtent, p.maxScrollExtent));
    return true;
  }

  void _scrollScreen(double fraction) {
    if (!_scroll.hasClients) return;
    final ScrollPosition p = _scroll.position;
    unawaited(
      _scroll.animateTo(
        (p.pixels + p.viewportDimension * fraction).clamp(p.minScrollExtent, p.maxScrollExtent),
        duration: Motion.of(context, Motion.volumeScroll),
        curve: Motion.decelerate,
      ),
    );
  }

  /// A swipe turns the page only when it is a fling: a drag that stops
  /// (a slow drag, a vertical swipe the horizontal recognizer won by
  /// default, the end of a selection drag) has no direction and used to
  /// turn back a page.
  void _flingTurn(DragEndDetails d) {
    final double v = d.primaryVelocity ?? 0;
    if (v.abs() < kMinFlingVelocity) return;
    _turn(v < 0 ? 1 : -1);
  }

  void _turn(int delta) {
    if (widget.layoutMode == ReaderLayout.scroll) {
      if (!_scroll.hasClients) return;
      final double step = _scroll.position.viewportDimension * 0.85 * delta;
      unawaited(
        _scroll.animateTo(
          (_scroll.offset + step).clamp(_scroll.position.minScrollExtent, _scroll.position.maxScrollExtent),
          duration: Motion.of(context, Motion.pageTurn),
          curve: Motion.decelerate,
        ),
      );
      return;
    }
    final Layout? l = _live;
    if (l == null) return;
    final (int s, int b, int o) = _c.position;
    if (delta < 0 && _index == 0 && s > 0 && !l.isDone(s - 1)) {
      // The chapter before isn't laid out yet: it is now, and the page in
      // front keeps its place after it.
      l.ensure(s - 1);
      setState(() => _index = _spreadOf(l.pageOf(s, b, o)));
      if (_pages?.hasClients ?? false) _pages!.jumpToPage(_index);
    }
    final int max = _spreadOf(l.knownPages - 1);
    _setIndex((_index + delta).clamp(0, max), animate: true);
  }

  void _setIndex(int target, {required bool animate}) {
    if (target == _index && _pages?.hasClients == true && _pages!.page?.round() == target) return;
    _anchor = null;
    _pendingGoTo = null;
    final bool reduced = Motion.reduced(context);
    final TurnPagerState? turner = _turner.currentState;
    if (turner != null && animate && (target - _index).abs() == 1) {
      _c.clearSelection();
      widget.onSelection(const <Rect>[]);
      turner.turn(target - _index);
      return;
    }
    if (widget.pageTurn == PageTurn.slide &&
        animate &&
        !reduced &&
        _pages?.hasClients == true &&
        (target - _index).abs() == 1) {
      unawaited(_pages!.animateToPage(target, duration: Motion.pageTurn, curve: Motion.spring));
    } else {
      setState(() => _index = target);
      if (_pages?.hasClients == true) _pages!.jumpToPage(target);
    }
    _c.clearSelection();
    widget.onSelection(const <Rect>[]);
    _reportFor(target, notify: true);
  }

  /// Read aloud: turn to the page the sentence starts on.
  void _follow(int global) {
    final (int, int, int) at = _doc.positionOfIndex(global);
    if (widget.layoutMode == ReaderLayout.scroll) {
      _goTo(at, animate: true);
      return;
    }
    final Layout? l = _layout;
    if (l == null || !_ready) return;
    final int target = _spreadOf(l.pageOf(at.$1, at.$2, at.$3));
    if (target != _index) _setIndex(target, animate: true);
  }

  double? _anchorY() {
    final ReaderPage? p = _live?.page(_pageOfSpread(_index));
    final Fragment? f = p?.firstText;
    if (f == null) return null;
    return _headH + f.rect.top;
  }

  // ------------------------------------------------------------ gestures

  Offset _toPage(Offset local, int column) {
    final double colW = _live!.pageSize.width;
    return local - Offset(widget.style.margin + column * (colW + 64), _headH);
  }

  (Fragment, int)? _hit(ReaderPage page, Offset p, {bool clamp = false}) {
    for (final Fragment f in page.fragments) {
      final int? o = f.offsetAt(p);
      if (o != null) return (f, o);
    }
    if (!clamp) return null;
    // Nearest text fragment by vertical distance.
    Fragment? best;
    double d = double.infinity;
    for (final Fragment f in page.fragments.where((Fragment f) => f.isText)) {
      final double dist = p.dy < f.rect.top ? f.rect.top - p.dy : (p.dy > f.rect.bottom ? p.dy - f.rect.bottom : 0);
      if (dist < d) {
        d = dist;
        best = f;
      }
    }
    if (best == null) return null;
    return (best, best.offsetAt(p, clamp: true)!);
  }

  (ReaderPage, int)? _pageAt(Offset local) {
    final Layout? l = _live;
    if (l == null) return null;
    final int column = widget.columns == 2 && local.dx > (l.pageSize.width + widget.style.margin + 32) ? 1 : 0;
    final ReaderPage? page = l.page(_pageOfSpread(_index) + column);
    return page == null ? null : (page, column);
  }

  int _global(Fragment f, int o) => f.block.start + o;

  void _onTapUp(TapUpDetails d, Size size) {
    if (_c.selection != null) {
      _c.clearSelection();
      widget.onSelection(const <Rect>[]);
      return;
    }
    final (ReaderPage, int)? at = _pageAt(d.localPosition);
    if (at != null) {
      final Offset p = _toPage(d.localPosition, at.$2);
      for (final Fragment f in at.$1.fragments) {
        final String? href = f.linkAt(p);
        if (href != null) return widget.onLink(href);
        final int? o = f.offsetAt(p);
        if (o != null) {
          final int g = _global(f, o);
          for (final Mark m in _c.marks) {
            if (g >= m.from && g < m.to) return widget.onMarkTap(m.id, d.globalPosition);
          }
        }
      }
    }
    final double x = d.localPosition.dx / size.width;
    if (widget.layoutMode == ReaderLayout.paged && x < 0.25) return _turn(-1);
    if (widget.layoutMode == ReaderLayout.paged && x > 0.75) return _turn(1);
    widget.onCentreTap();
  }

  void _onLongPress(LongPressStartDetails d) {
    final (ReaderPage, int)? at = _pageAt(d.localPosition);
    if (at == null) return;
    final (Fragment, int)? hit = _hit(at.$1, _toPage(d.localPosition, at.$2));
    if (hit == null) return;
    final (Fragment f, int o) = hit;
    final String text = f.block.text;
    int a = o, b = o;
    final RegExp word = RegExp(r"[\p{L}\p{N}’'-]", unicode: true);
    while (a > 0 && word.hasMatch(text[a - 1])) {
      a--;
    }
    while (b < text.length && word.hasMatch(text[b])) {
      b++;
    }
    if (a == b) return;
    _dragging = false;
    _anchorWord = (_global(f, a), _global(f, b));
    _pressAt = d.localPosition;
    _setSelection(_global(f, a), _global(f, b));
  }

  void _setSelection(int from, int to) {
    if (_c.selection == (from, to)) return;
    _c.selection = (from, to);
    _c._report();
    _emitSelection();
  }

  /// A finger held on the text and dragged: the selection runs from the word
  /// the press began on to the character under the finger, either way.
  void _extendFromAnchor(int g) {
    final (int from, int to) = _anchorWord;
    if (g < from) {
      _setSelection(g, to);
    } else if (g >= to) {
      _setSelection(from, g + 1);
    } else {
      _setSelection(from, to);
    }
  }

  /// A selection handle dragged to [edge] (global): the point is lifted half a
  /// line so it falls inside the line it marks.
  void _dragEdge(Offset edge, {required bool start}) {
    final (int, int)? sel = _c.selection;
    if (sel == null) return;
    final ReaderStyle s = widget.style;
    final Offset lift = Offset(0, s.size * s.lineHeight / 2);
    final int? g;
    if (widget.layoutMode == ReaderLayout.scroll) {
      g = _scrollGlobalAt(edge - lift);
    } else {
      final RenderObject? box = _surface.currentContext?.findRenderObject();
      if (box is! RenderBox) return;
      g = _globalAt(box.globalToLocal(edge) - lift);
    }
    if (g == null) return;
    final (int a, int b) = sel;
    _setSelection(start ? math.min(g, b - 1) : a, start ? b : math.max(g, a + 1));
  }

  /// The global character index nearest a view point (paged), clamped to the
  /// text of the page under it.
  int? _globalAt(Offset local) {
    final (ReaderPage, int)? at = _pageAt(local);
    if (at == null) return null;
    final (Fragment, int)? hit = _hit(at.$1, _toPage(local, at.$2), clamp: true);
    return hit == null ? null : _global(hit.$1, hit.$2);
  }

  void _endDrag() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _emitSelection();
  }

  void _emitSelection() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onSelection(widget.layoutMode == ReaderLayout.scroll ? _scrollSelectionRects() : _selectionRects());
    });
  }

  /// Selection rectangles in view coordinates.
  List<Rect> _selectionRects() {
    final (int, int)? s = _c.selection;
    final Layout? l = _live;
    if (s == null || l == null) return const <Rect>[];
    final List<Rect> out = <Rect>[];
    for (int col = 0; col < widget.columns; col++) {
      final ReaderPage? page = l.page(_pageOfSpread(_index) + col);
      if (page == null) continue;
      final Offset origin = Offset(widget.style.margin + col * (l.pageSize.width + 64), _headH);
      for (final Rect r in _boxes(page, s.$1, s.$2)) {
        out.add(r.shift(origin));
      }
    }
    return out;
  }

  List<Rect> _boxes(ReaderPage page, int a, int b) {
    final List<Rect> out = <Rect>[];
    for (final Fragment f in page.fragments) {
      final int base = f.block.start;
      if (base + f.end <= a || base + f.start >= b) continue;
      out.addAll(f.boxes((a - base).clamp(0, f.block.text.length), (b - base).clamp(0, f.block.text.length)));
    }
    return out;
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      _pinchStart = (_pointers.values.first - _pointers.values.last).distance;
      _pinchSteps = 0;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    final double? start = _pinchStart;
    if (_pointers.length == 2 && start != null && start > 0) {
      final double ratio = (_pointers.values.first - _pointers.values.last).distance / start;
      final int steps = (math.log(ratio) / math.log(1.18)).truncate();
      if (steps != _pinchSteps) {
        widget.onFontStep(steps - _pinchSteps);
        _pinchSteps = steps;
      }
    }
  }

  void _onPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) _pinchStart = null;
  }

  // ------------------------------------------------------------ scroll

  /// Blocks are numbered across the book: section [s] starts at `_starts[s]`.
  late final List<int> _starts = () {
    final List<int> starts = <int>[];
    int n = 0;
    for (final Section sec in _doc.sections) {
      starts.add(n);
      n += sec.blocks.length;
    }
    starts.add(n);
    return starts;
  }();

  int get _total => _starts.last;

  int _flatIndex(int s, int b) => (_starts[s.clamp(0, _doc.sections.length - 1)] + b).clamp(0, math.max(0, _total - 1));

  (int, int) _blockAt(int i) {
    int lo = 0, hi = _doc.sections.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (_starts[mid] <= i) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return (lo, i - _starts[lo]);
  }

  /// The block the scroll list is built around (offset 0): blocks before it
  /// grow upward, the rest downward, so a place is reached without walking.
  int _anchorFlat = 0;
  final Key _centre = const ValueKey<String>('centre');

  /// The blocks on the tree now, by flat index: each registers in initState
  /// and leaves in dispose, so this is as big as the viewport, not the book.
  final Map<int, _ScrollBlockState> _mounted = <int, _ScrollBlockState>{};
  final GlobalKey _scrollSurface = GlobalKey();

  /// A scroll jump is over: the place on screen is the reader's again, and
  /// it is read once the frame has laid it out.
  void _landed() {
    _c.placed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reportScroll();
      _c._report();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollUpdateNotification) {
      _reportScroll();
      if (_c.selection != null) _followSelection();
    }
    // The last update lands before the frame lays it out: measure once more
    // after that frame, so the saved place is what's on screen at rest.
    if (n is ScrollEndNotification) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportScroll();
      });
      SchedulerBinding.instance.ensureVisualUpdate();
    }
    return false;
  }

  /// The first block whose box crosses the top of the viewport.
  void _reportScroll() {
    if (!_c.placed) return;
    final double top = MediaQuery.paddingOf(context).top + 8;
    int? best;
    for (final MapEntry<int, _ScrollBlockState> e in _mounted.entries) {
      if (best != null && e.key > best) continue;
      final RenderObject? r = e.value.context.findRenderObject();
      if (r is! RenderBox || !r.attached) continue;
      if (r.localToGlobal(Offset.zero).dy + r.size.height > top) best = e.key;
    }
    if (best == null) return;
    final (int s, int b) = _blockAt(best);
    if (_c.position.$1 != s || _c.position.$2 != b) {
      _c.position = (s, b, 0);
      _c.lastVisible = (s, b, 0);
      _c._report();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_imagesReady) return const SizedBox.expand();
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerUp,
      child: widget.layoutMode == ReaderLayout.scroll ? _buildScroll(context) : _buildPaged(context),
    );
  }

  Widget _buildPaged(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final Size size = box.biggest;
      _ensureLayout(size);
      final Layout? live = _live;
      // The first layout of a far place is not ready for a frame or more.
      if (live == null) return ColoredBox(color: widget.style.theme.paper, child: const SizedBox.expand());
      final Layout l = live;
      final int spreads = _spreadOf(math.max(0, l.knownPages - 1)) + 1;
      Widget spread(int i) => _Spread(
        key: ValueKey<int>(i),
        layout: l,
        first: _pageOfSpread(i),
        columns: widget.columns,
        style: widget.style,
        marks: _c.marks,
        selection: _c.selection,
        spoken: _c.spoken,
        resources: _doc.resources,
        head: widget.runningHead,
        foot: widget.footer,
        headH: _headH,
        footH: _footH,
      );
      if (widget.pageTurn == PageTurn.slide && !Motion.reduced(context)) _pager();
      final Widget pages = switch (widget.pageTurn) {
        // Not PageView.onPageChanged: it reads the page clamped to the extent
        // of the last layout, so a jump the engine makes before the pager is
        // rebuilt with the new page count (a far jump, earlier chapters laid
        // out in the background) reported an old page near the start, and the
        // reader's place became that page. The page shown is read unclamped.
        PageTurn.slide when !Motion.reduced(context) => NotificationListener<ScrollUpdateNotification>(
          onNotification: (ScrollUpdateNotification n) {
            final ScrollMetrics m = n.metrics;
            if (n.depth != 0 || !m.hasViewportDimension || m.viewportDimension <= 0) return false;
            // Against the pages known now, not the count this pager was built with.
            final int last = _spreadOf(math.max(0, (_live?.knownPages ?? 1) - 1));
            final int i = (m.pixels / m.viewportDimension).round().clamp(0, last);
            if (i != _index) _onPagerPage(i);
            return false;
          },
          child: PageView.builder(
            // A new controller is a new pager, opening on its initial page: a
            // pager keeps its old offset across a controller swap.
            key: ObjectKey(_pages),
            controller: _pages,
            itemCount: spreads,
            itemBuilder: (BuildContext context, int i) => spread(i),
          ),
        ),
        PageTurn.curl || PageTurn.cover => TurnPager(
          key: _turner,
          style: widget.pageTurn,
          index: _index,
          count: spreads,
          builder: spread,
          backFace: Color.alphaBlend(widget.style.theme.ink.withValues(alpha: 0.08), widget.style.theme.paper),
          onTurned: (int i) {
            _anchor = null;
            setState(() => _index = i);
            _c.clearSelection();
            widget.onSelection(const <Rect>[]);
            _reportFor(i, notify: true);
          },
        ),
        PageTurn.fade => GestureDetector(
          onHorizontalDragEnd: _flingTurn,
          child: AnimatedSwitcher(duration: Motion.pageFade, child: spread(_index)),
        ),
        _ => GestureDetector(onHorizontalDragEnd: _flingTurn, child: spread(_index)),
      };
      return Stack(
        key: _surface,
        children: <Widget>[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (TapUpDetails d) => _onTapUp(d, size),
            onLongPressStart: _onLongPress,
            onLongPressMoveUpdate: (LongPressMoveUpdateDetails d) {
              // A held finger jitters; extend only once it really moves.
              if (!_dragging && d.offsetFromOrigin.distance < kTouchSlop) return;
              if (!_dragging) setState(() => _dragging = true);
              final int? g = _globalAt(d.localPosition);
              if (g != null) _extendFromAnchor(g);
            },
            onLongPressEnd: (_) => _endDrag(),
            onLongPressCancel: _endDrag,
            child: pages,
          ),
          if (_c.selection != null && !_dragging) ..._handles(),
        ],
      );
    },
  );

  /// A selection handle at [edge], the foot of the selection's first or last
  /// line, in the coordinates of the Stack it sits in.
  Widget _handleAt(Offset edge, {required bool start}) {
    final Offset at = SelectionHandle.topLeft(edge, start: start);
    return Positioned(
      left: at.dx,
      top: at.dy,
      child: SelectionHandle(
        start: start,
        colour: widget.style.theme.handle,
        onDrag: (Offset global) => _dragEdge(global, start: start),
      ),
    );
  }

  List<Widget> _handles() {
    final List<Rect> rects = _selectionRects();
    if (rects.isEmpty) return const <Widget>[];
    return <Widget>[
      _handleAt(Offset(rects.first.left, rects.first.bottom), start: true),
      _handleAt(Offset(rects.last.right, rects.last.bottom), start: false),
    ];
  }

  // ------------------------------------------------------------ scroll selection

  /// The blocks on the tree now, in reading order.
  List<(int, _ScrollBlockState)> _mountedBlocks() {
    final List<(int, _ScrollBlockState)> out = <(int, _ScrollBlockState)>[
      for (final MapEntry<int, _ScrollBlockState> e in _mounted.entries) (e.key, e.value),
    ];
    out.sort(((int, _ScrollBlockState) a, (int, _ScrollBlockState) b) => a.$1.compareTo(b.$1));
    return out;
  }

  /// The global character index nearest a screen point (scroll): the block
  /// under it, or the nearest one when it is between blocks.
  int? _scrollGlobalAt(Offset global) {
    final List<(double, _ScrollBlockState)> near = <(double, _ScrollBlockState)>[];
    for (final (int, _ScrollBlockState) e in _mountedBlocks()) {
      final Rect? r = e.$2.bounds;
      if (r == null) continue;
      near.add((global.dy < r.top ? r.top - global.dy : (global.dy > r.bottom ? global.dy - r.bottom : 0), e.$2));
    }
    near.sort(((double, _ScrollBlockState) a, (double, _ScrollBlockState) b) => a.$1.compareTo(b.$1));
    for (final (double, _ScrollBlockState) e in near) {
      final int? g = e.$2.globalAt(global, clamp: true);
      if (g != null) return g;
    }
    return null;
  }

  /// The selection's rectangles on screen (scroll), global coordinates.
  List<Rect> _scrollSelectionRects() {
    final (int, int)? s = _c.selection;
    if (s == null) return const <Rect>[];
    return <Rect>[for (final (int, _ScrollBlockState) e in _mountedBlocks()) ...e.$2.globalBoxes(s.$1, s.$2)];
  }

  void _scrollLongPressMove(Offset global) {
    if (_c.selection == null) return;
    // A held finger jitters; extend only once it really moves.
    if (!_dragging) {
      if ((global - _pressAt).distance < kTouchSlop) return;
      setState(() => _dragging = true);
    }
    final int? g = _scrollGlobalAt(global);
    if (g != null) _extendFromAnchor(g);
  }

  bool _followPending = false;

  /// The selection moved with the scroll: put the handles and the toolbar
  /// where it is now, once the frame has laid the new offset out.
  void _followSelection() {
    if (_followPending) return;
    _followPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _followPending = false;
      if (!mounted || _c.selection == null) return;
      setState(() {});
      widget.onSelection(_scrollSelectionRects());
    });
  }

  List<Widget> _scrollHandles() {
    final (int, int)? sel = _c.selection;
    final RenderObject? stack = _scrollSurface.currentContext?.findRenderObject();
    if (sel == null || stack is! RenderBox || !stack.hasSize) return const <Widget>[];
    Rect? first, last;
    for (final (int, _ScrollBlockState) e in _mountedBlocks()) {
      final (int lo, int hi) = e.$2.range;
      if (first == null && sel.$1 >= lo && sel.$1 < hi) first = e.$2.globalBoxes(sel.$1, sel.$2).firstOrNull;
      if (sel.$2 > lo && sel.$2 <= hi) last = e.$2.globalBoxes(sel.$1, sel.$2).lastOrNull;
    }
    bool shown(Offset p) => p.dy >= 0 && p.dy <= stack.size.height;
    final Offset? a = first == null ? null : stack.globalToLocal(first.bottomLeft);
    final Offset? b = last == null ? null : stack.globalToLocal(last.bottomRight);
    return <Widget>[
      if (a != null && shown(a)) _handleAt(a, start: true),
      if (b != null && shown(b)) _handleAt(b, start: false),
    ];
  }

  Widget _scrollBlock(int i, double width) {
    final (int s, int b) = _blockAt(i);
    return _ScrollBlock(
      key: ValueKey<int>(i),
      index: i,
      registry: _mounted,
      doc: _doc,
      section: s,
      block: b,
      width: width,
      style: widget.style,
      marks: _c.marks,
      spoken: _c.spoken,
      selection: _c.selection,
      images: _images,
      onTap: (int? global, String? href, Offset at) {
        if (_c.selection != null) {
          _c.clearSelection();
          widget.onSelection(const <Rect>[]);
          return;
        }
        if (href != null) return widget.onLink(href);
        if (global != null) {
          for (final Mark m in _c.marks) {
            if (global >= m.from && global < m.to) return widget.onMarkTap(m.id, at);
          }
        }
        widget.onCentreTap();
      },
      onSelect: ((int, int) range, List<Rect> rects, Offset at) {
        _dragging = false;
        _anchorWord = range;
        _pressAt = at;
        _c.selection = range;
        _c._report();
        widget.onSelection(rects);
      },
      onLongPressMove: _scrollLongPressMove,
      onLongPressEnd: _endDrag,
    );
  }

  Widget _buildScroll(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final double width = math.min(box.maxWidth - widget.style.margin * 2, widget.style.size * 38);
      final double side = (box.maxWidth - width) / 2;
      final double top = MediaQuery.paddingOf(context).top + 24;
      final int at = _anchorFlat.clamp(0, _total);
      return Stack(
        key: _scrollSurface,
        fit: StackFit.expand,
        children: <Widget>[
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: CustomScrollView(
              controller: _scroll,
              center: _centre,
              // The place sits where the first block of a book does.
              anchor: box.maxHeight > 0 ? (top / box.maxHeight).clamp(0.0, 0.5) : 0,
              slivers: <Widget>[
                // Before the place: block `at - 1` first, upward.
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, top, side, 0),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (BuildContext context, int k) => _scrollBlock(at - 1 - k, width),
                      childCount: at,
                      findChildIndexCallback: (Key key) => key is ValueKey<int> ? at - 1 - key.value : null,
                    ),
                  ),
                ),
                SliverPadding(
                  key: _centre,
                  padding: EdgeInsets.fromLTRB(side, 0, side, 120),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (BuildContext context, int k) => _scrollBlock(at + k, width),
                      childCount: _total - at,
                      findChildIndexCallback: (Key key) => key is ValueKey<int> ? key.value - at : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_c.selection != null && !_dragging) ..._scrollHandles(),
        ],
      );
    },
  );
}

/// One spread: one page, or two side by side on a wide screen, with the
/// running head and footer.
class _Spread extends StatelessWidget {
  const _Spread({
    required this.layout,
    required this.first,
    required this.columns,
    required this.style,
    required this.marks,
    required this.selection,
    required this.spoken,
    required this.resources,
    required this.head,
    required this.foot,
    required this.headH,
    required this.footH,
    super.key,
  });

  final Layout layout;
  final int first;
  final int columns;
  final ReaderStyle style;
  final List<Mark> marks;
  final (int, int)? selection;
  final (int, int)? spoken;
  final Map<String, dynamic> resources;
  final String Function((int, int, int))? head;
  final (String, String) Function((int, int, int), (int, int, int))? foot;
  final double headH;
  final double footH;

  @override
  Widget build(BuildContext context) {
    final ReaderPage? page = layout.page(first);
    final (int, int, int) at = page?.first ?? (0, 0, 0);
    final TextStyle meta = TextStyle(
      fontFamily: UnfurlType.mono,
      fontSize: 11,
      color: style.theme.inkMuted,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.44,
    );
    final ReaderPage? lastPage = columns == 2 ? (layout.page(first + 1) ?? page) : page;
    final (String, String)? f = foot?.call(at, lastPage?.last ?? at);
    return RepaintBoundary(
      child: ColoredBox(
        color: style.theme.paper,
        child: Stack(
          children: <Widget>[
            if (head != null)
              Positioned(
                top: 28,
                left: style.margin,
                right: style.margin,
                child: Text(
                  head!(at),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: meta,
                ),
              ),
            // A spread's gutter: a 1dp rule in muted ink (board 6, V7).
            if (columns == 2)
              Positioned(
                left: style.margin + layout.pageSize.width + 32,
                top: headH,
                width: 1,
                height: layout.pageSize.height,
                child: ColoredBox(color: style.theme.inkMuted.withValues(alpha: 0.25)),
              ),
            for (int col = 0; col < columns; col++)
              if (layout.page(first + col) != null)
                Positioned(
                  left: style.margin + col * (layout.pageSize.width + 64),
                  top: headH,
                  width: layout.pageSize.width,
                  height: layout.pageSize.height,
                  child: _PageContent(
                    page: layout.page(first + col)!,
                    style: style,
                    marks: marks,
                    selection: selection,
                    spoken: spoken,
                    doc: layout.doc,
                  ),
                ),
            if (f != null)
              Positioned(
                bottom: 28,
                left: style.margin,
                right: style.margin,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text(f.$1, style: meta),
                    Flexible(
                      child: Text(
                        f.$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: meta,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A page's text, images and tables, with highlights under the text.
class _PageContent extends StatelessWidget {
  const _PageContent({
    required this.page,
    required this.style,
    required this.marks,
    required this.selection,
    required this.spoken,
    required this.doc,
  });

  final ReaderPage page;
  final ReaderStyle style;
  final List<Mark> marks;
  final (int, int)? selection;
  final (int, int)? spoken;
  final ReadingDocument doc;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: <Widget>[
      Positioned.fill(
        child: CustomPaint(
          painter: _PagePainter(page: page, style: style, marks: marks, selection: selection, spoken: spoken),
        ),
      ),
      // A table wider than the page: an invisible sideways scroller over it;
      // the page painter draws it at the scrolled offset.
      for (final Fragment f in page.fragments)
        if (f.scroll != null)
          Positioned(
            key: ObjectKey(f),
            left: 0,
            right: 0,
            top: f.rect.top,
            height: f.rect.height,
            child: _TableScroller(fragment: f),
          ),
      for (final Fragment f in page.fragments)
        if (f.block.kind == BlockKind.image && doc.resources[f.block.image] != null)
          Positioned.fromRect(
            rect: f.rect,
            child: ClipRRect(
              borderRadius: Radii.pageR,
              child: Image.memory(
                doc.resources[f.block.image]!,
                fit: BoxFit.contain,
                cacheWidth: (f.rect.width * MediaQuery.devicePixelRatioOf(context)).round(),
                gaplessPlayback: true,
                semanticLabel: f.block.text,
              ),
            ),
          ),
    ],
  );
}

/// Paints one page: under-text marks (highlights, the spoken sentence, the
/// selection), then each fragment.
class _PagePainter extends CustomPainter {
  _PagePainter({
    required this.page,
    required this.style,
    required this.marks,
    required this.selection,
    required this.spoken,
  }) : super(repaint: Listenable.merge(<Listenable?>[for (final Fragment f in page.fragments) f.scroll]));

  final ReaderPage page;
  final ReaderStyle style;
  final List<Mark> marks;
  final (int, int)? selection;
  final (int, int)? spoken;

  List<Rect> _boxes(int a, int b) {
    final List<Rect> out = <Rect>[];
    for (final Fragment f in page.fragments) {
      final int base = f.block.start;
      if (base + f.end <= a || base + f.start >= b) continue;
      out.addAll(f.boxes((a - base).clamp(0, f.block.text.length), (b - base).clamp(0, f.block.text.length)));
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ReaderStyle s = style;
    void fill(List<Rect> rects, Color c) {
      final Paint p = Paint()..color = c;
      for (final Rect r in rects) {
        canvas.drawRRect(RRect.fromRectAndRadius(r.inflate(1), const Radius.circular(2)), p);
      }
    }

    // Clipped to the page: a scrolled table's marks run past its edges.
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    for (final Mark m in marks) {
      fill(_boxes(m.from, m.to), m.color);
    }
    if (spoken != null) fill(_boxes(spoken!.$1, spoken!.$2), s.theme.handle.withValues(alpha: 0.16));
    if (selection != null) fill(_boxes(selection!.$1, selection!.$2), s.theme.handle.withValues(alpha: 0.30));
    canvas.restore();

    for (final Fragment f in page.fragments) {
      final Block b = f.block;
      switch (b.kind) {
        case BlockKind.rule:
          canvas.drawLine(
            Offset(f.rect.left + f.rect.width * 0.3, f.rect.center.dy),
            Offset(f.rect.right - f.rect.width * 0.3, f.rect.center.dy),
            Paint()
              ..color = s.theme.rule
              ..strokeWidth = 1,
          );
        case BlockKind.table when f.scroll != null:
          canvas
            ..save()
            ..clipRect(Rect.fromLTWH(0, f.rect.top - 1, size.width, f.rect.height + 2))
            ..translate(f.scroll!.value * -1, 0);
          _paintTable(canvas, f, s);
          canvas.restore();
        case BlockKind.table:
          _paintTable(canvas, f, s);
        case BlockKind.image:
          break;
        default:
          if (b.kind == BlockKind.code) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTRB(0, f.rect.top - 10, size.width, f.rect.bottom + 10),
                const Radius.circular(8),
              ),
              Paint()..color = s.theme.rule,
            );
          }
          if (b.kind == BlockKind.quote) {
            final bool rtl = s.directionFor(b) == TextDirection.rtl;
            canvas.drawRect(
              Rect.fromLTWH(rtl ? size.width - 3 : 0, f.rect.top + 2, 3, f.rect.height - 4),
              Paint()..color = s.theme.rule,
            );
          }
          if (f.bulletPainter != null) {
            final bool rtl = s.directionFor(b) == TextDirection.rtl;
            f.bulletPainter!.paint(
              canvas,
              Offset(
                rtl ? f.rect.right + s.size * 0.5 : f.rect.left - f.bulletPainter!.width - s.size * 0.5,
                f.rect.top,
              ),
            );
          }
          if (b.checked != null && f.start == 0) {
            final TextPainter box = TextPainter(
              text: TextSpan(
                text: String.fromCharCode((b.checked! ? AppIcons.checkBox : AppIcons.checkBoxBlank).codePoint),
                style: TextStyle(
                  fontFamily: 'Material Symbols Rounded',
                  fontSize: 20,
                  color: b.checked! ? s.theme.handle : s.theme.inkMuted,
                  fontVariations: const <FontVariation>[FontVariation('wght', 350)],
                ),
              ),
              textDirection: TextDirection.ltr,
            )..layout();
            box.paint(
              canvas,
              Offset(
                s.directionFor(b) == TextDirection.rtl ? f.rect.right + 8 : f.rect.left - 28,
                f.rect.top + (s.size * s.lineHeight - 20) / 2,
              ),
            );
            box.dispose();
          }
          if (f.scroll != null) {
            // Wide code: scrolled inside its padding, the box stays put.
            canvas
              ..save()
              ..clipRect(Rect.fromLTRB(f.rect.left, f.rect.top - 1, size.width - f.rect.left, f.rect.bottom + 1))
              ..translate(-f.scroll!.value, 0);
            f.paintText(canvas);
            canvas.restore();
          } else {
            f.paintText(canvas);
          }
      }
    }
  }

  /// The rules; the cells' text is painted with the rest of the text.
  void _paintTable(Canvas canvas, Fragment f, ReaderStyle s) {
    final List<List<String>> rows = f.block.rows!;
    final Paint ink = Paint()
      ..color = s.theme.ink
      ..strokeWidth = 1;
    final Paint rule = Paint()
      ..color = s.theme.rule
      ..strokeWidth = 1;
    double y = f.rect.top;
    if (f.rowStart == 0) canvas.drawLine(Offset(f.rect.left, y), Offset(f.rect.right, y), ink);
    for (int r = f.rowStart; r < f.rowEnd; r++) {
      y += f.rowHeights![r - f.rowStart];
      canvas.drawLine(Offset(f.rect.left, y), Offset(f.rect.right, y), r == rows.length - 1 ? ink : rule);
    }
    f.paintText(canvas);
  }

  @override
  bool shouldRepaint(_PagePainter old) =>
      old.page != page ||
      old.style != style ||
      old.marks != marks ||
      old.selection != selection ||
      old.spoken != spoken;
}

/// Scrolls a wide table sideways by moving its fragment's offset. It draws
/// nothing; taps and long presses fall through to the page.
class _TableScroller extends StatefulWidget {
  const _TableScroller({required this.fragment});

  final Fragment fragment;

  @override
  State<_TableScroller> createState() => _TableScrollerState();
}

class _TableScrollerState extends State<_TableScroller> {
  late final ScrollController _c = ScrollController(initialScrollOffset: widget.fragment.scroll!.value)
    ..addListener(() => widget.fragment.scroll!.value = _c.offset);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    controller: _c,
    // Padding on both sides (a table has none), so the last column ends at the edge.
    child: SizedBox(width: widget.fragment.rect.right + widget.fragment.rect.left, height: widget.fragment.rect.height),
  );
}

/// One block in scroll layout, laid out at the column width, with a
/// chapter divider before a section's first block.
class _ScrollBlock extends StatefulWidget {
  const _ScrollBlock({
    required this.index,
    required this.registry,
    required this.doc,
    required this.section,
    required this.block,
    required this.width,
    required this.style,
    required this.marks,
    required this.spoken,
    required this.selection,
    required this.images,
    required this.onTap,
    required this.onSelect,
    required this.onLongPressMove,
    required this.onLongPressEnd,
    super.key,
  });

  final int index;
  final Map<int, _ScrollBlockState> registry;
  final ReadingDocument doc;
  final int section;
  final int block;
  final double width;
  final ReaderStyle style;
  final List<Mark> marks;
  final (int, int)? spoken;
  final (int, int)? selection;
  final ImageSizes images;
  final void Function(int? global, String? href, Offset at) onTap;

  /// A long press chose a word: its range, its boxes on screen and where the
  /// finger is (global).
  final void Function((int, int) range, List<Rect> rects, Offset at) onSelect;

  /// The finger of a long press moved (global), and let go.
  final void Function(Offset global) onLongPressMove;
  final VoidCallback onLongPressEnd;

  @override
  State<_ScrollBlock> createState() => _ScrollBlockState();
}

class _ScrollBlockState extends State<_ScrollBlock> {
  Layout? _layout;
  double? _w;
  ReaderStyle? _s;

  /// The block's text area, under any chapter divider and spacing.
  final GlobalKey _content = GlobalKey();

  Block get _block => widget.doc.sections[widget.section].blocks[widget.block];

  @override
  void initState() {
    super.initState();
    widget.registry[widget.index] = this;
  }

  /// Global [from, to] of this block's text.
  (int, int) get range => (_block.start, _block.start + _block.text.length);

  /// The whole block on screen (global), once it has a size.
  Rect? get bounds {
    final RenderObject? r = context.findRenderObject();
    if (r is! RenderBox || !r.attached || !r.hasSize) return null;
    return r.localToGlobal(Offset.zero) & r.size;
  }

  RenderBox? get _contentBox {
    final RenderObject? r = _content.currentContext?.findRenderObject();
    return r is RenderBox && r.attached && r.hasSize ? r : null;
  }

  /// The global character index under a global point in this block; with
  /// [clamp], the nearest one in it. Null when the block has no text there.
  int? globalAt(Offset global, {bool clamp = false}) {
    final RenderBox? box = _contentBox;
    if (box == null) return null;
    final Offset p = box.globalToLocal(global);
    final ReaderPage page = _page();
    Fragment? best;
    double d = double.infinity;
    for (final Fragment f in page.fragments.where((Fragment f) => f.isText)) {
      final double dist = p.dy < f.rect.top ? f.rect.top - p.dy : (p.dy > f.rect.bottom ? p.dy - f.rect.bottom : 0);
      if (dist < d) {
        d = dist;
        best = f;
      }
    }
    final int? o = best?.offsetAt(p, clamp: clamp);
    return o == null ? null : _block.start + o;
  }

  /// The boxes of the global range [from, to) in this block, global coordinates.
  List<Rect> globalBoxes(int from, int to) {
    final RenderBox? box = _contentBox;
    final (int lo, int hi) = range;
    if (box == null || to <= lo || from >= hi) return const <Rect>[];
    final int len = _block.text.length;
    final List<Rect> out = <Rect>[];
    for (final Fragment f in _page().fragments) {
      for (final Rect r in f.boxes((from - lo).clamp(0, len), (to - lo).clamp(0, len))) {
        out.add(Rect.fromPoints(box.localToGlobal(r.topLeft), box.localToGlobal(r.bottomRight)));
      }
    }
    return out;
  }

  ReaderPage _page() {
    if (_layout == null || _w != widget.width || _s != widget.style) {
      _layout?.dispose();
      final Section one = Section(title: '', blocks: <Block>[widget.doc.sections[widget.section].blocks[widget.block]]);
      final ReadingDocument single = ReadingDocument.view(widget.doc, <Section>[one]);
      _layout = Layout(
        doc: single,
        style: widget.style,
        pageSize: Size(widget.width, 100000),
        images: widget.images,
        before: widget.block > 0 ? widget.doc.sections[widget.section].blocks[widget.block - 1] : null,
      );
      _w = widget.width;
      _s = widget.style;
    }
    _layout!.ensure(0);
    return _layout!.sections[0]!.first;
  }

  @override
  void dispose() {
    if (identical(widget.registry[widget.index], this)) widget.registry.remove(widget.index);
    _layout?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ReaderPage page = _page();
    final Block b = widget.doc.sections[widget.section].blocks[widget.block];
    final Block? prev = widget.block > 0 ? widget.doc.sections[widget.section].blocks[widget.block - 1] : null;
    final double height = page.fragments.isEmpty
        ? 0
        : page.fragments.map((Fragment f) => f.rect.bottom).reduce(math.max) + (b.kind == BlockKind.code ? 10 : 0);
    final ReaderStyle s = widget.style;
    final TextStyle divider = TextStyle(
      fontFamily: UnfurlType.sans,
      fontSize: 13,
      letterSpacing: 13 * 0.08,
      fontWeight: FontWeight.w600,
      color: s.theme.inkMuted,
    );
    final int base = b.start;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.block == 0 && widget.section > 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Row(
              spacing: 12,
              children: <Widget>[
                Expanded(child: Container(height: 1, color: s.theme.rule)),
                Text(widget.doc.sections[widget.section].title.toUpperCase(), style: divider),
                Expanded(child: Container(height: 1, color: s.theme.rule)),
              ],
            ),
          ),
        SizedBox(
          height: s.spaceBefore(
            b,
            prev,
            opens: widget.block > 0 && chapterOpeners(widget.doc).contains((widget.section, widget.block - 1)),
          ),
        ),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (TapUpDetails d) {
            for (final Fragment f in page.fragments) {
              final String? href = f.linkAt(d.localPosition);
              if (href != null) return widget.onTap(null, href, d.globalPosition);
              final int? o = f.offsetAt(d.localPosition);
              if (o != null) return widget.onTap(base + o, null, d.globalPosition);
            }
            widget.onTap(null, null, d.globalPosition);
          },
          onLongPressStart: (LongPressStartDetails d) {
            for (final Fragment f in page.fragments) {
              final int? o = f.offsetAt(d.localPosition);
              if (o == null) continue;
              final String text = b.text;
              int a = o, e = o;
              final RegExp word = RegExp(r"[\p{L}\p{N}’'-]", unicode: true);
              while (a > 0 && word.hasMatch(text[a - 1])) {
                a--;
              }
              while (e < text.length && word.hasMatch(text[e])) {
                e++;
              }
              if (a == e) return;
              widget.onSelect((base + a, base + e), globalBoxes(base + a, base + e), d.globalPosition);
              return;
            }
          },
          onLongPressMoveUpdate: (LongPressMoveUpdateDetails d) => widget.onLongPressMove(d.globalPosition),
          onLongPressEnd: (_) => widget.onLongPressEnd(),
          onLongPressCancel: widget.onLongPressEnd,
          child: SizedBox(
            key: _content,
            height: height,
            child: _PageContent(
              page: page,
              style: s,
              marks: widget.marks,
              selection: widget.selection,
              spoken: widget.spoken,
              doc: _layout!.doc,
            ),
          ),
        ),
      ],
    );
  }
}
