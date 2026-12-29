import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../../tool/builder.dart';

void main() {
  late AppDatabase db;
  late PoetryRepository repository;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedDatabase(db, language: 'en');
    await buildPassages(db);
    await db.customStatement(
      'INSERT INTO passages_fts (rowid, search_text) '
      'SELECT id, search_text FROM poem_passages',
    );
    repository = PoetryRepository(db);
  });

  group('findCandidatePassages', () {
    test('finds the passage containing the recited words', () async {
      final candidates = await repository.findCandidatePassages(
        const ['once', 'upon', 'midnight'],
      );

      expect(candidates, isNotEmpty);
      final raven = candidates.first;
      expect(raven.poemId, 1);
      expect(raven.poemAuthorNames, 'Edgar Allan Poe');
      expect(raven.startToken, 0);
      expect(raven.poemBody, contains('midnight'));
    });

    test('returns no candidates for empty input without querying', () async {
      expect(await repository.findCandidatePassages(const []), isEmpty);
      expect(
        await repository.findCandidatePassages(const ['', '  ']),
        isEmpty,
      );
    });

    test('treats hostile input as literal text, never FTS syntax', () async {
      final injected = await repository.findCandidatePassages(
        const ['" OR "1"="1', 'midnight) OR (1=1'],
      );

      // Quoted literals match no passage; the query must not throw and must
      // not degenerate into returning the whole table.
      expect(injected, isEmpty);
    });

    test('respects the candidate limit', () async {
      final candidates = await repository.findCandidatePassages(
        const ['the'],
        limit: 1,
      );

      expect(candidates.length, lessThanOrEqualTo(1));
    });

    test('queries the tail of long transcripts', () async {
      final filler = List.filled(12, 'xyzzy');
      final candidates = await repository.findCandidatePassages(
        [...filler, 'midnight', 'dreary'],
      );

      expect(
        candidates.map((candidate) => candidate.poemId),
        contains(1),
      );
    });

    test('uses 3-char terms when fewer than two 4-char terms exist', () async {
      final candidates = await repository.findCandidatePassages(
        const ['the', 'and', 'it'],
      );

      expect(candidates, isNotEmpty);
    });

    test('uses short terms when fewer than two 3-char terms exist', () async {
      final candidates = await repository.findCandidatePassages(
        const ['a', 'i'],
      );

      // Should not throw when falling through the 4-char and 3-char pools.
      expect(candidates, isA<List<RecitationCandidate>>());
    });

    test('falls back to OR when no pair matches both terms', () async {
      final candidates = await repository.findCandidatePassages(
        const ['midnight', 'unmatched'],
      );

      expect(
        candidates.map((candidate) => candidate.poemId),
        contains(1),
      );
    });
  });

  group('in-place database updates', () {
    FtsDatabase buildStandaloneFts({
      required int poemId,
      required String poemKey,
      required String title,
      required String body,
      required String passageText,
      required int endToken,
    }) {
      final raw = sql.sqlite3.openInMemory()
        ..execute('''
          CREATE TABLE poems_index (
            poem_id INTEGER PRIMARY KEY,
            poem_key TEXT NOT NULL,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            year INTEGER,
            alt_titles TEXT,
            shard_id TEXT,
            content_hash TEXT NOT NULL,
            first_line TEXT
          )
        ''')
        ..execute(ftsModulePoemsFtsDdl)
        ..execute('''
          CREATE TABLE poem_passages (
            id INTEGER PRIMARY KEY,
            poem_id INTEGER NOT NULL,
            poem_key TEXT NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL
          )
        ''')
        ..execute(ftsModulePassagesFtsDdl)
        ..execute(
          'INSERT INTO poems_index '
          '(poem_id, poem_key, title, author_names, content_hash) '
          'VALUES (?, ?, ?, ?, ?)',
          [poemId, poemKey, title, 'Test Poet', 'h'],
        )
        ..execute(
          'INSERT INTO poems_fts '
          '(rowid, title, author_names, body, alt_titles, first_line) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [poemId, title, 'Test Poet', body, null, null],
        )
        ..execute(
          'INSERT INTO poem_passages '
          '(id, poem_id, poem_key, start_token, end_token) '
          'VALUES (1, ?, ?, 0, ?)',
          [poemId, poemKey, endToken],
        )
        ..execute(
          'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
          [passageText],
        );
      return SqliteFtsDatabase(raw);
    }

    test('setFtsDatabase attaches, replaces, and clears L2 FTS DB', () async {
      final catalogDb = AppDatabase(NativeDatabase.memory());
      addTearDown(catalogDb.close);
      await catalogDb.batchInsertPoems([
        {
          'id': 1,
          'title': 'Зимнее утро',
          'author_names': 'Александр Пушкин',
          'body':
              'Мороз и солнце; день чудесный!\n'
              'Еще ты дремлешь, друг прелестный',
          'year': '1829',
          'poemKey': 'ru:winter',
          'language': 'ru',
          'contentHash': '1' * 64,
        },
      ]);

      final repo = PoetryRepository(catalogDb);
      expect(
        await repo.findCandidatePassages(
          const ['мороз', 'солнце', 'день', 'чудесный'],
          language: 'ru',
        ),
        isEmpty,
      );

      final fts1 = buildStandaloneFts(
        poemId: 1,
        poemKey: 'ru:winter',
        title: 'Зимнее утро',
        body: 'мороз солнце день чудесный уникальноеслово1',
        passageText: 'мороз и солнце день чудесный',
        endToken: 5,
      );
      addTearDown(fts1.close);
      repo.setFtsDatabase('ru', fts1);

      final found = await repo.findCandidatePassages(
        const ['мороз', 'солнце', 'день', 'чудесный'],
        language: 'ru',
      );
      expect(found.map((c) => c.poemKey), ['ru:winter']);
      expect(
        (await repo.searchPoems('уникальноеслово1', const [
          'ru',
        ])).map((p) => p.poemKey),
        ['ru:winter'],
      );

      final fts2 = buildStandaloneFts(
        poemId: 1,
        poemKey: 'ru:winter',
        title: 'Зимнее утро',
        body: 'уникальноеслово2',
        passageText: 'совсем другие слова здесь',
        endToken: 4,
      );
      addTearDown(fts2.close);
      repo.setFtsDatabase('ru', fts2);

      expect(
        await repo.findCandidatePassages(
          const ['мороз', 'солнце', 'день', 'чудесный'],
          language: 'ru',
        ),
        isEmpty,
      );
      expect(
        (await repo.searchPoems('уникальноеслово2', const [
          'ru',
        ])).map((p) => p.poemKey),
        ['ru:winter'],
      );

      repo.setFtsDatabase('ru', null);
      expect(
        await repo.findCandidatePassages(
          const ['совсем', 'другие', 'слова'],
          language: 'ru',
        ),
        isEmpty,
      );
    });

    test('updateDatabases replaces languages and clears caches', () async {
      final enDb = AppDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);
      await seedDatabase(enDb, language: 'en');
      await buildPassages(enDb);

      final ruDb = AppDatabase(NativeDatabase.memory());
      addTearDown(ruDb.close);
      await ruDb.batchInsertAuthors([
        {'id': 1, 'name': 'Анна Ахматова', 'poem_count': 1},
      ]);
      await ruDb.batchInsertPoems([
        {
          'id': 1,
          'title': 'Сжала руки',
          'author_names': 'Анна Ахматова',
          'body': 'Сжала руки под темной вуалью',
          'year': '1911',
          'poemKey': 'ru:hands',
          'language': 'ru',
          'contentHash': '2' * 64,
        },
      ]);

      final repo = PoetryRepository.multi({'en': enDb});
      expect(repo.activeLanguages, ['en']);
      expect(await repo.getAllAuthorItems(const ['en']), isNotEmpty);

      repo.updateDatabases({'ru': ruDb});
      expect(repo.activeLanguages, ['ru']);
      final authors = await repo.getAllAuthorItems(const ['ru']);
      expect(authors.map((a) => a.author.name), ['Анна Ахматова']);

      repo.updateDatabases(const {});
      expect(repo.activeLanguages, isEmpty);
      expect(await repo.getMetadata('any'), isNull);
    });
  });
}
