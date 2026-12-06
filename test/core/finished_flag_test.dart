// "Finished" follows the place: set at the end, cleared when a later place is well short of it.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/db/database.dart';
import 'package:unfurl/core/library/library.dart';
import 'package:unfurl/core/platform/platform.dart';

void main() {
  late AppDatabase db;
  late Library lib;
  const DocRef ref = DocRef(uri: 'content://t/ml.epub', name: 'ml.epub', size: 9);
  Future<void> save(double p) => lib.savePosition('fp', locator: '{}', progress: p, where: 'w', mode: 'reader');
  Future<bool> finished() async => (await lib.document('fp'))!.finished;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    lib = Library(db);
    await lib.touch('fp', ref);
  });
  tearDown(() => db.close());

  test('the end finishes it; 96% keeps it; reading back below 95% clears it', () async {
    await save(0.72);
    expect(await finished(), isFalse);
    await save(1);
    expect(await finished(), isTrue);
    await save(0.97);
    expect(await finished(), isTrue);
    await save(0.72);
    expect(await finished(), isFalse);
  });

  test('a flag left at 72% is cleared on the next open, so Continue reading has the book again', () async {
    await save(1);
    await db.customStatement('UPDATE documents SET progress = 0.72 WHERE fingerprint = ?', <Object?>['fp']);
    expect(await finished(), isTrue);
    await lib.touch('fp', ref);
    expect(await finished(), isFalse);
    final List<Document> opened = await lib.watchOpened().first;
    expect(opened.single.fingerprint, 'fp');
  });
}
