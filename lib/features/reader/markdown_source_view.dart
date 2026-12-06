import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/motion/kit.dart';
import '../../core/theme/reading_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../design_system/app_icon.dart';
import '../../design_system/buttons.dart';
import '../../design_system/app_menu.dart';
import '../../design_system/search_field.dart';
import '../../formats/text/markdown_source.dart';
import '../settings/settings_controller.dart';
import 'chrome.dart';
import 'reading_prefs.dart';
import 'sheets.dart' show readingThemeOf;

/// A Markdown file's raw text: monospaced, in the reading theme, with light
/// highlighting (headings, code, quotes, emphasis, links), and search. Long
/// lines wrap at the character, so every visual row is one fixed-height
/// line: the list is a lazy builder with exact jumps, however big the file.
class MarkdownSourceView extends ConsumerStatefulWidget {
  const MarkdownSourceView({
    required this.source,
    required this.title,
    required this.initialLine,
    required this.onLine,
    required this.onRendered,
    super.key,
  });

  final MarkdownSource source;
  final String title;
  final int initialLine;

  /// The line at the top of the screen, as it changes (the owner debounces).
  final ValueChanged<int> onLine;

  /// Back to Rendered, at this line.
  final ValueChanged<int> onRendered;

  @override
  ConsumerState<MarkdownSourceView> createState() => _MarkdownSourceViewState();
}

class _MarkdownSourceViewState extends ConsumerState<MarkdownSourceView> {
  final ScrollController _scroll = ScrollController();
  Timer? _searchTimer;
  final TextEditingController _searchText = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  bool _resultsOpen = false;
  int _session = 0;

  // Visual rows: row i shows lines[_rowLine[i]] from _rowStart[i], `_cols` chars.
  List<int> _rowLine = const <int>[];
  List<int> _rowStart = const <int>[];
  List<int> _lineRow = const <int>[];
  int _cols = 0;
  double _lineH = 20;
  int _line = 0;
  int? _jumpLine;

  bool _searching = false;
  String _query = '';
  List<int> _hitLine = const <int>[];
  List<int> _hitCol = const <int>[];
  int _hit = 0;

  MarkdownSource get _src => widget.source;

  @override
  void initState() {
    super.initState();
    _line = _jumpLine = widget.initialLine.clamp(0, math.max(0, _src.lines.length - 1));
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_rowLine.isEmpty || !_scroll.hasClients) return;
    final int row = (_scroll.offset / _lineH).floor().clamp(0, _rowLine.length - 1);
    final int line = _rowLine[row];
    if (line != _line) {
      _line = line;
      widget.onLine(line);
    }
  }

  void _layout(int cols) {
    if (cols == _cols) return;
    _cols = cols;
    final List<int> rl = <int>[], rs = <int>[];
    final List<int> lr = List<int>.filled(_src.lines.length, 0);
    for (int i = 0; i < _src.lines.length; i++) {
      lr[i] = rl.length;
      final int n = _src.lines[i].length;
      int s = 0;
      do {
        rl.add(i);
        rs.add(s);
        s += cols;
      } while (s < n);
    }
    _rowLine = rl;
    _rowStart = rs;
    _lineRow = lr;
    _jumpLine ??= _line; // a new width keeps the same line on top
    if (_query.isNotEmpty) _runSearch();
  }

  void _jumpTo(int row, {bool animate = false}) {
    if (!_scroll.hasClients) return;
    final double max = _scroll.position.maxScrollExtent;
    final double to = (row * _lineH).clamp(0, max).toDouble();
    if (animate && !Motion.reduced(context)) {
      unawaited(_scroll.animateTo(to, duration: Motion.of(context, Motion.fast), curve: Motion.decelerate));
    } else {
      _scroll.jumpTo(to);
    }
  }

  // -------------------------------------------------------------- search

  void _typed(String q) {
    _query = q.trim().toLowerCase();
    _searchTimer?.cancel();
    _searchTimer = Timer(Motion.searchDelay, () {
      if (!mounted) return;
      setState(_runSearch);
      if (_hitLine.isNotEmpty) _showHit();
    });
  }

  void _runSearch() {
    final List<int> hl = <int>[], hc = <int>[];
    if (_query.isNotEmpty) {
      for (int i = 0; i < _src.lines.length && hl.length < 5000; i++) {
        final String l = _src.lines[i];
        if (l.length < _query.length) continue;
        final String low = l.toLowerCase();
        for (int at = low.indexOf(_query); at >= 0; at = low.indexOf(_query, at + _query.length)) {
          hl.add(i);
          hc.add(at);
        }
      }
    }
    _hitLine = hl;
    _hitCol = hc;
    _hit = 0;
    _session++;
  }

  void _showHit() {
    final int row = _lineRow[_hitLine[_hit]] + _hitCol[_hit] ~/ _cols;
    // Centred a little below the top, so the match is not under the bar.
    _jumpTo(math.max(0, row - 3), animate: true);
  }

  void _step(int d) {
    if (_hitLine.isEmpty) return;
    setState(() => _hit = (_hit + d) % _hitLine.length);
    _showHit();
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
      _query = '';
      _hitLine = _hitCol = const <int>[];
      _resultsOpen = false;
    });
  }

  String get _summary {
    if (_hitLine.isEmpty) return 'No results';
    final String n = '${_hitLine.length}${_hitLine.length >= 5000 ? '+' : ''}';
    return _hitLine.length == 1 ? '1 result' : '${_hit + 1} of $n results';
  }

  Widget _hitRow(BuildContext context, int i, bool cur) => SearchHitRow(
    label: 'L${_hitLine[i] + 1}',
    text: _src.lines[_hitLine[i]],
    at: _hitCol[i],
    length: _query.length,
    current: cur,
    onTap: () {
      setState(() => _hit = i);
      _showHit();
    },
  );

  // --------------------------------------------------------------- paint

  @override
  Widget build(BuildContext context) {
    final ReadingPrefs prefs = ref.watch(readingPrefsProvider);
    final ReadingTheme theme = readingThemeOf(context, prefs, ref.read(settingsProvider));
    final double size = math.max(12, prefs.size - 4);
    final TextStyle base = TextStyle(fontFamily: UnfurlType.mono, fontSize: size, height: 1.5, color: theme.ink);
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextPainter probe = TextPainter(
      text: TextSpan(text: '0' * 20, style: base),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final double charW = probe.width / 20;
    _lineH = probe.height;
    probe.dispose();

    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (bool did, Object? _) {
        if (!did) searchBack(context, _closeSearch);
      },
      // The search field needs a Material above it; transparent, so the paper shows.
      child: Material(
        type: MaterialType.transparency,
        child: ColoredBox(
          color: theme.paper,
          child: Stack(
            children: <Widget>[
              Column(
                children: <Widget>[
                  _topBar(),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (BuildContext context, BoxConstraints box) {
                        final double pad = prefs.margin;
                        _layout(math.max(8, ((box.maxWidth - pad * 2) / charW).floor()));
                        final int? jump = _jumpLine;
                        if (jump != null) {
                          _jumpLine = null;
                          WidgetsBinding.instance.addPostFrameCallback((_) => _jumpTo(_lineRow[jump]));
                        }
                        final EdgeInsets inset = MediaQuery.paddingOf(context);
                        // No Material above this page: without a DefaultTextStyle, Text falls back to the
                        // framework's yellow double underline.
                        return DefaultTextStyle(
                          style: base,
                          child: RepaintBoundary(
                            child: ListView.builder(
                              controller: _scroll,
                              itemExtent: _lineH,
                              itemCount: _rowLine.length,
                              padding: EdgeInsets.fromLTRB(pad, Space.sm, pad, inset.bottom + Space.xl),
                              itemBuilder: (BuildContext context, int i) => Text.rich(
                                _row(i, base, theme),
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.clip,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ChromeSwitch(
                  showAlternate: _searching,
                  primary: const SizedBox.shrink(),
                  alternate: SearchHeader(
                    hint: 'Search in source',
                    controller: _searchText,
                    focusNode: _searchFocus,
                    onChanged: _typed,
                    onClose: _closeSearch,
                  ),
                ),
              ),
              SearchStepper(
                visible: _searching && _hitLine.isNotEmpty,
                onPrevious: () => _step(-1),
                onNext: () => _step(1),
              ),
              SearchResultsPanel(
                visible: _searching && _query.isNotEmpty,
                summary: _summary,
                count: _hitLine.length,
                current: _hit,
                session: _session,
                open: _resultsOpen,
                onToggle: () => setState(() => _resultsOpen = !_resultsOpen),
                itemBuilder: _hitRow,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar() => ReaderTopBar(
    title: widget.title,
    onBack: () => Navigator.of(context).maybePop(),
    toggle: ModeToggle(
      reader: false,
      pageIcon: AppIcons.code,
      onChanged: (bool r) => r ? widget.onRendered(_line) : null,
    ),
    actions: <Widget>[
      Builder(
        builder: (BuildContext b) => AppIconButton(
          icon: AppIcons.moreHoriz,
          semanticLabel: 'More options',
          onPressed: () async {
            final String? choice = await showAppMenu<String>(
              context: context,
              anchorContext: b,
              entries: const <AppMenuEntry<String>>[
                AppMenuEntry<String>(value: 'search', label: 'Search in source', icon: AppIcons.search),
              ],
            );
            if (choice == 'search' && mounted) _openSearch();
          },
        ),
      ),
    ],
  );

  static final RegExp _inline = RegExp(
    r'(`[^`\n]+`)|(\*\*[^*\n]+\*\*|__[^_\n]+__)|(\*[^*\s][^*\n]*\*|(?<!\w)_[^_\s][^_\n]*_(?!\w))|(!?\[[^\]\n]*\]\([^)\n]*\))',
  );

  /// One visual row: the line's own colour by kind, inline marks over it,
  /// search hits behind it.
  TextSpan _row(int i, TextStyle base, ReadingTheme theme) {
    final int line = _rowLine[i], from = _rowStart[i];
    final String full = _src.lines[line];
    final int to = math.min(full.length, from + _cols);
    final SourceKind kind = SourceKind.values[_src.kinds[line]];
    final TextStyle lineStyle = switch (kind) {
      SourceKind.heading => base.copyWith(color: theme.accentText, fontWeight: FontWeight.w700),
      SourceKind.code || SourceKind.fence || SourceKind.rule => base.copyWith(color: theme.inkMuted),
      SourceKind.quote => base.copyWith(color: theme.inkMuted),
      SourceKind.plain => base,
    };
    // 0 plain, 1 code, 2 strong, 3 emphasis, 4 link; hits 0 none, 1 hit, 2 current.
    final List<int> mark = List<int>.filled(to - from, 0);
    if (kind != SourceKind.code && kind != SourceKind.fence) {
      for (final RegExpMatch m in _inline.allMatches(full)) {
        final int tag = m.group(1) != null ? 1 : (m.group(2) != null ? 2 : (m.group(3) != null ? 3 : 4));
        for (int k = math.max(m.start, from); k < math.min(m.end, to); k++) {
          mark[k - from] = tag;
        }
      }
    }
    final List<int> hit = List<int>.filled(to - from, 0);
    if (_query.isNotEmpty && _hitLine.isNotEmpty) {
      final int first = _firstHit(line);
      for (int h = first; h < _hitLine.length && _hitLine[h] == line; h++) {
        for (int k = math.max(_hitCol[h], from); k < math.min(_hitCol[h] + _query.length, to); k++) {
          hit[k - from] = h == _hit ? 2 : 1;
        }
      }
    }
    TextStyle styled(int tag, int h) {
      TextStyle s = switch (tag) {
        1 => lineStyle.copyWith(color: theme.accentText),
        2 => lineStyle.copyWith(fontWeight: FontWeight.w700),
        3 => lineStyle.copyWith(fontStyle: FontStyle.italic),
        4 => lineStyle.copyWith(color: theme.accentText, decoration: TextDecoration.underline),
        _ => lineStyle,
      };
      if (h > 0) s = s.copyWith(backgroundColor: theme.highlights[h == 2 ? 1 : 0], color: theme.ink);
      return s;
    }

    final List<InlineSpan> spans = <InlineSpan>[];
    int s = 0;
    while (s < mark.length) {
      int e = s + 1;
      while (e < mark.length && mark[e] == mark[s] && hit[e] == hit[s]) {
        e++;
      }
      spans.add(TextSpan(text: full.substring(from + s, from + e), style: styled(mark[s], hit[s])));
      s = e;
    }
    return TextSpan(style: lineStyle, children: spans);
  }

  /// Index of the first hit on [line] (hits are in line order).
  int _firstHit(int line) {
    int lo = 0, hi = _hitLine.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_hitLine[mid] < line) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}
