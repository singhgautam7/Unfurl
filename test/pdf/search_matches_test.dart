import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/features/pdf/pdf_screen.dart';

void main() {
  test('matching ignores case and reports offsets into the original text', () {
    expect(searchMatches('The Moon, the moon', 'MOON'), <int>[4, 14]);
  });

  test('a letter whose lower case is longer does not shift later offsets', () {
    // "İ".toLowerCase() can be longer than "İ" on some platforms, which moved every later hit.
    const String hay = 'İİİ moon';
    expect(searchMatches(hay, 'moon'), <int>[hay.indexOf('moon')]);
  });

  test('hits do not overlap', () {
    expect(searchMatches('aaaa', 'aa'), <int>[0, 2]);
    expect(searchMatches('abababa', 'aba'), <int>[0, 4]);
  });

  test('the needle is literal text, not a pattern', () {
    expect(searchMatches('a.c abc (x)', 'a.c'), <int>[0]);
    expect(searchMatches('call (x) now', '(x)'), <int>[5]);
  });

  test('a phrase matches across a line break, with offsets and length on the original text', () {
    const String hay = 'one of\r\nthe many';
    expect(searchMatches(hay, 'of the'), <int>[4]);
    expect(searchRanges(hay, 'of the'), <(int, int)>[(4, 11)]);
    expect(searchMatches('a\n\n  b', 'a b'), <int>[0]);
  });

  test('a hyphen at a line end is let through', () {
    const String hay = 'good hyph-\nenation here';
    expect(searchRanges(hay, 'hyphenation'), <(int, int)>[(5, 18)]);
    expect(searchMatches('a well-known thing', 'well-known'), <int>[2]);
    expect(searchMatches('well - known', 'wellknown'), isEmpty);
  });
}
