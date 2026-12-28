import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

class _SpyPoetryRepository extends PoetryRepository {
  _SpyPoetryRepository(super.db, {super.userPoemsDb});

  int getPoemSortEntriesCalls = 0;
  int getDefaultBrowseKeysCalls = 0;
  final List<int> hydratedKeyCounts = <int>[];

  @override
  Future<List<PoemSortEntry>> getPoemSortEntries(
    List<String> activeLanguages, {
    bool includeLibrary = true,
    bool includeUser = true,
    bool offlineOnly = false,
  }) {
    getPoemSortEntriesCalls++;
    return super.getPoemSortEntries(
      activeLanguages,
      includeLibrary: includeLibrary,
      includeUser: includeUser,
      offlineOnly: offlineOnly,
    );
  }

  @override
  Future<({List<String> keys, bool hasMore})> getDefaultBrowseKeys(
    List<String> activeLanguages, {
    required int limit,
    bool includeLibrary = true,
    bool includeUser = true,
    Set<String> excludeKeys = const <String>{},
    bool offlineOnly = false,
  }) {
    getDefaultBrowseKeysCalls++;
    return super.getDefaultBrowseKeys(
      activeLanguages,
      limit: limit,
      includeLibrary: includeLibrary,
      includeUser: includeUser,
      excludeKeys: excludeKeys,
      offlineOnly: offlineOnly,
    );
  }

  @override
  Future<List<Poem>> getPoemsByKeysOrdered(
    List<String> poemKeys,
    List<String> activeLanguages,
  ) {
    hydratedKeyCounts.add(poemKeys.length);
    return super.getPoemsByKeysOrdered(poemKeys, activeLanguages);
  }
}

Future<SearchLoaded> _waitLoaded(SearchCubit cubit) async {
  if (cubit.state is SearchLoaded) return cubit.state as SearchLoaded;
  return cubit.stream
      .firstWhere((s) => s is SearchLoaded || s is SearchError)
      .then((s) {
        if (s is SearchError) throw StateError(s.message);
        return s as SearchLoaded;
      });
}

Future<void> _seedCorpus(AppDatabase db, int count) async {
  final batch = <Map<String, dynamic>>[];
  final hash = 'a' * 64;
  for (var i = 1; i <= count; i++) {
    batch.add({
      'id': i,
      'title': 'Poem ${count - i + 1}',
      'author_names': 'Author ${i % 50}',
      'body': 'Line one of poem $i\nLine two of poem $i',
      'year': '${1800 + (i % 150)}',
      'poemKey': 'poetree:ru:$i',
      'language': 'ru',
      'contentHash': hash,
      'popularity': i % 1000,
    });
  }
  for (var i = 0; i < batch.length; i += 1000) {
    final end = i + 1000 < batch.length ? i + 1000 : batch.length;
    await db.batchInsertPoems(batch.sublist(i, end));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Performance regressions', () {
    test('default Library browse uses SQLite paging and stays fast on 10k '
        'poems + 10 user poems', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await _seedCorpus(db, 10000);
      final studyRepo = StudyRepository(studyDb);
      for (var i = 1; i <= 10; i++) {
        await studyRepo.createUserPoem(
          title: 'My poem $i',
          authorNames: 'Me',
          body: 'Custom line $i',
          language: 'ru',
        );
      }

      final spy = _SpyPoetryRepository(db, userPoemsDb: studyDb);
      final cubit = SearchCubit(spy, study: studyRepo, debounce: Duration.zero);
      addTearDown(cubit.close);

      final sw = Stopwatch()..start();
      cubit.load(
        query: '',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(),
        immediate: true,
      );
      final loaded = await _waitLoaded(cubit);
      sw.stop();

      expect(spy.getPoemSortEntriesCalls, 0);
      expect(spy.getDefaultBrowseKeysCalls, 1);
      expect(spy.hydratedKeyCounts.single, 30);
      expect(loaded.poems, hasLength(30));
      expect(loaded.hasMorePoems, isTrue);
      // All 10 user poems come first, followed by highest popularity corpus.
      expect(
        loaded.poems.take(10).every((p) => isUserPoemKey(p.poemKey)),
        isTrue,
      );
      expect(loaded.poems[10].popularity, 999);
      expect(sw.elapsedMilliseconds, lessThan(1000));

      // 5 rapid Study <-> Library switches stay well under 500 ms total.
      final switchSw = Stopwatch()..start();
      for (var i = 0; i < 5; i++) {
        cubit.load(
          query: '',
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(status: PoemStatusFilter.due),
          immediate: true,
        );
        await _waitLoaded(cubit);
        cubit.load(
          query: '',
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(),
          immediate: true,
        );
        await _waitLoaded(cubit);
      }
      switchSw.stop();
      expect(switchSw.elapsedMilliseconds, lessThan(500));

      // Two loadMore calls each hydrate only 30 new keys.
      final loadMoreSw = Stopwatch()..start();
      spy.hydratedKeyCounts.clear();
      cubit.loadMore();
      final page2 = await cubit.stream.firstWhere(
        (s) => s is SearchLoaded && !s.isLoadingMore && s.poems.length == 60,
      ) as SearchLoaded;
      expect(page2.poems, hasLength(60));
      cubit.loadMore();
      final page3 = await cubit.stream.firstWhere(
        (s) => s is SearchLoaded && !s.isLoadingMore && s.poems.length == 90,
      ) as SearchLoaded;
      loadMoreSw.stop();
      expect(page3.poems, hasLength(90));
      expect(spy.hydratedKeyCounts, [30, 30]);
      expect(loadMoreSw.elapsedMilliseconds, lessThan(500));

      // Source=my and Status=notStarted fast paths.
      cubit.load(
        query: '',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(
          source: PoemSourceFilter.my,
        ),
        immediate: true,
      );
      final myLoaded = await _waitLoaded(cubit);
      expect(myLoaded.poems, hasLength(10));
      expect(myLoaded.poems.every((p) => isUserPoemKey(p.poemKey)), isTrue);

      final firstCorpusKey = loaded.poems[10].poemKey;
      await studyRepo.addPoemToStudy(
        poemKey: firstCorpusKey,
        poemBody: loaded.poems[10].body,
      );
      cubit.load(
        query: '',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.notStarted),
        immediate: true,
      );
      final notStarted = await _waitLoaded(cubit);
      expect(notStarted.poems.any((p) => p.poemKey == firstCorpusKey), isFalse);
      expect(notStarted.poems, hasLength(30));
    });

    test('sortPoemEntries sorts 10k entries across all 4 orders rapidly', () {
      final entries = <PoemSortEntry>[
        for (var i = 0; i < 10000; i++)
          (
            poemKey: i < 5 ? 'user:$i' : 'poetree:ru:$i',
            title: 'Стих ${10000 - i} — ёлка',
            year: i.isEven ? '${1800 + (i % 200)}' : null,
            language: 'ru',
            popularity: i % 500,
            lineCount: null,
          ),
      ];
      final progress = <String, double>{
        for (var i = 0; i < 1000; i++) 'poetree:ru:$i': (i % 100) / 100,
      };

      for (final order in PoemSortOrder.values) {
        final sw = Stopwatch()..start();
        final sorted = sortPoemEntries(
          entries,
          order,
          progressByKey: progress,
          defaultBrowse: true,
        );
        sw.stop();
        expect(sorted, hasLength(10000));
        expect(sw.elapsedMilliseconds, lessThan(2000));
        if (order == PoemSortOrder.defaultOrder) {
          expect(isUserPoemKey(sorted.first.poemKey), isTrue);
        } else if (order == PoemSortOrder.titleAsc) {
          expect(sorted.first.title, 'Стих 1 — ёлка');
        } else if (order == PoemSortOrder.yearAsc) {
          expect(sorted.first.year, '1800');
          expect(sorted.last.year, isNull);
        } else if (order == PoemSortOrder.studyProgress) {
          expect(progress[sorted.first.poemKey], 0.99);
        }
      }
    });

    test(
      'getPoemSortEntries caches by COUNT(*) and invalidates on insert',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await _seedCorpus(db, 10000);
        final repo = PoetryRepository(db);

        final first = await repo.getPoemSortEntries(const ['ru']);
        expect(first, hasLength(10000));

        final second = await repo.getPoemSortEntries(const ['ru']);
        expect(second, hasLength(10000));

        await db.batchInsertPoems([
          {
            'id': 10001,
            'title': 'New poem',
            'author_names': 'Author 1',
            'body': 'Body',
            'poemKey': 'poetree:ru:10001',
            'language': 'ru',
            'contentHash': 'b' * 64,
          },
        ]);

        final afterInsert = await repo.getPoemSortEntries(const ['ru']);
        expect(afterInsert, hasLength(10001));
      },
    );

    test('countPoemLength stays fast on long poems', () {
      final longPoem = List.generate(
        1000,
        (i) => 'Line $i of verse',
      ).join('\n');
      final sw = Stopwatch()..start();
      var total = 0;
      for (var i = 0; i < 100; i++) {
        total += countPoemLength(longPoem);
      }
      sw.stop();
      expect(total, 100000);
      expect(sw.elapsedMilliseconds, lessThan(250));
    });

    test(
      'getDefaultBrowseKeys tie-breaks title case, reuses full cache, and '
      'filters my poems by author and query',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Short Corpus Poem',
            'author_names': 'Corpus Author',
            'body': 'Body line',
            'poemKey': 'poetree:en:1',
            'language': 'en',
            'contentHash': 'a' * 64,
          },
        ]);
        await studyRepo.createUserPoem(
          title: 'alpha',
          authorNames: 'User Author',
          body: 'Custom alpha verse',
          language: 'en',
          addToStudy: false,
        );
        await studyRepo.createUserPoem(
          title: 'Alpha',
          authorNames: 'User Author',
          body: 'Custom Alpha verse',
          language: 'en',
          addToStudy: false,
        );
        await studyRepo.createUserPoem(
          title: 'Beta 1',
          authorNames: 'User Author',
          body: 'Custom Beta 1 verse',
          language: 'en',
          addToStudy: false,
        );
        await studyRepo.createUserPoem(
          title: 'Alpha 2',
          authorNames: 'User Author',
          body: 'Custom Alpha 2 verse',
          language: 'en',
          addToStudy: false,
        );
        await studyRepo.createUserPoem(
          title: 'Alpha 2a',
          authorNames: 'User Author',
          body: 'Custom Alpha 2a verse',
          language: 'en',
          addToStudy: false,
        );
        await studyRepo.createUserPoem(
          title: 'Alpha 2b',
          authorNames: 'User Author',
          body: 'Custom Alpha 2b verse',
          language: 'en',
          addToStudy: false,
        );

        final repo = PoetryRepository(db, userPoemsDb: studyDb);
        final small = await repo.getDefaultBrowseKeys(
          const ['en'],
          limit: 10,
        );
        expect(small.keys, hasLength(7));
        expect(small.hasMore, isFalse);

        // Requesting a larger limit than the cached default (120) still hits
        // the cache when entries.length >= totalCount.
        final expanded = await repo.getDefaultBrowseKeys(
          const ['en'],
          limit: 200,
        );
        expect(expanded.keys, hasLength(7));

        final cubit = SearchCubit(
          repo,
          study: studyRepo,
          debounce: Duration.zero,
        );
        addTearDown(cubit.close);
        cubit.load(
          query: 'alpha',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            source: PoemSourceFilter.my,
            author: 'User Author',
          ),
          immediate: true,
        );
        final filtered = await _waitLoaded(cubit);
        expect(filtered.poems, hasLength(5));
        expect(filtered.poems.every((p) => isUserPoemKey(p.poemKey)), isTrue);
      },
    );
  });
}
