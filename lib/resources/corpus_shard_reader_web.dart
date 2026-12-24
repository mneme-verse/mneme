// coverage:ignore-file
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:mneme/resources/corpus_shard_types.dart';

/// Reads `shard_poems` and `shard_passages` from decompressed SQLite shard
/// bytes on web using `WasmDatabase`.
Future<ShardPayload> readShardPayloadBytes(
  Uint8List dbBytes, {
  required String shardKey,
}) async {
  final safeKey = shardKey.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
  final result = await WasmDatabase.open(
    databaseName: 'shard_tmp_$safeKey',
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
    initializeDatabase: () async => dbBytes,
  );
  final executor = result.resolvedExecutor;
  try {
    await executor.ensureOpen(_ShardExecutorUser());
    final poemRows = await executor.runSelect(
      'SELECT poem_key, body FROM shard_poems',
      const [],
    );
    final passageRows = await executor.runSelect(
      'SELECT poem_key, start_token, end_token, search_text '
      'FROM shard_passages',
      const [],
    );
    return ShardPayload(
      poemBodies: [
        for (final row in poemRows)
          (
            poemKey: row['poem_key']! as String,
            body: row['body']! as String,
          ),
      ],
      passages: [
        for (final row in passageRows)
          (
            poemKey: row['poem_key']! as String,
            startToken: row['start_token']! as int,
            endToken: row['end_token']! as int,
            searchText: row['search_text']! as String,
          ),
      ],
    );
  } finally {
    await executor.close();
  }
}

class _ShardExecutorUser extends QueryExecutorUser {
  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
