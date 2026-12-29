import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mneme/recitation/passage_builder.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:sqlite3/sqlite3.dart';

/// Reads `shard_poems` and, when [includePassages] is true, reads
/// `shard_passages` if present or derives passages client-side from
/// `shard_poems` using a temporary file inside an isolate.
Future<ShardPayload> readShardPayloadBytes(
  Uint8List dbBytes, {
  required String shardKey,
  bool includePassages = true,
}) {
  final copy = Uint8List.fromList(dbBytes);
  return Isolate.run(() async {
    final tempDir = Directory.systemTemp.createTempSync('mneme-shard-');
    final tempFile = File('${tempDir.path}/shard.db');
    try {
      tempFile.writeAsBytesSync(copy, flush: true);
      final db = sqlite3.open(tempFile.path, mode: OpenMode.readOnly);
      try {
        final poemBodies = <({String poemKey, String body})>[];
        for (final row in db.select('SELECT poem_key, body FROM shard_poems')) {
          poemBodies.add((
            poemKey: row['poem_key'] as String,
            body: row['body'] as String,
          ));
        }
        final passages = <RecitationPassageRow>[];
        if (includePassages) {
          final hasPassagesTable = db
              .select(
                'SELECT 1 FROM sqlite_master '
                "WHERE type = 'table' AND name = 'shard_passages' LIMIT 1",
              )
              .isNotEmpty;
          if (hasPassagesTable) {
            for (final row in db.select(
              'SELECT poem_key, start_token, end_token, search_text '
              'FROM shard_passages',
            )) {
              passages.add((
                poemKey: row['poem_key'] as String,
                startToken: row['start_token'] as int,
                endToken: row['end_token'] as int,
                searchText: row['search_text'] as String,
              ));
            }
          } else {
            passages.addAll(buildPassagesForPoems(poemBodies));
          }
        }
        return ShardPayload(poemBodies: poemBodies, passages: passages);
      } finally {
        db.close();
      }
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}

/// Reads a shard in a single isolate pass on native platforms, returning
/// `priorityBody` immediately alongside a zero-cost `readAll` thunk.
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
}) async {
  final payload = await readShardPayloadBytes(
    dbBytes,
    shardKey: shardKey,
    includePassages: includePassages,
  );
  String? priorityBody;
  if (priorityPoemKey.isNotEmpty) {
    for (final entry in payload.poemBodies) {
      if (entry.poemKey == priorityPoemKey) {
        priorityBody = entry.body;
        break;
      }
    }
  }
  return (
    priorityBody: priorityBody,
    readAll: () async => payload,
    dispose: () async {},
  );
}
