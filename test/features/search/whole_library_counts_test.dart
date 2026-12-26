import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

class _StubSemanticSearchService extends Fake implements SemanticSearchService {
  _StubSemanticSearchService({required this.hits});

  final List<VectorSearchHit> hits;

  @override
  bool isReadyForAny(Iterable<String> languages) => true;

  @override
  Future<List<VectorSearchHit>> search(
    String query,
    List<String> languages, {
    int limit = 20,
    int oversample = 2,
    Set<String>? allowedPoemKeys,
  }) async => hits.take(limit).toList();
}

Future<SearchLoaded> _waitLoaded(SearchCubit cubit) async {
  return cubit.stream
      .where((s) => s is SearchLoaded)
      .cast<SearchLoaded>()
      .first;
}

Widget _wrapRu(
  Widget child, {
  required PoetryRepository poetry,
  required StudyRepository study,
}) {
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<PoetryRepository>.value(value: poetry),
      RepositoryProvider<StudyRepository>.value(value: study),
    ],
    child: MaterialApp(
      locale: const Locale('ru'),
      theme: MnemeTheme.light(),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    ),
  );
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('PoetryRepository whole-library counts', () {
    test(
      'countSearchPoems returns 0 for empty or punctuation queries',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = PoetryRepository(db);

        expect(await repo.countSearchPoems('', const ['ru']), 0);
        expect(await repo.countSearchPoems('   ', const ['ru']), 0);
        expect(await repo.countSearchPoems('!!! ---', const ['ru']), 0);
      },
    );

    test(
      'countSearchPoems counts all >100 matches across monolithic DB',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Автор Один', 'poem_count': 125},
        ]);
        await db.batchInsertPoems([
          for (var i = 0; i < 125; i++)
            {
              'id': i + 1,
              'title': 'Стих $i',
              'author_names': 'Автор Один',
              'body': 'Это тестовый текст номер $i',
              'year': '1900',
              'alt_titles': null,
              'poemKey': 'ru:test:$i',
              'language': 'ru',
              'contentHash': (i + 1).toString().padLeft(64, '0'),
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (var i = 0; i < 125; i++) {'poem_id': i + 1, 'author_id': 1},
        ]);

        final repo = PoetryRepository(db);
        expect(await repo.countSearchPoems('тест', const ['ru']), 125);
        expect(await repo.countSearchPoems('отсутствует', const ['ru']), 0);
      },
    );

    test(
      'countSearchPoems uses standalone L2 FTS database when present',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final ftsRaw = sqlite3.sqlite3.openInMemory()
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
        ''');
        for (var i = 1; i <= 115; i++) {
          ftsRaw.execute(
            'INSERT INTO poems_fts (rowid, title, author_names, body, '
            'alt_titles, first_line) VALUES (?, ?, ?, ?, NULL, NULL)',
            [i, 'Стих $i', 'Автор', 'Тестовое стихотворение $i'],
          );
        }
        final ftsDb = SqliteFtsDatabase(ftsRaw);
        addTearDown(ftsDb.close);

        final repo = PoetryRepository(
          db,
          ftsDatabases: {'ru': ftsDb},
        );
        expect(await repo.countSearchPoems('тест', const ['ru']), 115);
      },
    );

    test(
      'countSearchPoems includes userPoemsDb and sums multi-lang DBs',
      () async {
        final ruDb = AppDatabase(NativeDatabase.memory());
        final enDb = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(ruDb.close);
        addTearDown(enDb.close);
        addTearDown(studyDb.close);

        await ruDb.batchInsertAuthors([
          {'id': 1, 'name': 'Русский Автор', 'poem_count': 60},
        ]);
        await ruDb.batchInsertPoems([
          for (var i = 0; i < 60; i++)
            {
              'id': i + 1,
              'title': 'RU $i',
              'author_names': 'Русский Автор',
              'body': 'тестовый стих $i',
              'year': null,
              'alt_titles': null,
              'poemKey': 'ru:$i',
              'language': 'ru',
              'contentHash': (i + 1).toString().padLeft(64, 'a'),
            },
        ]);
        await enDb.batchInsertAuthors([
          {'id': 1, 'name': 'English Author', 'poem_count': 55},
        ]);
        await enDb.batchInsertPoems([
          for (var i = 0; i < 55; i++)
            {
              'id': i + 1,
              'title': 'EN $i',
              'author_names': 'English Author',
              'body': 'тест word $i',
              'year': null,
              'alt_titles': null,
              'poemKey': 'en:$i',
              'language': 'en',
              'contentHash': (i + 1).toString().padLeft(64, 'b'),
            },
        ]);

        final study = StudyRepository(studyDb);
        await study.createUserPoem(
          title: 'User RU',
          body: 'тестовый пользовательский текст',
          language: 'ru',
          addToStudy: false,
        );
        await study.createUserPoem(
          title: 'User EN',
          body: 'тестовый english user text',
          language: 'en',
          addToStudy: false,
        );

        final multi = PoetryRepository.multi({
          'ru': ruDb,
          'en': enDb,
        }, userPoemsDb: studyDb);
        expect(await multi.countSearchPoems('тест', const ['ru']), 61);
        expect(await multi.countSearchPoems('тест', const ['ru', 'en']), 117);
        expect(await multi.countSearchPoems('тест', const []), 117);

        final userOnly = PoetryRepository.multi(const {}, userPoemsDb: studyDb);
        expect(await userOnly.countSearchPoems('тест', const ['ru']), 1);
        expect(await userOnly.countSearchPoems('тест', const []), 2);
      },
    );

    test('countSearchAuthors returns exact >100 count, folds ё/е, and deduplicates', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await db.batchInsertAuthors([
        for (var i = 0; i < 105; i++)
          {
            'id': i + 1,
            'name': i == 0 ? 'Пётр Тестов $i' : 'Поэт Тестов $i',
            'poem_count': 1,
          },
      ]);

      final study = StudyRepository(studyDb);
      // Duplicate of corpus author -> must not double-count.
      await study.createUserPoem(
        title: 'Dup',
        authorNames: 'Поэт Тестов 1',
        body: 'some body',
        language: 'ru',
        addToStudy: false,
      );
      // Distinct user author matching query.
      await study.createUserPoem(
        title: 'New',
        authorNames: 'Артём Тестовый',
        body: 'some body',
        language: 'ru',
        addToStudy: false,
      );

      final repo = PoetryRepository(db, userPoemsDb: studyDb);
      expect(await repo.countSearchAuthors('', const ['ru']), 0);
      expect(await repo.countSearchAuthors('тест', const ['ru']), 106);
      expect(await repo.countSearchAuthors('петр тестов 0', const ['ru']), 1);
    });
  });

  group('SearchCubit and HomePage whole-library counts', () {
    test(
      'reports exact >100 counts even when semantic search is active',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        addTearDown(studyDb.close);

        await db.batchInsertAuthors([
          for (var i = 0; i < 105; i++)
            {'id': i + 1, 'name': 'Тестов Автор $i', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          for (var i = 0; i < 125; i++)
            {
              'id': i + 1,
              'title': 'Стихотворение $i',
              'author_names': 'Тестов Автор ${i % 105}',
              'body': 'Строка для тест номер $i',
              'year': '1910',
              'alt_titles': null,
              'poemKey': 'ru:p:$i',
              'language': 'ru',
              'contentHash': (i + 1).toString().padLeft(64, 'c'),
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (var i = 0; i < 125; i++)
            {'poem_id': i + 1, 'author_id': (i % 105) + 1},
        ]);

        final semantic = _StubSemanticSearchService(
          hits: [
            for (var i = 0; i < 125; i++)
              VectorSearchHit(poemKey: 'ru:p:$i', score: 0.9 - i * 0.001),
          ],
        );
        final poetry = PoetryRepository(
          db,
          userPoemsDb: studyDb,
          semanticSearch: semantic,
        );
        final study = StudyRepository(studyDb);
        final cubit = SearchCubit(
          poetry,
          study: study,
          debounce: Duration.zero,
        );
        addTearDown(cubit.close);

        final loadedFuture = _waitLoaded(cubit);
        cubit.load(
          query: 'тест',
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(),
          immediate: true,
        );
        final loaded = await loadedFuture;
        expect(loaded.wholeLibraryCounts, (authors: 105, poems: 125));
      },
    );

    testWidgets(
      'HomePage fallback banner shows exact >100 poem and author counts',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        addTearDown(studyDb.close);

        await db.batchInsertAuthors([
          for (var i = 0; i < 105; i++)
            {'id': i + 1, 'name': 'Тестов Автор $i', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          for (var i = 0; i < 125; i++)
            {
              'id': i + 1,
              'title': 'Стихотворение $i',
              'author_names': 'Тестов Автор ${i % 105}',
              'body': 'Строка для тест номер $i',
              'year': '1910',
              'alt_titles': null,
              'poemKey': 'ru:w:$i',
              'language': 'ru',
              'contentHash': (i + 1).toString().padLeft(64, 'd'),
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (var i = 0; i < 125; i++)
            {'poem_id': i + 1, 'author_id': (i % 105) + 1},
        ]);

        final poetry = PoetryRepository(
          db,
          userPoemsDb: studyDb,
        );
        final study = StudyRepository(studyDb);

        await tester.pumpWidget(
          _wrapRu(
            const HomePage(language: 'ru', languages: ['ru']),
            poetry: poetry,
            study: study,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('home-section-switcher')),
            matching: find.text('Изучение'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'тест',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(
          find.text('105 авторов · 125 стихотворений в библиотеке'),
          findsOneWidget,
        );
      },
    );
  });
}
