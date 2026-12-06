import 'package:flutter/material.dart';

/// Space, shape, icon and elevation tokens from `specs/design/unfurl-tokens.js`
/// (Mull's values plus Unfurl's `cover` and `page` radii).
///
/// Nothing in a feature names a raw size, radius or duration. It comes from
/// here, from [Motion], or from [UnfurlColors].

/// 4 · 8 · 12 · 16 · 24 · 32, plus the screen-level values.
abstract final class Space {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;

  /// Screen margin.
  static const double screen = 20;

  /// Gap between rows in a list.
  static const double row = 10;

  /// Gap between sections on a screen.
  static const double section = 28;

  /// Bottom padding on every scrollable so content clears the floating nav.
  static const double bottomSafe = 108;
}

/// chip 8 · thumb 14 · card 20 · sheet 28 · cover 6 · page 2 · full.
abstract final class Radii {
  static const double chip = 8;
  static const double thumb = 14;
  static const double card = 20;
  static const double sheet = 28;

  /// The full-height content card; on Unfurl, the Continue reading hero.
  static const double wordCard = 28;

  /// A book cover tile.
  static const double cover = 6;

  /// A rendered PDF page.
  static const double page = 2;
  static const double full = 999;

  /// The mono detail box on an error state, a format badge's 4 (v3).
  static const double box = 12;
  static const double badge = 4;

  static const BorderRadius chipR = BorderRadius.all(Radius.circular(chip));
  static const BorderRadius thumbR = BorderRadius.all(Radius.circular(thumb));
  static const BorderRadius cardR = BorderRadius.all(Radius.circular(card));
  static const BorderRadius wordCardR = BorderRadius.all(Radius.circular(wordCard));
  static const BorderRadius coverR = BorderRadius.all(Radius.circular(cover));
  static const BorderRadius pageR = BorderRadius.all(Radius.circular(page));
  static const BorderRadius sheetR = BorderRadius.vertical(top: Radius.circular(sheet));
  static const BorderRadius fullR = BorderRadius.all(Radius.circular(full));
  static const BorderRadius boxR = BorderRadius.all(Radius.circular(box));
  static const BorderRadius badgeR = BorderRadius.all(Radius.circular(badge));
}

/// Material Symbols Rounded at weight 350, 24dp, 48dp tap target.
abstract final class IconSpec {
  static const double size = 24;

  /// The `wght` axis the boards draw every symbol at, standing in for Mull's
  /// 1.75 stroke.
  static const double weight = 350;
  static const double tapTarget = 48;

  /// The round icon button's visible disc inside its 48dp target.
  static const double button = 44;

  /// A file tile with no preview: the format's glyph, centred, at this
  /// share of the tile's width (as wide as v2's large extension label).
  static const double tileFraction = 0.58;
}

/// A control that can't act right now (Material's disabled opacity).
abstract final class Opacities {
  static const double disabled = 0.38;
}

/// Depth lives in 1px outlines; a shadow exists on exactly one object, the
/// nav pill. Readers add no shadows.
abstract final class Elevations {
  static const double navPill = 6;
  static const double navPillBlur = 18;
}

/// V3-COMFORT (`sleepTimer`, `autoScroll`, `autoPageTurn`, `volumeKeys`).
abstract final class ComfortSpec {
  static const List<int> sleepMinutes = <int>[15, 30, 45, 60];

  /// Nine auto-scroll speeds, dp per second; level 4 (60) by default.
  static const List<double> scrollSpeeds = <double>[20, 30, 45, 60, 80, 105, 135, 170, 210];
  static const int defaultLevel = 4;

  /// Auto page turn intervals, seconds; 30 by default.
  static const List<int> turnSeconds = <int>[10, 15, 20, 30, 45, 60, 90, 120];
  static const int defaultTurn = 30;

  /// A volume key scrolls this much of the viewport in continuous modes.
  static const double volumeScrollFraction = 0.9;
}

/// The shared slider (`AppSlider`, the page scrubber): Material 3's thick rounded track with a vertical bar
/// thumb and a gap either side. Slim at rest; while pressed the track thickens and the thumb grows taller.
abstract final class SliderSpec {
  static const double trackRest = 6;
  static const double trackActive = 14;
  static const double thumbWidth = 4;
  static const double thumbRest = 28;
  static const double thumbActive = 44;

  /// Between the thumb and each part of the track.
  static const double gap = 6;

  /// The track's ends where it meets the gap: a small radius, as Material 3's.
  static const double innerRadius = 2;

  /// The "where you were" mark: width, height, and its distance above the track's centre.
  static const double tickWidth = 2;
  static const double tickHeight = 6;
  static const double tickRise = 14;
}
