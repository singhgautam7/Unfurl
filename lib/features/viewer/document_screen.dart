import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/files.dart';
import '../../core/library/access.dart';
import '../../core/library/library.dart';
import '../../core/locator.dart';
import '../../core/open.dart';
import '../../core/platform/platform.dart';
import '../../core/providers.dart';
import '../../core/motion/motion.dart';
import '../../core/motion/rolling_number.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../design_system/app_icon.dart';
import '../../design_system/app_snackbar.dart';
import '../../design_system/buttons.dart';
import '../../design_system/covers.dart';
import '../../design_system/states.dart';
import '../../formats/format_problem.dart';
import '../../formats/format_registry.dart';
import '../comics/comics_screen.dart';
import '../office/image_screen.dart';
import '../office/office_screens.dart';
import '../office/sheet_screen.dart';
import '../pdf/pdf_screen.dart';
import '../reader/reader_screen.dart';
import '../reader/reading_prefs.dart';
import '../settings/settings_controller.dart';
import 'access_view.dart';

/// A document as the viewers receive it: the file, its identity, what
/// Unfurl remembers about it, and where to open it.
class OpenedDoc {
  const OpenedDoc({
    required this.ref,
    required this.fingerprint,
    required this.format,
    required this.record,
    this.at,
    this.mode,
    this.heroTag,
  });

  final DocRef ref;
  final String fingerprint;
  final FormatModule format;
  final Document record;

  /// A passage to open at (a note, a search hit); else the saved position.
  final Locator? at;

  /// 'page' or 'reader'; else the mode last used, else the format default.
  final String? mode;
  final Object? heroTag;

  Locator? get resume => at ?? (record.position == null ? null : Locator.fromJson(record.position!));
}

/// Opens a file: checks it is still there, identifies it (fingerprint),
/// records it, and hands it to its viewer. Most files land with no loader
/// at all; the card appears only after 250ms.
class DocumentScreen extends ConsumerStatefulWidget {
  const DocumentScreen({required this.request, super.key});

  final OpenRequest request;

  @override
  ConsumerState<DocumentScreen> createState() => _DocumentScreenState();
}

class _DocumentScreenState extends ConsumerState<DocumentScreen> with WidgetsBindingObserver {
  OpenedDoc? _doc;
  bool _unsupported = false;
  bool _failed = false;
  FormatProblem? _problem;
  AccessProblem? _access;

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider);
    WidgetsBinding.instance.addObserver(this);
    // One place for every format: the lock follows the pref while a document is open.
    ref.listenManual<bool>(
      readingPrefsProvider.select((ReadingPrefs p) => p.lockRotation),
      (bool? _, bool on) => unawaited(Platform.lockRotation(on)),
      fireImmediately: true,
    );
    unawaited(_open(widget.request.ref));
  }

  /// Released in the background, so the launcher and other apps rotate freely.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(Platform.lockRotation(ref.read(readingPrefsProvider).lockRotation));
    } else if (state == AppLifecycleState.paused) {
      unawaited(Platform.lockRotation(false));
    }
  }

  late final Library _library;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(Platform.lockRotation(false));
    // The viewer has saved its place by now; Home and Library catch up once.
    if (_doc != null) _library.documentsChanged();
    super.dispose();
  }

  /// Opens [asked]; [relinkFrom] is the URI it was known by before, whose
  /// Recents row moves with it.
  Future<void> _open(DocRef asked, {String? relinkFrom}) async {
    try {
      await _openChecked(asked, relinkFrom: relinkFrom);
    } catch (_) {
      // A database or isolate error must not leave the opening card up for good.
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _openChecked(DocRef asked, {String? relinkFrom}) async {
    final FormatModule? byName = Formats.ofRef(asked);
    if (byName == null) return setState(() => _unsupported = true);
    FormatModule format = byName;
    DocRef? file = await Platform.stat(asked.uri);
    if (file == null) {
      // Not readable here: the same file somewhere Unfurl may read, or why not.
      final (DocRef? found, AccessProblem? problem) = await _library.locate(asked);
      if (!mounted) return;
      if (found == null) return setState(() => _access = problem);
      file = found;
      relinkFrom ??= asked.uri;
    }
    final DocRef opened = file.withSource(asked.source);
    final String? fp = await Files.fingerprint(opened.uri);
    if (!mounted) return;
    if (fp == null) {
      // Readable but 0 bytes: no fingerprint, and nothing to show.
      if (await Files.withFd<int>(opened.uri, (Fd fd) async => fd.length) == 0) {
        if (mounted) setState(() => _problem = const FormatProblem(ProblemKind.damaged, 'empty file, 0 bytes'));
        return;
      }
      final (_, AccessProblem? problem) = await _library.locate(asked);
      if (!mounted) return;
      return setState(() => _access = problem ?? AccessProblem(state: FileAccess.unknown, ref: asked));
    }
    // The first bytes decide where the extension misleads (board 6, V3).
    try {
      final Uint8List head =
          await Files.withFd<Uint8List>(opened.uri, (Fd fd) async => fd.read(0, 512)) ?? Uint8List(0);
      format = Formats.sniff(head, byName) ?? byName;
    } on FormatProblem catch (p) {
      if (!mounted) return;
      return setState(() => _problem = p);
    }
    if (!mounted) return;
    final Library library = _library;
    final SettingsController settings = ref.read(settingsProvider.notifier);
    final Document record = await library.touch(fp, opened);
    if (!mounted) return;
    // Only the same content keeps the old row's place in Recents.
    if (relinkFrom != null && await library.fingerprintAt(relinkFrom) == fp) {
      await library.relink(relinkFrom, opened, fp);
    } else {
      await library.addRecent(opened, fp);
      if (relinkFrom != null && mounted) {
        AppSnackbar.info(context, 'This is a different file. ${widget.request.ref.name} stays in Recents.');
      }
    }
    await settings.setOpenedFile();
    if (!mounted) return;
    setState(() {
      _access = null;
      _doc = OpenedDoc(
        ref: opened,
        fingerprint: fp,
        format: format,
        record: record,
        at: widget.request.at,
        mode: widget.request.mode,
        heroTag: widget.request.heroTag,
      );
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, Motion.fast),
    switchInCurve: Motion.decelerate,
    child: KeyedSubtree(
      key: ValueKey<Object>(
        _problem ??
            (_failed
                ? 'failed'
                : _unsupported
                ? 'unsupported'
                : _access ?? _doc?.fingerprint ?? 'opening'),
      ),
      child: _body(),
    ),
  );

  Widget _body() {
    final OpenedDoc? doc = _doc;
    if (_problem != null) return problemState(context, widget.request.ref, _problem!);
    if (_failed) return corruptState(context, widget.request.ref);
    if (_unsupported) return _unsupportedState(context, widget.request.ref);
    final AccessProblem? access = _access;
    if (access != null) {
      return AccessView(
        problem: access,
        onRelink: (DocRef to) => _open(to, relinkFrom: access.ref.uri),
        onGone: () => setState(
          () => _access = AccessProblem(
            state: FileAccess.gone,
            ref: access.ref,
            docId: access.docId,
            sender: access.sender,
            exists: false,
            folderApp: access.folderApp,
            sdk: access.sdk,
          ),
        ),
      );
    }
    if (doc == null) return OpeningCard(ref: widget.request.ref);
    return switch (doc.format.view) {
      ViewKind.page when doc.format == Formats.pdf => PdfScreen(doc: doc),
      ViewKind.page => DocxScreen(doc: doc),
      ViewKind.slides => PptxScreen(doc: doc),
      ViewKind.grid => SheetScreen(doc: doc),
      ViewKind.image => ImageScreen(doc: doc),
      ViewKind.reader => ReaderScreen(doc: doc),
      ViewKind.comics => ComicsScreen(doc: doc),
    };
  }
}

/// Board 4, V5: shown only once opening has taken 250ms.
/// A file on its way in: its name, type and size on a quiet card, shown
/// only if opening takes longer than the loading threshold. Heavy work
/// (Reader mode for a PDF, parsing a book) passes a [label], a 0..1
/// [progress], the document's [pages] when known and, if the file can be read
/// meanwhile, [onKeepReading]. Facts and tips rotate at the bottom.
class OpeningCard extends StatelessWidget {
  const OpeningCard({
    required this.ref,
    this.label = 'Opening',
    this.progress,
    this.onClose,
    this.immediate = false,
    this.pages,
    this.onKeepReading,
    super.key,
  });

  final DocRef ref;
  final String label;
  final ValueListenable<double>? progress;

  /// Instead of leaving the document (Reader mode goes back to the page).
  final VoidCallback? onClose;

  /// Shown at once: a mode switch the reader asked for, under an animation
  /// that would otherwise reveal an empty page.
  final bool immediate;

  /// The page count, when known: one of the facts.
  final int? pages;

  /// Reading the pages meanwhile; offers the button and the background line.
  final VoidCallback? onKeepReading;

  List<String> _lines() => <String>[
    if (pages != null && pages! > 0) '${pages!} ${pages == 1 ? 'page' : 'pages'}',
    if (ref.size > 0) '${Formats.labelOf(ref.name)} file, ${Files.size(ref.size)}',
    'Reading colours, fonts and spacing are in Settings, under Reader.',
    'Switch between Page view and Reader mode from the top bar.',
    'Press and hold a word to highlight it or add a note.',
    'Unfurl opens PDF, EPUB, Kindle, FB2, HTML and comics, all offline.',
    'Volume buttons can turn pages. Turn them on in Settings.',
    'The sleep timer fades read aloud out and stops auto-scroll.',
  ];

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final FormatModule? m = Formats.ofRef(ref);
    final ValueListenable<double>? progress = this.progress;
    final TextStyle quiet = UnfurlType.bodySmall.copyWith(color: c.onSurfaceVariant);
    return Scaffold(
      body: Delayed(
        after: immediate ? Duration.zero : Delayed.threshold,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (progress == null) const LoadingHairline(visible: true),
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.xs, 6, Space.xs, Space.sm),
                child: AppIconButton(
                  icon: AppIcons.close,
                  semanticLabel: 'Close',
                  onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                ),
              ),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: Space.screen),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(Space.lg),
                        decoration: BoxDecoration(
                          color: c.surfaceContainer,
                          borderRadius: BorderRadius.circular(Radii.card),
                          border: Border.all(color: c.outline),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: Space.md,
                          children: <Widget>[
                            Row(
                              spacing: Space.md,
                              children: <Widget>[
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: c.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(Radii.chip),
                                  ),
                                  child: AppIcon(m?.icon ?? AppIcons.description, size: 20, color: c.icon),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        ref.name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: UnfurlType.titleMedium.copyWith(color: c.onSurface),
                                      ),
                                      Text(
                                        <String>[
                                          Formats.labelOf(ref.name),
                                          if (ref.size > 0) Files.size(ref.size),
                                        ].join(' · '),
                                        style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            Text(label, style: UnfurlType.note.copyWith(color: c.onSurfaceVariant)),
                            if (progress != null)
                              ValueListenableBuilder<double>(
                                valueListenable: progress,
                                builder: (BuildContext context, double v, Widget? _) => Row(
                                  spacing: Space.md,
                                  children: <Widget>[
                                    Expanded(
                                      child: TweenAnimationBuilder<double>(
                                        tween: Tween<double>(end: v),
                                        duration: Motion.of(context, Motion.fast),
                                        curve: Motion.curveOf(context, Motion.decelerate),
                                        builder: (BuildContext context, double t, Widget? _) =>
                                            ProgressTrack(value: t, height: 4),
                                      ),
                                    ),
                                    RollingNumber(
                                      value: (v.clamp(0, 1) * 100).round(),
                                      format: (int n) => '$n%',
                                      style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant),
                                    ),
                                  ],
                                ),
                              ),
                            if (onKeepReading != null) ...<Widget>[
                              Text(
                                'Reader mode keeps preparing in the background. We’ll tell you when it’s ready.',
                                style: quiet,
                              ),
                              AppButton(
                                label: 'Read in Page view meanwhile',
                                type: AppButtonType.secondary,
                                height: 40,
                                onPressed: onKeepReading,
                              ),
                            ] else if (progress != null)
                              Text('Keep this page open while it prepares.', style: quiet),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.screen, Space.md, Space.screen, Space.xl),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: _Tips(lines: _lines(), style: quiet),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One line at a time, every [Motion.tipRotate]. A Timer, not a ticker:
/// nothing draws between changes.
class _Tips extends StatefulWidget {
  const _Tips({required this.lines, required this.style});

  final List<String> lines;
  final TextStyle style;

  @override
  State<_Tips> createState() => _TipsState();
}

class _TipsState extends State<_Tips> {
  late int _i = math.Random().nextInt(widget.lines.length);
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(Motion.tipRotate, (_) {
      if (mounted) setState(() => _i = (_i + 1) % widget.lines.length);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool off = Motion.isOff(context);
    final bool still = Motion.reduced(context);
    return AnimatedSwitcher(
      duration: off ? Duration.zero : Motion.of(context, Motion.reveal),
      switchInCurve: Motion.curveOf(context, Motion.decelerate),
      transitionBuilder: (Widget child, Animation<double> a) => FadeTransition(
        opacity: a,
        child: still
            ? child
            : SlideTransition(
                position: Tween<Offset>(begin: const Offset(0, 0.3), end: Offset.zero).animate(a),
                child: child,
              ),
      ),
      child: Text(
        widget.lines[_i % widget.lines.length],
        key: ValueKey<int>(_i),
        textAlign: TextAlign.center,
        style: widget.style,
      ),
    );
  }
}

Widget _unsupportedState(BuildContext context, DocRef ref) => DocStateScaffold(
  title: ref.name,
  state: EmptyState(
    icon: AppIcons.helpCenter,
    tone: EmptyTone.neutral,
    small: true,
    title: 'Unfurl can’t open this type of file',
    message:
        '${ref.extension.toUpperCase()} files aren’t a format Unfurl reads. Another app on your phone may be able to.',
    actions: <Widget>[
      AppButton(
        label: 'Open in another app',
        icon: AppIcons.openInNew,
        onPressed: () => Platform.openWith(ref.uri, ref.mime),
      ),
    ],
  ),
);

/// A blocking state inside a viewer: the bare top bar (back, file name) over
/// [EmptyState] (board 4, V6).
class DocStateScaffold extends StatelessWidget {
  const DocStateScaffold({required this.title, required this.state, super.key});

  final String title;
  final Widget state;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              height: 64,
              child: Row(
                children: <Widget>[
                  const SizedBox(width: Space.xs),
                  AppIconButton(
                    icon: AppIcons.back,
                    semanticLabel: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UnfurlType.titleMedium.copyWith(color: c.onSurface),
                    ),
                  ),
                  const SizedBox(width: Space.lg),
                ],
              ),
            ),
            Expanded(child: state),
          ],
        ),
      ),
    );
  }
}

/// "This file can't be opened": damaged or incomplete.
Widget corruptState(BuildContext context, DocRef ref) => DocStateScaffold(
  title: ref.name,
  state: EmptyState(
    icon: AppIcons.brokenImage,
    tone: EmptyTone.danger,
    small: true,
    title: 'This file can’t be opened',
    message: 'It looks damaged or incomplete. If it came from a download, try getting it again.',
    actions: <Widget>[
      AppButton(
        label: 'Open in another app',
        icon: AppIcons.openInNew,
        onPressed: () => Platform.openWith(ref.uri, ref.mime),
      ),
      AppButton(label: 'Close', type: AppButtonType.secondary, onPressed: () => Navigator.of(context).maybePop()),
    ],
  ),
);

/// Board 6, V3: a file Unfurl recognises but can't read. DRM and a damaged
/// archive in the danger tone, an unsupported variant neutral; the file name,
/// format and cause in the mono box. [onOpenReadable] offers what could be read.
Widget problemState(BuildContext context, DocRef ref, FormatProblem p, {VoidCallback? onOpenReadable}) {
  final String ext = Formats.labelOf(ref.name);
  final FormatModule? m = Formats.ofRef(ref);
  final bool comic = m == Formats.comics;
  final (int, int)? readable = p.readable;
  final (IconData icon, EmptyTone tone, String title, String message, String detail) = switch (p.kind) {
    ProblemKind.drm => (
      AppIcons.lock,
      EmptyTone.danger,
      'This book is protected (DRM) and can’t be opened',
      'The store locked this file to its own app. Unfurl doesn’t remove DRM. Open it in the app you bought it from, or download a DRM-free copy if the store offers one.',
      '${ref.name} · $ext · ${p.detail}',
    ),
    ProblemKind.damaged when readable != null => (
      AppIcons.brokenImage,
      EmptyTone.danger,
      'This archive is damaged',
      'Unfurl could read ${readable.$1}${readable.$2 > readable.$1 ? ' of ${readable.$2}' : ''} pages. The file may not have finished downloading. Try copying or downloading it again.',
      '${ref.name} · $ext · ${readable.$2 > readable.$1 ? 'pages ${readable.$1 + 1}–${readable.$2} unreadable' : 'the end of the file is missing'}',
    ),
    ProblemKind.damaged => (
      AppIcons.brokenImage,
      EmptyTone.danger,
      comic ? 'This archive is damaged' : 'This file can’t be opened',
      'It looks damaged or incomplete. If it came from a download, try getting it again.',
      '${ref.name} · $ext · ${p.detail}',
    ),
    ProblemKind.tooLarge => (
      AppIcons.help,
      EmptyTone.neutral,
      'This file is too large to open',
      'Unfurl reads files of up to the size it can hold in memory. Another app may be able to open this one.',
      '${ref.name} · $ext · ${Files.size(ref.size)}',
    ),
    ProblemKind.unsupported => (
      AppIcons.help,
      EmptyTone.neutral,
      comic ? 'This comic archive type isn’t supported' : 'This Kindle file type isn’t supported',
      switch (p.detail) {
        'Topaz (AZW1)' => 'Unfurl opens MOBI, PRC, AZW and AZW3 (KF8). This file uses Topaz, an older Kindle format made from scanned pages.',
        'KFX' => 'Unfurl opens MOBI, PRC, AZW and AZW3 (KF8). This file uses KFX, a newer Kindle format.',
        'RAR 5 archive' =>
          'Unfurl opens CBZ, CB7, CBT and CBR made with RAR 4 or older. This comic was packed with RAR 5.',
        _ =>
          comic
              ? 'Unfurl opens CBZ, CBR, CB7 and CBT comics. This file’s archive couldn’t be read.'
              : 'Unfurl opens MOBI, PRC, AZW and AZW3 (KF8). This file uses a variant it can’t read.',
      },
      '${ref.name} · ${p.detail}',
    ),
  };
  return Scaffold(
    body: SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, 0, 0),
            child: AppIconButton(
              icon: AppIcons.close,
              semanticLabel: 'Close',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
          Expanded(
            child: EmptyState(
              icon: icon,
              tone: tone,
              small: true,
              top: Space.xl,
              title: title,
              message: message,
              detail: detail,
              actions: <Widget>[
                if (onOpenReadable != null && readable != null)
                  AppButton(label: 'Open ${readable.$1} pages', onPressed: onOpenReadable)
                else
                  AppButton(
                    label: 'Open in another app',
                    icon: AppIcons.openInNew,
                    onPressed: () => Platform.openWith(ref.uri, ref.mime),
                  ),
                AppButton(label: 'Close', type: AppButtonType.text, onPressed: () => Navigator.of(context).maybePop()),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
