import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/files.dart';
import 'package:unfurl/formats/format_problem.dart';

Uint8List Function(int, int) _reader(Uint8List d) =>
    (int at, int n) => d.sublist(at.clamp(0, d.length), (at + n).clamp(0, d.length));

void main() {
  test('an empty file has no fingerprint', () {
    expect(Files.fingerprintOf(0, _reader(Uint8List(0))), isNull);
  });

  test('a non-empty fingerprint is unchanged (pinned)', () {
    final Uint8List d = Uint8List.fromList(<int>[for (int i = 0; i < 1024; i++) i % 256, ...'hello'.codeUnits]);
    expect(Files.fingerprintOf(d.length, _reader(d)), 'sl-2pzz12nlzhnp-2pzz12nlzhnp');
  });

  test('the size check rejects above the cap only', () {
    Files.checkSize(Files.parseCap);
    Files.checkSize(10, cap: 10);
    expect(
      () => Files.checkSize(11, cap: 10),
      throwsA(isA<FormatProblem>().having((FormatProblem p) => p.kind, 'kind', ProblemKind.tooLarge)),
    );
    expect(() => Files.checkSize(Files.parseCap + 1), throwsA(isA<FormatProblem>()));
  });
}
