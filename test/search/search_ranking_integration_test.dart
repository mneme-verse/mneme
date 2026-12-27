import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

class _MockSemanticSearch extends Mock implements SemanticSearchService {}

void main() {
  test(
    'exact title ranks first across global, author, and candidate searches',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Poet A', 'poem_count': 3},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Other Reflections',
          'author_names': 'Poet A',
          'body': 'Winter morning winter morning winter morning',
          'poemKey': 'en:1',
          'language': 'en',
          'contentHash': '1' * 64,
          'body_downloaded': 1,
          'popularity': 900,
        },
        {
          'id': 2,
          'title': 'Winter morning',
          'author_names': 'Poet A',
          'body': 'Cold sun shines bright',
          'poemKey': 'en:2',
          'language': 'en',
          'contentHash': '2' * 64,
          'body_downloaded': 1,
          'popularity': 50,
        },
        {
          'id': 3,
          'title': 'Winter morning song',
          'author_names': 'Poet A',
          'body': 'Quiet snow falls',
          'poemKey': 'en:3',
          'language': 'en',
          'contentHash': '3' * 64,
          'body_downloaded': 1,
          'popularity': 10,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
        {'poem_id': 3, 'author_id': 1},
      ]);

      final semantic = _MockSemanticSearch();
      when(() => semantic.isReadyForAny(any())).thenReturn(true);
      when(
        () => semantic.search(
          any(),
          any(),
          limit: any(named: 'limit'),
          allowedPoemKeys: any(named: 'allowedPoemKeys'),
        ),
      ).thenAnswer(
        (_) async => const [
          VectorSearchHit(poemKey: 'en:1', score: 0.92),
          VectorSearchHit(poemKey: 'en:3', score: 0.85),
        ],
      );

      final repo = PoetryRepository(
        db,
        language: 'en',
        semanticSearch: semantic,
      );

      final global = await repo.searchPoemsWithConfidence(
        'winter morning',
        const ['en'],
      );
      expect(global.poems.map((p) => p.poemKey).toList(), [
        'en:2',
        'en:3',
        'en:1',
      ]);

      final byAuthor = await repo.searchPoemsByAuthorWithConfidence(
        'Poet A',
        'winter morning',
        const ['en'],
      );
      expect(byAuthor.poems.map((p) => p.poemKey).toList(), [
        'en:2',
        'en:3',
        'en:1',
      ]);

      final allPoems = await repo.getPoemsByAuthor('Poet A');
      final inCandidates = await repo.searchPoemsWithinCandidatesWithConfidence(
        allPoems,
        'winter morning',
        const ['en'],
      );
      expect(inCandidates.poems.map((p) => p.poemKey).toList(), [
        'en:2',
        'en:3',
        'en:1',
      ]);
    },
  );

  test(
    'identical exact titles sort user poems first then popularity desc',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Autumn',
          'author_names': 'Poet Low',
          'body': 'Leaves fall',
          'poemKey': 'en:low',
          'language': 'en',
          'contentHash': 'a' * 64,
          'body_downloaded': 1,
          'popularity': 10,
        },
        {
          'id': 2,
          'title': 'Autumn',
          'author_names': 'Poet High',
          'body': 'Leaves fall again',
          'poemKey': 'en:high',
          'language': 'en',
          'contentHash': 'b' * 64,
          'body_downloaded': 1,
          'popularity': 500,
        },
      ]);
      final now = DateTime.now().millisecondsSinceEpoch;
      await studyDb
          .into(studyDb.userPoems)
          .insert(
            UserPoemsCompanion.insert(
              poemKey: 'user:autumn',
              language: 'en',
              title: 'Autumn',
              authorNames: const Value('Me'),
              body: 'My autumn verse',
              contentHash: 'c' * 64,
              createdAtMillis: now,
              updatedAtMillis: now,
            ),
          );

      final repo = PoetryRepository(db, userPoemsDb: studyDb, language: 'en');
      final result = await repo.searchPoemsWithConfidence('Autumn', const [
        'en',
      ]);
      expect(result.poems.map((p) => p.poemKey).toList(), [
        'user:autumn',
        'en:high',
        'en:low',
      ]);
    },
  );

  test(
    'undownloaded poem with L2 FTS body phrase outranks non-phrase hit',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Scattered Words',
          'author_names': 'Author A',
          'body': 'silver is here and elsewhere moon appears silver silver',
          'poemKey': 'en:scattered',
          'language': 'en',
          'contentHash': '1' * 64,
          'body_downloaded': 1,
        },
        {
          'id': 2,
          'title': 'Remote Verse',
          'author_names': 'Author B',
          'body': '',
          'poemKey': 'en:remote',
          'language': 'en',
          'contentHash': '2' * 64,
          'body_downloaded': 0,
          'shard_id': 's1',
        },
      ]);

      final ftsRaw = sqlite3.sqlite3.openInMemory()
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
        ..execute(
          "INSERT INTO poems_index VALUES (1, 'en:scattered', "
          "'Scattered Words', 'Author A', NULL, NULL, NULL, '${'1' * 64}')",
        )
        ..execute(
          'INSERT INTO poems_fts (rowid, title, author_names, body, '
          "alt_titles) VALUES (1, 'Scattered Words', 'Author A', "
          "'silver is here and elsewhere moon appears silver silver', NULL)",
        )
        ..execute(
          "INSERT INTO poems_index VALUES (2, 'en:remote', "
          "'Remote Verse', 'Author B', NULL, NULL, 's1', '${'2' * 64}')",
        )
        ..execute(
          'INSERT INTO poems_fts (rowid, title, author_names, body, '
          "alt_titles) VALUES (2, 'Remote Verse', 'Author B', "
          "'under the silver moon we walked', NULL)",
        );
      final ftsDb = SqliteFtsDatabase(ftsRaw);
      addTearDown(ftsDb.close);

      final repo = PoetryRepository(
        db,
        language: 'en',
        ftsDatabases: {'en': ftsDb},
      );
      final res = await repo.searchPoemsWithConfidence('silver moon', const [
        'en',
      ]);
      expect(res.poems.map((p) => p.poemKey).toList(), [
        'en:remote',
        'en:scattered',
      ]);
    },
  );

  test(
    'caps semantic tail to stop endless pagination and skips < 3 char queries',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.batchInsertPoems([
        for (var i = 0; i < 40; i++)
          {
            'id': i + 1,
            'title': 'Verse $i',
            'author_names': 'Poet',
            'body': 'Ordinary lines $i',
            'poemKey': 'en:$i',
            'language': 'en',
            'contentHash': i.toString().padLeft(64, '0'),
            'body_downloaded': 1,
          },
      ]);

      final semantic = _MockSemanticSearch();
      when(() => semantic.isReadyForAny(any())).thenReturn(true);
      when(
        () => semantic.search(
          any(),
          any(),
          limit: any(named: 'limit'),
          allowedPoemKeys: any(named: 'allowedPoemKeys'),
        ),
      ).thenAnswer(
        (_) async => [
          for (var i = 0; i < 35; i++)
            VectorSearchHit(poemKey: 'en:$i', score: 0.90 - i * 0.005),
        ],
      );

      final repo = PoetryRepository(
        db,
        language: 'en',
        semanticSearch: semantic,
      );
      final cubit = SearchCubit(repo, debounce: Duration.zero);
      addTearDown(cubit.close);

      // Query shorter than 3 normalized characters must not invoke semantic
      // search.
      cubit.load(
        query: 've',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((cubit.state as SearchLoaded).semanticActive, isFalse);
      verifyNever(
        () => semantic.search(
          any(),
          any(),
          limit: any(named: 'limit'),
          allowedPoemKeys: any(named: 'allowedPoemKeys'),
        ),
      );

      // Long query keeps only semantic tail capped at 10 -> hasMorePoems false.
      cubit.load(
        query: 'nonmatchingtheme',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final loaded = cubit.state as SearchLoaded;
      expect(loaded.semanticActive, isTrue);
      expect(loaded.poems, hasLength(10));
      expect(loaded.hasMorePoems, isFalse);
    },
  );

  test(
    'empty-query browse handles unmatched multi-DB languages and combines '
    'user and corpus poems',
    () async {
      final enDb = AppDatabase(NativeDatabase.memory());
      final ruDb = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);
      addTearDown(ruDb.close);
      addTearDown(studyDb.close);

      await enDb.batchInsertPoems([
        {
          'id': 1,
          'title': 'Corpus Verse',
          'author_names': 'Poet',
          'body': 'Lines',
          'poemKey': 'en:corpus',
          'language': 'en',
          'contentHash': 'a' * 64,
          'body_downloaded': 1,
        },
      ]);
      final now = DateTime.now().millisecondsSinceEpoch;
      await studyDb
          .into(studyDb.userPoems)
          .insert(
            UserPoemsCompanion.insert(
              poemKey: 'user:mine',
              language: 'en',
              title: 'My Verse',
              authorNames: const Value('Me'),
              body: 'Custom lines',
              contentHash: 'b' * 64,
              createdAtMillis: now,
              updatedAtMillis: now,
            ),
          );

      final repo = PoetryRepository.multi({
        'en': enDb,
        'ru': ruDb,
      }, userPoemsDb: studyDb);

      // No matching corpus DB for 'de' -> returns empty user slice.
      final unmatched = await repo.searchPoemsWithConfidence('', const ['de']);
      expect(unmatched.poems, isEmpty);

      // Matching language combines user poems ahead of corpus poems.
      final combined = await repo.searchPoemsWithConfidence('', const ['en']);
      expect(combined.poems.map((p) => p.poemKey).toList(), [
        'user:mine',
        'en:corpus',
      ]);
    },
  );
}
