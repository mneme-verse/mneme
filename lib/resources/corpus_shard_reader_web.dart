// coverage:ignore-file
import 'dart:typed_data';

import 'package:mneme/recitation/passage_builder.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:sqlite3/wasm.dart';

const _vfsName = 'mneme-shard-ro';
Future<({WasmSqlite3 sqlite3, _ReadOnlyBytesVfs vfs})>? _runtimeFuture;
var _shardSeq = 0;

Future<({WasmSqlite3 sqlite3, _ReadOnlyBytesVfs vfs})> _ensureRuntime() {
  return _runtimeFuture ??= () async {
    final sqlite3 = await WasmSqlite3.loadFromUrl(Uri.parse('sqlite3.wasm'));
    final vfs = _ReadOnlyBytesVfs();
    sqlite3.registerVirtualFileSystem(vfs);
    return (sqlite3: sqlite3, vfs: vfs);
  }();
}

/// Reads `shard_poems` and optionally `shard_passages` from decompressed
/// SQLite shard bytes on web using a cached in-memory `WasmSqlite3` runtime
/// (no `drift_worker.js` spawn or persistent OPFS/IndexedDB `shard_tmp_*`).
Future<ShardPayload> readShardPayloadBytes(
  Uint8List dbBytes, {
  required String shardKey,
  bool includePassages = true,
}) async {
  final handle = await openShardBytesForPoem(
    dbBytes,
    shardKey: shardKey,
    priorityPoemKey: '',
    includePassages: includePassages,
    skipPriorityLookup: true,
  );
  return handle.readAll();
}

/// Opens decompressed SQLite shard bytes in memory, queries [priorityPoemKey]
/// immediately (~1-3 ms), and defers reading all remaining rows to `readAll`.
Future<
  ({
    String? priorityBody,
    Future<ShardPayload> Function() readAll,
    Future<void> Function() dispose,
  })
>
openShardBytesForPoem(
  Uint8List dbBytes, {
  required String shardKey,
  required String priorityPoemKey,
  bool includePassages = true,
  bool skipPriorityLookup = false,
}) async {
  final runtime = await _ensureRuntime();
  final safeKey = shardKey.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
  final filePath = '/shard_${safeKey}_${_shardSeq++}.db';
  runtime.vfs.put(filePath, dbBytes);

  CommonDatabase? db;
  var closed = false;

  Future<void> dispose() async {
    if (closed) return;
    closed = true;
    try {
      db?.close();
    } finally {
      db = null;
      runtime.vfs.remove(filePath);
    }
  }

  try {
    final openedDb = runtime.sqlite3.open(
      filePath,
      vfs: _vfsName,
      mode: OpenMode.readOnly,
    );
    db = openedDb;

    String? priorityBody;
    if (!skipPriorityLookup && priorityPoemKey.isNotEmpty) {
      final rows = openedDb.select(
        'SELECT body FROM shard_poems WHERE poem_key = ? LIMIT 1',
        [priorityPoemKey],
      );
      if (rows.isNotEmpty) {
        priorityBody = rows.first['body'] as String?;
      }
    }

    ShardPayload? cachedPayload;
    Future<ShardPayload> readAll() async {
      final existing = cachedPayload;
      if (existing != null) return existing;
      final activeDb = db;
      if (activeDb == null || closed) {
        return const ShardPayload(poemBodies: [], passages: []);
      }
      try {
        final poemRows = activeDb.select(
          'SELECT poem_key, body FROM shard_poems',
        );
        final poemBodies = <({String poemKey, String body})>[
          for (final row in poemRows)
            (
              poemKey: row['poem_key']! as String,
              body: row['body']! as String,
            ),
        ];
        final passages = <RecitationPassageRow>[];
        if (includePassages) {
          final hasPassagesTable = activeDb
              .select(
                'SELECT 1 FROM sqlite_master '
                "WHERE type = 'table' AND name = 'shard_passages' LIMIT 1",
              )
              .isNotEmpty;
          if (hasPassagesTable) {
            for (final row in activeDb.select(
              'SELECT poem_key, start_token, end_token, search_text '
              'FROM shard_passages',
            )) {
              passages.add((
                poemKey: row['poem_key']! as String,
                startToken: row['start_token']! as int,
                endToken: row['end_token']! as int,
                searchText: row['search_text']! as String,
              ));
            }
          } else {
            passages.addAll(buildPassagesForPoems(poemBodies));
          }
        }
        final payload = ShardPayload(
          poemBodies: poemBodies,
          passages: passages,
        );
        cachedPayload = payload;
        return payload;
      } finally {
        await dispose();
      }
    }

    return (
      priorityBody: priorityBody,
      readAll: readAll,
      dispose: dispose,
    );
  } on Object {
    await dispose();
    rethrow;
  }
}

final class _ReadOnlyBytesVfs extends BaseVirtualFileSystem {
  _ReadOnlyBytesVfs() : super(name: _vfsName);

  final Map<String, Uint8List> _files = {};

  void put(String path, Uint8List bytes) {
    _files[path] = bytes;
  }

  void remove(String path) {
    _files.remove(path);
  }

  @override
  int xAccess(String path, int flags) => _files.containsKey(path) ? 1 : 0;

  @override
  void xDelete(String path, int syncDir) {
    _files.remove(path);
  }

  @override
  String xFullPathName(String path) => path.startsWith('/') ? path : '/$path';

  @override
  XOpenResult xOpen(Sqlite3Filename path, int flags) {
    final name = path.path;
    if (name == null || !_files.containsKey(name)) {
      throw const VfsException(SqlError.SQLITE_CANTOPEN);
    }
    return (
      outFlags: SqlFlag.SQLITE_OPEN_READONLY,
      file: _ReadOnlyBytesFile(_files[name]!),
    );
  }

  @override
  void xSleep(Duration duration) {}
}

class _ReadOnlyBytesFile extends BaseVfsFile {
  _ReadOnlyBytesFile(this._bytes);

  final Uint8List _bytes;
  int _lockMode = SqlFileLockingLevels.SQLITE_LOCK_NONE;

  @override
  int readInto(Uint8List buffer, int offset) {
    if (offset >= _bytes.length) return 0;
    final remaining = _bytes.length - offset;
    final count = buffer.length < remaining ? buffer.length : remaining;
    final slice = _bytes.buffer.asUint8List(
      _bytes.offsetInBytes + offset,
      count,
    );
    buffer.setRange(0, count, slice);
    return count;
  }

  @override
  int xCheckReservedLock() =>
      _lockMode >= SqlFileLockingLevels.SQLITE_LOCK_RESERVED ? 1 : 0;

  @override
  void xClose() {}

  @override
  int xFileSize() => _bytes.length;

  @override
  void xLock(int mode) {
    _lockMode = mode;
  }

  @override
  void xSync(int flags) {}

  @override
  void xTruncate(int size) {
    throw const VfsException(SqlError.SQLITE_READONLY);
  }

  @override
  void xUnlock(int mode) {
    _lockMode = mode;
  }

  @override
  void xWrite(Uint8List buffer, int fileOffset) {
    throw const VfsException(SqlError.SQLITE_READONLY);
  }
}
