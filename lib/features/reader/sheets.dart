import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/library/access.dart';
import '../../core/providers.dart';
import '../../core/motion/kit.dart';
import '../../core/platform/platform.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/reading_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../design_system/app_slider.dart';
import '../../design_system/search_field.dart';
import '../../design_system/app_icon.dart';
import '../../design_system/buttons.dart';
import '../../design_system/chips.dart';
import '../../design_system/containers.dart';
import '../../design_system/covers.dart';
import '../../design_system/sheets.dart';
import '../settings/settings_controller.dart';
import 'reading_prefs.dart';

/// The frame every reader sheet shares (board 3): `surfaceContainer`, 28dp
/// top corners, a 1px outline on top, the handle. One sheet at a time.
class ReaderSheet extends StatelessWidget {
  const ReaderSheet({
    required this.child,
    this.heightFactor,
    this.padding = const EdgeInsets.fromLTRB(Space.screen, 10, Space.screen, 0),
    this.controller,
    this.surface = false,
    this.title,
    super.key,
  });

  /// Pinned under the handle with a close button ([SheetTitleBar]); the
  /// content scrolls beneath it.
  final String? title;

  /// A draggable sheet's controller, so scrolling the content resizes it.
  final ScrollController? controller;

  /// v3 sheets (board 6 `sheetP`) sit on `surface`, their tiles on
  /// `surfaceContainer`; v1/v2 reader sheets keep `surfaceContainer`.
  final bool surface;

  final Widget child;

  /// A fixed height (Contents 0.9); null wraps the content.
  final double? heightFactor;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final double h = MediaQuery.sizeOf(context).height;
    final Widget handle = Center(
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(bottom: Space.lg),
        decoration: BoxDecoration(color: c.outline, borderRadius: Radii.fullR),
      ),
    );
    return Container(
      height: heightFactor == null ? null : h * heightFactor!,
      constraints: BoxConstraints(maxHeight: h * 0.94),
      decoration: BoxDecoration(
        color: surface ? c.surface : c.surfaceContainer,
        borderRadius: Radii.sheetR,
        border: Border(top: BorderSide(color: c.outline)),
      ),
      padding: padding.copyWith(bottom: padding.bottom + MediaQuery.paddingOf(context).bottom + Space.lg),
      child: controller != null && title != null
          // Draggable with a title: the title stays put (its close button
          // always in reach); dragging the content resizes the sheet.
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                handle,
                SheetTitleBar(title: title!),
                const SizedBox(height: Space.sm),
                Expanded(
                  child: SingleChildScrollView(controller: controller, child: child),
                ),
              ],
            )
          : controller != null
          // Draggable: the handle scrolls with the content, so dragging it
          // (or anything) resizes the sheet.
          ? SingleChildScrollView(
              controller: controller,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[handle, child]),
            )
          : Column(
              mainAxisSize: heightFactor == null ? MainAxisSize.min : MainAxisSize.max,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                handle,
                if (heightFactor == null)
                  Flexible(child: SingleChildScrollView(child: child))
                else
                  Expanded(child: child),
              ],
            ),
    );
  }
}

Future<T?> showReaderSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool scrim = true,
  double? heightFactor,
  bool surface = false,
}) => pushHeldSheet<T>(
  context: context,
  barrierColor: scrim ? context.colors.scrim : Colors.transparent,
  builder: (BuildContext ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
    child: ReaderSheet(
      heightFactor: heightFactor,
      surface: surface,
      child: Builder(builder: builder),
    ),
  ),
);

// ------------------------------------------------------------ reading settings

/// Reading settings: opens at about half height over the live page, which
/// re-renders on every change. [pdf] shows the Page view's settings instead
/// ("Page settings"). Rows open their own choice sheets, as Settings does.
Future<void> showReadingSettings(BuildContext context, {bool pdf = false}) => pushHeldSheet<void>(
  context: context,
  barrierColor: Colors.transparent,
  builder: (BuildContext ctx) => DraggableScrollableSheet(
    initialChildSize: math.min(0.94, (pdf ? 560 : 600) / MediaQuery.sizeOf(ctx).height),
    minChildSize: 0.3,
    maxChildSize: 0.94,
    expand: false,
    builder: (BuildContext ctx, ScrollController scroll) => ReaderSheet(
      controller: scroll,
      title: pdf ? 'Page settings' : 'Reading settings',
      child: pdf ? const _PageSettings() : const _ReadingSettings(),
    ),
  ),
);

class _ReadingSettings extends ConsumerWidget {
  const _ReadingSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Space.lg,
    children: <Widget>[
      const ReadingSettingsList(),
      AppButton(
        label: 'Reset to defaults',
        icon: AppIcons.history,
        type: AppButtonType.secondary,
        height: IconSpec.tapTarget,
        onPressed: ref.read(readingPrefsProvider.notifier).reset,
      ),
      const SizedBox(height: Space.sm),
    ],
  );
}

/// The reading settings, one implementation for the reader's sheet and
/// Settings › Reader: brightness first, then the page, then the text. Each
/// value row opens a choice sheet; a choice applies at once, live behind it.
class ReadingSettingsList extends StatelessWidget {
  const ReadingSettingsList({this.live = true, super.key});

  /// In the reader the screen follows the brightness slider; in Settings it
  /// only sets the default the reader applies.
  final bool live;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Space.sm,
    children: <Widget>[
      const SectionHeader(label: 'Page'),
      const ListContainer(children: <Widget>[_LayoutRow(), _PageTurnRow()]),
      const SizedBox(height: Space.sm),
      const SectionHeader(label: 'Screen'),
      ListContainer(
        children: <Widget>[
          BrightnessRow(live: live),
          const KeepScreenOnRow(),
          const LockRotationRow(),
        ],
      ),
      const SizedBox(height: Space.sm),
      const SectionHeader(label: 'Text'),
      const ListContainer(
        children: <Widget>[
          ReaderColoursRow(),
          _PrefRow<ReaderFont>(
            icon: AppIcons.textFields,
            label: 'Font',
            select: _font,
            describe: _fontName,
            open: showFontSheet,
          ),
          _PrefRow<double>(
            icon: AppIcons.formatSize,
            label: 'Text size',
            select: _size,
            describe: _sizeName,
            open: showTextSizeSheet,
          ),
          _PrefRow<double>(
            icon: AppIcons.densityMedium,
            label: 'Line spacing',
            select: _lineHeight,
            describe: _lineHeightName,
            open: _lineSpacingSheet,
          ),
          _PrefRow<double>(
            icon: AppIcons.fitWidth,
            label: 'Margins',
            select: _margin,
            describe: _marginName,
            open: _marginsSheet,
          ),
          _PrefRow<bool>(
            icon: AppIcons.alignJustify,
            label: 'Alignment',
            select: _justify,
            describe: _justifyName,
            open: _alignSheet,
          ),
          _HyphenationRow(),
        ],
      ),
    ],
  );
}

ReaderFont _font(ReadingPrefs p) => p.font;
String _fontName(ReaderFont f) => f.label;
double _size(ReadingPrefs p) => p.size;
String _sizeName(double s) => '${s.round()} pt';
double _lineHeight(ReadingPrefs p) => p.lineHeight;
double _margin(ReadingPrefs p) => p.margin;
bool _justify(ReadingPrefs p) => p.justify;
String _justifyName(bool j) => j ? 'Justified' : 'Left aligned';

const List<(double, String, IconData)> _lineHeights = <(double, String, IconData)>[
  (1.3, 'Tight', AppIcons.densitySmall),
  (1.6, 'Medium', AppIcons.densityMedium),
  (1.8, 'Loose', AppIcons.densityLarge),
];
const List<(double, String)> _margins = <(double, String)>[(16, 'Narrow'), (24, 'Medium'), (36, 'Wide')];

String _lineHeightName(double v) =>
    _lineHeights.firstWhere(((double, String, IconData) e) => e.$1 == v, orElse: () => _lineHeights[1]).$2;
String _marginName(double v) => _margins.firstWhere(((double, String) e) => e.$1 == v, orElse: () => _margins[1]).$2;

/// A settings row that shows one reading pref's value and opens its sheet.
/// It watches only that field.
class _PrefRow<T> extends ConsumerWidget {
  const _PrefRow({
    required this.icon,
    required this.label,
    required this.select,
    required this.describe,
    required this.open,
  });

  final IconData icon;
  final String label;
  final T Function(ReadingPrefs) select;
  final String Function(T) describe;
  final Future<void> Function(BuildContext) open;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListRow(
    icon: icon,
    label: label,
    subtitle: describe(ref.watch(readingPrefsProvider.select(select))),
    onTap: () => open(context),
  );
}

class ReaderColoursRow extends ConsumerWidget {
  const ReaderColoursRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UnfurlColors c = context.colors;
    final (ReadingThemeId id, bool auto) = ref.watch(
      readingPrefsProvider.select(
        (ReadingPrefs p) => (p.themeFor(darkChrome: c.isDark, amoledChrome: c.tone == Tone.amoled), p.theme == null),
      ),
    );
    final String name = ReadingTheme.names[id.index];
    return ListRow(
      icon: AppIcons.palette,
      label: 'Reader colours',
      subtitle: auto ? '$name, follows the app' : name,
      onTap: () => showReaderColoursSheet(context),
    );
  }
}

class KeepScreenOnRow extends ConsumerWidget {
  const KeepScreenOnRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListRow(
    icon: AppIcons.smartphone,
    label: 'Keep screen on',
    subtitle: 'The screen stays lit while you read',
    switchValue: ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.keepScreenOn)),
    onChanged: (bool v) => _set(ref, (ReadingPrefs x) => x.copyWith(keepScreenOn: v)),
  );
}

class LockRotationRow extends ConsumerWidget {
  const LockRotationRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListRow(
    icon: AppIcons.screenLockRotation,
    label: 'Lock rotation',
    subtitle: 'The page stays as it is when you turn the phone',
    switchValue: ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.lockRotation)),
    onChanged: (bool v) => _set(ref, (ReadingPrefs x) => x.copyWith(lockRotation: v)),
  );
}

class _HyphenationRow extends ConsumerWidget {
  const _HyphenationRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListRow(
    icon: AppIcons.wrapText,
    label: 'Hyphenation',
    subtitle: 'Break long words at line ends',
    switchValue: ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.hyphenate)),
    onChanged: (bool v) => _set(ref, (ReadingPrefs x) => x.copyWith(hyphenate: v)),
  );
}

class _LayoutRow extends StatelessWidget {
  const _LayoutRow();

  @override
  Widget build(BuildContext context) => _PrefRow<ReaderLayout>(
    icon: AppIcons.swapHoriz,
    label: 'Layout',
    select: (ReadingPrefs p) => p.layout,
    describe: _layoutName,
    open: _layoutSheet,
  );
}

String _layoutName(ReaderLayout l) => l == ReaderLayout.paged ? 'Paged' : 'Continuous';

/// Page turn only means something in Paged mode: in Continuous the row stays,
/// dimmed and inert, and says why.
class _PageTurnRow extends ConsumerWidget {
  const _PageTurnRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool paged = ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.layout == ReaderLayout.paged));
    return AnimatedOpacity(
      opacity: paged ? 1 : Opacities.disabled,
      duration: Motion.of(context, Motion.fast),
      child: ListRow(
        icon: AppIcons.menuBook,
        label: 'Page turn',
        subtitle: paged
            ? ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.pageTurn)).label
            : 'Only in Paged mode',
        onTap: paged ? () => _pageTurnSheet(context) : null,
      ),
    );
  }
}

class _PageSettings extends ConsumerWidget {
  const _PageSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(
      readingPrefsProvider.select(
        (ReadingPrefs p) => (pdfLayout: p.pdfLayout, pdfCrop: p.pdfCrop, pdfRecolour: p.pdfRecolour),
      ),
    );
    final UnfurlColors c = context.colors;
    void set(ReadingPrefs Function(ReadingPrefs) f) => ref.read(readingPrefsProvider.notifier).update(f);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Space.sm,
      children: <Widget>[
        const SectionHeader(label: 'Scrolling'),
        SegmentedToggle<PdfLayout>(
          options: const <(PdfLayout, String, IconData?)>[
            (PdfLayout.continuous, 'Continuous', AppIcons.swapVert),
            (PdfLayout.paged, 'Paged', AppIcons.swapHoriz),
          ],
          selected: p.pdfLayout,
          onChanged: (PdfLayout v) => set((ReadingPrefs x) => x.copyWith(pdfLayout: v)),
        ),
        const SizedBox(height: Space.sm),
        const SectionHeader(label: 'Screen'),
        const ListContainer(children: <Widget>[BrightnessRow(), KeepScreenOnRow(), LockRotationRow()]),
        const SizedBox(height: Space.sm),
        const SectionHeader(label: 'Pages'),
        ListContainer(
          children: <Widget>[
            ListRow(
              icon: AppIcons.crop,
              label: 'Crop margins',
              subtitle: 'Trim the white edges of each page',
              switchValue: p.pdfCrop,
              onChanged: (bool v) => set((ReadingPrefs x) => x.copyWith(pdfCrop: v)),
            ),
            // Reader colours only matter while pages are recoloured: they
            // open under the switch, in the same card.
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ListRow(
                  icon: AppIcons.darkMode,
                  label: 'Recolour pages',
                  subtitle: 'Pages take the reader colours; photos keep theirs',
                  switchValue: p.pdfRecolour,
                  onChanged: (bool v) => set((ReadingPrefs x) => x.copyWith(pdfRecolour: v)),
                ),
                ShowHide(
                  visible: p.pdfRecolour,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Divider(color: c.divider),
                      const ReaderColoursRow(),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
      ],
    );
  }
}

// ------------------------------------------------- shared reading controls

void _set(WidgetRef ref, ReadingPrefs Function(ReadingPrefs) f) => ref.read(readingPrefsProvider.notifier).update(f);

/// A choice sheet (Kuber's radio sheet): one row per option, the picked one
/// filled. A choice applies at once and the sheet stays open to compare.
Future<void> _choiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required T Function(ReadingPrefs) select,
  required ReadingPrefs Function(ReadingPrefs, T) apply,
  String? description,
  Widget Function(T value)? leading,
  String? Function(T value)? note,
  TextStyle Function(T value)? style,
}) => showAppBottomSheet<void>(
  context: context,
  title: title,
  description: description,
  builder: (BuildContext ctx) => Consumer(
    builder: (BuildContext ctx, WidgetRef ref, _) {
      final T current = ref.watch(readingPrefsProvider.select(select));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: Space.xs,
        children: <Widget>[
          for (final (T value, String label) in options)
            ChoiceRow(
              label: label,
              note: note?.call(value),
              style: style?.call(value),
              leading: leading?.call(value),
              selected: value == current,
              onTap: () {
                Haptics.tick();
                _set(ref, (ReadingPrefs x) => apply(x, value));
              },
            ),
        ],
      );
    },
  ),
);

Future<void> showReaderColoursSheet(BuildContext context) {
  final UnfurlColors c = context.colors;
  return _choiceSheet<ReadingThemeId>(
    context,
    title: 'Reader colours',
    description: 'The page behind your text. Photos keep their own colours.',
    options: <(ReadingThemeId, String)>[
      for (final ReadingThemeId id in ReadingThemeId.values) (id, ReadingTheme.names[id.index]),
    ],
    select: (ReadingPrefs p) => p.themeFor(darkChrome: c.isDark, amoledChrome: c.tone == Tone.amoled),
    apply: (ReadingPrefs x, ReadingThemeId id) => x.copyWith(theme: id),
    leading: (ReadingThemeId id) => IgnorePointer(
      child: ExcludeSemantics(
        child: ThemeSwatch(
          theme: ReadingTheme.of(ThemeFamily.saffron, id),
          selected: false,
          semantic: ReadingTheme.names[id.index],
          size: 36,
          onTap: () {},
        ),
      ),
    ),
  );
}

/// Each font named in its own typeface.
Future<void> showFontSheet(BuildContext context) => _choiceSheet<ReaderFont>(
  context,
  title: 'Font',
  options: <(ReaderFont, String)>[for (final ReaderFont f in ReaderFont.values) (f, f.label)],
  select: _font,
  apply: (ReadingPrefs x, ReaderFont f) => x.copyWith(font: f),
  note: (ReaderFont f) => f.note,
  style: (ReaderFont f) => TextStyle(fontFamily: f.family, fontSize: f == ReaderFont.openDyslexic ? 16 : 18),
);

Future<void> _lineSpacingSheet(BuildContext context) => _choiceSheet<double>(
  context,
  title: 'Line spacing',
  options: <(double, String)>[for (final (double v, String l, IconData _) in _lineHeights) (v, l)],
  select: _lineHeight,
  apply: (ReadingPrefs x, double v) => x.copyWith(lineHeight: v),
  leading: (double v) => AppIcon(
    _lineHeights.firstWhere(((double, String, IconData) e) => e.$1 == v).$3,
    size: 22,
    color: context.colors.icon,
  ),
);

Future<void> _marginsSheet(BuildContext context) => _choiceSheet<double>(
  context,
  title: 'Margins',
  description: 'Space at the sides of the page',
  options: _margins,
  select: _margin,
  apply: (ReadingPrefs x, double v) => x.copyWith(margin: v),
);

Future<void> _alignSheet(BuildContext context) => _choiceSheet<bool>(
  context,
  title: 'Alignment',
  options: const <(bool, String)>[(true, 'Justified'), (false, 'Left aligned')],
  select: _justify,
  apply: (ReadingPrefs x, bool v) => x.copyWith(justify: v),
  note: (bool v) => v ? 'Even edges on both sides' : 'A ragged right edge',
  leading: (bool v) => AppIcon(v ? AppIcons.alignJustify : AppIcons.alignLeft, size: 22, color: context.colors.icon),
);

Future<void> _layoutSheet(BuildContext context) => _choiceSheet<ReaderLayout>(
  context,
  title: 'Layout',
  options: <(ReaderLayout, String)>[for (final ReaderLayout l in ReaderLayout.values) (l, _layoutName(l))],
  select: (ReadingPrefs p) => p.layout,
  apply: (ReadingPrefs x, ReaderLayout l) => x.copyWith(layout: l),
  note: (ReaderLayout l) => l == ReaderLayout.paged ? 'Turn the page, one at a time' : 'Scroll through the book',
  leading: (ReaderLayout l) =>
      AppIcon(l == ReaderLayout.paged ? AppIcons.swapHoriz : AppIcons.swapVert, size: 22, color: context.colors.icon),
);

Future<void> _pageTurnSheet(BuildContext context) => _choiceSheet<PageTurn>(
  context,
  title: 'Page turn',
  options: <(PageTurn, String)>[for (final PageTurn t in PageTurn.values) (t, t.label)],
  select: (ReadingPrefs p) => p.pageTurn,
  apply: (ReadingPrefs x, PageTurn t) => x.copyWith(pageTurn: t),
);

/// Text size (Kuber's sheet): a stepped slider over a live preview in the
/// reading font and colours. Each step applies at once.
Future<void> showTextSizeSheet(BuildContext context) => showAppBottomSheet<void>(
  context: context,
  title: 'Text size',
  builder: (BuildContext ctx) => const _TextSizeBody(),
  actions: <Widget>[
    Builder(
      builder: (BuildContext ctx) => SizedBox(
        width: double.infinity,
        child: AppButton(label: 'Done', onPressed: () => Navigator.of(ctx).pop()),
      ),
    ),
  ],
);

class _TextSizeBody extends ConsumerWidget {
  const _TextSizeBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UnfurlColors c = context.colors;
    final p = ref.watch(
      readingPrefsProvider.select(
        (ReadingPrefs p) => (
          size: p.size,
          font: p.font,
          lineHeight: p.lineHeight,
          theme: p.themeFor(darkChrome: c.isDark, amoledChrome: c.tone == Tone.amoled),
        ),
      ),
    );
    final ThemeFamily family = ref.watch(settingsProvider.select((AppSettings s) => s.family));
    final ReadingTheme t = ReadingTheme.of(family, p.theme);
    const List<double> sizes = ReadingPrefs.sizes;
    final int at = math.max(0, sizes.indexOf(p.size));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text('Size', style: UnfurlType.titleMedium.copyWith(color: c.onSurface)),
            ),
            RollingNumber(
              value: p.size.round(),
              style: UnfurlType.monoLabel.copyWith(color: c.primary).weight(600),
              format: (int n) => '$n pt',
            ),
          ],
        ),
        AppSlider(
          value: at.toDouble(),
          max: (sizes.length - 1).toDouble(),
          divisions: sizes.length - 1,
          label: 'Text size',
          onChanged: (double v) {
            final double s = sizes[v.round()];
            if (s != p.size) _set(ref, (ReadingPrefs x) => x.copyWith(size: s));
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text('A', style: UnfurlType.bodySmall.copyWith(color: c.onSurfaceVariant)),
            Text('A', style: UnfurlType.title.copyWith(color: c.onSurfaceVariant)),
          ],
        ),
        const SizedBox(height: Space.lg),
        // The page as it will read: paper, ink and font of the reader.
        AnimatedContainer(
          duration: Motion.of(context, Motion.fast),
          curve: Motion.curveOf(context, Motion.decelerate),
          padding: const EdgeInsets.all(Space.lg),
          decoration: BoxDecoration(
            color: t.paper,
            borderRadius: Radii.cardR,
            border: Border.all(color: c.outline),
          ),
          child: AnimatedDefaultTextStyle(
            duration: Motion.of(context, Motion.fast),
            curve: Motion.curveOf(context, Motion.decelerate),
            style: TextStyle(fontFamily: p.font.family, fontSize: p.size, height: p.lineHeight, color: t.ink),
            child: const Text(
              'It was a bright cold day in April, and the reader settled in for one more chapter.',
              maxLines: 4,
              overflow: TextOverflow.fade,
            ),
          ),
        ),
      ],
    );
  }
}

/// A choice in a sheet: a radio, the label (in its own style, if given) and
/// a note; the picked row is filled with the accent container.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({
    required this.label,
    required this.selected,
    required this.onTap,
    this.note,
    this.leading,
    this.style,
    super.key,
  });

  final String label;
  final String? note;
  final Widget? leading;
  final TextStyle? style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final Color fg = selected ? c.onPrimaryContainer : c.onSurface;
    final Color fg2 = selected ? c.onPrimaryContainer : c.onSurfaceVariant;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      label: <String>[label, ?note].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.fast),
        curve: Motion.curveOf(context, Motion.decelerate),
        constraints: const BoxConstraints(minHeight: 56),
        decoration: BoxDecoration(
          // Never from transparent: the target at alpha 0.
          color: selected ? c.primaryContainer : c.primaryContainer.withValues(alpha: 0),
          borderRadius: Radii.cardR,
        ),
        child: PressableRow(
          borderRadius: Radii.cardR,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
            child: Row(
              spacing: Space.md,
              children: <Widget>[
                AppIcon(
                  selected ? AppIcons.radioOn : AppIcons.radioOff,
                  fill: selected,
                  color: selected ? c.primary : c.iconMuted,
                ),
                ?leading,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(label, style: (style ?? UnfurlType.titleMedium).copyWith(color: fg)),
                      if (note != null) Text(note!, style: UnfurlType.bodySmall.copyWith(color: fg2)),
                    ],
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

/// Screen brightness for reading, or the phone's ("Auto"): a titled row with
/// its value, the Auto toggle, and the slider under the title. One control
/// for Reading settings, Page settings and Settings › Reader.
class BrightnessRow extends ConsumerWidget {
  const BrightnessRow({this.live = true, super.key});

  /// In the reader the screen follows the slider; in Settings it only sets
  /// the default the reader applies.
  final bool live;

  static const double _manualDefault = 0.44;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UnfurlColors c = context.colors;
    final double? brightness = ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.brightness));
    final bool auto = brightness == null;
    final double v = brightness ?? _manualDefault;
    void setTo(double? x) {
      ref
          .read(readingPrefsProvider.notifier)
          .update((ReadingPrefs s) => x == null ? s.copyWith(clearBrightness: true) : s.copyWith(brightness: x));
      if (live) unawaited(Platform.setBrightness(x));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.md, Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            spacing: Space.lg,
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.surfaceContainerHigh, borderRadius: Radii.boxR),
                child: Center(child: AppIcon(AppIcons.brightness, size: 20, color: c.icon)),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text('Brightness', style: UnfurlType.titleMedium.copyWith(color: c.onSurface)),
                    Text(
                      auto ? 'Follows the phone' : '${(v * 100).round()}%',
                      style: UnfurlType.bodySmall.copyWith(color: c.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              PillChip(label: 'Auto', toggle: true, selected: auto, onTap: () => setTo(auto ? v : null)),
            ],
          ),
          Padding(
            // Under the title, as Kuber's slider rows.
            padding: const EdgeInsets.only(left: 40 + Space.lg - Space.sm),
            child: AppSlider(value: v, label: 'Brightness', muted: auto, onChanged: setTo),
          ),
        ],
      ),
    );
  }
}

/// A reading theme as a circle: paper with "Aa" in ink, and a primary ring
/// when chosen.
class ThemeSwatch extends StatelessWidget {
  const ThemeSwatch({
    required this.theme,
    required this.selected,
    required this.onTap,
    required this.semantic,
    this.label,
    this.size = 44,
    this.letters = true,
    super.key,
  });

  final ReadingTheme theme;
  final bool selected;
  final VoidCallback onTap;
  final String semantic;
  final String? label;
  final double size;
  final bool letters;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: semantic,
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        kind: PressKind.chip,
        child: GestureDetector(
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: <Widget>[
              AnimatedContainer(
                duration: Motion.of(context, Motion.fast),
                width: size,
                height: size,
                // Room for the selection ring, which draws outside the circle.
                margin: const EdgeInsets.all(4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: theme.paper,
                  shape: BoxShape.circle,
                  border: selected ? null : Border.all(color: c.outline),
                  boxShadow: selected
                      ? <BoxShadow>[
                          BoxShadow(color: c.surfaceContainer, spreadRadius: 2),
                          BoxShadow(color: c.primary, spreadRadius: 4),
                        ]
                      : null,
                ),
                child: letters
                    ? Text(
                        'Aa',
                        style: TextStyle(
                          fontFamily: kLiterata,
                          fontSize: size * 0.29,
                          fontWeight: FontWeight.w500,
                          color: theme.ink,
                        ),
                      )
                    : null,
              ),
              if (label != null)
                Text(
                  label!,
                  style: UnfurlType.label
                      .copyWith(fontSize: 11, color: selected ? c.onSurface : c.onSurfaceVariant)
                      .weight(selected ? 600 : 500),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ contents

/// A row in the Contents tab.
class TocRow {
  const TocRow({required this.title, required this.where, required this.current, required this.onTap, this.level = 0});

  final String title;
  final String where;
  final bool current;
  final int level;
  final VoidCallback onTap;
}

/// A bookmark or highlight row.
class MarkRow {
  const MarkRow({required this.annotation, required this.label, required this.where, required this.onTap});

  final Annotation annotation;
  final String label;
  final String where;
  final VoidCallback onTap;
}

/// Contents, Bookmarks, Highlights (R8): at 90% with the current chapter in
/// the middle; the segmented control or a horizontal swipe switches tabs.
class ContentsSheet extends StatefulWidget {
  const ContentsSheet({
    required this.title,
    required this.toc,
    required this.bookmarks,
    required this.highlights,
    required this.theme,
    this.initialTab = 0,
    super.key,
  });

  final String title;
  final List<TocRow> toc;
  final List<MarkRow> bookmarks;
  final List<MarkRow> highlights;
  final ReadingTheme theme;
  final int initialTab;

  @override
  State<ContentsSheet> createState() => _ContentsSheetState();
}

class _ContentsSheetState extends State<ContentsSheet> {
  late int _tab = widget.initialTab;
  late final PageController _pages = PageController(initialPage: widget.initialTab);

  /// Made once, on the first layout, centred on the current chapter: a new controller per build leaked and
  /// jumped back to the current row on every rebuild.
  ScrollController? _tocScroll;
  int? _color;

  @override
  void dispose() {
    _pages.dispose();
    _tocScroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: <Widget>[
        SheetTitleBar(title: widget.title),
        SegmentedToggle<int>(
          options: const <(int, String, IconData?)>[
            (0, 'Contents', null),
            (1, 'Bookmarks', null),
            (2, 'Highlights', null),
          ],
          selected: _tab,
          onChanged: (int i) {
            setState(() => _tab = i);
            unawaited(
              _pages.animateToPage(
                i,
                duration: Motion.of(context, Motion.containerTransform),
                curve: Motion.decelerate,
              ),
            );
          },
        ),
        Expanded(
          child: PageView(
            controller: _pages,
            onPageChanged: (int i) => setState(() => _tab = i),
            children: <Widget>[_toc(c), _bookmarks(c), _highlights(c)],
          ),
        ),
      ],
    );
  }

  Widget _toc(UnfurlColors c) {
    if (widget.toc.isEmpty) return _empty(c, 'This document has no table of contents.');
    final int current = widget.toc.indexWhere((TocRow r) => r.current);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) => ListView.builder(
        controller: _tocScroll ??= ScrollController(
          initialScrollOffset: current < 0 ? 0 : (current * 52 - box.maxHeight / 2 + 26).clamp(0, double.infinity),
        ),
        padding: EdgeInsets.zero,
        itemCount: widget.toc.length,
        itemExtent: 52,
        itemBuilder: (BuildContext context, int i) {
          final TocRow r = widget.toc[i];
          return Semantics(
            button: true,
            selected: r.current,
            child: Material(
              color: r.current ? c.primaryContainer : c.primaryContainer.withValues(alpha: 0),
              borderRadius: Radii.cardR,
              child: Pressable(
                kind: PressKind.row,
                child: InkWell(
                  borderRadius: Radii.cardR,
                  onTap: r.onTap,
                  child: Padding(
                    padding: EdgeInsets.only(left: Space.screen - 8 + r.level * Space.lg, right: Space.md),
                    child: Row(
                      spacing: Space.md,
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            r.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: UnfurlType.body
                                .copyWith(height: 1.3, color: r.current ? c.onPrimaryContainer : c.onSurface)
                                .weight(r.current ? 600 : 400),
                          ),
                        ),
                        Text(
                          r.where,
                          style: UnfurlType.monoLabel.copyWith(
                            color: r.current ? c.onPrimaryContainer : c.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _empty(UnfurlColors c, String text) => Padding(
    padding: const EdgeInsets.only(top: Space.xxl),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: UnfurlType.body.copyWith(color: c.onSurfaceVariant),
    ),
  );

  Widget _bookmarks(UnfurlColors c) {
    if (widget.bookmarks.isEmpty) return _empty(c, 'No bookmarks yet. Tap the bookmark in the top bar to add one.');
    return SingleChildScrollView(
      child: Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: Radii.cardR,
          border: Border.all(color: c.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: <Widget>[
            for (int i = 0; i < widget.bookmarks.length; i++) ...<Widget>[
              if (i > 0) Divider(color: c.divider),
              Pressable(
                kind: PressKind.row,
                child: InkWell(
                  onTap: widget.bookmarks[i].onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
                    child: Row(
                      spacing: 14,
                      children: <Widget>[
                        AppIcon(AppIcons.bookmark, fill: true, color: c.primary),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                widget.bookmarks[i].label,
                                style: UnfurlType.titleMedium.copyWith(color: c.onSurface),
                              ),
                              Text(
                                widget.bookmarks[i].annotation.quote,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: kLiterata,
                                  fontSize: 13,
                                  height: 1.5,
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          widget.bookmarks[i].where,
                          style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _highlights(UnfurlColors c) {
    final List<MarkRow> rows = widget.highlights
        .where((MarkRow r) => _color == null || r.annotation.color == _color)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Space.md,
      children: <Widget>[
        Row(
          spacing: Space.sm,
          children: <Widget>[
            Material(
              color: _color == null ? c.primaryContainer : c.surfaceContainerHigh,
              shape: const StadiumBorder(),
              child: Pressable(
                kind: PressKind.chip,
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => setState(() => _color = null),
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    child: Text(
                      'All ${widget.highlights.length}',
                      style: UnfurlType.titleSmall.copyWith(color: _color == null ? c.onPrimaryContainer : c.onSurface),
                    ),
                  ),
                ),
              ),
            ),
            for (final HighlightColor h in HighlightColor.values)
              Semantics(
                button: true,
                selected: _color == h.index,
                label: '${h.label} highlights',
                onTap: () => setState(() => _color = h.index),
                excludeSemantics: true,
                child: Material(
                  color: _color == h.index ? c.primaryContainer : c.surfaceContainerHigh,
                  shape: const CircleBorder(),
                  child: Pressable(
                    kind: PressKind.chip,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => setState(() => _color = h.index),
                      child: SizedBox.square(
                        dimension: IconSpec.tapTarget - 8,
                        child: Center(
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(color: widget.theme.highlights[h.index], shape: BoxShape.circle),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        Expanded(
          child: rows.isEmpty
              ? _empty(c, 'No highlights yet. Press and hold a passage to start.')
              : SingleChildScrollView(
                  child: Container(
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: Radii.cardR,
                      border: Border.all(color: c.outline),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: <Widget>[
                        for (int i = 0; i < rows.length; i++) ...<Widget>[
                          if (i > 0) Divider(color: c.divider),
                          Pressable(
                            kind: PressKind.row,
                            child: InkWell(
                              onTap: rows[i].onTap,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  spacing: 6,
                                  children: <Widget>[
                                    Text(
                                      rows[i].where,
                                      style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant),
                                    ),
                                    HighlightQuote(
                                      text: rows[i].annotation.quote,
                                      color: widget.theme.highlights[rows[i].annotation.color ?? 0],
                                    ),
                                    if (rows[i].annotation.note != null)
                                      Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        spacing: 6,
                                        children: <Widget>[
                                          AppIcon(AppIcons.editNote, size: 18, color: c.onSurfaceVariant),
                                          Expanded(
                                            child: Text(
                                              rows[i].annotation.note!,
                                              style: UnfurlType.note.copyWith(color: c.onSurfaceVariant),
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// A quote in the reading serif with its highlight colour behind the text.
class HighlightQuote extends StatelessWidget {
  const HighlightQuote({required this.text, required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      text: text,
      style: TextStyle(backgroundColor: color, color: context.colors.onSurface),
    ),
    style: TextStyle(fontFamily: kLiterata, fontSize: 15, height: 1.55, color: context.colors.onSurface),
  );
}

// ------------------------------------------------------------ note

/// Write or edit a note on a highlight. Returns the text, '' to remove the
/// note, or null when dismissed.
Future<String?> showNoteSheet(
  BuildContext context, {
  required String quote,
  required Color color,
  String? initial,
  VoidCallback? onDelete,
}) {
  return showReaderSheet<String>(context, (BuildContext ctx) {
    final UnfurlColors c = ctx.colors;
    return TextControllerScope(
      initial: initial,
      builder: (BuildContext ctx, TextEditingController text) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: <Widget>[
          Text(initial == null ? 'Add a note' : 'Note', style: UnfurlType.sheetTitle.copyWith(color: c.onSurface)),
          HighlightQuote(text: quote.length > 240 ? '${quote.substring(0, 240)}…' : quote, color: color),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: Radii.cardR,
              border: Border.all(color: c.outline),
            ),
            child: TextField(
              controller: text,
              autofocus: true,
              minLines: 3,
              maxLines: 8,
              style: UnfurlType.body.copyWith(color: c.onSurface),
              decoration: InputDecoration.collapsed(
                hintText: 'What did this make you think?',
                hintStyle: UnfurlType.body.copyWith(color: c.onSurfaceVariant),
              ),
            ),
          ),
          AppButton(label: 'Save note', onPressed: () => Navigator.of(ctx).pop(text.text.trim())),
          if (onDelete != null)
            AppButton(
              label: 'Remove highlight',
              type: AppButtonType.text,
              onPressed: () {
                Navigator.of(ctx).pop();
                onDelete();
              },
            ),
        ],
      ),
    );
  });
}

// ------------------------------------------------------------ go to

/// "Go to": a page 1 to [pages], or, when the format has none, a percent 0 to
/// 100. Opens on [current], selected so typing replaces it. Returns the
/// number, or null when dismissed. The reader and the PDF Page view share it.
Future<int?> showGoToSheet(BuildContext context, {int? pages, int? current, String noun = 'page'}) {
  final int lo = pages == null ? 0 : 1, hi = pages ?? 100;
  return showAppBottomSheet<int>(
    context: context,
    icon: AppIcons.pinDrop,
    title: pages == null ? 'Go to' : 'Go to $noun',
    builder: (BuildContext ctx) => TextControllerScope(
      initial: current == null ? null : '$current',
      builder: (BuildContext ctx, TextEditingController text) {
        String? error;
        bool selected = false;
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter set) {
            final UnfurlColors c = ctx.colors;
            if (!selected) {
              selected = true;
              text.selection = TextSelection(baseOffset: 0, extentOffset: text.text.length);
            }
            void go() {
              final int? v = int.tryParse(text.text.trim());
              if (v == null || v < lo || v > hi) {
                set(() => error = pages == null ? 'Pick a number from 0 to 100' : 'Pick a $noun from 1 to $hi');
                return;
              }
              Navigator.of(ctx).pop(v);
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Space.lg,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: Radii.cardR,
                    border: Border.all(color: error == null ? c.primary : c.danger),
                  ),
                  child: TextField(
                    controller: text,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.go,
                    inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => error != null ? set(() => error = null) : null,
                    onSubmitted: (_) => go(),
                    style: UnfurlType.body.copyWith(color: c.onSurface),
                    decoration: InputDecoration.collapsed(
                      hintText: pages == null
                          ? 'Percent, 0 to 100'
                          : '${noun[0].toUpperCase()}${noun.substring(1)}, 1 to $hi',
                      hintStyle: UnfurlType.body.copyWith(color: c.onSurfaceVariant),
                    ),
                  ),
                ),
                if (error != null) Text(error!, style: UnfurlType.body.copyWith(color: c.danger)),
                AppButton(label: 'Go', onPressed: go),
              ],
            );
          },
        );
      },
    ),
  );
}

// ------------------------------------------------------------ book info

/// Book info (R10): the cover, the facts, and Export highlights.
Future<void> showBookInfo(
  BuildContext context, {
  required Widget cover,
  required String title,
  required String? author,
  required List<(String, String)> facts,
  required int highlights,
  required VoidCallback? onExport,
  DocRef? ref,
}) async {
  // The Location row says where the file is, not its name (see locationLabel).
  if (ref != null) {
    final Recent? row = await ProviderScope.containerOf(context).read(libraryProvider).recent(ref.uri);
    final String where = locationLabel(
      uri: ref.uri,
      docId: ref.source?.docId ?? row?.docId,
      authority: ref.source?.authority ?? row?.authority,
      sender: ref.source?.sender ?? row?.sender,
    );
    final bool has = facts.any(((String, String) f) => f.$1 == 'Location');
    facts = <(String, String)>[
      for (final (String, String) f in facts) f.$1 == 'Location' ? (f.$1, where) : f,
      if (!has) ('Location', where),
    ];
  }
  if (!context.mounted) return;
  return showReaderSheet<void>(context, (BuildContext ctx) {
    final UnfurlColors c = ctx.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Space.lg,
      children: <Widget>[
        Row(
          spacing: Space.lg,
          children: <Widget>[
            cover,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: <Widget>[
                  Text(title, style: UnfurlType.sheetTitle.copyWith(color: c.onSurface)),
                  if (author != null)
                    Text(author, style: UnfurlType.body.copyWith(fontSize: 14, height: 1.4, color: c.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
        Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: Radii.cardR,
            border: Border.all(color: c.outline),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: <Widget>[
              for (int i = 0; i < facts.length; i++) ...<Widget>[
                if (i > 0) Divider(color: c.divider),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: Space.md,
                    children: <Widget>[
                      SizedBox(
                        width: 96,
                        child: Text(
                          facts[i].$1,
                          style: UnfurlType.note.copyWith(height: 1.4, color: c.onSurfaceVariant),
                        ),
                      ),
                      Expanded(
                        child: SelectableText(
                          facts[i].$2,
                          style: UnfurlType.monoLabel.copyWith(fontSize: 12.5, height: 1.45, color: c.onSurface),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        if (onExport != null) ...<Widget>[
          AppButton(
            label: 'Export highlights',
            icon: AppIcons.share,
            type: AppButtonType.secondary,
            onPressed: highlights == 0 ? null : onExport,
          ),
          Text(
            highlights == 0
                ? 'No highlights to export yet'
                : '$highlights ${highlights == 1 ? 'highlight' : 'highlights'} as Markdown, via the share sheet',
            textAlign: TextAlign.center,
            style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant),
          ),
        ],
      ],
    );
  });
}

// ------------------------------------------------------------ voice

/// Read aloud's voice and speed (R10).
/// Before the book is read out loud: somewhere quiet, or headphones on.
Future<bool> confirmReadAloud(BuildContext context) async {
  void close(bool go) => Navigator.of(context, rootNavigator: true).pop(go);
  return await showAppBottomSheet<bool>(
        context: context,
        icon: AppIcons.headphones,
        title: 'Read this book aloud?',
        description: 'Unfurl will read out loud from where you are. Put your headphones on, or make sure you are somewhere you won’t disturb anyone.',
        actions: <Widget>[
          AppButton(label: 'Start reading', icon: AppIcons.play, onPressed: () => close(true)),
          AppButton(label: 'Not now', type: AppButtonType.text, onPressed: () => close(false)),
        ],
        builder: (BuildContext _) => const SizedBox.shrink(),
      ) ??
      false;
}

Future<void> showVoiceSheet(BuildContext context, {required double rate, required ValueChanged<double> onRate}) =>
    showReaderSheet<void>(context, (BuildContext ctx) => _VoiceSheet(rate: rate, onRate: onRate));

class _VoiceSheet extends ConsumerStatefulWidget {
  const _VoiceSheet({required this.rate, required this.onRate});

  final double rate;
  final ValueChanged<double> onRate;

  @override
  ConsumerState<_VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends ConsumerState<_VoiceSheet> {
  late double _rate = widget.rate;
  List<Map<Object?, Object?>>? _voices;

  @override
  void initState() {
    super.initState();
    unawaited(
      Platform.voices().then((List<Map<Object?, Object?>> v) {
        if (mounted) setState(() => _voices = v);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final String? chosen = ref.watch(readingPrefsProvider.select((ReadingPrefs p) => p.ttsVoice));
    final String lang = Localizations.localeOf(context).languageCode;
    final List<Map<Object?, Object?>> voices = (_voices ?? const <Map<Object?, Object?>>[])
        .where((Map<Object?, Object?> v) => (v['locale'] as String? ?? '').startsWith(lang))
        .take(12)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Space.lg,
      children: <Widget>[
        Text('Read aloud', style: UnfurlType.sheetTitle.copyWith(color: c.onSurface)),
        const SectionHeader(label: 'Speed'),
        SegmentedToggle<double>(
          options: <(double, String, IconData?)>[for (final double r in ReadingPrefs.rates) (r, r.toString(), null)],
          selected: _rate,
          onChanged: (double r) {
            setState(() => _rate = r);
            widget.onRate(r);
            ref.read(readingPrefsProvider.notifier).update((ReadingPrefs p) => p.copyWith(ttsRate: r));
          },
        ),
        const SectionHeader(label: 'Voice'),
        if (_voices == null)
          const SizedBox(height: 56)
        else if (voices.isEmpty)
          Text(
            'No offline voices are installed for this language.',
            style: UnfurlType.note.copyWith(color: c.onSurfaceVariant),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: Radii.cardR,
              border: Border.all(color: c.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: <Widget>[
                for (int i = 0; i < voices.length; i++) ...<Widget>[
                  if (i > 0) Divider(color: c.divider),
                  _voiceRow(
                    c,
                    voices[i],
                    i,
                    chosen == null ? voices[i]['selected'] == true : voices[i]['name'] == chosen,
                  ),
                ],
              ],
            ),
          ),
        Pressable(
          kind: PressKind.row,
          child: InkWell(
            onTap: Platform.openTtsSettings,
            child: SizedBox(
              height: IconSpec.tapTarget,
              child: Row(
                spacing: Space.md,
                children: <Widget>[
                  AppIcon(AppIcons.settings, size: 20, color: c.onSurfaceVariant),
                  Expanded(
                    child: Text(
                      'More voices in system text-to-speech settings',
                      style: UnfurlType.note.copyWith(height: 1.5, color: c.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _voiceRow(UnfurlColors c, Map<Object?, Object?> v, int i, bool on) {
    final String name = v['name']! as String;
    return Pressable(
      kind: PressKind.row,
      child: InkWell(
        onTap: () {
          ref.read(readingPrefsProvider.notifier).update((ReadingPrefs p) => p.copyWith(ttsVoice: name));
          unawaited(Platform.setVoice(name));
        },
        child: SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.only(left: Space.lg, right: Space.xs),
            child: Row(
              spacing: Space.md,
              children: <Widget>[
                AppIcon(on ? AppIcons.radioOn : AppIcons.radioOff, color: on ? c.primary : c.iconMuted),
                Expanded(
                  child: Text(
                    '${v['label']} · Voice ${i + 1}',
                    style: UnfurlType.titleMedium.copyWith(color: c.onSurface).weight(on ? 600 : 400),
                  ),
                ),
                AppIconButton(
                  icon: AppIcons.playCircle,
                  filled: false,
                  semanticLabel: 'Hear this voice',
                  onPressed: () => Platform.previewVoice(name, 'It is a truth universally acknowledged.'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ Mull

/// "Define in Mull": Mull shows its own word sheet over the book (it
/// handles PROCESS_TEXT); without Mull, a short pitch with a Play Store link.
Future<void> defineInMull(BuildContext context, String word) async {
  final String w = word.trim();
  if (await Platform.isMullInstalled() && await Platform.defineInMull(w)) return;
  if (!context.mounted) return;
  await showReaderSheet<void>(context, (BuildContext ctx) {
    final UnfurlColors c = ctx.colors;
    final String shown = w.length > 30 ? '${w.substring(0, 30)}…' : w;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.asset('assets/images/mull.png', width: 56, height: 56, cacheWidth: 168),
          ),
        ),
        Text('Define “$shown” in Mull', style: UnfurlType.sheetTitle.copyWith(color: c.onSurface)),
        Text(
          'Mull is a free offline dictionary from the same maker. Look up any word without leaving your book.',
          style: UnfurlType.body.copyWith(color: c.onSurfaceVariant),
        ),
        const SizedBox(height: Space.xs),
        AppButton(
          label: 'Get it on Play Store',
          icon: AppIcons.shop,
          onPressed: () {
            Navigator.of(ctx).pop();
            unawaited(Platform.openStore(Platform.mullPackage));
          },
        ),
        AppButton(label: 'Not now', type: AppButtonType.text, onPressed: () => Navigator.of(ctx).pop()),
      ],
    );
  });
}

/// Copies to the clipboard and says so.
Future<void> copyText(String text) => Clipboard.setData(ClipboardData(text: text));

/// The chrome is light or dark; reading themes follow it unless chosen.
ReadingTheme readingThemeOf(BuildContext context, ReadingPrefs prefs, AppSettings settings) {
  final UnfurlColors c = context.colors;
  return ReadingTheme.of(settings.family, prefs.themeFor(darkChrome: c.isDark, amoledChrome: c.tone == Tone.amoled));
}
