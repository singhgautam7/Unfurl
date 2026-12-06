import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/motion/motion.dart';
import '../../core/theme/reading_theme.dart';
import '../../core/theme/tokens.dart';
import '../settings/settings_controller.dart';

/// The four reading fonts (board 1, section 5), all bundled.
enum ReaderFont {
  literata('Literata', 'Literata', 'Serif. Default for books.'),
  instrument('Instrument', 'Instrument Sans', 'The house sans.'),
  atkinson('Atkinson', 'Atkinson Hyperlegible Next', 'Distinct letterforms for low vision.'),
  openDyslexic('OpenDyslexic', 'OpenDyslexic', 'Weighted baselines for dyslexic readers.');

  const ReaderFont(this.label, this.family, this.note);
  final String label;
  final String family;
  final String note;
}

/// Page-turn styles (v2 · V2-03), in picker order. Shown only when paged.
enum PageTurn {
  slide('Slide'),
  curl('Curl'),
  cover('Cover'),
  fade('Fade'),
  none('None');

  const PageTurn(this.label);
  final String label;

  /// Under reduced motion Curl and Cover become Fade, Slide becomes None.
  PageTurn effective({required bool reduced}) => !reduced
      ? this
      : switch (this) {
          PageTurn.curl || PageTurn.cover || PageTurn.fade => PageTurn.fade,
          PageTurn.slide || PageTurn.none => PageTurn.none,
        };
}

enum ReaderLayout { paged, scroll }

enum PdfLayout { continuous, paged }

/// Reading defaults: typography, page behaviour and the PDF page options.
/// Every change applies live, without reloading the document.
@immutable
class ReadingPrefs {
  const ReadingPrefs({
    this.theme,
    this.font = ReaderFont.literata,
    this.size = 18,
    this.lineHeight = 1.6,
    this.margin = 24,
    this.justify = true,
    this.hyphenate = true,
    this.layout = ReaderLayout.paged,
    this.pageTurn = PageTurn.slide,
    this.brightness,
    this.keepScreenOn = true,
    this.lockRotation = false,
    this.volumeKeys = false,
    this.volumeInvert = false,
    this.pdfOpensReader = false,
    this.pdfLayout = PdfLayout.continuous,
    this.pdfCrop = false,
    this.pdfRecolour = false,
    this.ttsRate = 1.0,
    this.ttsVoice,
  });

  /// Null follows the chrome: Light in light, Dark or AMOLED in dark.
  final ReadingThemeId? theme;
  final ReaderFont font;

  /// 14 to 28 in steps of 2.
  final double size;

  /// 1.3, 1.6 or 1.8.
  final double lineHeight;

  /// 16, 24 or 36.
  final double margin;
  final bool justify;
  final bool hyphenate;
  final ReaderLayout layout;
  final PageTurn pageTurn;

  /// 0..1, or null for the system's.
  final double? brightness;
  final bool keepScreenOn;
  final bool lockRotation;
  final bool volumeKeys;

  /// "Invert direction": volume up goes forward (v3, Settings › Controls).
  final bool volumeInvert;

  /// "PDFs open in": Page (false) or Reader.
  final bool pdfOpensReader;
  final PdfLayout pdfLayout;
  final bool pdfCrop;

  /// Page view in the reading colours (photos keep theirs). Off unless chosen:
  /// a page shows the file's own colours in every app theme.
  final bool pdfRecolour;
  final double ttsRate;
  final String? ttsVoice;

  static const List<double> sizes = <double>[14, 16, 18, 20, 22, 24, 26, 28];
  static const List<double> lineHeights = <double>[1.3, 1.6, 1.8];
  static const List<double> margins = <double>[16, 24, 36];
  static const List<double> rates = <double>[0.8, 1.0, 1.25, 1.5, 2.0];

  ReadingThemeId themeFor({required bool darkChrome, required bool amoledChrome}) =>
      theme ?? (darkChrome ? (amoledChrome ? ReadingThemeId.amoled : ReadingThemeId.dark) : ReadingThemeId.light);

  ReadingPrefs copyWith({
    ReadingThemeId? theme,
    ReaderFont? font,
    double? size,
    double? lineHeight,
    double? margin,
    bool? justify,
    bool? hyphenate,
    ReaderLayout? layout,
    PageTurn? pageTurn,
    double? brightness,
    bool clearBrightness = false,
    bool? keepScreenOn,
    bool? lockRotation,
    bool? volumeKeys,
    bool? volumeInvert,
    bool? pdfOpensReader,
    PdfLayout? pdfLayout,
    bool? pdfCrop,
    bool? pdfRecolour,
    double? ttsRate,
    String? ttsVoice,
  }) => ReadingPrefs(
    theme: theme ?? this.theme,
    font: font ?? this.font,
    size: size ?? this.size,
    lineHeight: lineHeight ?? this.lineHeight,
    margin: margin ?? this.margin,
    justify: justify ?? this.justify,
    hyphenate: hyphenate ?? this.hyphenate,
    layout: layout ?? this.layout,
    pageTurn: pageTurn ?? this.pageTurn,
    brightness: clearBrightness ? null : (brightness ?? this.brightness),
    keepScreenOn: keepScreenOn ?? this.keepScreenOn,
    lockRotation: lockRotation ?? this.lockRotation,
    volumeKeys: volumeKeys ?? this.volumeKeys,
    volumeInvert: volumeInvert ?? this.volumeInvert,
    pdfOpensReader: pdfOpensReader ?? this.pdfOpensReader,
    pdfLayout: pdfLayout ?? this.pdfLayout,
    pdfCrop: pdfCrop ?? this.pdfCrop,
    pdfRecolour: pdfRecolour ?? this.pdfRecolour,
    ttsRate: ttsRate ?? this.ttsRate,
    ttsVoice: ttsVoice ?? this.ttsVoice,
  );

  static T _enum<T extends Enum>(List<T> values, String? name, T fallback) =>
      values.where((T v) => v.name == name).firstOrNull ?? fallback;

  static ReadingPrefs read(SharedPreferences p) => ReadingPrefs(
    theme: ReadingThemeId.values.where((ReadingThemeId r) => r.name == p.getString('reading.theme')).firstOrNull,
    font: _enum(ReaderFont.values, p.getString('reading.font'), ReaderFont.literata),
    size: p.getDouble('reading.size') ?? 18,
    lineHeight: p.getDouble('reading.lineHeight') ?? 1.6,
    margin: p.getDouble('reading.margin') ?? 24,
    justify: p.getBool('reading.justify') ?? true,
    hyphenate: p.getBool('reading.hyphenate') ?? true,
    layout: _enum(ReaderLayout.values, p.getString('reading.layout'), ReaderLayout.paged),
    pageTurn: _enum(PageTurn.values, p.getString('reading.pageTurn'), PageTurn.slide),
    brightness: p.getDouble('reading.brightness'),
    keepScreenOn: p.getBool('reading.keepScreenOn') ?? true,
    lockRotation: p.getBool('reading.lockRotation') ?? false,
    volumeKeys: p.getBool('reading.volumeKeys') ?? false,
    volumeInvert: p.getBool('reading.volumeInvert') ?? false,
    pdfOpensReader: p.getBool('pdf.opensReader') ?? false,
    pdfLayout: _enum(PdfLayout.values, p.getString('pdf.layout'), PdfLayout.continuous),
    pdfCrop: p.getBool('pdf.crop') ?? false,
    // A new key: the old one was written as true by any reading change, so it
    // can't tell a choice from the old default.
    pdfRecolour: p.getBool('pdf.recolourPages') ?? false,
    ttsRate: p.getDouble('tts.rate') ?? 1.0,
    ttsVoice: p.getString('tts.voice'),
  );

  /// Writes the keys whose value differs from [since] (all of them when it is
  /// null). Each platform write is awaited, so an unchanged key costs nothing.
  Future<void> write(SharedPreferences p, {ReadingPrefs? since}) async {
    final ReadingPrefs? o = since;
    if (o == null || o.theme != theme) {
      theme == null ? await p.remove('reading.theme') : await p.setString('reading.theme', theme!.name);
    }
    if (o == null || o.font != font) await p.setString('reading.font', font.name);
    if (o == null || o.size != size) await p.setDouble('reading.size', size);
    if (o == null || o.lineHeight != lineHeight) await p.setDouble('reading.lineHeight', lineHeight);
    if (o == null || o.margin != margin) await p.setDouble('reading.margin', margin);
    if (o == null || o.justify != justify) await p.setBool('reading.justify', justify);
    if (o == null || o.hyphenate != hyphenate) await p.setBool('reading.hyphenate', hyphenate);
    if (o == null || o.layout != layout) await p.setString('reading.layout', layout.name);
    if (o == null || o.pageTurn != pageTurn) await p.setString('reading.pageTurn', pageTurn.name);
    if (o == null || o.brightness != brightness) {
      brightness == null ? await p.remove('reading.brightness') : await p.setDouble('reading.brightness', brightness!);
    }
    if (o == null || o.keepScreenOn != keepScreenOn) await p.setBool('reading.keepScreenOn', keepScreenOn);
    if (o == null || o.lockRotation != lockRotation) await p.setBool('reading.lockRotation', lockRotation);
    if (o == null || o.volumeKeys != volumeKeys) await p.setBool('reading.volumeKeys', volumeKeys);
    if (o == null || o.volumeInvert != volumeInvert) await p.setBool('reading.volumeInvert', volumeInvert);
    if (o == null || o.pdfOpensReader != pdfOpensReader) await p.setBool('pdf.opensReader', pdfOpensReader);
    if (o == null || o.pdfLayout != pdfLayout) await p.setString('pdf.layout', pdfLayout.name);
    if (o == null || o.pdfCrop != pdfCrop) await p.setBool('pdf.crop', pdfCrop);
    if (o == null || o.pdfRecolour != pdfRecolour) {
      await p.setBool('pdf.recolourPages', pdfRecolour);
      await p.remove('pdf.recolour');
    }
    if (o == null || o.ttsRate != ttsRate) await p.setDouble('tts.rate', ttsRate);
    if ((o == null || o.ttsVoice != ttsVoice) && ttsVoice != null) await p.setString('tts.voice', ttsVoice!);
  }
}

/// Flushes the debounced prefs write when the app is paused: Android may end
/// a backgrounded app without disposing anything.
class _FlushOnPause with WidgetsBindingObserver {
  _FlushOnPause(this.flush);

  final void Function() flush;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) flush();
  }
}

class ReadingPrefsController extends Notifier<ReadingPrefs> {
  /// What is on disk now; a write sends only what differs from it.
  late ReadingPrefs _persisted;
  late ReadingPrefs _latest;
  late SharedPreferences _prefs;
  Timer? _saveTimer;

  @override
  ReadingPrefs build() {
    _prefs = ref.watch(prefsProvider);
    final ReadingPrefs p = ReadingPrefs.read(_prefs);
    _persisted = _latest = p;
    _saveTimer?.cancel();
    final _FlushOnPause observer = _FlushOnPause(flush);
    WidgetsBinding.instance.addObserver(observer);
    ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(observer);
      flush();
    });
    return p;
  }

  /// Applies at once (the page re-lays out within a frame) and persists after
  /// [Motion.saveDelay]: a slider drag or a pinch writes once, when it rests.
  void update(ReadingPrefs Function(ReadingPrefs p) change) {
    state = _latest = change(state);
    _saveTimer?.cancel();
    _saveTimer = Timer(Motion.saveDelay, flush);
  }

  /// Writes what changed now.
  void flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final ReadingPrefs old = _persisted, now = _latest;
    if (identical(old, now)) return;
    _persisted = now;
    unawaited(now.write(_prefs, since: old));
  }

  void reset() {
    const ReadingPrefs d = ReadingPrefs();
    update(
      (ReadingPrefs p) => d.copyWith(
        theme: p.theme,
        keepScreenOn: p.keepScreenOn,
        lockRotation: p.lockRotation,
        volumeKeys: p.volumeKeys,
        volumeInvert: p.volumeInvert,
        pdfOpensReader: p.pdfOpensReader,
        pageTurn: p.pageTurn,
        ttsRate: p.ttsRate,
        ttsVoice: p.ttsVoice,
        clearBrightness: true,
      ),
    );
  }
}

final NotifierProvider<ReadingPrefsController, ReadingPrefs> readingPrefsProvider =
    NotifierProvider<ReadingPrefsController, ReadingPrefs>(ReadingPrefsController.new);

/// Auto-scroll's speed level, remembered per mode ('reader', 'pdf',
/// 'webtoon'), and auto page turn's interval (v3 · V3-COMFORT).
abstract final class ComfortPrefs {
  static int level(SharedPreferences p, String mode) => p.getInt('autoscroll.$mode') ?? ComfortSpec.defaultLevel;
  static Future<void> setLevel(SharedPreferences p, String mode, int level) => p.setInt('autoscroll.$mode', level);
  static int seconds(SharedPreferences p) => p.getInt('autoturn.seconds') ?? ComfortSpec.defaultTurn;
  static Future<void> setSeconds(SharedPreferences p, int s) => p.setInt('autoturn.seconds', s);
}
