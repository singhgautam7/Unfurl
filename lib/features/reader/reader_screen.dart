import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/files.dart';
import '../../core/locator.dart';
import '../../core/providers.dart';
import '../../core/library/library.dart';
import '../../core/motion/motion.dart';
import '../../core/library/enrich.dart';
import '../../formats/books.dart';
import '../../formats/format_problem.dart';
import '../../formats/format_registry.dart';
import '../../design_system/app_icon.dart';
import '../../formats/reading_document.dart';
import '../../formats/text/markdown_source.dart';
import '../viewer/document_screen.dart';
import 'markdown_source_view.dart';
import 'reader_scaffold.dart';

/// EPUB, Markdown and plain text: straight into Reader mode, their only
/// view. The file is converted off the UI isolate.
class ReaderScreen extends ConsumerStatefulWidget {
  const ReaderScreen({required this.doc, super.key});

  final OpenedDoc doc;

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> {
  ReadingDocument? _reading;

  /// Markdown only: the raw lines, and which of the two views shows.
  MarkdownSource? _src;
  List<int>? _blockLines;
  bool _source = false;
  int _sourceLine = 0;
  Locator? _start;
  Timer? _lineTimer;
  bool _failed = false;
  FormatProblem? _problem;
  late final Library _library;

  bool get _md => widget.doc.format.id == 'md';

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider);
    _source = _md && (widget.doc.mode ?? widget.doc.record.mode) == 'source';
    unawaited(_load());
  }

  @override
  void dispose() {
    _lineTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final Uint8List? bytes = await Files.readAll(widget.doc.ref.uri);
      if (bytes == null) throw const FormatException('unreadable');
      final String name = widget.doc.ref.name;
      final FormatModule f = widget.doc.format;
      final ReadingDocument doc;
      if (_md) {
        // The source's lines and the block-to-line map come from the same isolate.
        final (ReadingDocument, MarkdownSource, List<int>) m = await _parseMarkdown(bytes, name);
        doc = m.$1;
        _src = m.$2;
        _blockLines = m.$3;
        if (_source) _sourceLine = _lineOf(widget.doc.resume, doc);
      } else {
        doc = await _parse(f.id, bytes, name);
      }
      // A book opened from outside the library still shows its own title.
      if (f.book && widget.doc.record.title == null && doc.title.isNotEmpty) {
        unawaited(_library.touch(widget.doc.fingerprint, widget.doc.ref, title: doc.title, author: doc.author));
      }
      if (f.book && !Covers.tried(widget.doc.fingerprint)) {
        unawaited(
          _cover(f.id, bytes, name).then((Uint8List? c) => Covers.write(widget.doc.fingerprint, c ?? Uint8List(0))),
        );
      }
      if (mounted) setState(() => _reading = doc);
    } on FormatProblem catch (p) {
      unawaited(_library.unreadable(widget.doc.fingerprint));
      if (mounted) setState(() => _problem = p);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  static Future<Uint8List?> _cover(String format, Uint8List bytes, String name) =>
      Isolate.run(() => Books.meta(format, bytes, name).cover).catchError((Object _) => null);

  /// Static, so the isolate's closure carries only the bytes.
  static Future<ReadingDocument> _parse(String format, Uint8List bytes, String name) =>
      Isolate.run(() => Books.document(format, bytes, name));

  static Future<(ReadingDocument, MarkdownSource, List<int>)> _parseMarkdown(Uint8List bytes, String name) =>
      Isolate.run(() {
        final ReadingDocument doc = Books.document('md', bytes, name);
        final MarkdownSource src = MarkdownSource.parse(bytes);
        return (doc, src, src.blockLines(doc));
      });

  int _lineOf(Locator? at, ReadingDocument reading) {
    final List<int>? map = _blockLines;
    if (at == null || map == null || map.isEmpty) return 0;
    return map[(at.resolveIn(reading).$2).clamp(0, map.length - 1)];
  }

  /// Rendered to Source: the line the current block starts on.
  void _toSource(Locator at) {
    final ReadingDocument r = _reading!;
    setState(() {
      _sourceLine = _lineOf(at, r);
      _source = true;
    });
    unawaited(_saveMode(at, 'source'));
  }

  /// Source to Rendered: the block that holds [line], or the nearest above.
  void _toRendered(int line) {
    final ReadingDocument r = _reading!;
    final Locator at = Locator.inDocument(r, 0, MarkdownSource.blockAt(_blockLines!, line), 0);
    setState(() {
      _start = at;
      _source = false;
    });
    unawaited(_saveMode(at, 'reader'));
  }

  /// Source scrolled: keep the place as the same block Locator Rendered uses.
  void _onLine(int line) {
    _lineTimer?.cancel();
    _lineTimer = Timer(Motion.saveDelay, () {
      final ReadingDocument? r = _reading;
      if (r == null || !_source) return;
      unawaited(_saveMode(Locator.inDocument(r, 0, MarkdownSource.blockAt(_blockLines!, line), 0), 'source'));
    });
  }

  Future<void> _saveMode(Locator at, String mode) {
    final ReadingDocument r = _reading!;
    final String title = r.chapters[r.chapterAt(r.sections[0].blocks[at.block ?? 0].start)].title;
    return _library.savePosition(
      widget.doc.fingerprint,
      locator: at.toJson(),
      progress: at.progress,
      where: title.isNotEmpty ? title : '${r.unitLabel} 1',
      mode: mode,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_problem != null) return problemState(context, widget.doc.ref, _problem!);
    if (_failed) return corruptState(context, widget.doc.ref);
    final ReadingDocument? r = _reading;
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.fast),
      switchInCurve: Motion.decelerate,
      child: r == null
          ? OpeningCard(key: const ValueKey<String>('opening'), ref: widget.doc.ref)
          : _md && _source && _src != null
          ? MarkdownSourceView(
              key: const ValueKey<String>('source'),
              source: _src!,
              title: r.title.isEmpty ? widget.doc.ref.name : r.title,
              initialLine: _sourceLine,
              onLine: _onLine,
              onRendered: _toRendered,
            )
          : ReaderScaffold(
              key: const ValueKey<String>('reader'),
              doc: widget.doc,
              reading: r,
              start: _start,
              onPageMode: _md && _src != null ? _toSource : null,
              pageIcon: _md ? AppIcons.code : AppIcons.article,
            ),
    );
  }
}
