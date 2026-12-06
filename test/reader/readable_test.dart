import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/reader/engine/layout.dart';

void main() {
  test('characters the reading fonts lack become look-alikes of the same length', () {
    const String raw = 'well\uFFFEknown non\u2011stop 1\u20122 a\u2010b\u2007c\u202Fd soft\u00ADhyphen \u2212 \u2013';
    final String out = readable(raw);
    expect(out.length, raw.length, reason: 'offsets stay one to one');
    expect(out, 'well-known non-stop 1\u20132 a-b c d soft\u00ADhyphen \u2212 \u2013');
    expect(readable('plain'), 'plain');
  });
}
