// A walk that can't write its batches still ends: the scan queue never hangs
// and the folder is not left "Scanning".
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unfurl/core/db/database.dart';
import 'package:unfurl/core/library/library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const EventChannel scan = EventChannel('unfurl/scan');
  late AppDatabase db;
  late Library lib;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    lib = Library(db);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(scan, null);
    await db.close();
  });

  Map<String, Object?> file(String name) => <String, Object?>{
    'docId': '/$name',
    'uri': 'content://tree/A/$name',
    'parent': '',
    'name': name,
    'dir': false,
    'size': 1,
    'modified': 1,
  };

  test('failed writes and a failed walk both end the scan', () async {
    final int id = await db
        .into(db.folders)
        .insert(FoldersCompanion.insert(uri: 'content://tree/A', name: 'A', addedAt: DateTime(2026)));
    // Writes fail: the table is gone by the time the batch arrives.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      scan,
      MockStreamHandler.inline(
        onListen: (Object? args, MockStreamHandlerEventSink sink) async {
          await db.customStatement('DROP TABLE entries');
          sink.success(<Object?>[file('a.pdf')]);
          sink.endOfStream();
        },
      ),
    );
    await lib.scan(id).timeout(const Duration(seconds: 5));
    expect(lib.scans.value, isEmpty);
  });

  test('a walk that errors ends and marks access lost', () async {
    final int id = await db
        .into(db.folders)
        .insert(FoldersCompanion.insert(uri: 'content://tree/A', name: 'A', addedAt: DateTime(2026)));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      scan,
      MockStreamHandler.inline(
        onListen: (Object? args, MockStreamHandlerEventSink sink) {
          sink.success(<Object?>[file('a.pdf')]);
          sink.error(code: 'lost', message: 'gone');
        },
      ),
    );
    await lib.scan(id).timeout(const Duration(seconds: 5));
    expect(lib.scans.value, isEmpty);
    expect((await lib.folder(id))!.accessLost, isTrue);
  });
}
