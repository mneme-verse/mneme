import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:mneme/db/poem_length.dart';
import 'package:mneme/db/tables.dart';

part 'database.g.dart';

/// Minimum schema version that can migrate in place without deleting the file.
const minMigratableCorpusSchemaVersion = 2;

/// Corpus schema version. v3 adds `shard_id` and `body_downloaded` to `poems`
/// so catalog packs can be installed first and shards merged progressively.
/// v4 adds nullable `first_line` to `poems` and indexes it in `poems_fts` so
/// L0 catalogs can display and search opening lines without downloading poem
/// bodies. v5 adds nullable `popularity` to `poems` and `authors` for offline
/// Wikimedia pageview popularity ranking. v6 adds nullable `poetree_id` to
/// `poems` for direct PoeTree browser links. v7 adds nullable `line_count` to
/// `poems` so L0 catalogs can display and filter poem lengths without
/// downloading poem bodies. v8 introduces Zstandard (`.zst`) archive
/// compression, passage-free L1 shards, and catalog-primary modular releases
/// (SQLite tables are unchanged from v7). Upgrading from v2/v3/v4/v5/v6 runs
/// non-destructive `ALTER TABLE` statements (and rebuilds `poems_fts` for v4).
const corpusSchemaVersion = 8;

@DriftDatabase(tables: [Poems, Authors, PoemAuthors, Metadata, PoemPassages])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => corpusSchemaVersion;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (m) async {
        await m.createAll();
        await createSearchObjects();
      },
      onUpgrade: (m, from, to) async {
        if (from < 2) {
          // v1 lacks poem_key, language, content_hash, poem_passages and
          // the renamed FTS columns. Rebuilding is safe because every row
          // can be reinstalled from a signed corpus pack; migrating user
          // data is unnecessary (reviews live in the study database).
          for (final table in [
            'poems_fts',
            'passages_fts',
            'poem_passages',
            'poem_authors',
            'poems',
            'authors',
            'metadata',
          ]) {
            await customStatement('DROP TABLE IF EXISTS $table');
          }
          await m.createAll();
          await createSearchObjects();
          return;
        }
        if (from < 3) {
          await customStatement('ALTER TABLE poems ADD COLUMN shard_id TEXT');
          await customStatement(
            'ALTER TABLE poems '
            'ADD COLUMN body_downloaded INTEGER NOT NULL DEFAULT 1',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS poems_shard_id_idx ON poems (shard_id)',
          );
        }
        if (from < 4) {
          await customStatement('ALTER TABLE poems ADD COLUMN first_line TEXT');
          await customStatement('DROP TRIGGER IF EXISTS poems_ai');
          await customStatement('DROP TRIGGER IF EXISTS poems_ad');
          await customStatement('DROP TRIGGER IF EXISTS poems_au');
          await customStatement('DROP TABLE IF EXISTS poems_fts');
          await customStatement(
            // ignore: lines_longer_than_80_chars // SQL statement
            "CREATE VIRTUAL TABLE poems_fts USING fts5(title, author_names, body, alt_titles, first_line, content='poems', content_rowid='id', prefix='2 3', tokenize='unicode61 remove_diacritics 2')",
          );
          await customStatement(
            "INSERT INTO poems_fts(poems_fts) VALUES('rebuild')",
          );
          await createFtsTriggers();
        }
        if (from < 5) {
          await customStatement(
            'ALTER TABLE poems ADD COLUMN popularity INTEGER',
          );
          await customStatement(
            'ALTER TABLE authors ADD COLUMN popularity INTEGER',
          );
        }
        if (from < 6) {
          await customStatement(
            'ALTER TABLE poems ADD COLUMN poetree_id INTEGER',
          );
        }
        if (from < 7) {
          await customStatement(
            'ALTER TABLE poems ADD COLUMN line_count INTEGER',
          );
        }
      },
    );
  }

  /// Creates the FTS5 tables, the passage index and the sync triggers.
  Future<void> createSearchObjects() async {
    // External-content FTS5 table with prefix index for fast as-you-type
    // queries and full diacritic folding across all PoeTree languages.
    await customStatement(
      // ignore: lines_longer_than_80_chars // SQL statement
      "CREATE VIRTUAL TABLE poems_fts USING fts5(title, author_names, body, alt_titles, first_line, content='poems', content_rowid='id', prefix='2 3', tokenize='unicode61 remove_diacritics 2')",
    );

    await customStatement(
      'CREATE VIRTUAL TABLE passages_fts USING fts5(search_text, '
      "content='poem_passages', content_rowid='id')",
    );

    await customStatement(
      'CREATE INDEX poem_passages_poem_id_idx ON poem_passages (poem_id)',
    );

    await customStatement(
      'CREATE INDEX IF NOT EXISTS poems_shard_id_idx ON poems (shard_id)',
    );

    // Create triggers to keep FTS in sync
    await createFtsTriggers();
  }

  /// Create FTS triggers to keep the FTS index in sync with the poems table
  Future<void> createFtsTriggers() async {
    // Trigger for INSERT operations
    await customStatement('''
      CREATE TRIGGER poems_ai AFTER INSERT ON poems BEGIN
        INSERT INTO poems_fts (rowid, title, author_names, body, alt_titles, first_line) VALUES (new.id, new.title, new.author_names, new.body, new.alt_titles, new.first_line);
      END;
    ''');

    // Trigger for DELETE operations
    await customStatement('''
      CREATE TRIGGER poems_ad AFTER DELETE ON poems BEGIN
        INSERT INTO poems_fts (poems_fts, rowid, title, author_names, body, alt_titles, first_line) VALUES ('delete', old.id, old.title, old.author_names, old.body, old.alt_titles, old.first_line);
      END;
    ''');

    // Trigger for UPDATE operations
    await customStatement('''
      CREATE TRIGGER poems_au AFTER UPDATE ON poems BEGIN
        INSERT INTO poems_fts (poems_fts, rowid, title, author_names, body, alt_titles, first_line) VALUES ('delete', old.id, old.title, old.author_names, old.body, old.alt_titles, old.first_line);
        INSERT INTO poems_fts (rowid, title, author_names, body, alt_titles, first_line) VALUES (new.id, new.title, new.author_names, new.body, new.alt_titles, new.first_line);
      END;
    ''');
  }

  /// Bulk insert poems using JSON for performance
  Future<void> batchInsertPoems(List<Map<String, dynamic>> poems) async {
    if (poems.isEmpty) return;

    final jsonString = json.encode(poems);

    await customStatement(
      r'''
      INSERT INTO poems (
        id, title, author_names, body, year, alt_titles, poem_key, language,
        content_hash, shard_id, body_downloaded, first_line, popularity,
        poetree_id, line_count
      )
      SELECT
        json_extract(value, '$.id'),
        json_extract(value, '$.title'),
        json_extract(value, '$.author_names'),
        json_extract(value, '$.body'),
        json_extract(value, '$.year'),
        json_extract(value, '$.alt_titles'),
        json_extract(value, '$.poemKey'),
        json_extract(value, '$.language'),
        json_extract(value, '$.contentHash'),
        json_extract(value, '$.shard_id'),
        COALESCE(json_extract(value, '$.body_downloaded'), 1),
        json_extract(value, '$.first_line'),
        json_extract(value, '$.popularity'),
        json_extract(value, '$.poetree_id'),
        json_extract(value, '$.line_count')
      FROM json_each(?)
      ''',
      [jsonString],
    );
  }

  /// Bulk insert authors using JSON
  Future<void> batchInsertAuthors(List<Map<String, dynamic>> authors) async {
    if (authors.isEmpty) return;

    final jsonString = json.encode(authors);

    await customStatement(
      r'''
      INSERT INTO authors (id, name, poem_count, popularity)
      SELECT
        json_extract(value, '$.id'),
        json_extract(value, '$.name'),
        json_extract(value, '$.poem_count'),
        json_extract(value, '$.popularity')
      FROM json_each(?)
      ''',
      [jsonString],
    );
  }

  /// Bulk insert poem-author relations
  Future<void> batchInsertPoemAuthors(
    List<Map<String, dynamic>> relations,
  ) async {
    if (relations.isEmpty) return;

    final jsonString = json.encode(relations);

    await customStatement(
      r'''
      INSERT INTO poem_authors (poem_id, author_id)
      SELECT
        json_extract(value, '$.poem_id'),
        json_extract(value, '$.author_id')
      FROM json_each(?)
      ''',
      [jsonString],
    );
  }

  /// Bulk insert recitation passages
  Future<void> batchInsertPassages(
    List<Map<String, dynamic>> passages,
  ) async {
    if (passages.isEmpty) return;

    final jsonString = json.encode(passages);

    await customStatement(
      r'''
      INSERT INTO poem_passages (poem_id, start_token, end_token, search_text)
      SELECT
        json_extract(value, '$.poem_id'),
        json_extract(value, '$.start_token'),
        json_extract(value, '$.end_token'),
        json_extract(value, '$.search_text')
      FROM json_each(?)
      ''',
      [jsonString],
    );
  }

  /// Merges downloaded shard content (poem bodies and recitation passages)
  /// into this database using batched SQL updates.
  ///
  /// Updating `poems.body` fires the `poems_au` trigger so `poems_fts` stays in
  /// sync automatically. When [chunkSize] is positive, writes are split into
  /// short transactions (optionally pausing [chunkPause] between chunks) so
  /// web/UI queries stay responsive during background merges. When
  /// [includePassages] is `false`, `poem_passages` and `passages_fts` updates
  /// are skipped (used when an L2 standalone FTS index is installed).
  Future<void> mergeShardData({
    required List<({String poemKey, String body})> poemBodies,
    required List<
      ({String poemKey, int startToken, int endToken, String searchText})
    >
    passages,
    int? chunkSize,
    Duration chunkPause = Duration.zero,
    bool includePassages = true,
    void Function(List<String> persistedPoemKeys)? onBodiesChunkCommitted,
  }) async {
    if (poemBodies.isEmpty && (!includePassages || passages.isEmpty)) return;

    final keys = <String>{
      for (final entry in poemBodies) entry.poemKey,
      if (includePassages)
        for (final entry in passages) entry.poemKey,
    };
    if (keys.isEmpty) return;

    final keyToId = <String, int>{};
    final keyList = keys.toList();
    const lookupChunkSize = 400;
    for (var i = 0; i < keyList.length; i += lookupChunkSize) {
      final chunk = keyList.sublist(
        i,
        (i + lookupChunkSize).clamp(0, keyList.length),
      );
      final rows = await customSelect(
        'SELECT id, poem_key FROM poems '
        'WHERE poem_key IN (SELECT value FROM json_each(?))',
        variables: [Variable.withString(json.encode(chunk))],
      ).get();
      for (final row in rows) {
        keyToId[row.read<String>('poem_key')] = row.read<int>('id');
      }
    }

    final resolvedBodies = <({String poemKey, int id, String body})>[];
    final affectedPoemIds = <int>{};
    for (final entry in poemBodies) {
      final id = keyToId[entry.poemKey];
      if (id == null) continue;
      affectedPoemIds.add(id);
      resolvedBodies.add((
        poemKey: entry.poemKey,
        id: id,
        body: entry.body,
      ));
    }

    final passagesByPoemId = <int, List<Map<String, dynamic>>>{};
    if (includePassages) {
      for (final entry in passages) {
        final id = keyToId[entry.poemKey];
        if (id == null) continue;
        affectedPoemIds.add(id);
        passagesByPoemId.putIfAbsent(id, () => <Map<String, dynamic>>[]).add({
          'poem_id': id,
          'start_token': entry.startToken,
          'end_token': entry.endToken,
          'search_text': entry.searchText,
        });
      }
    }

    final effectiveChunkSize = (chunkSize != null && chunkSize > 0)
        ? chunkSize
        : affectedPoemIds.length;

    final useSingleTransaction =
        chunkSize == null ||
        chunkSize <= 0 ||
        (resolvedBodies.length <= effectiveChunkSize &&
            (!includePassages || affectedPoemIds.length <= effectiveChunkSize));

    Future<void> writeBodiesChunk(
      List<({String poemKey, int id, String body})> chunk,
    ) async {
      final payload = json.encode([
        for (final entry in chunk)
          {
            'id': entry.id,
            'body': entry.body,
            'line_count': countPoemLength(entry.body),
          },
      ]);
      await customStatement(
        'UPDATE poems '
        r"SET body = json_extract(j.value, '$.body'), "
        'body_downloaded = 1, '
        r"line_count = json_extract(j.value, '$.line_count') "
        'FROM json_each(?) AS j '
        r"WHERE poems.id = json_extract(j.value, '$.id')",
        [payload],
      );
    }

    Future<void> writePassagesChunk(List<int> idChunk) async {
      final idJson = json.encode(idChunk);
      await customStatement(
        'INSERT INTO passages_fts (passages_fts, rowid, search_text) '
        "SELECT 'delete', id, search_text FROM poem_passages "
        'WHERE poem_id IN (SELECT value FROM json_each(?))',
        [idJson],
      );
      await customStatement(
        'DELETE FROM poem_passages '
        'WHERE poem_id IN (SELECT value FROM json_each(?))',
        [idJson],
      );
      final chunkRows = <Map<String, dynamic>>[];
      for (final id in idChunk) {
        final rows = passagesByPoemId[id];
        if (rows != null) chunkRows.addAll(rows);
      }
      if (chunkRows.isNotEmpty) {
        await batchInsertPassages(chunkRows);
        await customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages '
          'WHERE poem_id IN (SELECT value FROM json_each(?))',
          [idJson],
        );
      }
    }

    if (useSingleTransaction) {
      await transaction(() async {
        if (resolvedBodies.isNotEmpty) {
          await writeBodiesChunk(resolvedBodies);
        }
        if (includePassages && affectedPoemIds.isNotEmpty) {
          await writePassagesChunk(affectedPoemIds.toList());
        }
      });
      if (resolvedBodies.isNotEmpty) {
        onBodiesChunkCommitted?.call([
          for (final entry in resolvedBodies) entry.poemKey,
        ]);
      }
      return;
    }

    for (var i = 0; i < resolvedBodies.length; i += effectiveChunkSize) {
      final end = (i + effectiveChunkSize).clamp(0, resolvedBodies.length);
      final chunk = resolvedBodies.sublist(i, end);
      await transaction(() => writeBodiesChunk(chunk));
      onBodiesChunkCommitted?.call([for (final entry in chunk) entry.poemKey]);
      final hasMore =
          end < resolvedBodies.length ||
          (includePassages && affectedPoemIds.isNotEmpty);
      if (hasMore && chunkPause > Duration.zero) {
        await Future<void>.delayed(chunkPause);
      }
    }

    if (includePassages && affectedPoemIds.isNotEmpty) {
      final idList = affectedPoemIds.toList();
      for (var i = 0; i < idList.length; i += effectiveChunkSize) {
        final end = (i + effectiveChunkSize).clamp(0, idList.length);
        final idChunk = idList.sublist(i, end);
        await transaction(() => writePassagesChunk(idChunk));
        if (end < idList.length && chunkPause > Duration.zero) {
          await Future<void>.delayed(chunkPause);
        }
      }
    }
  }
}
