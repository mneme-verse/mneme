import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

class _FakeShardLoader implements CorpusShardLoader {
  _FakeShardLoader(this.shards);

  final Map<String, ShardPayload> shards;
  final List<String> requested = [];

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    final key = '$language/$shardId';
    requested.add(key);
    return shards[key];
  }
}

class _FakeProgressiveShardLoader implements ProgressiveShardLoader {
  _FakeProgressiveShardLoader(
    this.shards, {
    this.readGate,
  });

  final Map<String, ShardPayload> shards;
  final Completer<void>? readGate;
  final List<String> cleaned = [];

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => shards['$language/$shardId'];

  @override
  Future<FastShardHandle?> openShardForPoem({
    required String language,
    required String shardId,
    required String priorityPoemKey,
    bool includePassages = true,
  }) async {
    final key = '$language/$shardId';
    final payload = shards[key];
    if (payload == null) return null;
    String? priorityBody;
    for (final entry in payload.poemBodies) {
      if (entry.poemKey == priorityPoemKey) {
        priorityBody = entry.body;
        break;
      }
    }
    return FastShardHandle(
      priorityBody: priorityBody,
      readRemaining: () async {
        if (readGate != null) await readGate!.future;
        return ShardPayload(
          poemBodies: payload.poemBodies,
          passages: includePassages ? payload.passages : const [],
        );
      },
      cleanupRawCache: () async {
        cleaned.add(key);
      },
      dispose: () async {},
    );
  }

  @override
  Future<void> cleanupShardCache({
    required String language,
    required String shardId,
  }) async {
    cleaned.add('$language/$shardId');
  }
}

void main() {
  group('Schema v3 migration and shard merging', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('mneme-v3-');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('migrates v2 database non-destructively to v3', () async {
      final file = File(p.join(tempDir.path, 'ru.db'));
      sqlite3.open(file.path)
        ..execute('''
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            body TEXT NOT NULL,
            year INTEGER,
            alt_titles TEXT,
            poem_key TEXT NOT NULL UNIQUE,
            language TEXT NOT NULL,
            content_hash TEXT NOT NULL
          )
        ''')
        ..execute('''
          CREATE TABLE authors (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            poem_count INTEGER NOT NULL DEFAULT 0
          )
        ''')
        ..execute('''
          CREATE TABLE poem_authors (
            poem_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL,
            PRIMARY KEY (poem_id, author_id)
          )
        ''')
        ..execute('''
          CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''')
        ..execute('''
          CREATE TABLE poem_passages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            poem_id INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            search_text TEXT NOT NULL
          )
        ''')
        ..execute(
          'INSERT INTO poems (title, author_names, body, poem_key, language, '
          "content_hash) VALUES ('Old title', 'Author', 'Old body', 'ru:1', "
          "'ru', '${'a' * 64}')",
        )
        ..execute('PRAGMA user_version = 2')
        ..close();

      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);

      final poems = await db.select(db.poems).get();
      expect(poems, hasLength(1));
      expect(poems.single.poemKey, 'ru:1');
      expect(poems.single.shardId, isNull);
      expect(poems.single.bodyDownloaded, isTrue);
      expect(poems.single.popularity, isNull);

      final version = (await db.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version');
      expect(version, corpusSchemaVersion);
    });

    test('migrates v3 database non-destructively to v4', () async {
      final file = File(p.join(tempDir.path, 'en.db'));
      sqlite3.open(file.path)
        ..execute('''
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            body TEXT NOT NULL,
            year TEXT,
            alt_titles TEXT,
            poem_key TEXT NOT NULL UNIQUE,
            language TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            shard_id TEXT,
            body_downloaded INTEGER NOT NULL DEFAULT 1
          )
        ''')
        ..execute('''
          CREATE TABLE authors (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            poem_count INTEGER NOT NULL DEFAULT 0
          )
        ''')
        ..execute('''
          CREATE TABLE poem_authors (
            poem_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL,
            PRIMARY KEY (poem_id, author_id)
          )
        ''')
        ..execute('''
          CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''')
        ..execute('''
          CREATE TABLE poem_passages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            poem_id INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            search_text TEXT NOT NULL
          )
        ''')
        ..execute(
          'INSERT INTO authors (id, name, poem_count) '
          "VALUES (1, 'Poe', 1)",
        )
        ..execute(
          'INSERT INTO poems (title, author_names, body, poem_key, language, '
          "content_hash, shard_id, body_downloaded) VALUES ('Raven', 'Poe', "
          "'Nevermore', 'en:1', 'en', '${'b' * 64}', 'b001', 1)",
        )
        ..execute('PRAGMA user_version = 3')
        ..close();

      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);

      final poems = await db.select(db.poems).get();
      final authors = await db.select(db.authors).get();
      expect(poems.single.poemKey, 'en:1');
      expect(poems.single.popularity, isNull);
      expect(authors.single.name, 'Poe');
      expect(authors.single.popularity, isNull);

      final version = (await db.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version');
      expect(version, corpusSchemaVersion);
    });

    test('migrates v6 database non-destructively to v7', () async {
      final file = File(p.join(tempDir.path, 'v6.db'));
      sqlite3.open(file.path)
        ..execute('''
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            body TEXT NOT NULL,
            year TEXT,
            alt_titles TEXT,
            poem_key TEXT NOT NULL UNIQUE,
            language TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            shard_id TEXT,
            body_downloaded INTEGER NOT NULL DEFAULT 1,
            first_line TEXT,
            popularity INTEGER,
            poetree_id INTEGER
          )
        ''')
        ..execute('''
          CREATE TABLE authors (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            poem_count INTEGER NOT NULL DEFAULT 0,
            popularity INTEGER
          )
        ''')
        ..execute('''
          CREATE TABLE poem_authors (
            poem_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL,
            PRIMARY KEY (poem_id, author_id)
          )
        ''')
        ..execute('''
          CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''')
        ..execute('''
          CREATE TABLE poem_passages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            poem_id INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            search_text TEXT NOT NULL
          )
        ''')
        ..execute(
          'INSERT INTO poems (title, author_names, body, poem_key, language, '
          'content_hash, shard_id, body_downloaded, poetree_id) VALUES '
          "('Remote', 'Author', '', 'ru:v6', 'ru', '${'c' * 64}', 'b001', 0, "
          '123)',
        )
        ..execute('PRAGMA user_version = 6')
        ..close();

      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);

      final before = (await db.select(db.poems).get()).single;
      expect(before.poemKey, 'ru:v6');
      expect(before.poetreeId, 123);
      expect(before.lineCount, isNull);
      expect(before.bodyDownloaded, isFalse);

      final version = (await db.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version');
      expect(version, corpusSchemaVersion);

      await db.customStatement(
        'CREATE VIRTUAL TABLE poems_fts USING fts5( '
        'title, author_names, body, alt_titles, first_line, '
        "content='poems', content_rowid='id')",
      );
      await db.customStatement(
        "INSERT INTO poems_fts(poems_fts) VALUES('rebuild')",
      );
      await db.createFtsTriggers();
      await db.mergeShardData(
        poemBodies: const [
          (poemKey: 'ru:v6', body: 'Line 1\n\nLine 2\nLine 3'),
        ],
        passages: const [],
        includePassages: false,
      );

      final after = (await db.select(db.poems).get()).single;
      expect(after.bodyDownloaded, isTrue);
      expect(after.lineCount, 3);
    });

    test(
      'mergeShardData updates poems_fts and replaces external-content '
      'passages_fts safely',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Pushkin', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          {
            'id': 10,
            'title': 'Winter Morning',
            'author_names': 'Pushkin',
            'body': '',
            'year': 1829,
            'alt_titles': null,
            'poemKey': 'ru:10',
            'language': 'ru',
            'contentHash': 'b' * 64,
            'shard_id': 'a1',
            'body_downloaded': 0,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 10, 'author_id': 1},
        ]);
        // Seed an old passage to verify external-content delete command works.
        await db.batchInsertPassages([
          {
            'poem_id': 10,
            'start_token': 0,
            'end_token': 2,
            'search_text': 'stale passage',
          },
        ]);
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );

        await db.mergeShardData(
          poemBodies: const [(poemKey: 'ru:10', body: 'Frost and sun')],
          passages: const [
            (
              poemKey: 'ru:10',
              startToken: 0,
              endToken: 3,
              searchText: 'frost and sun',
            ),
          ],
        );

        final poem = (await db.select(db.poems).get()).single;
        expect(poem.body, 'Frost and sun');
        expect(poem.bodyDownloaded, isTrue);

        final staleHits = await db
            .customSelect(
              "SELECT rowid FROM passages_fts WHERE passages_fts MATCH 'stale'",
            )
            .get();
        expect(staleHits, isEmpty);

        final newHits = await db
            .customSelect(
              "SELECT rowid FROM passages_fts WHERE passages_fts MATCH 'frost'",
            )
            .get();
        expect(newHits, hasLength(1));

        final bodyHits = await db
            .customSelect(
              "SELECT rowid FROM poems_fts WHERE poems_fts MATCH 'frost*'",
            )
            .get();
        expect(bodyHits, hasLength(1));
      },
    );

    test(
      'PoetryRepository supports L2 FTS, hybrid RRF, shard loading, and stats',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Author A', 'poem_count': 2},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Alpha Poem',
            'author_names': 'Author A',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'en:1',
            'language': 'en',
            'contentHash': 'c' * 64,
            'shard_id': 'a1',
            'body_downloaded': 0,
          },
          {
            'id': 2,
            'title': 'Beta Poem',
            'author_names': 'Author A',
            'body': 'Moonlight sea',
            'year': null,
            'alt_titles': null,
            'poemKey': 'en:2',
            'language': 'en',
            'contentHash': 'd' * 64,
            'shard_id': 'a1',
            'body_downloaded': 1,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
        ]);

        // Build L2 standalone FTS database covering both poems' full bodies.
        final ftsRaw = sqlite3.openInMemory()
          ..execute(
            'CREATE TABLE poems_index (poem_id INTEGER PRIMARY KEY, '
            'poem_key TEXT NOT NULL, title TEXT NOT NULL, '
            'author_names TEXT NOT NULL, year INTEGER, alt_titles TEXT, '
            'shard_id TEXT, content_hash TEXT NOT NULL)',
          )
          ..execute('''
            CREATE VIRTUAL TABLE poems_fts USING fts5(
              title, author_names, body, alt_titles,
              prefix='2 3', tokenize='unicode61 remove_diacritics 2'
            )
          ''')
          ..execute('''
            CREATE TABLE poem_passages (
              id INTEGER PRIMARY KEY,
              poem_id INTEGER NOT NULL,
              poem_key TEXT NOT NULL,
              start_token INTEGER NOT NULL,
              end_token INTEGER NOT NULL,
              search_text TEXT NOT NULL
            )
          ''')
          ..execute('''
            CREATE VIRTUAL TABLE passages_fts USING fts5(
              search_text, content='poem_passages', content_rowid='id'
            )
          ''')
          ..execute(
            "INSERT INTO poems_index VALUES (1, 'en:1', 'Alpha Poem', "
            "'Author A', NULL, NULL, 'a1', '${'c' * 64}')",
          )
          ..execute(
            'INSERT INTO poems_fts (rowid, title, author_names, body, '
            "alt_titles) VALUES (1, 'Alpha Poem', 'Author A', 'Ocean waves', "
            'NULL)',
          )
          ..execute(
            "INSERT INTO poems_index VALUES (2, 'en:2', 'Beta Poem', "
            "'Author A', NULL, NULL, 'a1', '${'d' * 64}')",
          )
          ..execute(
            'INSERT INTO poems_fts (rowid, title, author_names, body, '
            "alt_titles) VALUES (2, 'Beta Poem', 'Author A', 'Moonlight sea', "
            'NULL)',
          )
          ..execute(
            "INSERT INTO poem_passages VALUES (1, 1, 'en:1', 0, 2, "
            "'ocean waves')",
          )
          ..execute(
            'INSERT INTO passages_fts (rowid, search_text) VALUES (1, '
            "'ocean waves')",
          );
        final ftsDb = SqliteFtsDatabase(ftsRaw);
        addTearDown(ftsDb.close);

        // Build tiny semantic model + vector index pointing "ocean" -> en:1.
        final weights = Int8List(32);
        weights[0] = 100;
        final modelBytes = StaticEmbedder.encodeBytes(
          vocab: ['ocean'],
          dims: 32,
          scales: Float32List.fromList([0.01]),
          weights: weights,
        );
        final vec1 = Float32List(32)..[0] = 1.0;
        final vec2 = Float32List(32)..[1] = 1.0;
        final indexBytes = VectorIndex.encode(
          entries: [
            (poemKey: 'en:1', vector: vec1),
            (poemKey: 'en:2', vector: vec2),
          ],
          dims: 32,
        );
        final files = <String, Uint8List>{
          defaultEmbeddingModelId: modelBytes,
          vectorIndexFileFor('en'): indexBytes,
        };
        final semantic = SemanticSearchService(
          isModulePresent: files.containsKey,
          readModuleBytes: (id) async => files[id],
        );
        final shardLoader = _FakeShardLoader({
          'en/a1': const ShardPayload(
            poemBodies: [(poemKey: 'en:1', body: 'Ocean waves crash')],
            passages: [
              (
                poemKey: 'en:1',
                startToken: 0,
                endToken: 3,
                searchText: 'ocean waves crash',
              ),
            ],
          ),
        });

        final lexicalOnlyRepo = PoetryRepository(
          db,
          language: 'en',
          ftsDatabases: {'en': ftsDb},
        );
        // Safe FTS5 sanitization quotes "NOT" literally instead of throwing.
        expect(
          await lexicalOnlyRepo.searchPoems('ocean NOT beta', ['en']),
          isEmpty,
        );

        final repo = PoetryRepository(
          db,
          language: 'en',
          ftsDatabases: {'en': ftsDb},
          semanticSearch: semantic,
          shardLoader: shardLoader,
        );

        // Hybrid search finds en:1 even though catalog body is empty.
        final oceanHits = await repo.searchPoems('ocean!', ['en']);
        expect(oceanHits.first.poemKey, 'en:1');

        final passageHits = await repo.findCandidatePassages(
          ['ocean', 'waves'],
          language: 'en',
        );
        expect(passageHits.single.poemKey, 'en:1');

        expect(await repo.downloadStats(language: 'en'), (
          downloaded: 1,
          total: 2,
        ));
        expect(await repo.authorDownloadStats('Author A', language: 'en'), (
          downloaded: 1,
          total: 2,
        ));

        // On-demand shard download hydrates en:1 body and passages.
        final loaded = await repo.ensurePoemBodyLoaded(oceanHits.first);
        expect(loaded!.bodyDownloaded, isTrue);
        expect(loaded.body, 'Ocean waves crash');
        expect(shardLoader.requested, ['en/a1']);

        expect(await repo.downloadStats(language: 'en'), (
          downloaded: 2,
          total: 2,
        ));
        expect(await repo.downloadAuthorPoems('Author A', language: 'en'), 0);
      },
    );

    test(
      'migrates v3 database non-destructively to v4 and rebuilds FTS',
      () async {
        final file = File(p.join(tempDir.path, 'ru_v3.db'));
        sqlite3.open(file.path)
          ..execute('''
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            body TEXT NOT NULL,
            year INTEGER,
            alt_titles TEXT,
            poem_key TEXT NOT NULL UNIQUE,
            language TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            shard_id TEXT,
            body_downloaded INTEGER NOT NULL DEFAULT 1
          )
        ''')
          ..execute('''
          CREATE TABLE authors (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            poem_count INTEGER NOT NULL DEFAULT 0
          )
        ''')
          ..execute('''
          CREATE TABLE poem_authors (
            poem_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL,
            PRIMARY KEY (poem_id, author_id)
          )
        ''')
          ..execute('''
          CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''')
          ..execute('''
          CREATE TABLE poem_passages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            poem_id INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            search_text TEXT NOT NULL
          )
        ''')
          ..execute(
            'CREATE VIRTUAL TABLE poems_fts USING fts5( '
            'title, author_names, body, alt_titles, '
            "content='poems', content_rowid='id', prefix='2 3', "
            "tokenize='unicode61 remove_diacritics 2')",
          )
          ..execute(
            'INSERT INTO poems (title, author_names, body, poem_key, language, '
            "content_hash, body_downloaded) VALUES ('Winter', 'Pushkin', "
            "'Frost and sun', 'ru:1', 'ru', '${'a' * 64}', 1)",
          )
          ..execute('PRAGMA user_version = 3')
          ..close();

        final db = AppDatabase(NativeDatabase(file));
        addTearDown(db.close);

        final poems = await db.select(db.poems).get();
        expect(poems, hasLength(1));
        expect(poems.single.poemKey, 'ru:1');
        expect(poems.single.firstLine, isNull);
        expect(poems.single.poetreeId, isNull);

        final version =
            (await db.customSelect('PRAGMA user_version').getSingle())
                .read<int>('user_version');
        expect(version, corpusSchemaVersion);

        final ftsCols = await db
            .customSelect('PRAGMA table_info(poems_fts)')
            .get();
        expect(
          ftsCols.map((r) => r.read<String>('name')),
          contains('first_line'),
        );

        final repo = PoetryRepository(db);
        final hits = await repo.searchPoems('frost', ['ru']);
        expect(hits.single.poemKey, 'ru:1');
      },
    );

    test(
      'PoetryRepository indexes first_line in L0 catalog and supports v4 5-col '
      'L2 FTS BM25 ranking',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Author A', 'poem_count': 2},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Alpha',
            'author_names': 'Author A',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'en:1',
            'language': 'en',
            'contentHash': 'a' * 64,
            'shard_id': 'a1',
            'body_downloaded': 0,
            'first_line': 'Nightingale sings at dawn',
          },
          {
            'id': 2,
            'title': 'Beta',
            'author_names': 'Author A',
            'body': 'Filler line\nFiller line\nAnd then a nightingale flew',
            'year': null,
            'alt_titles': null,
            'poemKey': 'en:2',
            'language': 'en',
            'contentHash': 'b' * 64,
            'shard_id': 'a1',
            'body_downloaded': 1,
            'first_line': 'Filler line',
          },
        ]);

        // Local catalog FTS search finds en:1 (empty body) and ranks it above
        // en:2 (mid-body match) because first_line has BM25 weight 8.0 vs 1.0.
        final localRepo = PoetryRepository(db, language: 'en');
        final localHits = await localRepo.searchPoems('nightingale', ['en']);
        expect(localHits.map((p) => p.poemKey).toList(), ['en:1', 'en:2']);

        // 5-column L2 FTS DB also ranks first_line match above body match.
        final ftsRaw = sqlite3.openInMemory()
          ..execute(
            'CREATE TABLE poems_index (poem_id INTEGER PRIMARY KEY, '
            'poem_key TEXT NOT NULL, title TEXT NOT NULL, '
            'author_names TEXT NOT NULL, year INTEGER, alt_titles TEXT, '
            'shard_id TEXT, content_hash TEXT NOT NULL, first_line TEXT)',
          )
          ..execute('''
            CREATE VIRTUAL TABLE poems_fts USING fts5(
              title, author_names, body, alt_titles, first_line,
              prefix='2 3', tokenize='unicode61 remove_diacritics 2'
            )
          ''')
          ..execute(
            "INSERT INTO poems_index VALUES (1, 'en:1', 'Alpha', 'Author A', "
            "NULL, NULL, 'a1', '${'a' * 64}', 'Nightingale sings at dawn')",
          )
          ..execute(
            'INSERT INTO poems_fts (rowid, title, author_names, body, '
            "alt_titles, first_line) VALUES (1, 'Alpha', 'Author A', "
            "'Nightingale sings at dawn', NULL, 'Nightingale sings at dawn')",
          )
          ..execute(
            "INSERT INTO poems_index VALUES (2, 'en:2', 'Beta', 'Author A', "
            "NULL, NULL, 'a1', '${'b' * 64}', 'Filler line')",
          )
          ..execute(
            'INSERT INTO poems_fts (rowid, title, author_names, body, '
            "alt_titles, first_line) VALUES (2, 'Beta', 'Author A', "
            "'Filler line one two three four five six seven eight "
            "nightingale', NULL, 'Filler line')",
          );
        final ftsDb = SqliteFtsDatabase(ftsRaw);
        addTearDown(ftsDb.close);

        final ftsRepo = PoetryRepository(
          db,
          language: 'en',
          ftsDatabases: {'en': ftsDb},
        );
        final ftsHits = await ftsRepo.searchPoems('nightingale', ['en']);
        expect(ftsHits.map((p) => p.poemKey).toList(), ['en:1', 'en:2']);
      },
    );

    test(
      'mergeShardData batches and chunks updates while keeping FTS5 consistent',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertPoems([
          for (var i = 1; i <= 95; i++)
            {
              'id': i,
              'title': 'Poem $i',
              'author_names': 'Yesenin',
              'body': '',
              'year': 1920,
              'alt_titles': null,
              'poemKey': 'ru:$i',
              'language': 'ru',
              'contentHash': 'a' * 64,
              'shard_id': 'a75',
              'body_downloaded': 0,
            },
        ]);

        final committedChunks = <int>[];
        await db.mergeShardData(
          poemBodies: [
            for (var i = 1; i <= 95; i++)
              (poemKey: 'ru:$i', body: 'Береза слово$i под окном'),
          ],
          passages: [
            for (var i = 1; i <= 95; i++)
              (
                poemKey: 'ru:$i',
                startToken: 0,
                endToken: 4,
                searchText: 'береза слово$i под окном',
              ),
          ],
          chunkSize: 30,
          chunkPause: const Duration(milliseconds: 1),
          onBodiesChunkCommitted: (keys) => committedChunks.add(keys.length),
        );

        expect(committedChunks, [30, 30, 30, 5]);
        final downloaded = await db
            .customSelect(
              'SELECT COUNT(*) AS cnt FROM poems WHERE body_downloaded = 1',
            )
            .getSingle();
        expect(downloaded.read<int>('cnt'), 95);

        final ftsHits = await db
            .customSelect(
              "SELECT rowid FROM poems_fts WHERE poems_fts MATCH 'слово95*'",
            )
            .get();
        expect(ftsHits.single.read<int>('rowid'), 95);

        final passageHits = await db
            .customSelect(
              'SELECT rowid FROM passages_fts '
              "WHERE passages_fts MATCH 'слово42'",
            )
            .get();
        expect(passageHits, hasLength(1));

        // Verify external-content FTS5 index integrity.
        await db.customStatement(
          "INSERT INTO poems_fts(poems_fts) VALUES('integrity-check')",
        );
      },
    );

    test(
      'mergeShardData skips passages when includePassages is false',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Birch',
            'author_names': 'Yesenin',
            'body': '',
            'year': 1913,
            'alt_titles': null,
            'poemKey': 'ru:1',
            'language': 'ru',
            'contentHash': 'a' * 64,
            'shard_id': 'a75',
            'body_downloaded': 0,
          },
        ]);

        await db.mergeShardData(
          poemBodies: const [(poemKey: 'ru:1', body: 'Белая береза')],
          passages: const [
            (
              poemKey: 'ru:1',
              startToken: 0,
              endToken: 2,
              searchText: 'белая береза',
            ),
          ],
          includePassages: false,
        );

        final poem = (await db.select(db.poems).get()).single;
        expect(poem.body, 'Белая береза');
        expect(poem.bodyDownloaded, isTrue);
        expect(await db.select(db.poemPassages).get(), isEmpty);
        final ftsHits = await db
            .customSelect(
              "SELECT rowid FROM poems_fts WHERE poems_fts MATCH 'берез*'",
            )
            .get();
        expect(ftsHits, hasLength(1));
      },
    );

    test(
      'PoetryRepository serves priority body before background merge finishes '
      'and cleans up raw shard cache afterward',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 75, 'name': 'Yesenin', 'poem_count': 2},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'First',
            'author_names': 'Yesenin',
            'body': '',
            'year': 1913,
            'alt_titles': null,
            'poemKey': 'ru:1',
            'language': 'ru',
            'contentHash': 'a' * 64,
            'shard_id': 'a75',
            'body_downloaded': 0,
          },
          {
            'id': 2,
            'title': 'Second',
            'author_names': 'Yesenin',
            'body': '',
            'year': 1914,
            'alt_titles': null,
            'poemKey': 'ru:2',
            'language': 'ru',
            'contentHash': 'b' * 64,
            'shard_id': 'a75',
            'body_downloaded': 0,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 75},
          {'poem_id': 2, 'author_id': 75},
        ]);

        final gate = Completer<void>();
        final loader = _FakeProgressiveShardLoader(
          const {
            'ru/a75': ShardPayload(
              poemBodies: [
                (poemKey: 'ru:1', body: 'First body'),
                (poemKey: 'ru:2', body: 'Second body'),
              ],
              passages: [
                (
                  poemKey: 'ru:1',
                  startToken: 0,
                  endToken: 2,
                  searchText: 'first body',
                ),
              ],
            ),
          },
          readGate: gate,
        );
        final repo = PoetryRepository(
          db,
          shardLoader: loader,
        );

        final firstCatalog = (await repo.getPoemByKey('ru:1', language: 'ru'))!;
        final loadedFirst = await repo.ensurePoemBodyLoaded(
          firstCatalog,
          language: 'ru',
        );
        expect(loadedFirst?.body, 'First body');
        expect(loadedFirst?.bodyDownloaded, isTrue);

        // Before background merge completes, raw cache is not cleaned yet,
        // DB row is still empty, and overlay reports accurate stats.
        expect(loader.cleaned, isEmpty);
        final rawRowBefore = await (db.select(
          db.poems,
        )..where((t) => t.id.equals(1))).getSingle();
        expect(rawRowBefore.bodyDownloaded, isFalse);
        expect(await repo.downloadStats(language: 'ru'), (
          downloaded: 1,
          total: 2,
        ));
        expect(await repo.authorDownloadStats('Yesenin', language: 'ru'), (
          downloaded: 1,
          total: 2,
        ));

        // Opening the second poem waits for overlay only, then completes.
        final secondCatalog = (await repo.getPoemByKey(
          'ru:2',
          language: 'ru',
        ))!;
        final secondFuture = repo.ensurePoemBodyLoaded(
          secondCatalog,
          language: 'ru',
        );
        gate.complete();
        final loadedSecond = await secondFuture;
        expect(loadedSecond?.body, 'Second body');
        expect(loadedSecond?.bodyDownloaded, isTrue);

        // After background merge commits, both rows are persisted and raw
        // shard cache is cleaned up.
        await repo.waitForPendingShardMerges();
        final rows = await db.select(db.poems).get();
        expect(rows.every((r) => r.bodyDownloaded), isTrue);
        expect(rows.firstWhere((r) => r.id == 1).body, 'First body');
        expect(rows.firstWhere((r) => r.id == 2).body, 'Second body');
        expect(loader.cleaned, ['ru/a75']);
        expect(await repo.downloadStats(language: 'ru'), (
          downloaded: 2,
          total: 2,
        ));
      },
    );

    test(
      'PoetryRepository covers overlay edge cases, error handling, and '
      'progressive author cleanup',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Poet', 'poem_count': 4},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'P1',
            'author_names': 'Poet',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:1',
            'language': 'ru',
            'contentHash': 'a' * 64,
            'shard_id': 's1',
            'body_downloaded': 0,
          },
          {
            'id': 2,
            'title': 'P2',
            'author_names': 'Poet',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:2',
            'language': 'ru',
            'contentHash': 'b' * 64,
            'shard_id': 's2',
            'body_downloaded': 0,
          },
          {
            'id': 3,
            'title': 'P3',
            'author_names': 'Poet',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:3',
            'language':
                'fr', // intentionally not in _databases -> languageOfPoem
            'contentHash': 'c' * 64,
            'shard_id': 's3',
            'body_downloaded': 0,
          },
          {
            'id': 4,
            'title': 'P4',
            'author_names': 'Poet',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:4',
            'language': 'ru',
            'contentHash': 'd' * 64,
            'shard_id': 's4',
            'body_downloaded': 0,
          },
          {
            'id': 5,
            'title': 'P5',
            'author_names': 'Other',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:5',
            'language': 'ru',
            'contentHash': 'e' * 64,
            'shard_id': 's5',
            'body_downloaded': 0,
          },
          {
            'id': 6,
            'title': 'P6',
            'author_names': 'Other',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:6',
            'language': 'ru',
            'contentHash': 'f' * 64,
            'shard_id': 's6',
            'body_downloaded': 0,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
          {'poem_id': 3, 'author_id': 1},
          {'poem_id': 4, 'author_id': 1},
        ]);

        // 1. Progressive loader with empty payload, throwing readRemaining,
        //    missing priority key, and concurrent openShardForPoem race.
        final s1Gate = Completer<void>();
        final s6ReadGate = Completer<void>();
        final s6SecondOpenStarted = Completer<void>();
        final s6ReleaseSecondOpen = Completer<void>();
        var s6OpenCalls = 0;
        final cleaned = <String>[];
        final progressive = _CallbackProgressiveLoader(
          onOpen: (lang, shardId, priorityKey) async {
            if (shardId == 's1') {
              return FastShardHandle(
                priorityBody: 'Body 1',
                readRemaining: () async {
                  await s1Gate.future;
                  return const ShardPayload(
                    poemBodies: [(poemKey: 'ru:1', body: 'Body 1')],
                    passages: [],
                  );
                },
                cleanupRawCache: () async => cleaned.add('$lang/$shardId'),
                dispose: () async {},
              );
            }
            if (shardId == 's2') {
              return FastShardHandle(
                priorityBody: null, // forces fallback wait & DB read
                readRemaining: () async => const ShardPayload(
                  poemBodies: [],
                  passages: [],
                ),
                cleanupRawCache: () async => cleaned.add('$lang/$shardId'),
                dispose: () async {},
              );
            }
            if (shardId == 's3') {
              return FastShardHandle(
                priorityBody: 'Body 3',
                readRemaining: () async => throw StateError('read boom'),
                cleanupRawCache: () async {},
                dispose: () async {},
              );
            }
            if (shardId == 's6') {
              s6OpenCalls++;
              if (s6OpenCalls == 2) {
                s6SecondOpenStarted.complete();
                await s6ReleaseSecondOpen.future;
              }
              return FastShardHandle(
                priorityBody: null,
                readRemaining: () async {
                  await s6ReadGate.future;
                  return const ShardPayload(
                    poemBodies: [(poemKey: 'ru:6', body: 'Body 6')],
                    passages: [],
                  );
                },
                cleanupRawCache: () async => cleaned.add('$lang/$shardId'),
                dispose: () async {},
              );
            }
            return null;
          },
          onLoad: (lang, shardId) async => const ShardPayload(
            poemBodies: [(poemKey: 'ru:4', body: 'Body 4')],
            passages: [],
          ),
          onCleanup: (lang, shardId) async => cleaned.add('$lang/$shardId'),
        );

        final repo = PoetryRepository(db, shardLoader: progressive);

        // Cached body + awaitMerge while s1 merge is still gated.
        final p1 = (await repo.getPoemByKey('ru:1', language: 'ru'))!;
        final firstRes = await repo.ensurePoemBodyLoaded(p1, language: 'ru');
        expect(firstRes?.body, 'Body 1');

        final cachedAwait = repo.ensurePoemBodyLoaded(
          p1,
          language: 'ru',
          awaitMerge: true,
        );
        // downloadAuthorPoems awaits in-flight merge for s1 and cleans up s4.
        final authorDl = repo.downloadAuthorPoems('Poet', language: 'ru');
        s1Gate.complete();
        expect((await cachedAwait)?.body, 'Body 1');
        await authorDl;
        expect(cleaned, contains('ru/s4'));

        // Missing priorityBody + empty payload returns poem cleanly.
        final p2 = (await repo.getPoemByKey('ru:2', language: 'ru'))!;
        expect(await repo.ensurePoemBodyLoaded(p2, language: 'ru'), isNotNull);

        // Concurrent openShardForPoem race hits existingOverlay branch and
        // _resolveAfterOverlay with awaitMerge: true.
        final p6 = (await repo.getPoemByKey('ru:6', language: 'ru'))!;
        final p6First = repo.ensurePoemBodyLoaded(p6, language: 'ru');
        final p6Second = repo.ensurePoemBodyLoaded(
          p6,
          language: 'ru',
          awaitMerge: true,
        );
        await Future<void>.delayed(Duration.zero);
        s6ReadGate.complete();
        if (!s6ReleaseSecondOpen.isCompleted) s6ReleaseSecondOpen.complete();
        final p6Results = await Future.wait([p6First, p6Second]);
        expect(p6Results[0]?.body, 'Body 6');
        expect(p6Results[1]?.body, 'Body 6');

        // Poem whose language isn't in _databases falls back to languageOfPoem
        // and covers readPayload throwing StateError.
        final p3 = (await repo.getPoemByKey('ru:3', language: 'ru'))!;
        final p3Loaded = await repo.ensurePoemBodyLoaded(p3);
        expect(p3Loaded?.body, 'Body 3');
        await repo.waitForPendingShardMerges();

        // Non-progressive loader where requested poemKey is missing from shard.
        final plainRepo = PoetryRepository(
          db,
          shardLoader: _FakeShardLoader(const {
            'ru/s5': ShardPayload(
              poemBodies: [(poemKey: 'ru:other', body: 'Other')],
              passages: [],
            ),
          }),
        );
        final p5 = (await plainRepo.getPoemByKey('ru:5', language: 'ru'))!;
        expect(
          await plainRepo.ensurePoemBodyLoaded(p5, language: 'ru'),
          isNotNull,
        );
        await plainRepo.waitForPendingShardMerges();

        // _resolveAfterOverlay fallback when overlay completes without the key.
        await db.batchInsertPoems([
          {
            'id': 7,
            'title': 'P7',
            'author_names': 'Other',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'ru:7',
            'language': 'ru',
            'contentHash': '0' * 64,
            'shard_id': 's7',
            'body_downloaded': 0,
          },
        ]);
        final s7Gate = Completer<void>();
        final s7Repo = PoetryRepository(
          db,
          shardLoader: _CallbackProgressiveLoader(
            onOpen: (lang, shardId, priorityKey) async => FastShardHandle(
              priorityBody: null,
              readRemaining: () async {
                await s7Gate.future;
                return const ShardPayload(
                  poemBodies: [(poemKey: 'ru:other7', body: 'Other 7')],
                  passages: [],
                );
              },
              cleanupRawCache: () async {},
              dispose: () async {},
            ),
            onLoad: (lang, shardId) async => null,
            onCleanup: (lang, shardId) async {},
          ),
        );
        final p7 = (await s7Repo.getPoemByKey('ru:7', language: 'ru'))!;
        final p7First = s7Repo.ensurePoemBodyLoaded(p7, language: 'ru');
        await Future<void>.delayed(Duration.zero);
        final p7Second = s7Repo.ensurePoemBodyLoaded(p7, language: 'ru');
        s7Gate.complete();
        expect(await Future.wait([p7First, p7Second]), hasLength(2));
        await s7Repo.waitForPendingShardMerges();
      },
    );
  });
}

class _CallbackProgressiveLoader implements ProgressiveShardLoader {
  _CallbackProgressiveLoader({
    required this.onOpen,
    required this.onLoad,
    required this.onCleanup,
  });

  final Future<FastShardHandle?> Function(
    String language,
    String shardId,
    String priorityPoemKey,
  )
  onOpen;
  final Future<ShardPayload?> Function(String language, String shardId) onLoad;
  final Future<void> Function(String language, String shardId) onCleanup;

  @override
  Future<FastShardHandle?> openShardForPoem({
    required String language,
    required String shardId,
    required String priorityPoemKey,
    bool includePassages = true,
  }) => onOpen(language, shardId, priorityPoemKey);

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) => onLoad(language, shardId);

  @override
  Future<void> cleanupShardCache({
    required String language,
    required String shardId,
  }) => onCleanup(language, shardId);
}
