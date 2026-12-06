import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../motion/motion.dart';
import '../../formats/format_registry.dart';
import '../db/database.dart';
import '../files.dart';
import '../platform/platform.dart';
import '../tracking/stats_store.dart';
import 'access.dart';

/// A file in the Library (a book, or any file Unfurl opens), with what
/// Unfurl knows of it.
@immutable
class BookItem {
  BookItem({required this.entry, required this.folder, this.doc});

  final Entry entry;
  final Folder folder;
  final Document? doc;

  String get title => doc?.title ?? entry.title ?? stem(entry.name);
  String? get author => doc?.author ?? entry.author;
  double get progress => doc?.progress ?? 0;
  bool get finished => doc?.finished ?? false;
  bool get unread => !finished && progress <= 0;
  String? get fingerprint => entry.fingerprint ?? doc?.fingerprint;

  /// A comic's issue or volume.
  String? get issue => doc?.issue ?? entry.issue;

  /// The index found DRM (`Entries.enriched` -2).
  bool get protected => entry.enriched == -2;

  /// A comic read but without ComicInfo: the tile says "No metadata".
  bool get noMetadata => format == Formats.comics && entry.enriched == 1 && entry.title == null;
  late final FormatModule format = Formats.of(entry.name, entry.mime) ?? Formats.pdf;

  /// "Books › Austen": the folder, then the subfolders down to the file. A
  /// book found across the device shows where it is on the phone.
  String get path => folder.source == 'device'
      ? (entry.parent.isEmpty ? 'Internal storage' : entry.parent.split('/').join(' › '))
      : <String>[folder.name, if (entry.parent.isNotEmpty) ...entry.parent.split('/')].join(' › ');

  DocRef get ref =>
      DocRef(uri: entry.uri, name: entry.name, size: entry.size, modified: entry.modified, mime: entry.mime);

  /// "Thesis Draft" for "Thesis Draft.docx".
  static String stem(String name) {
    final int dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }
}

enum LibrarySort { recent, title, progress }

/// "1 readable file", "16 readable files".
String readableFiles(int n) => n == 1 ? '1 readable file' : '$n readable files';

/// A subfolder row: name and how many readable files sit at or below it.
@immutable
class SubfolderInfo {
  const SubfolderInfo({required this.name, required this.path, required this.readable, required this.total});

  final String name;

  /// Relative path from the granted root.
  final String path;
  final int readable;
  final int total;
}

/// The scan in progress, for the folder screen's "Scanning" card.
@immutable
class ScanState {
  const ScanState({required this.folderId, required this.found, required this.expected});

  final int folderId;
  final int found;

  /// The last scan's count, so the card can say "of about 600".
  final int expected;
}

/// Folders, the index, documents, annotations and recents. The only writer
/// of the database; nothing here ever writes to a user's file.
class Library {
  Library(this.db);

  final AppDatabase db;

  /// Reads a file's fingerprint; replaced in tests.
  Future<String?> Function(String uri) fingerprinter = Files.fingerprint;

  /// Folder id to an in-flight scan.
  final ValueNotifier<Map<int, ScanState>> scans = ValueNotifier<Map<int, ScanState>>(const <int, ScanState>{});
  final Map<int, StreamSubscription<List<ScannedEntry>>> _running = <int, StreamSubscription<List<ScannedEntry>>>{};
  final Map<int, Completer<void>> _finishing = <int, Completer<void>>{};

  /// The platform walks one folder at a time (one scan channel), so scans
  /// queue; a folder already waiting isn't queued twice.
  final Set<int> _queued = <int>{};
  Future<void> _queue = Future<void>.value();

  /// Called after each folder scan finishes, for metadata and covers.
  VoidCallback? onScanned;

  /// Every format the Library lists (PDF, EPUB, Kindle, FB2, HTML, comics).
  static final List<String> bookExts = Formats.bookExtensions;

  /// Every format Unfurl opens: what Library's All lists.
  static final List<String> readableExts = <String>[for (final FormatModule m in Formats.all) ...m.extensions];

  /// What "Find books across this device" looks for: books, minus HTML, which
  /// would pull in every saved web page and app help file on the phone.
  static final List<String> deviceExts = <String>[
    for (final String e in bookExts)
      if (!Formats.html.extensions.contains(e)) e,
  ];

  // ---------------------------------------------------------------- folders

  /// The user's folders (not the hidden "this device" row).
  Stream<List<Folder>> watchFolders() =>
      (db.select(db.folders)
            ..where((f) => f.source.equals('device').not())
            ..orderBy(<OrderClauseGenerator<$FoldersTable>>[(f) => OrderingTerm.asc(f.name)]))
          .watch();

  Future<Folder?> folder(int id) => (db.select(db.folders)..where((f) => f.id.equals(id))).getSingleOrNull();

  /// Adds a picked folder (or re-grants one already known) and scans it.
  Future<Folder> addFolder(PickedFolder picked) async {
    final Folder? existing = await (db.select(db.folders)..where((f) => f.uri.equals(picked.uri))).getSingleOrNull();
    final int id;
    if (existing != null) {
      id = existing.id;
      await (db.update(
        db.folders,
      )..where((f) => f.id.equals(id))).write(const FoldersCompanion(accessLost: Value<bool>(false)));
    } else {
      id = await db
          .into(db.folders)
          .insert(
            FoldersCompanion.insert(
              uri: picked.uri,
              name: picked.name,
              path: Value<String>(picked.path),
              addedAt: DateTime.now(),
            ),
          );
    }
    unawaited(scan(id));
    return (await folder(id))!;
  }

  /// Adds a folder picked in Files (all-files access), stored as its path.
  Future<Folder> addPathFolder(String path, {required String name, required String readable}) async {
    final String uri = Uri.file(path).toString();
    final Folder? existing = await (db.select(db.folders)..where((f) => f.uri.equals(uri))).getSingleOrNull();
    final int id =
        existing?.id ??
        await db
            .into(db.folders)
            .insert(
              FoldersCompanion.insert(
                uri: uri,
                name: name,
                path: Value<String>(readable),
                addedAt: DateTime.now(),
                source: const Value<String>('path_folder'),
              ),
            );
    if (existing != null) {
      await (db.update(
        db.folders,
      )..where((f) => f.id.equals(id))).write(const FoldersCompanion(accessLost: Value<bool>(false)));
    }
    await scan(id);
    return (await folder(id))!;
  }

  /// What Unfurl knows about files by where they were last opened from.
  Future<Map<String, Document>> documentsByUris(Iterable<String> uris) async {
    final List<String> all = uris.toList();
    final Map<String, Document> out = <String, Document>{};
    for (int i = 0; i < all.length; i += 500) {
      final List<String> chunk = all.sublist(i, (i + 500).clamp(0, all.length));
      for (final Document d in await (db.select(db.documents)..where((x) => x.uri.isIn(chunk))).get()) {
        out[d.uri] = d;
      }
    }
    return out;
  }

  /// Books (every book format) indexed under a folder.
  Future<int> bookCount(int folderId) async => (await (db.select(
    db.entries,
  )..where((e) => e.folderId.equals(folderId) & e.isDir.equals(false) & e.ext.isIn(bookExts))).get()).length;

  /// Folders whose path is [path] or holds it.
  Future<Folder?> folderForPath(String path) async {
    for (final Folder f in await db.select(db.folders).get()) {
      if (f.source == 'device') continue;
      final String? own = Uri.tryParse(f.uri)?.scheme == 'file' ? Uri.parse(f.uri).toFilePath() : null;
      if (own == path) return f;
    }
    return null;
  }

  // ---------------------------------------------------------------- places

  /// Files tab: pinned folders, by name.
  Stream<List<Place>> watchPinned() =>
      (db.select(db.places)
            ..where((p) => p.pinned.equals(true))
            ..orderBy(<OrderClauseGenerator<$PlacesTable>>[(p) => OrderingTerm.asc(p.name)]))
          .watch();

  /// Files tab: the last eight folders opened.
  Stream<List<Place>> watchRecentPlaces() =>
      (db.select(db.places)
            ..where((p) => p.visitedAt.isNotNull())
            ..orderBy(<OrderClauseGenerator<$PlacesTable>>[(p) => OrderingTerm.desc(p.visitedAt)])
            ..limit(8))
          .watch();

  Stream<bool> watchPinnedPath(String path) => (db.select(
    db.places,
  )..where((p) => p.path.equals(path))).watchSingleOrNull().map((Place? p) => p?.pinned ?? false);

  // Upserts through drift (not customStatement) so the Files lists update live.
  Future<void> visit(String path, String name) => db
      .into(db.places)
      .insert(
        PlacesCompanion.insert(path: path, name: name, visitedAt: Value<DateTime?>(DateTime.now())),
        onConflict: DoUpdate(
          (_) => PlacesCompanion(name: Value<String>(name), visitedAt: Value<DateTime?>(DateTime.now())),
        ),
      );

  Future<void> setPinned(String path, String name, {required bool pinned}) => db
      .into(db.places)
      .insert(
        PlacesCompanion.insert(path: path, name: name, pinned: Value<bool>(pinned)),
        onConflict: DoUpdate((_) => PlacesCompanion(pinned: Value<bool>(pinned))),
      );

  /// Remove access: the grant is released and the folder leaves the index;
  /// documents keep their positions and notes (keyed by fingerprint).
  Future<void> removeFolder(Folder f) async {
    await _running.remove(f.id)?.cancel();
    final Completer<void>? finishing = _finishing.remove(f.id);
    if (finishing != null && !finishing.isCompleted) finishing.complete();
    if (f.source == 'saf_folder') await Platform.releaseFolder(f.uri);
    await (db.delete(db.folders)..where((x) => x.id.equals(f.id))).go();
  }

  /// Folders on their way out: hidden at once, released when the undo
  /// window closes.
  final ValueNotifier<Set<int>> removing = ValueNotifier<Set<int>>(const <int>{});
  final Map<int, Timer> _removeTimers = <int, Timer>{};

  /// The x on a folder: gone from the list now, access released after
  /// [delay] unless [undoRemove] comes first.
  void removeWithUndo(Folder f, {Duration delay = Motion.toastLong}) {
    removing.value = <int>{...removing.value, f.id};
    _removeTimers[f.id] = Timer(delay, () async {
      _removeTimers.remove(f.id);
      await removeFolder(f);
      removing.value = <int>{...removing.value}..remove(f.id);
    });
  }

  void undoRemove(int id) {
    _removeTimers.remove(id)?.cancel();
    removing.value = <int>{...removing.value}..remove(id);
  }

  DateTime? _refreshed;

  /// A resume this soon after a rescan (back from a picker, a share sheet, a
  /// permission dialog) checks the grants but doesn't walk the folders again.
  static const Duration rescanAfter = Duration(seconds: 15);

  /// Marks folders whose grant Android removed, and rescans the rest.
  Future<void> refreshAll() async {
    final DateTime now = DateTime.now();
    final bool rescan = _refreshed == null || now.difference(_refreshed!) >= rescanAfter;
    if (rescan) _refreshed = now;
    final List<String> granted = await Platform.persistedFolders();
    final bool allFiles = await Platform.hasAllFilesAccess();
    for (final Folder f in await db.select(db.folders).get()) {
      // Path folders and the device row live on all-files access; the rest on
      // their own SAF grant.
      final bool lost = f.source == 'saf_folder' ? !granted.contains(f.uri) : !allFiles;
      if (lost != f.accessLost) {
        await (db.update(
          db.folders,
        )..where((x) => x.id.equals(f.id))).write(FoldersCompanion(accessLost: Value<bool>(lost)));
      }
      // A folder that just came back is walked whatever the clock says.
      if (lost || (!rescan && lost == f.accessLost)) continue;
      if (f.source == 'device') {
        unawaited(_rescanDevice(f));
      } else {
        unawaited(scan(f.id));
      }
    }
  }

  /// Walks the folder on the platform side and folds the batches into the
  /// index as they arrive: new rows in, changed rows updated (their
  /// fingerprint cleared if size or time moved), missing rows out.
  Future<void> scan(int folderId) {
    if (!_queued.add(folderId)) return _queue;
    return _queue = _queue
        .then((_) => _scan(folderId))
        .catchError((Object _) {})
        .whenComplete(() => _queued.remove(folderId));
  }

  Future<void> _scan(int folderId) async {
    final Folder? f = await folder(folderId);
    if (f == null) return;
    final int previous = await _count(folderId);
    final Map<String, Entry> known = <String, Entry>{
      for (final Entry e in await (db.select(db.entries)..where((x) => x.folderId.equals(folderId))).get()) e.docId: e,
    };
    final Set<String> seen = <String>{};
    final Completer<void> done = _finishing[folderId] = Completer<void>();
    int found = 0;
    _setScan(folderId, ScanState(folderId: folderId, found: 0, expected: previous));
    // Batches are written in arrival order; the end of the walk waits for
    // the last write before pruning what wasn't seen.
    Future<void> writes = Future<void>.value();
    bool writeFailed = false;
    // removeFolder drops the entry from _running: later writes are skipped.
    bool removed() => !_running.containsKey(folderId);
    _running[folderId] = Platform.scan(f.uri, exts: deviceExts).listen(
      (List<ScannedEntry> batch) {
        found += batch.length;
        _setScan(folderId, ScanState(folderId: folderId, found: found, expected: previous));
        for (final ScannedEntry s in batch) {
          seen.add(s.docId);
        }
        writes = writes
            .then(
              (_) => removed()
                  ? null
                  : db.batch((Batch b) {
                      for (final ScannedEntry s in batch) {
                        final Entry? old = known[s.docId];
                        final int dot = s.name.lastIndexOf('.');
                        final String ext = s.isDir || dot < 0
                            ? ''
                            : (s.name.toLowerCase().endsWith('.fb2.zip')
                                  ? 'fbz'
                                  : s.name.substring(dot + 1).toLowerCase());
                        if (old == null) {
                          b.insert(
                            db.entries,
                            EntriesCompanion.insert(
                              folderId: folderId,
                              docId: s.docId,
                              uri: s.uri,
                              parent: s.parent,
                              name: s.name,
                              ext: ext,
                              mime: Value<String?>(s.mime),
                              isDir: s.isDir,
                              size: Value<int>(s.size),
                              modified: Value<int>(s.modified),
                              source: Value<String>(f.source),
                            ),
                            mode: InsertMode.insertOrIgnore,
                          );
                        } else if (old.size != s.size ||
                            old.modified != s.modified ||
                            old.name != s.name ||
                            old.parent != s.parent) {
                          final bool contentChanged = old.size != s.size || old.modified != s.modified;
                          b.update(
                            db.entries,
                            EntriesCompanion(
                              uri: Value<String>(s.uri),
                              parent: Value<String>(s.parent),
                              name: Value<String>(s.name),
                              ext: Value<String>(ext),
                              size: Value<int>(s.size),
                              modified: Value<int>(s.modified),
                              fingerprint: contentChanged
                                  ? const Value<String?>(null)
                                  : Value<String?>(old.fingerprint),
                              enriched: contentChanged ? const Value<int>(0) : Value<int>(old.enriched),
                            ),
                            where: ($EntriesTable x) => x.id.equals(old.id),
                          );
                        }
                      }
                    }),
            )
            .catchError((Object _) {
              writeFailed = true;
            });
      },
      onError: (Object e) async {
        try {
          await writes;
          if (!removed()) {
            await (db.update(
              db.folders,
            )..where((x) => x.id.equals(folderId))).write(const FoldersCompanion(accessLost: Value<bool>(true)));
          }
        } catch (_) {
          // The scan is over either way; `done` below always completes.
        } finally {
          if (!done.isCompleted) done.complete();
        }
      },
      onDone: () async {
        try {
          await writes;
          final List<int> gone = <int>[
            for (final Entry e in known.values)
              if (!seen.contains(e.docId)) e.id,
          ];
          // Nothing else is written: a rescan that finds nothing new must not
          // re-run the library's queries. A walk whose writes failed prunes nothing.
          if (gone.isNotEmpty && !writeFailed && !removed()) {
            await (db.delete(db.entries)..where((x) => x.id.isIn(gone))).go();
          }
        } catch (_) {
          // A failed prune leaves stale rows until the next walk.
        } finally {
          if (!done.isCompleted) done.complete();
        }
      },
      cancelOnError: true,
    );
    await done.future;
    _running.remove(folderId);
    _finishing.remove(folderId);
    final Map<int, ScanState> next = Map<int, ScanState>.of(scans.value)..remove(folderId);
    scans.value = next;
    onScanned?.call();
  }

  void _setScan(int id, ScanState s) => scans.value = <int, ScanState>{...scans.value, id: s};

  Future<int> _count(int folderId) async {
    final Expression<int> n = db.entries.id.count();
    final TypedResult r =
        await (db.selectOnly(db.entries)
              ..addColumns(<Expression<Object>>[n])
              ..where(db.entries.folderId.equals(folderId)))
            .getSingle();
    return r.read(n) ?? 0;
  }

  // ---------------------------------------------------------------- browse

  /// Readable files (a format Unfurl opens) per folder, for the folder row.
  Stream<Map<int, int>> watchReadableCounts() {
    final Expression<int> n = db.entries.id.count();
    final List<String> exts = <String>[for (final FormatModule m in Formats.all) ...m.extensions];
    return (db.selectOnly(db.entries)
          ..addColumns(<Expression<Object>>[db.entries.folderId, n])
          ..where(db.entries.isDir.equals(false) & db.entries.ext.isIn(exts))
          ..groupBy(<Expression<Object>>[db.entries.folderId]))
        .watch()
        .map(
          (List<TypedResult> rows) => <int, int>{
            for (final TypedResult r in rows) r.read(db.entries.folderId)!: r.read(n) ?? 0,
          },
        );
  }

  /// Every book in every folder, with its document.
  /// The hidden folder row that holds "Find books across this device".
  static const String deviceUri = 'device://all';

  /// Turns device-wide discovery on (MediaStore, all-files access) or off.
  /// Off removes its rows; positions and notes stay (keyed by fingerprint).
  Future<void> setFindOnDevice({required bool on}) async {
    final Folder? existing = await (db.select(db.folders)..where((f) => f.uri.equals(deviceUri))).getSingleOrNull();
    if (!on) {
      if (existing != null) await (db.delete(db.folders)..where((f) => f.id.equals(existing.id))).go();
      return;
    }
    final int id =
        existing?.id ??
        await db
            .into(db.folders)
            .insert(
              FoldersCompanion.insert(
                uri: deviceUri,
                name: 'This device',
                addedAt: DateTime.now(),
                source: const Value<String>('device'),
              ),
            );
    await _rescanDevice((await folder(id))!, force: existing == null);
  }

  /// MediaStore's generation is kept in the device row's `path`: a rescan
  /// runs only when it has moved (or on first use).
  Future<void> _rescanDevice(Folder f, {bool force = false}) async {
    final int gen = await Platform.mediaGeneration();
    if (!force && gen >= 0 && f.path == 'gen:$gen') return;
    await scan(f.id);
    await (db.update(
      db.folders,
    )..where((x) => x.id.equals(f.id))).write(FoldersCompanion(path: Value<String>('gen:$gen')));
  }

  /// Library's files: every readable one in added folders (books first
  /// among them; the chips filter), or with "Find books across this device"
  /// every book on the phone.
  Stream<List<BookItem>> watchBooks({bool device = false}) {
    final JoinedSelectStatement<HasResultSet, dynamic> q =
        db.select(db.entries).join(<Join<HasResultSet, dynamic>>[
          innerJoin(db.folders, db.folders.id.equalsExp(db.entries.folderId)),
          leftOuterJoin(db.documents, db.documents.fingerprint.equalsExp(db.entries.fingerprint)),
        ])..where(
          db.entries.isDir.equals(false) &
              db.entries.hidden.equals(false) &
              db.entries.ext.isIn(readableExts) &
              (device ? db.folders.source.equals('device') : db.folders.source.equals('device').not()),
        );
    return q.watch().map((List<TypedResult> rows) {
      // One book however many folders hold a copy: the same fingerprint is
      // the same book (its place and notes are shared already). The copy in
      // a folder Unfurl can still read wins.
      final List<BookItem> out = <BookItem>[];
      final Map<String, int> at = <String, int>{};
      for (final TypedResult r in rows) {
        final BookItem b = BookItem(
          entry: r.readTable(db.entries),
          folder: r.readTable(db.folders),
          doc: r.readTableOrNull(db.documents),
        );
        final String? fp = b.entry.fingerprint;
        final int? i = fp == null ? null : at[fp];
        if (i == null) {
          if (fp != null) at[fp] = out.length;
          out.add(b);
        } else if (out[i].folder.accessLost && !b.folder.accessLost) {
          out[i] = b;
        }
      }
      return out;
    });
  }

  /// The ids of entries matching a search (FTS5).
  Future<Set<int>> search(String query) async => (await db.searchEntries(query)).toSet();

  /// One level of a folder: its entries (files and directories), with docs.
  Stream<List<(Entry, Document?)>> watchLevel(int folderId, String parent, {bool deep = false}) {
    final Expression<bool> where = deep
        ? db.entries.folderId.equals(folderId) &
              db.entries.isDir.equals(false) &
              (parent.isEmpty
                  ? const Constant<bool>(true)
                  : (db.entries.parent.equals(parent) | db.entries.parent.like('$parent/%')))
        : db.entries.folderId.equals(folderId) & db.entries.parent.equals(parent);
    final JoinedSelectStatement<HasResultSet, dynamic> q = db.select(db.entries).join(<Join<HasResultSet, dynamic>>[
      leftOuterJoin(db.documents, db.documents.fingerprint.equalsExp(db.entries.fingerprint)),
    ])..where(where);
    return q.watch().map(
      (List<TypedResult> rows) => <(Entry, Document?)>[
        for (final TypedResult r in rows) (r.readTable(db.entries), r.readTableOrNull(db.documents)),
      ],
    );
  }

  /// Readable and total file counts under each directory of a folder. Counted
  /// in SQL per directory and type, then rolled up to the parents.
  Future<Map<String, (int, int)>> countsUnder(int folderId) async {
    final Expression<int> n = db.entries.id.count();
    final List<TypedResult> rows =
        await (db.selectOnly(db.entries)
              ..addColumns(<Expression<Object>>[db.entries.parent, db.entries.ext, db.entries.mime, n])
              ..where(db.entries.folderId.equals(folderId) & db.entries.isDir.equals(false))
              ..groupBy(<Expression<Object>>[db.entries.parent, db.entries.ext, db.entries.mime]))
            .get();
    final Map<String, (int, int)> out = <String, (int, int)>{};
    for (final TypedResult row in rows) {
      final int count = row.read(n) ?? 0;
      final bool readable = Formats.of('x.${row.read(db.entries.ext)}', row.read(db.entries.mime)) != null;
      String dir = row.read(db.entries.parent)!;
      while (true) {
        final (int r, int t) = out[dir] ?? (0, 0);
        out[dir] = (r + (readable ? count : 0), t + count);
        if (dir.isEmpty) break;
        final int slash = dir.lastIndexOf('/');
        dir = slash < 0 ? '' : dir.substring(0, slash);
      }
    }
    return out;
  }

  Future<void> setHidden(int entryId, {required bool hidden}) =>
      (db.update(db.entries)..where((x) => x.id.equals(entryId))).write(EntriesCompanion(hidden: Value<bool>(hidden)));

  // ---------------------------------------------------------------- documents

  Future<Document?> document(String fingerprint) =>
      (db.select(db.documents)..where((d) => d.fingerprint.equals(fingerprint))).getSingleOrNull();

  Stream<Document?> watchDocument(String fingerprint) =>
      (db.select(db.documents)..where((d) => d.fingerprint.equals(fingerprint))).watchSingleOrNull();

  /// Called on open: records the document (keyed by fingerprint), its last
  /// known location, and ties every index row with that fingerprint to it.
  Future<Document> touch(
    String fingerprint,
    DocRef ref, {
    String? title,
    String? author,
    int? units,
    String? issue,
  }) async {
    final FormatModule? m = Formats.ofRef(ref);
    final Document? d = await document(fingerprint);
    // A book the library already read keeps its own title and author.
    if (title == null && d?.title == null) {
      final Entry? e =
          await (db.select(db.entries)
                ..where((x) => x.fingerprint.equals(fingerprint) & x.title.isNotNull())
                ..limit(1))
              .getSingleOrNull();
      title = e?.title;
      author ??= e?.author;
      issue ??= e?.issue;
    }
    final DateTime now = DateTime.now();
    if (d == null) {
      await db
          .into(db.documents)
          .insert(
            DocumentsCompanion.insert(
              fingerprint: fingerprint,
              uri: ref.uri,
              name: ref.name,
              format: m?.id ?? ref.extension,
              title: Value<String?>(title),
              author: Value<String?>(author),
              units: Value<int?>(units),
              issue: Value<String?>(issue),
              openedAt: Value<DateTime?>(now),
              addedAt: now,
              size: Value<int>(ref.size),
            ),
          );
    } else {
      final bool stale = d.finished && d.progress < 0.95;
      if (stale) await StatsStore(db).setFinished(fingerprint, finished: false);
      await (db.update(db.documents)..where((x) => x.fingerprint.equals(fingerprint))).write(
        DocumentsCompanion(
          uri: Value<String>(ref.uri),
          name: Value<String>(ref.name),
          openedAt: Value<DateTime?>(now),
          // A "finished" flag left behind by a jump to the end, with the place now far short of it.
          finished: stale ? const Value<bool>(false) : const Value<bool>.absent(),
          title: title == null ? const Value<String?>.absent() : Value<String?>(title),
          author: author == null ? const Value<String?>.absent() : Value<String?>(author),
          units: units == null ? const Value<int?>.absent() : Value<int?>(units),
          issue: issue == null ? const Value<String?>.absent() : Value<String?>(issue),
        ),
      );
    }
    // Only when it changes: any write to entries re-runs every library query.
    final List<Entry> here = await (db.select(db.entries)..where((x) => x.uri.equals(ref.uri))).get();
    if (here.any((Entry e) => e.fingerprint != fingerprint)) {
      await (db.update(
        db.entries,
      )..where((x) => x.uri.equals(ref.uri))).write(EntriesCompanion(fingerprint: Value<String?>(fingerprint)));
    }
    return (await document(fingerprint))!;
  }

  /// Saved debounced while reading and on pause, as a `Locator`.
  Future<void> savePosition(
    String fingerprint, {
    required String locator,
    required double progress,
    required String where,
    required String mode,
    int? readMs,
    int? readWords,
  }) async {
    final bool wasFinished = (await document(fingerprint))?.finished ?? false;
    // Finished at the end; a later place below 95% (read back, re-reading) clears it.
    await db.customStatement(
      'UPDATE documents SET position = ?, progress = ?, "where" = ?, mode = ?, read_ms = read_ms + ?, read_words = read_words + ?, '
      'finished = CASE WHEN ? >= 0.999 THEN 1 WHEN ? < 0.95 THEN 0 ELSE finished END WHERE fingerprint = ?',
      <Object?>[locator, progress, where, mode, readMs ?? 0, readWords ?? 0, progress, progress, fingerprint],
    );
    // Insights' "finished" date, once (V3-INSIGHTS).
    if (progress >= 0.999) await StatsStore(db).setFinished(fingerprint, finished: true);
    if (progress < 0.95 && wasFinished) await StatsStore(db).setFinished(fingerprint, finished: false);
  }

  Future<void> setFinished(String fingerprint, {required bool finished}) async {
    await (db.update(db.documents)..where((d) => d.fingerprint.equals(fingerprint))).write(
      DocumentsCompanion(
        finished: Value<bool>(finished),
        progress: finished ? const Value<double>(1) : const Value<double>.absent(),
      ),
    );
    await StatsStore(db).setFinished(fingerprint, finished: finished);
  }

  /// Documents opened before, newest first: Continue reading and the recent
  /// books row, which show a handful of them.
  Stream<List<Document>> watchOpened({int limit = 60}) =>
      (db.select(db.documents)
            ..where((d) => d.openedAt.isNotNull())
            ..orderBy(<OrderClauseGenerator<$DocumentsTable>>[(d) => OrderingTerm.desc(d.openedAt)])
            ..limit(limit))
          .watch();

  /// A position save writes quietly (it must not re-run the library's queries
  /// while reading); this tells the lists once, when a document closes.
  void documentsChanged() => db.markTablesUpdated(<TableInfo<Table, Object?>>{db.documents});

  // ---------------------------------------------------------------- recents

  /// A file that turned out unreadable (DRM, a damaged archive, an
  /// unsupported variant) leaves Home and Recents, unless it was read before:
  /// a saved place or any annotation keeps its record.
  Future<void> unreadable(String fingerprint) => db.transaction(() async {
    final Document? d = await document(fingerprint);
    if (d == null || d.position != null) return;
    final int marks = await (db.select(
      db.annotations,
    )..where((a) => a.fingerprint.equals(fingerprint))).get().then((List<Annotation> a) => a.length);
    if (marks > 0) return;
    await (db.delete(db.documents)..where((x) => x.fingerprint.equals(fingerprint))).go();
    await (db.delete(db.recents)..where((x) => x.fingerprint.equals(fingerprint))).go();
  });

  /// [ref]'s source is kept from when the file arrived: opening it again
  /// from Recents doesn't know it and leaves it as it was.
  Future<void> addRecent(DocRef ref, String? fingerprint) {
    final FileSource? from = ref.source;
    Value<T> given<T>(T value) => from == null ? Value<T>.absent() : Value<T>(value);
    return db
        .into(db.recents)
        .insertOnConflictUpdate(
          RecentsCompanion.insert(
            uri: ref.uri,
            fingerprint: Value<String?>(fingerprint),
            name: ref.name,
            mime: Value<String?>(ref.mime),
            size: Value<int>(ref.size),
            openedAt: DateTime.now(),
            authority: given<String?>(from?.authority),
            docId: given<String?>(from?.docId),
            sender: given<String?>(from?.sender),
            senderPackage: given<String?>(from?.senderPackage),
            persisted: given<bool>(from?.persisted ?? false),
          ),
        );
  }

  Future<Recent?> recent(String uri) => (db.select(db.recents)..where((r) => r.uri.equals(uri))).getSingleOrNull();

  /// The document last seen at [uri], or the one its Recents row names.
  Future<String?> fingerprintAt(String uri) async =>
      (await recent(uri))?.fingerprint ??
      (await (db.select(db.documents)
                ..where((d) => d.uri.equals(uri))
                ..limit(1))
              .getSingleOrNull())
          ?.fingerprint;

  /// Other places the same content (its fingerprint) was seen: folders added
  /// to the Library, then other Recents rows, newest first.
  Future<List<DocRef>> copiesOf(String fingerprint, {required String except}) async {
    final List<Entry> entries = await (db.select(
      db.entries,
    )..where((e) => e.fingerprint.equals(fingerprint) & e.hidden.equals(false))).get();
    final List<Recent> recents =
        await (db.select(db.recents)
              ..where((r) => r.fingerprint.equals(fingerprint))
              ..orderBy(<OrderClauseGenerator<$RecentsTable>>[(r) => OrderingTerm.desc(r.openedAt)]))
            .get();
    final Set<String> seen = <String>{except};
    return <DocRef>[
      for (final Entry e in entries)
        if (seen.add(e.uri)) DocRef(uri: e.uri, name: e.name, size: e.size, modified: e.modified, mime: e.mime),
      for (final Recent r in recents)
        if (seen.add(r.uri)) DocRef(uri: r.uri, name: r.name, size: r.size, mime: r.mime),
    ];
  }

  /// The same file at a new URI (an allowed folder, a fresh grant): its
  /// Recents row moves with everything known of where it came from. Positions,
  /// highlights and notes are keyed by fingerprint and stay as they are.
  Future<void> relink(String from, DocRef to, String fingerprint) => db.transaction(() async {
    if (from == to.uri) return;
    final Recent? old = await recent(from);
    await addRecent(
      to.source != null || old == null
          ? to
          : to.withSource(
              FileSource(
                authority: Uri.tryParse(to.uri)?.authority,
                docId: old.docId,
                sender: old.sender,
                senderPackage: old.senderPackage,
                persisted: true,
              ),
            ),
      fingerprint,
    );
    await (db.delete(db.recents)..where((r) => r.uri.equals(from))).go();
    await (db.update(
      db.documents,
    )..where((d) => d.fingerprint.equals(fingerprint))).write(DocumentsCompanion(uri: Value<String>(to.uri)));
  });

  /// "Remove from Recents": gone from Home and Recents; its place, highlights
  /// and notes stay (opening the file again brings it back).
  Future<void> forgetRecent(String uri) async {
    final Set<String> uris = <String>{uri};
    await db.transaction(() async {
      final String? fp = await fingerprintAt(uri);
      await removeRecent(uri);
      if (fp == null) return;
      for (final Recent r in await (db.select(db.recents)..where((r) => r.fingerprint.equals(fp))).get()) {
        uris.add(r.uri);
      }
      await (db.delete(db.recents)..where((r) => r.fingerprint.equals(fp))).go();
      await (db.update(
        db.documents,
      )..where((d) => d.fingerprint.equals(fp))).write(const DocumentsCompanion(openedAt: Value<DateTime?>(null)));
    });
    await _releaseUnused(uris);
  }

  /// Gives back the persisted read grant of each file no Recents row or library entry uses
  /// any more (Android keeps a limited number; Kotlin never releases a folder's).
  Future<void> _releaseUnused(Iterable<String> uris) async {
    for (final String u in uris) {
      final bool inRecents = await (db.select(db.recents)..where((r) => r.uri.equals(u))).getSingleOrNull() != null;
      final bool inEntries =
          await (db.select(db.entries)
                ..where((e) => e.uri.equals(u))
                ..limit(1))
              .get()
              .then((l) => l.isNotEmpty);
      if (!inRecents && !inEntries) await Platform.releaseFile(u);
    }
  }

  /// What Unfurl can do about a file it couldn't read at [asked]: the same
  /// content somewhere it may read (returned as the first value), or the
  /// state to show.
  Future<(DocRef?, AccessProblem?)> locate(DocRef asked) async {
    final Recent? row = await recent(asked.uri);
    final FileProbe probe = await Platform.probeFile(asked.uri, row?.docId);
    if (probe.covered != null) {
      final DocRef? r = await Platform.stat(probe.covered!);
      if (r != null) return (r, null);
    }
    final String? fp = await fingerprintAt(asked.uri);
    if (fp != null) {
      for (final DocRef copy in await copiesOf(fp, except: asked.uri)) {
        final DocRef? r = await Platform.stat(copy.uri);
        // The file there may have changed since it was indexed.
        if (r != null && await fingerprinter(r.uri) == fp) return (r, null);
      }
      // A folder scanned but not yet enriched has no fingerprints: the same
      // name and size in an allowed folder is a candidate, kept only if the
      // content matches.
      final Set<String> tried = <String>{asked.uri};
      final List<Entry> maybe =
          await (db.select(db.entries)..where(
                (e) =>
                    e.ext.equals(asked.extension) &
                    e.name.equals(asked.name) &
                    e.hidden.equals(false) &
                    e.fingerprint.isNull() &
                    (asked.size > 0 ? e.size.equals(asked.size) : const Constant<bool>(true)),
              ))
              .get();
      for (final Entry e in maybe) {
        if (!tried.add(e.uri)) continue;
        final DocRef? r = await Platform.stat(e.uri);
        if (r != null && await fingerprinter(r.uri) == fp) return (r, null);
      }
    }
    return (
      null,
      AccessProblem(
        state: sortAccess(readable: false, docId: probe.docId, exists: probe.exists),
        ref: asked,
        docId: probe.docId == null ? null : DocId(probe.docId!),
        sender: row?.sender,
        exists: probe.exists,
        folderApp: probe.folderApp,
        sdk: probe.sdk,
      ),
    );
  }

  /// Newest first, one row per document: the same file reached through two
  /// apps has two URIs but one fingerprint.
  Stream<List<Recent>> watchRecents() =>
      (db.select(db.recents)
            ..orderBy(<OrderClauseGenerator<$RecentsTable>>[(r) => OrderingTerm.desc(r.openedAt)])
            ..limit(60))
          .watch()
          .map((List<Recent> all) {
            final Set<String> seen = <String>{};
            return <Recent>[
              for (final Recent r in all)
                if (r.fingerprint == null || seen.add(r.fingerprint!)) r,
            ].take(30).toList();
          });

  Future<void> removeRecent(String uri) => (db.delete(db.recents)..where((r) => r.uri.equals(uri))).go();

  Future<void> clearRecents() async {
    final List<String> uris = <String>[for (final Recent r in await db.select(db.recents).get()) r.uri];
    await db.delete(db.recents).go();
    await db.update(db.documents).write(const DocumentsCompanion(openedAt: Value<DateTime?>(null)));
    await _releaseUnused(uris);
  }

  // ---------------------------------------------------------------- annotations

  Stream<List<Annotation>> watchAnnotations(String fingerprint) =>
      (db.select(db.annotations)
            ..where((a) => a.fingerprint.equals(fingerprint))
            ..orderBy(<OrderClauseGenerator<$AnnotationsTable>>[(a) => OrderingTerm.asc(a.progress)]))
          .watch();

  /// Every annotation with its document, newest first (the Notes tab).
  Stream<List<(Annotation, Document?)>> watchAllAnnotations() {
    final JoinedSelectStatement<HasResultSet, dynamic> q = db.select(db.annotations).join(<Join<HasResultSet, dynamic>>[
      leftOuterJoin(db.documents, db.documents.fingerprint.equalsExp(db.annotations.fingerprint)),
    ])..orderBy(<OrderingTerm>[OrderingTerm.desc(db.annotations.createdAt)]);
    return q.watch().map(
      (List<TypedResult> rows) => <(Annotation, Document?)>[
        for (final TypedResult r in rows) (r.readTable(db.annotations), r.readTableOrNull(db.documents)),
      ],
    );
  }

  Future<int> addAnnotation(AnnotationsCompanion a) => db.into(db.annotations).insert(a);

  Future<void> updateAnnotation(int id, {int? color, String? note, bool clearNote = false}) =>
      (db.update(db.annotations)..where((a) => a.id.equals(id))).write(
        AnnotationsCompanion(
          color: color == null ? const Value<int?>.absent() : Value<int?>(color),
          note: clearNote
              ? const Value<String?>(null)
              : (note == null ? const Value<String?>.absent() : Value<String?>(note)),
        ),
      );

  Future<void> deleteAnnotation(int id) => (db.delete(db.annotations)..where((a) => a.id.equals(id))).go();

  Future<void> restoreAnnotation(Annotation a) => db.into(db.annotations).insertOnConflictUpdate(a);
}
