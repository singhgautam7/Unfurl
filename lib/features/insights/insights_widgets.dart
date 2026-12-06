import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;

import '../../core/motion/kit.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/insights_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../design_system/app_icon.dart';

/// Board 6, V1 components: StatTile, BarChart, Heatmap, KeyValueCard,
/// StackedBar and the More tab's InsightsCard. Charts are painters over
/// theme colours, grown in once with the reveal motion.

/// A module's fill: `surfaceContainer`, on `surface` pages, panels and v3
/// sheets alike.
Color insightsFill(BuildContext context) => context.colors.surfaceContainer;

/// The card every module sits in: `surfaceContainer`, radius 20.
class InsightsBox extends StatelessWidget {
  const InsightsBox({required this.child, this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 12), super.key});

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(color: insightsFill(context), borderRadius: Radii.cardR),
    child: child,
  );
}

/// An integer shown through [format] (its text is the tile's value); it
/// rolls when it changes.
class InsightNumber {
  const InsightNumber(this.value, this.format);

  final int value;
  final String Function(int) format;
}

/// A label, a figure and an optional mono line. With [number] the figure
/// rolls (its text is [value]).
class StatTile extends StatelessWidget {
  const StatTile({required this.label, required this.value, this.sub, this.number, super.key});

  final String label;
  final String value;
  final String? sub;
  final InsightNumber? number;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return Semantics(
      container: true,
      label: '$label: $value${sub == null ? '' : ', $sub'}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: Space.md),
        decoration: BoxDecoration(color: insightsFill(context), borderRadius: BorderRadius.circular(18)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Space.xs,
          children: <Widget>[
            Text(label, style: UnfurlType.label.copyWith(color: c.onSurfaceVariant)),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: number == null
                  ? Text(value, maxLines: 1, style: UnfurlType.statValue.copyWith(color: c.onSurface))
                  : RollingNumber(
                      value: number!.value,
                      format: number!.format,
                      style: UnfurlType.statValue.copyWith(color: c.onSurface),
                    ),
            ),
            if (sub != null) Text(sub!, style: UnfurlType.monoSmall.copyWith(color: c.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

/// Stat tiles in [columns] columns, 8dp apart.
class StatGrid extends StatelessWidget {
  const StatGrid({required this.tiles, this.columns = 2, super.key});

  final List<StatTile> tiles;
  final int columns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final double w = (box.maxWidth - Space.sm * (columns - 1)) / columns;
      return Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: <Widget>[for (final StatTile t in tiles) SizedBox(width: w, child: t)],
      );
    },
  );
}

/// The header row inside a chart card: total and range, with optional
/// ‹ › steps around the range.
class ChartHeader extends StatelessWidget {
  const ChartHeader({required this.total, required this.range, this.onBack, this.onForward, super.key});

  final String total;
  final String range;
  final VoidCallback? onBack;
  final VoidCallback? onForward;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final TextStyle mono = UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant);
    Widget step(String glyph, String label, VoidCallback? onTap) => Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        kind: PressKind.iconButton,
        enabled: onTap != null,
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: IconSpec.tapTarget,
          child: Center(
            child: Text(glyph, style: mono.copyWith(color: onTap == null ? c.onSurfaceMuted : c.onSurface)),
          ),
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Text(total, style: UnfurlType.chartTotal.copyWith(color: c.onSurface)),
        ),
        if (onBack != null || onForward != null) step('‹', 'Earlier', onBack),
        Flexible(
          child: Text(range, maxLines: 1, overflow: TextOverflow.ellipsis, style: mono),
        ),
        if (onBack != null || onForward != null) step('›', 'Later', onForward),
      ],
    );
  }
}

/// Bars with labels under them: a zero is a 2dp outline stub so it still
/// reads as a day; the highlighted bar (today) is in accent. [showValues]
/// prints each non-zero value above its bar (finished books).
class BarChart extends StatefulWidget {
  const BarChart({
    required this.values,
    required this.labels,
    this.highlight,
    this.height = 110,
    this.barMaxWidth = 28,
    this.gap = 6,
    this.radius = 5,
    this.showValues = false,
    this.semanticLabel,
    this.tips,
    super.key,
  });

  final List<int> values;
  final List<String> labels;
  final int? highlight;
  final double height;
  final double barMaxWidth;
  final double gap;
  final double radius;
  final bool showValues;
  final String? semanticLabel;

  /// One line per bar ("Tue, 3 Dec · 42 min read"): shown in a popup when the bar is touched, and read
  /// out as the bar's semantics label. Without it the bars are not interactive.
  final List<String>? tips;

  @override
  State<BarChart> createState() => _BarChartState();
}

/// Draws in once (ChartDrawIn); a data change springs the bars from the old
/// heights to the new ones (SpringValue) and never replays the draw-in.
class _BarChartState extends State<BarChart> {
  List<int>? _prev; // null: the last change had a different bar count
  int _version = 0;

  /// The touched bar. Local to the chart: a touch repaints the chart and nothing else.
  int? _sel;

  @override
  void didUpdateWidget(BarChart old) {
    super.didUpdateWidget(old);
    if (listEquals(old.values, widget.values)) return;
    _prev = old.values.length == widget.values.length ? old.values : null;
    _version++;
    _sel = null;
  }

  int _at(double dx, double width) {
    final int n = widget.values.length;
    final double slot = (width - widget.gap * (n - 1)) / n;
    return (dx / (slot + widget.gap)).floor().clamp(0, n - 1);
  }

  void _select(int? i) {
    if (i == _sel) return;
    if (i != null) Haptics.tick();
    setState(() => _sel = i);
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final double valueSpace = widget.showValues ? 16 : 0;
    final List<String>? tips = widget.tips != null && widget.tips!.length == widget.values.length ? widget.tips : null;
    final int? sel = tips == null ? null : _sel;
    Widget chart(ChartProgress p, double v, double width) => SizedBox(
      height: widget.height + valueSpace + 16,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                size: Size.infinite,
                painter: _BarsPainter(
                  values: widget.values,
                  prev: _prev,
                  morph: (1 + v - _version).clamp(0.0, 1.0),
                  labels: widget.labels,
                  highlight: widget.highlight,
                  selected: sel,
                  tips: tips,
                  plot: widget.height,
                  valueSpace: valueSpace,
                  barMaxWidth: widget.barMaxWidth,
                  gap: widget.gap,
                  radius: widget.radius,
                  progress: p,
                  bar: c.primary,
                  hi: c.accent,
                  stub: c.outline,
                  label: UnfurlType.monoSmall.copyWith(height: 1, color: c.onSurfaceVariant),
                  labelHi: UnfurlType.monoSmall.copyWith(height: 1, fontWeight: FontWeight.w600, color: c.onSurface),
                  valueStyle: UnfurlType.monoSmall.copyWith(height: 1, fontWeight: FontWeight.w600, color: c.onSurface),
                  direction: Directionality.of(context),
                ),
              ),
            ),
          ),
          if (tips != null)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedSwitcher(
                  duration: Motion.of(context, Motion.fast),
                  switchInCurve: Motion.curveOf(context, Motion.decelerate),
                  child: sel == null
                      ? const SizedBox.shrink(key: ValueKey<int>(-1))
                      : _BarTip(
                          key: ValueKey<int>(sel),
                          text: tips[sel],
                          width: width,
                          centre: _centre(sel, width),
                          barTop: _barTop(sel, valueSpace),
                        ),
                ),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      container: widget.semanticLabel != null,
      label: widget.semanticLabel,
      excludeSemantics: widget.semanticLabel != null && tips == null,
      child: ChartDrawIn(
        kind: ChartKind.bars,
        count: widget.values.length,
        builder: (BuildContext context, ChartProgress p) => SpringValue(
          target: _version.toDouble(),
          builder: (BuildContext context, double v) => LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final Widget w = chart(p, v, box.maxWidth);
              if (tips == null) return w;
              // A touch or a drag picks the nearest column; a touch outside the chart lets go.
              return TapRegion(
                onTapOutside: (_) => _select(null),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (TapUpDetails d) {
                    final int i = _at(d.localPosition.dx, box.maxWidth);
                    _select(i == _sel ? null : i);
                  },
                  onHorizontalDragStart: (DragStartDetails d) => _select(_at(d.localPosition.dx, box.maxWidth)),
                  onHorizontalDragUpdate: (DragUpdateDetails d) => _select(_at(d.localPosition.dx, box.maxWidth)),
                  child: w,
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  double _centre(int i, double width) {
    final int n = widget.values.length;
    final double slot = (width - widget.gap * (n - 1)) / n;
    return i * (slot + widget.gap) + slot / 2;
  }

  double _barTop(int i, double valueSpace) {
    final int max = widget.values.fold<int>(1, math.max);
    final int v = widget.values[i];
    final double h = v == 0 ? 2 : math.max(3, v / max * widget.height);
    return valueSpace + widget.height - h;
  }
}

/// The popup: above the touched bar, kept inside the chart's width and top edge.
class _BarTip extends StatelessWidget {
  const _BarTip({required this.text, required this.width, required this.centre, required this.barTop, super.key});

  final String text;
  final double width;
  final double centre;
  final double barTop;

  static const double _padX = 10;
  static const double _padY = 6;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final TextStyle style = UnfurlType.label.copyWith(height: 1.2, color: c.onInverseSurface);
    final TextPainter tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final double w = math.min(width, tp.width + 2 * _padX + 1);
    final double h = tp.height + 2 * _padY;
    tp.dispose();
    final double left = (centre - w / 2).clamp(0, math.max(0, width - w));
    final double top = math.max(0, barTop - h - Space.xs);
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          left: left,
          top: top,
          width: w,
          height: h,
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.inverseSurface, borderRadius: BorderRadius.circular(Radii.chip)),
            child: Center(
              child: Text(text, maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: style),
            ),
          ),
        ),
      ],
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.labels,
    required this.highlight,
    required this.selected,
    required this.tips,
    required this.plot,
    required this.valueSpace,
    required this.barMaxWidth,
    required this.gap,
    required this.radius,
    required this.progress,
    required this.prev,
    required this.morph,
    required this.bar,
    required this.hi,
    required this.stub,
    required this.label,
    required this.labelHi,
    required this.valueStyle,
    required this.direction,
  });

  final List<int> values;
  final List<String> labels;
  final int? highlight;
  final int? selected;
  final List<String>? tips;
  final double plot;
  final double valueSpace;
  final double barMaxWidth;
  final double gap;
  final double radius;
  final ChartProgress progress;
  final List<int>? prev;

  /// 0 at the old heights, 1 at the new ones.
  final double morph;
  final Color bar;
  final Color hi;
  final Color stub;
  final TextStyle label;
  final TextStyle labelHi;
  final TextStyle valueStyle;
  final TextDirection direction;

  /// Centred on its bar, kept inside the chart ("5 Sep" under the first bar).
  void _text(Canvas canvas, String s, TextStyle style, Offset centre, double width) {
    if (s.isEmpty) return;
    final TextPainter tp = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: direction,
    )..layout();
    tp.paint(canvas, Offset((centre.dx - tp.width / 2).clamp(0, math.max(0, width - tp.width)), centre.dy));
    tp.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final int n = values.length;
    if (n == 0) return;
    final int max = values.fold<int>(1, math.max);
    final double slot = (size.width - gap * (n - 1)) / n;
    final double w = math.min(slot, barMaxWidth);
    final double base = valueSpace + plot;
    final Paint p = Paint();
    for (int i = 0; i < n; i++) {
      final double cx = i * (slot + gap) + slot / 2;
      final int v = values[i];
      final double now = v == 0 ? 2 : math.max(3, v / max * plot) * progress.item(i);
      final List<int>? before = prev;
      double h = now;
      if (morph < 1) {
        final int pv = before == null ? 0 : before[i];
        final int pmax = before == null ? 1 : before.fold<int>(1, math.max);
        final double was = before == null ? 0 : (pv == 0 ? 2 : math.max(3, pv / pmax * plot));
        h = was + (now - was) * morph;
      }
      final Color fill = v == 0 ? stub : (i == highlight ? hi : bar);
      // One bar picked: the others step back (Kuber's 38%).
      p.color = selected == null || i == selected ? fill : fill.withValues(alpha: fill.a * 0.38);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(cx - w / 2, base - h, w, h),
          topLeft: Radius.circular(math.min(radius, w / 2)),
          topRight: Radius.circular(math.min(radius, w / 2)),
          bottomLeft: Radius.circular(math.min(radius, w / 2)),
          bottomRight: Radius.circular(math.min(radius, w / 2)),
        ),
        p,
      );
      if (valueSpace > 0 && v > 0) _text(canvas, '$v', valueStyle, Offset(cx, base - h - 14), size.width);
      if (i < labels.length) {
        _text(canvas, labels[i], i == highlight ? labelHi : label, Offset(cx, base + 5), size.width);
      }
    }
  }

  /// One node per bar, labelled with the popup's text, when the bars can be touched.
  @override
  SemanticsBuilderCallback? get semanticsBuilder {
    final List<String>? t = tips;
    if (t == null) return null;
    return (Size size) {
      final int n = t.length;
      final double slot = (size.width - gap * (n - 1)) / n;
      return <CustomPainterSemantics>[
        for (int i = 0; i < n; i++)
          CustomPainterSemantics(
            rect: Rect.fromLTWH(i * (slot + gap), 0, slot + (i < n - 1 ? gap : 0), size.height),
            properties: SemanticsProperties(label: t[i], textDirection: direction, selected: i == selected),
          ),
      ];
    };
  }

  @override
  bool shouldRebuildSemantics(_BarsPainter old) => selected != old.selected || !listEquals(tips, old.tips);

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.progress.linear != progress.linear ||
      old.morph != morph ||
      !listEquals(old.values, values) ||
      old.bar != bar ||
      old.hi != hi ||
      old.highlight != highlight ||
      old.selected != selected ||
      !listEquals(old.tips, tips) ||
      old.plot != plot ||
      old.valueSpace != valueSpace ||
      old.barMaxWidth != barMaxWidth ||
      old.gap != gap ||
      old.radius != radius ||
      old.stub != stub ||
      old.label != label ||
      old.direction != direction ||
      !listEquals(old.prev, prev) ||
      !listEquals(old.labels, labels);
}

/// 53 weeks × 7 days, Monday on top; five levels from the seed's primary.
class Heatmap extends StatelessWidget {
  const Heatmap({required this.minutes, required this.months, required this.family, this.gap = 1.5, super.key});

  /// Monday-first, column by column; null is a day still to come.
  final List<int?> minutes;
  final List<String> months;
  final ThemeFamily family;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final List<Color> levels = InsightsColors.heatLevels(family, c.tone);
    final TextStyle mono = UnfurlType.monoSmall.copyWith(fontSize: 10, color: c.onSurfaceVariant);
    final int read = minutes.where((int? m) => m != null && m >= 1).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: <Widget>[
        Semantics(
          container: true,
          label: '$read ${read == 1 ? 'day' : 'days'} with reading in the last 12 months',
          excludeSemantics: true,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final double cell = (box.maxWidth - gap * 52) / 53;
              return ChartDrawIn(
                kind: ChartKind.line,
                builder: (BuildContext context, ChartProgress p) => RepaintBoundary(
                  child: CustomPaint(
                    size: Size(box.maxWidth, cell * 7 + gap * 6),
                    painter: _HeatPainter(minutes: minutes, levels: levels, cell: cell, gap: gap, fade: p.t),
                  ),
                ),
              );
            },
          ),
        ),
        // Equal slots, so twelve names fit any width and font scale.
        ExcludeSemantics(
          child: Row(
            children: <Widget>[
              for (final String m in months)
                Expanded(
                  child: Text(
                    m,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    textAlign: TextAlign.center,
                    style: mono,
                  ),
                ),
            ],
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: 3,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(right: 3),
              child: Text('Less', style: mono),
            ),
            for (final Color l in levels)
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: l, borderRadius: BorderRadius.circular(2)),
              ),
            Padding(
              padding: const EdgeInsets.only(left: 3),
              child: Text('More', style: mono),
            ),
          ],
        ),
      ],
    );
  }
}

class _HeatPainter extends CustomPainter {
  _HeatPainter({
    required this.minutes,
    required this.levels,
    required this.cell,
    required this.gap,
    required this.fade,
  });

  final List<int?> minutes;
  final List<Color> levels;
  final double cell;
  final double gap;
  final double fade;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint();
    for (int i = 0; i < minutes.length; i++) {
      final int? m = minutes[i];
      if (m == null) continue;
      final int col = i ~/ 7, row = i % 7;
      // Columns fill in left to right as it appears.
      final double a = ((fade * 1.4) - col / 53).clamp(0, 1);
      p.color = levels[InsightsSpec.heatLevel(m)].withValues(alpha: a);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(col * (cell + gap), row * (cell + gap), cell, cell),
          const Radius.circular(1.5),
        ),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_HeatPainter old) =>
      old.fade != fade ||
      old.cell != cell ||
      old.gap != gap ||
      !listEquals(old.minutes, minutes) ||
      !listEquals(old.levels, levels);
}

/// Pairs of a label, a figure and an optional mono line, in a grid.
class KeyValueCard extends StatelessWidget {
  const KeyValueCard({required this.items, this.numbers, this.columns = 2, super.key});

  final List<(String, String, String?)> items;

  /// Per item (same index): the figure as a rolling number, or null.
  final List<InsightNumber?>? numbers;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    return InsightsBox(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final double w = (box.maxWidth - 12 * (columns - 1)) / columns;
          return Wrap(
            spacing: 12,
            runSpacing: 14,
            children: <Widget>[
              for (int i = 0; i < items.length; i++)
                SizedBox(
                  width: w,
                  child: Semantics(
                    container: true,
                    label: '${items[i].$1}: ${items[i].$2}${items[i].$3 == null ? '' : ', ${items[i].$3}'}',
                    excludeSemantics: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 3,
                      children: <Widget>[
                        Text(items[i].$1, style: UnfurlType.label.copyWith(color: c.onSurfaceVariant)),
                        if (numbers?[i] case final InsightNumber n)
                          RollingNumber(
                            value: n.value,
                            format: n.format,
                            style: UnfurlType.kvValue.copyWith(color: c.onSurface),
                          )
                        else
                          Text(items[i].$2, style: UnfurlType.kvValue.copyWith(color: c.onSurface)),
                        if (items[i].$3 != null)
                          Text(items[i].$3!, style: UnfurlType.monoSmall.copyWith(color: c.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Shares of a whole, as one rounded bar with a two-column legend.
class StackedBar extends StatelessWidget {
  const StackedBar({required this.parts, required this.family, super.key});

  /// (label, share 0..1).
  final List<(String, double)> parts;
  final ThemeFamily family;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    String pct(double v) => '${(v * 100).round()}%';
    return InsightsBox(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 12,
              child: Row(
                spacing: 2,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < parts.length; i++)
                    Expanded(
                      flex: math.max(1, (parts[i].$2 * 1000).round()),
                      child: ColoredBox(color: InsightsColors.stack(family, i)),
                    ),
                ],
              ),
            ),
          ),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) => Wrap(
              spacing: 14,
              runSpacing: Space.sm,
              children: <Widget>[
                for (int i = 0; i < parts.length; i++)
                  SizedBox(
                    width: (box.maxWidth - 14) / 2,
                    child: Semantics(
                      container: true,
                      label: '${parts[i].$1}: ${pct(parts[i].$2)}',
                      excludeSemantics: true,
                      child: Row(
                        spacing: Space.sm,
                        children: <Widget>[
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: InsightsColors.stack(family, i),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              parts[i].$1,
                              style: UnfurlType.tableCell.copyWith(height: 1.2, color: c.onSurface).weight(500),
                            ),
                          ),
                          Text(pct(parts[i].$2), style: UnfurlType.monoLabel.copyWith(color: c.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The More tab's card (board 6, V1): this week's time and a 7-day mini
/// chart on `primaryContainer`, opening Insights.
class InsightsCard extends StatelessWidget {
  const InsightsCard({
    required this.value,
    required this.sub,
    required this.week,
    required this.onTap,
    this.today,
    super.key,
  });

  final String value;
  final String sub;

  /// Minutes, Monday to Sunday; the last day drawn is today.
  final List<int> week;
  final int? today;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final int max = week.fold<int>(1, math.max);
    return Semantics(
      button: true,
      label: 'Insights. $value. $sub',
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(color: c.primaryContainer, borderRadius: Radii.cardR),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 10, 16),
            child: Row(
              spacing: 14,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 6,
                    children: <Widget>[
                      Row(
                        spacing: 6,
                        children: <Widget>[
                          AppIcon(AppIcons.insights, size: 18, color: c.onPrimaryContainer),
                          Text(
                            'Insights',
                            style: UnfurlType.label.copyWith(fontSize: 13, color: c.onPrimaryContainer).weight(600),
                          ),
                        ],
                      ),
                      Text(value, style: UnfurlType.cardValue.copyWith(color: c.onPrimaryContainer)),
                      Text(sub, style: UnfurlType.tableCell.copyWith(height: 1.35, color: c.onPrimaryContainer)),
                    ],
                  ),
                ),
                // At large text the week gives its room to the words.
                if (MediaQuery.textScalerOf(context).scale(1) < 1.5)
                  SizedBox(
                    height: 52,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      spacing: 4,
                      children: <Widget>[
                        for (int i = 0; i < week.length; i++)
                          Container(
                            width: 8,
                            height: week[i] == 0 ? 3 : math.max(4, week[i] / max * 52),
                            decoration: BoxDecoration(
                              color: week[i] == 0 ? c.outline : (i == today ? c.onPrimaryContainer : c.primary),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                      ],
                    ),
                  ),
                AppIcon(AppIcons.chevronRight, color: c.onPrimaryContainer),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A grey block standing in for a module while it loads.
class SkeletonBlock extends StatelessWidget {
  const SkeletonBlock({required this.height, this.width, this.radius = 8, super.key});

  final double height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(color: context.colors.surfaceContainerHigh, borderRadius: BorderRadius.circular(radius)),
  );
}
