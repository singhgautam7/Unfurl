// ignore_for_file: discarded_futures, unawaited_futures (animation futures are fire-and-forget)

import 'package:flutter/material.dart';

import '../core/motion/kit.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/palette.dart';
import '../core/theme/tokens.dart';

/// Unfurl's one slider (Material 3, 2024): a rounded track in `primary` over a `primaryContainer` one, a vertical
/// bar thumb with a gap on each side. Slim at rest; pressed, the track thickens and the thumb grows taller on a
/// spring (no tween under reduced motion), and eases back on release.
///
/// A null [onChanged] disables it. [divisions] snaps the value. [muted] greys the active part (a setting that is
/// following the phone).
class AppSlider extends StatefulWidget {
  const AppSlider({
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.semanticValue,
    this.onChangeStart,
    this.onChangeEnd,
    this.muted = false,
    super.key,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;

  /// What a screen reader calls it ("Brightness").
  final String? label;

  /// What a screen reader reads for a value; the percentage by default.
  final String Function(double value)? semanticValue;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final bool muted;

  @override
  State<AppSlider> createState() => _AppSliderState();
}

class _AppSliderState extends State<AppSlider> {
  bool _pressed = false;

  bool get _enabled => widget.onChanged != null;
  double get _range => widget.max - widget.min;
  double get _fraction => _range <= 0 ? 0 : ((widget.value - widget.min) / _range).clamp(0.0, 1.0);

  double _at(double dx, double width) {
    double f = (dx / width).clamp(0.0, 1.0);
    final int? n = widget.divisions;
    if (n != null && n > 0) f = (f * n).round() / n;
    return widget.min + f * _range;
  }

  void _emit(double v) {
    if (v != widget.value) widget.onChanged?.call(v);
  }

  void _down(Offset local, double width) {
    if (!_enabled) return;
    setState(() => _pressed = true);
    final double v = _at(local.dx, width);
    widget.onChangeStart?.call(widget.value);
    _emit(v);
  }

  void _finish() {
    if (!_pressed) return;
    setState(() => _pressed = false);
    widget.onChangeEnd?.call(widget.value);
  }

  /// A screen reader's step: one division, else a tenth of the range.
  double get _stepSize => widget.divisions != null && widget.divisions! > 0 ? _range / widget.divisions! : _range / 10;

  void _step(int dir) {
    final double v = (widget.value + dir * _stepSize).clamp(widget.min, widget.max);
    widget.onChangeStart?.call(widget.value);
    _emit(v);
    widget.onChangeEnd?.call(v);
  }

  String _read(double v) =>
      widget.semanticValue?.call(v) ?? '${(_range <= 0 ? 0 : (v - widget.min) / _range * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final double up = (widget.value + _stepSize).clamp(widget.min, widget.max);
    final double down = (widget.value - _stepSize).clamp(widget.min, widget.max);
    return Semantics(
      slider: true,
      enabled: _enabled,
      label: widget.label,
      value: _read(widget.value),
      increasedValue: _read(up),
      decreasedValue: _read(down),
      onIncrease: _enabled ? () => _step(1) : null,
      onDecrease: _enabled ? () => _step(-1) : null,
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final double w = box.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragDown: (DragDownDetails e) => _down(e.localPosition, w),
              onHorizontalDragUpdate: (DragUpdateDetails e) {
                if (_enabled) _emit(_at(e.localPosition.dx, w));
              },
              onHorizontalDragEnd: (_) => _finish(),
              onHorizontalDragCancel: _finish,
              child: AppSliderTrack(fraction: _fraction, active: _pressed, enabled: _enabled, muted: widget.muted),
            );
          },
        ),
      ),
    );
  }
}

/// The slider's drawing and its girth spring, without gestures: [AppSlider] and the page scrubber both draw with
/// it. [fraction] is 0..1; [active] is "a finger is on it". [tick] marks a place (where you were).
class AppSliderTrack extends StatefulWidget {
  const AppSliderTrack({
    required this.fraction,
    required this.active,
    this.enabled = true,
    this.muted = false,
    this.tick,
    super.key,
  });

  final double fraction;
  final bool active;
  final bool enabled;
  final bool muted;
  final double? tick;

  @override
  State<AppSliderTrack> createState() => _AppSliderTrackState();
}

class _AppSliderTrackState extends State<AppSliderTrack> with SingleTickerProviderStateMixin {
  late final AnimationController _grow = AnimationController.unbounded(vsync: this, value: widget.active ? 1 : 0);

  @override
  void didUpdateWidget(AppSliderTrack old) {
    super.didUpdateWidget(old);
    if (old.active == widget.active) return;
    final double to = widget.active ? 1 : 0;
    final MotionLevel level = Motion.levelOf(context);
    if (level == MotionLevel.off) {
      _grow.stop();
      _grow.value = to;
    } else {
      _grow.springTo(to, Motion.spatial(level, widget.active ? Motion.springFast : Motion.springDefault));
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final Color active = !widget.enabled
        ? c.onSurface.withValues(alpha: Opacities.disabled)
        : widget.muted
        ? c.onSurfaceMuted
        : c.primary;
    final Color inactive = widget.enabled ? c.primaryContainer : c.onSurface.withValues(alpha: Opacities.disabled / 3);
    return SizedBox(
      height: IconSpec.tapTarget,
      width: double.infinity,
      child: AnimatedBuilder(
        animation: _grow,
        builder: (BuildContext context, Widget? _) => CustomPaint(
          key: const ValueKey<String>('slider-paint'),
          painter: AppSliderPainter(
            fraction: widget.fraction,
            grow: _grow.value,
            active: active,
            inactive: inactive,
            tick: widget.tick,
            tickColor: c.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Draws the slider: active track, gap, bar thumb, gap, inactive track. [grow] is 0 at rest and 1 pressed (a spring
/// may overshoot it a little).
class AppSliderPainter extends CustomPainter {
  const AppSliderPainter({
    required this.fraction,
    required this.grow,
    required this.active,
    required this.inactive,
    required this.tickColor,
    this.tick,
  });

  final double fraction;
  final double grow;
  final Color active;
  final Color inactive;
  final Color tickColor;
  final double? tick;

  double _lerp(double a, double b) => (a + (b - a) * grow).clamp(0.0, double.infinity);
  double get trackHeight => _lerp(SliderSpec.trackRest, SliderSpec.trackActive);
  double get thumbHeight => _lerp(SliderSpec.thumbRest, SliderSpec.thumbActive);

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2;
    final double x = size.width * fraction.clamp(0.0, 1.0);
    final double half = trackHeight / 2;
    const double edge = SliderSpec.thumbWidth / 2 + SliderSpec.gap;
    final Radius outer = Radius.circular(half);
    const Radius inner = Radius.circular(SliderSpec.innerRadius);
    if (x - edge > 0) {
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          0,
          cy - half,
          x - edge,
          cy + half,
          topLeft: outer,
          bottomLeft: outer,
          topRight: inner,
          bottomRight: inner,
        ),
        Paint()..color = active,
      );
    }
    if (x + edge < size.width) {
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          x + edge,
          cy - half,
          size.width,
          cy + half,
          topLeft: inner,
          bottomLeft: inner,
          topRight: outer,
          bottomRight: outer,
        ),
        Paint()..color = inactive,
      );
    }
    final double tickX = tick == null ? 0 : size.width * tick!.clamp(0.0, 1.0);
    if (tick != null && grow > 0.5) {
      canvas.drawRect(
        Rect.fromLTWH(
          tickX - SliderSpec.tickWidth / 2,
          cy - SliderSpec.tickRise,
          SliderSpec.tickWidth,
          SliderSpec.tickHeight,
        ),
        Paint()..color = tickColor,
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(x, cy), width: SliderSpec.thumbWidth, height: thumbHeight),
        const Radius.circular(SliderSpec.thumbWidth / 2),
      ),
      Paint()..color = active,
    );
  }

  @override
  bool shouldRepaint(AppSliderPainter old) =>
      old.fraction != fraction ||
      old.grow != grow ||
      old.active != active ||
      old.inactive != inactive ||
      old.tick != tick ||
      old.tickColor != tickColor;
}
