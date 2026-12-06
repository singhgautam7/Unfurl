import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/motion/kit.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/reading_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../design_system/app_icon.dart';
import '../../design_system/app_menu.dart';
import '../../design_system/app_slider.dart';
import '../../design_system/buttons.dart';
import '../../design_system/containers.dart';
import '../../design_system/search_field.dart';

/// Reader bars appear and leave together: slide 12dp and fade on
/// `chromeToggle`, decelerating (R12).
class ChromeSlide extends StatelessWidget {
  const ChromeSlide({required this.visible, required this.child, this.fromTop = true, super.key});

  final bool visible;
  final bool fromTop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Duration d = Motion.of(context, Motion.chromeToggle);
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: d,
        curve: Motion.decelerate,
        child: AnimatedSlide(
          offset: visible || Motion.reduced(context) ? Offset.zero : Offset(0, fromTop ? -0.12 : 0.12),
          duration: d,
          curve: Motion.decelerate,
          child: child,
        ),
      ),
    );
  }
}

/// Swaps a bar for its alternate (the search bar and its results): the new one fades and slides in 12dp on
/// `chromeToggle`, the old one the same way out. Reduced motion: a quick fade.
class ChromeSwitch extends StatelessWidget {
  const ChromeSwitch({
    required this.alternate,
    required this.primary,
    required this.showAlternate,
    this.fromTop = true,
    super.key,
  });

  final bool showAlternate;
  final bool fromTop;
  final Widget primary;
  final Widget alternate;

  @override
  Widget build(BuildContext context) {
    final bool reduced = Motion.reduced(context);
    final Curve curve = Motion.curveOf(context, Motion.decelerate);
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.chromeToggle),
      switchInCurve: curve,
      switchOutCurve: curve,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: fromTop ? Alignment.topCenter : Alignment.bottomCenter,
        children: <Widget>[...previous, ?current],
      ),
      // The same wrappers at every motion level, only the slide's distance changes. The level can change while a
      // bar is up (an accessibility service connecting turns motion Off), and a different wrapper would rebuild the
      // bar from scratch: a search field in it would lose its input connection and so its keyboard.
      transitionBuilder: (Widget child, Animation<double> a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: reduced ? Offset.zero : Offset(0, fromTop ? -0.12 : 0.12),
            end: Offset.zero,
          ).animate(a),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey<bool>(showAlternate), child: showAlternate ? alternate : primary),
    );
  }
}

/// The reader's top bar: back, title and where you are, the optional mode
/// toggle, then actions. `surface` with a 1px outline under it.
class ReaderTopBar extends StatelessWidget {
  const ReaderTopBar({
    required this.title,
    required this.onBack,
    this.subtitle,
    this.toggle,
    this.actions = const <Widget>[],
    super.key,
  });

  final String title;
  final String? subtitle;
  final VoidCallback onBack;
  final Widget? toggle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.outline)),
      ),
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: SizedBox(
        height: 64,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.xs, 6, Space.xs, Space.sm),
          child: Row(
            spacing: 2,
            children: <Widget>[
              AppIconButton(icon: AppIcons.back, semanticLabel: 'Back', onPressed: onBack),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UnfurlType.titleMedium.copyWith(color: c.onSurface),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: UnfurlType.monoLabel.copyWith(height: 1.4, color: c.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
              ?toggle,
              ...actions,
            ],
          ),
        ),
      ),
    );
  }
}

/// The bottom bar's frame: `surface`, a 1px outline above, the gesture
/// inset below.
class ReaderBottomBar extends StatelessWidget {
  const ReaderBottomBar({
    required this.children,
    this.padding = const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 0),
    super.key,
  });

  final List<Widget> children;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.outline)),
      ),
      padding: padding + EdgeInsets.only(bottom: math.max(16, MediaQuery.paddingOf(context).bottom)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Space.sm,
        children: children,
      ),
    );
  }
}

/// The bottom bar's line over the scrubber, one widget for every viewer that has a position. With pages:
/// "Page 201 of 276 · 72%" (tap for Go to) and "Chapter 55" or a [chapterTitle]; "P." and "Ch." when the line is
/// narrow. Without pages: "Chapter 55 of 74" and the percent (tap for Go to). A [chapter] of null with no title
/// leaves the right side empty (a deck has no chapters). [more] marks a page count still growing ("12+").
class BarLabels extends StatelessWidget {
  const BarLabels({
    required this.onTap,
    required this.page,
    required this.pages,
    required this.noun,
    required this.percent,
    this.unit = 'Chapter',
    this.chapter,
    this.chapters = 0,
    this.chapterTitle,
    this.more = false,
    super.key,
  });

  final VoidCallback onTap;
  final int? page;
  final int? pages;
  final String noun;
  final int percent;
  final String unit;
  final int? chapter;
  final int chapters;
  final String? chapterTitle;
  final bool more;

  /// Air under the line. The scrubber's 48 dp target puts 22 dp between the line and the track, and the icon row's
  /// discs sit 4 dp inside their targets under the next gap of [Space.sm]: 12 + 22 = 8 + 22 + 4.
  static const double gapBelow = 4;

  /// The tap target's height over the line (owner, 6 Dec 2026: 48 left a blank band above the text).
  static const double labelHeight = 32;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final TextStyle strong = UnfurlType.monoLabel.copyWith(color: c.onSurface);
    final TextStyle quiet = UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final int? p = page, n = pages;
        final String total = '$n${more ? '+' : ''}';
        // The short forms only when the long ones don't fit side by side (narrow screens, large text).
        double width(String t) {
          final TextPainter tp = TextPainter(
            text: TextSpan(text: t, style: strong),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final double w = tp.width;
          tp.dispose();
          return w;
        }

        final String? side = chapterTitle ?? (chapter == null ? null : '$unit $chapter');
        final bool compact =
            p != null &&
            n != null &&
            side != null &&
            width('$noun $p of $total · $percent%') + (chapterTitle == null ? width(side) : 48) + Space.xl >
                box.maxWidth;
        final Widget left = p == null || n == null
            ? Text('$unit ${chapter ?? 1} of $chapters', style: quiet)
            : Text.rich(
                TextSpan(
                  children: <TextSpan>[
                    TextSpan(text: '${compact ? '${noun[0]}.' : noun} $p of $total', style: strong),
                    TextSpan(text: ' · $percent%', style: quiet),
                  ],
                ),
              );
        final Widget right = p == null || n == null
            ? Text('$percent%', style: quiet)
            : side == null
            ? const SizedBox.shrink()
            : Text(
                chapterTitle != null
                    ? chapterTitle!
                    : compact
                    ? '${unit.substring(0, math.min(2, unit.length))}. $chapter'
                    : side,
                style: quiet,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
              );
        Widget tappable(Widget child, Alignment align) => GestureDetector(
          key: const ValueKey<String>('goto'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            // ponytail: 32 dp tall (not 48) so the bar has no blank band over the line; the label is wide and Go to
            // is also in the overflow. The text sits at the foot of its target: the gap to the track is then set by
            // the bar's spacing and [gapBelow] alone, and equals the gap from the track to the icon row.
            constraints: const BoxConstraints(minHeight: labelHeight, minWidth: 48),
            child: Align(alignment: align, widthFactor: 1, child: child),
          ),
        );
        return Padding(
          padding: const EdgeInsets.only(bottom: gapBelow),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: Space.md,
            children: <Widget>[
              if (p == null || n == null) ...<Widget>[left, tappable(right, Alignment.bottomRight)] else ...<Widget>[
                tappable(left, Alignment.bottomLeft),
                Flexible(child: right),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Page ⇄ Reader (or Slides ⇄ Reader). Page selected: `surface` thumb with
/// an outline; Reader selected: `primaryContainer`. Omitted, never
/// disabled, when a format has no Reader mode.
class ModeToggle extends StatelessWidget {
  const ModeToggle({required this.reader, required this.onChanged, this.pageIcon = AppIcons.article, super.key});

  final bool reader;
  final ValueChanged<bool> onChanged;
  final IconData pageIcon;

  static const double _w = 40, _h = 38, _gap = 2;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    // In the accent, so it is seen once: a `primary` thumb that slides
    // between Page and Reader on a `primaryContainer` track.
    Widget item({required bool isReader}) {
      final bool on = reader == isReader;
      // Markdown's two views are the rendered page and its source.
      final bool source = pageIcon == AppIcons.code;
      final String label = isReader ? (source ? 'Rendered' : 'Reader mode') : (source ? 'Source' : 'Page view');
      return AppTooltip(
        message: label,
        child: Semantics(
          button: true,
          selected: on,
          label: label,
          onTap: () => onChanged(isReader),
          excludeSemantics: true,
          child: Pressable(
            kind: PressKind.chip,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(isReader),
              child: SizedBox(
                width: _w,
                height: _h,
                child: Center(
                  child: TweenAnimationBuilder<Color?>(
                    tween: ColorTween(end: on ? c.onPrimary : c.onPrimaryContainer),
                    duration: Motion.of(context, Motion.navIndicator),
                    builder: (BuildContext context, Color? color, Widget? _) =>
                        AppIcon(isReader ? AppIcons.wrapText : pageIcon, size: 20, color: color),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(color: c.primaryContainer, borderRadius: Radii.fullR),
      child: SizedBox(
        width: _w * 2 + _gap,
        height: _h,
        child: Stack(
          children: <Widget>[
            AnimatedAlign(
              duration: Motion.of(context, Motion.navIndicator),
              curve: Motion.curveOf(context, Motion.spring),
              alignment: reader ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: _w,
                height: _h,
                decoration: BoxDecoration(color: c.primary, borderRadius: Radii.fullR),
              ),
            ),
            Row(spacing: _gap, children: <Widget>[item(isReader: false), item(isReader: true)]),
          ],
        ),
      ),
    );
  }
}

/// "Open in Reader mode", first in a viewer's overflow while it shows pages
/// and the format has a Reader mode.
const AppMenuEntry<String> kReaderModeEntry = AppMenuEntry<String>(
  value: 'reader',
  label: 'Open in Reader mode',
  icon: AppIcons.wrapText,
);

/// The page or chapter scrubber (board 1, PageScrubber): the shared [AppSliderTrack]
/// (it thickens while dragging) and a floating bubble with a live label and preview. A tick marks where you were.
class PageScrubber extends StatefulWidget {
  const PageScrubber({
    required this.value,
    required this.onChanged,
    required this.label,
    this.tick,
    this.preview,
    this.onDragging,
    super.key,
  });

  /// 0..1.
  final double value;
  final ValueChanged<double> onChanged;

  /// The bubble's text for a value ("p. 298 · Ch. IX").
  final String Function(double v) label;

  /// The last position, 0..1, marked while dragging.
  final double? tick;
  final Widget Function(double v)? preview;
  final ValueChanged<bool>? onDragging;

  @override
  State<PageScrubber> createState() => _PageScrubberState();
}

/// Centres the scrubber bubble over the thumb, clamped inside the screen.
class _BubbleLayout extends SingleChildLayoutDelegate {
  const _BubbleLayout({required this.centerX, required this.top, required this.maxWidth, required this.gutter});

  final double centerX;
  final double top;
  final double maxWidth;
  final double gutter;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints(maxWidth: maxWidth);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double hi = math.max(gutter, size.width - gutter - childSize.width);
    return Offset((centerX - childSize.width / 2).clamp(gutter, hi), top);
  }

  @override
  bool shouldRelayout(_BubbleLayout old) =>
      old.centerX != centerX || old.top != top || old.maxWidth != maxWidth || old.gutter != gutter;
}

class _PageScrubberState extends State<PageScrubber> {
  double? _drag;
  final GlobalKey _trackKey = GlobalKey();
  OverlayEntry? _bubble;

  double get _v => _drag ?? widget.value;

  @override
  void dispose() {
    _bubble?.remove();
    super.dispose();
  }

  void _update(Offset local, double width) {
    setState(() => _drag = (local.dx / width).clamp(0, 1));
    _bubble?.markNeedsBuild();
  }

  void _start(Offset local, double width) {
    widget.onDragging?.call(true);
    _update(local, width);
    _bubble = OverlayEntry(builder: (BuildContext context) => _buildBubble(width));
    Overlay.of(context).insert(_bubble!);
  }

  void _end() {
    final double v = _v;
    _bubble?.remove();
    _bubble = null;
    setState(() => _drag = null);
    widget.onDragging?.call(false);
    widget.onChanged(v);
  }

  Widget _buildBubble(double width) {
    final UnfurlColors c = context.colors;
    final RenderBox? track = _trackKey.currentContext?.findRenderObject() as RenderBox?;
    if (track == null || !track.attached) return const SizedBox.shrink();
    final Offset origin = track.localToGlobal(Offset.zero);
    final double screen = MediaQuery.sizeOf(context).width;
    final String text = widget.label(_v);
    final int cut = text.indexOf(' · ');
    final TextStyle style = UnfurlType.monoLabel.copyWith(fontSize: 12, color: c.onInverseSurface);
    return CustomSingleChildLayout(
      delegate: _BubbleLayout(
        centerX: origin.dx + width * _v,
        top: origin.dy + (widget.preview == null ? -52 : -196),
        maxWidth: screen * 0.7,
        gutter: Space.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: Space.sm,
        children: <Widget>[
          if (widget.preview != null)
            Container(
              width: 96,
              height: 136,
              decoration: BoxDecoration(
                border: Border.all(color: c.surface, width: 4),
                boxShadow: <BoxShadow>[BoxShadow(color: c.outline, spreadRadius: 1)],
              ),
              child: widget.preview!(_v),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 7),
            decoration: BoxDecoration(color: c.inverseSurface, borderRadius: BorderRadius.circular(10)),
            // The part before " · " (the page) stays whole; the rest gives way.
            child: cut < 0
                ? Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(text.substring(0, cut), maxLines: 1, style: style),
                      Flexible(
                        child: Text(text.substring(cut), maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool dragging = _drag != null;
    final Widget track = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final double w = box.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (DragStartDetails e) => _start(e.localPosition, w),
          onHorizontalDragUpdate: (DragUpdateDetails e) => _update(e.localPosition, w),
          onHorizontalDragEnd: (_) => _end(),
          onTapUp: (TapUpDetails e) => widget.onChanged((e.localPosition.dx / w).clamp(0, 1)),
          child: SizedBox(
            key: _trackKey,
            height: IconSpec.tapTarget,
            child: AppSliderTrack(fraction: _v, active: dragging, tick: widget.tick),
          ),
        );
      },
    );
    return Semantics(
      slider: true,
      value: widget.label(_v),
      child: track,
    );
  }
}

/// The small inverse chip: page numbers in immersive PDF, "Back to p. 62",
/// the font size while pinching.
class FloatingChip extends StatelessWidget {
  const FloatingChip({required this.text, this.onTap, this.icon, super.key});

  final String text;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Semantics(
      button: onTap != null,
      label: text,
      child: Material(
        color: c.inverseSurface,
        shape: const StadiumBorder(),
        child: Pressable(
          kind: PressKind.button,
          child: InkWell(
            onTap: onTap,
            customBorder: const StadiumBorder(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: onTap == null ? 0 : 40),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: Space.sm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: <Widget>[
                    if (icon != null) AppIcon(icon!, size: 16, color: c.onInverseSurface),
                    Text(text, style: UnfurlType.monoLabel.copyWith(fontSize: 12, color: c.onInverseSurface)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A tappable chip ("Go back to page 12"): the shared filled accent [AppButton].
class _ActionChip extends StatelessWidget {
  const _ActionChip({required this.text, required this.onTap, this.icon, this.iconAfter = false});

  final String text;
  final IconData? icon;
  final bool iconAfter;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => AppButton(
    label: text,
    icon: icon,
    iconAfterLabel: iconAfter,
    type: AppButtonType.primary,
    height: 40,
    onPressed: onTap,
  );
}

/// A chip that shows for a while, then fades (the page chip, "Back to").
class TimedChip extends StatefulWidget {
  const TimedChip({
    required this.text,
    required this.duration,
    this.onTap,
    this.onDone,
    this.icon,
    this.iconAfter = false,
    super.key,
  });

  final String text;
  final Duration duration;
  final VoidCallback? onTap;

  /// Called once the chip has faded out, so its owner can forget it.
  final VoidCallback? onDone;
  final IconData? icon;

  /// The icon follows the label (a "go back" chip whose place is ahead).
  final bool iconAfter;

  @override
  State<TimedChip> createState() => _TimedChipState();
}

class _TimedChipState extends State<TimedChip> {
  bool _shown = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, () {
      if (mounted) setState(() => _shown = false);
    });
  }

  @override
  void didUpdateWidget(TimedChip old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) {
      _timer?.cancel();
      _shown = true;
      _timer = Timer(widget.duration, () {
        if (mounted) setState(() => _shown = false);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !_shown,
    child: AnimatedOpacity(
      opacity: _shown ? 1 : 0,
      duration: Motion.of(context, Motion.fast),
      onEnd: () {
        if (!_shown) widget.onDone?.call();
      },
      child: widget.onTap == null
          ? FloatingChip(text: widget.text, icon: widget.icon)
          : _ActionChip(text: widget.text, icon: widget.icon, iconAfter: widget.iconAfter, onTap: widget.onTap!),
    ),
  );
}

/// Read aloud's docked player (board 1 MiniPlayer, R10): speed, previous
/// sentence, play or pause, next, close. 16dp above the gesture bar.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({
    required this.playing,
    required this.rate,
    required this.onToggle,
    required this.onPrevious,
    required this.onNext,
    required this.onClose,
    required this.onSpeed,
    this.sleep,
    super.key,
  });

  /// The sleep timer's chip (v3 · V3-COMFORT), before close.
  final Widget? sleep;

  final bool playing;
  final double rate;
  final VoidCallback onToggle;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onClose;
  final VoidCallback onSpeed;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(Space.sm, 6, 6, 6),
      decoration: BoxDecoration(
        color: c.surfaceContainerHigh,
        borderRadius: Radii.fullR,
        border: Border.all(color: c.outline),
        boxShadow: <BoxShadow>[
          BoxShadow(color: c.shadow, blurRadius: Elevations.navPillBlur, offset: const Offset(0, Elevations.navPill)),
        ],
      ),
      child: Row(
        spacing: 2,
        children: <Widget>[
          Semantics(
            button: true,
            label: 'Voice and speed, ${_rate(rate)}',
            onTap: onSpeed,
            excludeSemantics: true,
            child: Pressable(
              kind: PressKind.chip,
              child: InkWell(
                onTap: onSpeed,
                customBorder: const StadiumBorder(),
                child: Container(
                  constraints: const BoxConstraints(minHeight: IconSpec.tapTarget, minWidth: IconSpec.tapTarget),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  child: Text(
                    _rate(rate),
                    style: UnfurlType.monoLabel.copyWith(fontSize: 12, color: c.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          ),
          const Spacer(),
          AppIconButton(
            icon: AppIcons.skipPrevious,
            filled: false,
            semanticLabel: 'Previous sentence',
            onPressed: onPrevious,
          ),
          Semantics(
            button: true,
            label: playing ? 'Pause' : 'Play',
            onTap: onToggle,
            excludeSemantics: true,
            // A circle that squares to 12 dp while held (Expressive).
            child: Pressable(
              kind: PressKind.fab,
              restRadius: 26,
              builder: (BuildContext context, double radius, double pressed) => Material(
                color: playing ? c.primary : c.primaryContainer,
                animationDuration: Duration.zero,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onToggle,
                  overlayColor: pressedLayer(c),
                  splashFactory: NoSplash.splashFactory,
                  child: SizedBox.square(
                    dimension: 52,
                    child: AnimatedSwitcher(
                      duration: Motion.of(context, Motion.fast),
                      child: AppIcon(
                        playing ? AppIcons.pause : AppIcons.play,
                        key: ValueKey<bool>(playing),
                        fill: true,
                        color: playing ? c.onPrimary : c.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          AppIconButton(icon: AppIcons.skipNext, filled: false, semanticLabel: 'Next sentence', onPressed: onNext),
          const Spacer(),
          ?sleep,
          AppIconButton(icon: AppIcons.close, filled: false, semanticLabel: 'Stop reading aloud', onPressed: onClose),
        ],
      ),
    );
  }

  static String _rate(double r) => '${r == r.roundToDouble() ? r.toStringAsFixed(1) : r.toString()}x';
}

/// The selection toolbar (board 1, R9), laid out as Kindle's: the four
/// highlight colours on top, then each action as its icon over its name
/// (Copy, Note, Listen, Define), so nothing is an unlabelled icon. Floats
/// above the selection, or below it when there is no room.
class SelectionToolbar extends StatelessWidget {
  const SelectionToolbar({
    required this.theme,
    required this.selectedColor,
    required this.onCopy,
    required this.onHighlight,
    required this.onNote,
    required this.onReadAloud,
    this.onMore,
    required this.onDefine,
    this.centre,
    super.key,
  });

  /// Where the selection's middle is across the toolbar's slot. On wide
  /// windows the toolbar keeps its phone width and sits over the selection.
  final double? centre;

  /// Room the toolbar needs above a selection to sit there.
  static const double clearance = 200;

  final ReadingTheme theme;

  /// The colour of the highlight under the selection, if any.
  final int? selectedColor;
  final VoidCallback onCopy;
  final ValueChanged<int> onHighlight;
  final VoidCallback onNote;
  final VoidCallback? onReadAloud;
  final VoidCallback onDefine;

  /// v3 (board 6, V5): More opens Share as card, Read aloud from here and
  /// Search in book, anchored to the button.
  final void Function(BuildContext anchor)? onMore;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final double w = math.min(box.maxWidth, AdaptiveSpec.selectionToolbar);
      final double left = ((centre ?? box.maxWidth / 2) - w / 2).clamp(0, box.maxWidth - w);
      return Padding(
        padding: EdgeInsets.only(left: left),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: SizedBox(width: w, child: _bar(context)),
        ),
      );
    },
  );

  Widget _bar(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Material(
      color: c.surfaceContainerHigh.withValues(alpha: 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.xs),
        decoration: BoxDecoration(
          color: c.surfaceContainerHigh,
          borderRadius: Radii.cardR,
          border: Border.all(color: c.outline),
          boxShadow: <BoxShadow>[
            BoxShadow(color: c.shadow, blurRadius: Elevations.navPillBlur, offset: const Offset(0, Elevations.navPill)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: <Widget>[
                for (final HighlightColor h in HighlightColor.values)
                  Semantics(
                    button: true,
                    selected: selectedColor == h.index,
                    label: '${h.label} highlight',
                    onTap: () => onHighlight(h.index),
                    excludeSemantics: true,
                    child: Pressable(
                      kind: PressKind.chip,
                      child: InkWell(
                        onTap: () => onHighlight(h.index),
                        customBorder: const CircleBorder(),
                        child: SizedBox.square(
                          dimension: IconSpec.tapTarget,
                          child: Center(
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: theme.highlights[h.index],
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: selectedColor == h.index ? c.primary : c.outline,
                                  width: selectedColor == h.index ? 2 : 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            Divider(height: 1, color: c.divider),
            Row(
              children: <Widget>[
                Expanded(
                  child: _Tool(
                    label: 'Copy',
                    onTap: onCopy,
                    glyph: AppIcon(AppIcons.copy, size: 22, color: c.icon),
                  ),
                ),
                Expanded(
                  child: _Tool(
                    label: 'Note',
                    onTap: onNote,
                    glyph: AppIcon(AppIcons.editNote, size: 22, color: c.icon),
                  ),
                ),
                if (onReadAloud != null && onMore == null)
                  Expanded(
                    child: _Tool(
                      label: 'Listen',
                      semantic: 'Read aloud from here',
                      onTap: onReadAloud!,
                      glyph: AppIcon(AppIcons.readAloud, size: 22, color: c.icon),
                    ),
                  ),
                Expanded(
                  child: _Tool(
                    label: 'Define',
                    semantic: 'Define in Mull',
                    onTap: onDefine,
                    glyph: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset('assets/images/mull.png', width: 22, height: 22, cacheWidth: 66),
                    ),
                  ),
                ),
                if (onMore != null)
                  Expanded(
                    child: Builder(
                      builder: (BuildContext anchor) => _Tool(
                        label: 'More',
                        semantic: 'More actions',
                        onTap: () => onMore!(anchor),
                        glyph: AppIcon(AppIcons.moreVert, size: 22, color: c.icon),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One labelled action: the glyph over its name.
class _Tool extends StatelessWidget {
  const _Tool({required this.label, required this.onTap, required this.glyph, this.semantic});

  final String label;
  final VoidCallback onTap;
  final Widget glyph;

  /// The spoken name, when the short label needs more ("Read aloud from here").
  final String? semantic;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: semantic ?? label,
    onTap: onTap,
    excludeSemantics: true,
    child: Pressable(
      kind: PressKind.chip,
      child: InkWell(
        onTap: onTap,
        borderRadius: Radii.thumbR,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: Space.xs,
            children: <Widget>[
              glyph,
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UnfurlType.label.copyWith(fontSize: 12, color: context.colors.onSurface),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The search header, shared by the reader and the PDF page view: only the field, full width, a neutral
/// outline, one x at the far right (clears, then closes). The count lives in [SearchResultsPanel].
class SearchHeader extends StatelessWidget {
  const SearchHeader({
    required this.hint,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClose,
    super.key,
  });

  final String hint;

  /// Held by the page, not the field: the text and the focus outlive any rebuild of the header, and an
  /// element that is rebuilt cannot open the keyboard by itself (no autofocus; the page asks for focus once).
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClose;

  /// Where the header ends: the floating steppers hang under it.
  static double height(BuildContext context) => MediaQuery.paddingOf(context).top + Space.xs + 48 + 10 + 1;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: context.colors.surface,
      border: Border(bottom: BorderSide(color: context.colors.outline)),
    ),
    padding: EdgeInsets.fromLTRB(Space.md, MediaQuery.paddingOf(context).top + Space.xs, Space.md, 10),
    child: SearchField(
      hint: hint,
      controller: controller,
      focusNode: focusNode,
      height: 48,
      focusRing: false,
      onChanged: onChanged,
      onClose: onClose,
    ),
  );
}

/// Previous and next result: two round buttons floating at the right, under the header, while there are hits.
/// A [Positioned]: a direct child of the page's Stack.
class SearchStepper extends StatelessWidget {
  const SearchStepper({required this.visible, required this.onPrevious, required this.onNext, super.key});

  final bool visible;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Positioned(
    top: SearchHeader.height(context) + Space.xs,
    right: Space.sm,
    child: ChromeSwitch(
      showAlternate: visible,
      primary: const SizedBox.shrink(),
      // Stepping never touches the keyboard: a tap here is not "outside" the field, and the field keeps focus.
      alternate: TextFieldTapRegion(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            AppIconButton(
              icon: AppIcons.arrowUp,
              kind: AppIconButtonKind.filled,
              semanticLabel: 'Previous result',
              onPressed: () => keepingFocus(onPrevious),
            ),
            AppIconButton(
              icon: AppIcons.arrowDown,
              kind: AppIconButtonKind.filled,
              semanticLabel: 'Next result',
              onPressed: () => keepingFocus(onNext),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The results sheet at the bottom, shared by the reader and the PDF page view. Its summary line ("91 of 500+
/// results", "No results") rides on top of the keyboard while it is open (tap it to put the keyboard away); with
/// the keyboard closed the list of hits opens under it, already scrolled to the current one. A [Positioned]: a
/// direct child of the page's Stack, which must not resize for the keyboard.
class SearchResultsPanel extends StatelessWidget {
  const SearchResultsPanel({
    required this.visible,
    required this.summary,
    required this.count,
    required this.current,
    required this.session,
    required this.open,
    required this.onToggle,
    required this.itemBuilder,
    super.key,
  });

  final bool visible;
  final String summary;
  final int count;

  /// The hit the page shows; the list opens on it.
  final int current;

  /// A new search starts a new list (and its scroll).
  final int session;
  final bool open;
  final VoidCallback onToggle;
  final Widget Function(BuildContext context, int index, bool current) itemBuilder;

  @override
  Widget build(BuildContext context) {
    final double kb = MediaQuery.viewInsetsOf(context).bottom;
    return Positioned(
      left: 0,
      right: 0,
      bottom: kb,
      child: ChromeSwitch(
        showAlternate: visible,
        fromTop: false,
        primary: const SizedBox.shrink(),
        alternate: _body(context, kb > 0),
      ),
    );
  }

  Widget _body(BuildContext context, bool keyboard) {
    final UnfurlColors c = context.colors;
    final bool list = open && !keyboard && count > 0;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.outline)),
      ),
      padding: EdgeInsets.only(top: 10, bottom: keyboard ? Space.sm : MediaQuery.paddingOf(context).bottom + Space.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PressableRow(
            onTap: keyboard ? dismissKeyboard : onToggle,
            child: Padding(
              padding: EdgeInsets.fromLTRB(Space.screen, 0, Space.screen, list ? Space.sm : 0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(summary, style: UnfurlType.monoLabel.copyWith(color: c.onSurface)),
                    ),
                    if (count > 0)
                      ChevronTurn(
                        expanded: list,
                        openDegrees: 180,
                        child: Icon(Icons.expand_less_rounded, size: 18, color: c.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
            ),
          ),
          ExpandCollapse(
            expanded: list,
            child: _HitList(key: ValueKey<int>(session), count: count, current: current, itemBuilder: itemBuilder),
          ),
        ],
      ),
    );
  }
}

/// One hit in a [SearchResultsPanel] list for the viewers with text to quote: a mono [label] (a line, a cell, a
/// page) and the match in its context, two lines at most, the match in bold. The current hit is tinted.
class SearchHitRow extends StatelessWidget {
  const SearchHitRow({
    required this.label,
    required this.text,
    required this.at,
    required this.length,
    required this.current,
    required this.onTap,
    super.key,
  });

  final String label;

  /// The text holding the match, [length] characters from [at].
  final String text;
  final int at;
  final int length;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final String t = text.replaceAll(RegExp(r'\s'), ' ');
    final int from = math.min(at, t.length), to = math.min(t.length, at + length);
    final int a = math.max(0, from - 24), b = math.min(t.length, to + 36);
    return ColoredBox(
      color: c.primaryContainer.withValues(alpha: current ? 1 : 0),
      child: PressableRow(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.screen, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Space.md,
            children: <Widget>[
              SizedBox(
                width: 48,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UnfurlType.monoLabel.copyWith(color: current ? c.onPrimaryContainer : c.onSurfaceVariant),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: <TextSpan>[
                      TextSpan(text: '${a > 0 ? '…' : ''}${t.substring(a, from)}'),
                      TextSpan(
                        text: t.substring(from, to),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontVariations: <FontVariation>[FontVariation('wght', 700)],
                        ),
                      ),
                      TextSpan(text: '${t.substring(to, b)}${b < t.length ? '…' : ''}'),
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

/// The hits, one fixed height each so the scroll to the current one is exact: it starts there (no jump to
/// watch) and follows it when a step moves it out of view.
class _HitList extends StatefulWidget {
  const _HitList({required this.count, required this.current, required this.itemBuilder, super.key});

  final int count;
  final int current;
  final Widget Function(BuildContext context, int index, bool current) itemBuilder;

  @override
  State<_HitList> createState() => _HitListState();
}

class _HitListState extends State<_HitList> {
  static const double _maxHeight = 220;
  double _extent = 0;
  // Made at the first build, once the text scale is known.
  late final ScrollController _scroll = ScrollController(initialScrollOffset: _centred(widget.current));

  // Two lines of note text and the row's 10 dp above and below.
  static double _extentOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(UnfurlType.note.fontSize ?? 14) * 1.4 * 2 + 20;

  double _centred(int i) => math.max(0, i * _extent - (_maxHeight - _extent) / 2);

  @override
  void didUpdateWidget(_HitList old) {
    super.didUpdateWidget(old);
    if (old.current == widget.current || !_scroll.hasClients) return;
    final ScrollPosition p = _scroll.position;
    final double top = widget.current * _extent;
    if (top >= p.pixels && top + _extent <= p.pixels + p.viewportDimension) return;
    unawaited(
      _scroll.animateTo(
        _centred(widget.current).clamp(0, p.maxScrollExtent).toDouble(),
        duration: Motion.of(context, Motion.fast),
        curve: Motion.curveOf(context, Motion.decelerate),
      ),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _extent = _extentOf(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: _maxHeight),
      child: ListView.builder(
        controller: _scroll,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemExtent: _extent,
        itemCount: widget.count,
        itemBuilder: (BuildContext context, int i) => widget.itemBuilder(context, i, i == widget.current),
      ),
    );
  }
}
