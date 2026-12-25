import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show TargetPlatform;
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingShardLoader implements CorpusShardLoader {
  _TrackingShardLoader(this.payloads);

  final Map<String, ShardPayload?> payloads;
  final List<String> requested = <String>[];

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    final key = '$language/$shardId';
    requested.add(key);
    return payloads[key];
  }
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'SearchCubit prefetches high-confidence poem and refreshes state in place',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Парус',
          'author_names': 'Михаил Лермонтов',
          'body': '',
          'year': '1832',
          'poemKey': 'ru:sail',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
        {
          'id': 2,
          'title': 'Морской ветер',
          'author_names': 'Другой Поэт',
          'body': '',
          'year': '1840',
          'poemKey': 'ru:wind',
          'language': 'ru',
          'contentHash': '2' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [(poemKey: 'ru:sail', body: 'Белеет парус одинокий')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit = SearchCubit(
        poetry,
        autoDownloadGuard: guard,
        prefetchDelay: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      final refreshed = Completer<SearchLoaded>();
      final states = <SearchState>[];
      final sub = cubit.stream.listen((state) {
        states.add(state);
        if (state is SearchLoaded &&
            state.poems.any(
              (p) => p.poemKey == 'ru:sail' && p.bodyDownloaded,
            ) &&
            !refreshed.isCompleted) {
          refreshed.complete(state);
        }
      });
      addTearDown(sub.cancel);

      cubit.load(
        query: 'парус',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );

      final finalState = await refreshed.future.timeout(
        const Duration(seconds: 3),
      );
      expect(loader.requested, ['ru/s1']);
      expect(
        finalState.poems
            .firstWhere((p) => p.poemKey == 'ru:sail')
            .bodyDownloaded,
        isTrue,
      );
      // Should never emit SearchLoading a second time for the in-place refresh.
      expect(states.whereType<SearchLoading>().length, 1);
      await poetry.waitForPendingShardMerges();
    },
  );

  test(
    'SearchCubit does not prefetch ambiguous low-confidence queries',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Весна в лесу',
          'author_names': 'Поэт А',
          'body': '',
          'year': '1830',
          'poemKey': 'ru:1',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
        {
          'id': 2,
          'title': 'Весна на море',
          'author_names': 'Поэт Б',
          'body': '',
          'year': '1831',
          'poemKey': 'ru:2',
          'language': 'ru',
          'contentHash': '2' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [(poemKey: 'ru:1', body: 'Body 1')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit = SearchCubit(
        poetry,
        autoDownloadGuard: guard,
        prefetchDelay: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      cubit.load(
        query: 'весна',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(loader.requested, isEmpty);
    },
  );

  test(
    'SearchCubit caches failed shard in session and does not retry repeatedly',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Парус',
          'author_names': 'Михаил Лермонтов',
          'body': '',
          'year': '1832',
          'poemKey': 'ru:sail',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);

      final loader = _TrackingShardLoader({'ru/s1': null});
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit = SearchCubit(
        poetry,
        autoDownloadGuard: guard,
        prefetchDelay: Duration.zero,
      );
      addTearDown(cubit.close);

      cubit.load(
        query: 'парус',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(loader.requested, ['ru/s1']);
      expect(guard.isShardFailed('ru/s1'), isTrue);

      // Re-running the same search should not hit the failed shard again.
      cubit.load(
        query: 'парус',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(loader.requested, ['ru/s1']);
    },
  );

  test(
    'SearchCubit blocks prefetch on cellular wifiOnly and invokes callback',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Парус',
          'author_names': 'Михаил Лермонтов',
          'body': '',
          'year': '1832',
          'poemKey': 'ru:sail',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);

      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [(poemKey: 'ru:sail', body: 'Белеет парус')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.cellular,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );

      VoidCallback? allowRetry;
      final cubit = SearchCubit(
        poetry,
        autoDownloadGuard: guard,
        prefetchDelay: Duration.zero,
        onCellularAutoDownloadBlocked: (cb) => allowRetry = cb,
      );
      addTearDown(cubit.close);

      cubit.load(
        query: 'парус',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(loader.requested, isEmpty);
      expect(allowRetry, isNotNull);

      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.always);
      allowRetry!();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loader.requested, ['ru/s1']);
      await poetry.waitForPendingShardMerges();
    },
  );

  test(
    'SearchCubit marks shard failed when shard loader throws',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Парус',
          'author_names': 'Михаил Лермонтов',
          'body': '',
          'year': '1832',
          'poemKey': 'ru:sail',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      final poetry = PoetryRepository(
        db,
        shardLoader: _ThrowingShardLoader(),
      );
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit = SearchCubit(
        poetry,
        autoDownloadGuard: guard,
        prefetchDelay: Duration.zero,
      );
      addTearDown(cubit.close);

      cubit.load(
        query: 'парус',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(guard.isShardFailed('ru/s1'), isTrue);
    },
  );

  test(
    'PoetryRepository hybrid search hydrates top semantic hit excluded '
    'from RRF',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'UnicornAlpha',
          'author_names': 'Poet A',
          'body': 'UnicornAlpha text',
          'year': '1900',
          'poemKey': 'en:a',
          'language': 'en',
          'contentHash': '1' * 64,
          'body_downloaded': 1,
        },
        {
          'id': 2,
          'title': 'Other Poem',
          'author_names': 'Poet B',
          'body': 'Different text',
          'year': '1901',
          'poemKey': 'en:b',
          'language': 'en',
          'contentHash': '2' * 64,
          'body_downloaded': 1,
        },
      ]);

      final semantic = _StubSemanticSearchService(
        hits: const [VectorSearchHit(poemKey: 'en:b', score: 0.99)],
      );
      final poetry = PoetryRepository(
        db,
        language: 'en',
        semanticSearch: semantic,
      );
      // limit=1 -> fetchDepth=1; lexical #1 ('en:a') wins RRF tie so
      // semanticHits.first ('en:b') is missing from poemsByKey and hydrated.
      final res = await poetry.searchPoemsWithConfidence(
        'UnicornAlpha',
        const ['en'],
        limit: 1,
      );
      expect(res.poems, hasLength(1));
      expect(res.poems.first.poemKey, 'en:a');
    },
  );

  test(
    'PoetryRepository.mergeLexicalHits handles mixed scored and unscored hits',
    () {
      Poem fakePoem(int id, String key) => Poem(
        id: id,
        title: key,
        authorNames: 'Author',
        body: '',
        poemKey: key,
        language: 'en',
        contentHash: '0' * 64,
        bodyDownloaded: false,
      );

      final scoredA = LexicalSearchHit(
        poem: fakePoem(1, 'en:s1'),
        bm25: -5,
      );
      final scoredB = LexicalSearchHit(
        poem: fakePoem(2, 'en:s2'),
        bm25: -5,
      );
      final scoredBest = LexicalSearchHit(
        poem: fakePoem(3, 'en:best'),
        bm25: -10,
      );
      final nullA = LexicalSearchHit(poem: fakePoem(4, 'ru:n1'));
      final nullB = LexicalSearchHit(poem: fakePoem(5, 'ru:n2'));

      final merged = PoetryRepository.mergeLexicalHits([
        [nullA, scoredA, nullB],
        [scoredB, scoredBest],
      ]);
      expect(
        merged.map((h) => h.poem.poemKey).toList(),
        ['en:best', 'en:s1', 'en:s2', 'ru:n1', 'ru:n2'],
      );
      final reversed = PoetryRepository.mergeLexicalHits([
        [scoredA, nullA],
        [scoredB, nullB],
      ]);
      expect(
        reversed.map((h) => h.poem.poemKey).toList(),
        ['en:s1', 'en:s2', 'ru:n1', 'ru:n2'],
      );
    },
  );

  test(
    'PoetryRepository.downloadAuthorPoems awaits shard merge started mid-loop',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Pending Poet', 'poem_count': 2},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Pending Poem 1',
          'author_names': 'Pending Poet',
          'body': '',
          'year': '1900',
          'poemKey': 'en:pending1',
          'language': 'en',
          'contentHash': '1' * 64,
          'shard_id': 'ps1',
          'body_downloaded': 0,
        },
        {
          'id': 2,
          'title': 'Pending Poem 2',
          'author_names': 'Pending Poet',
          'body': '',
          'year': '1901',
          'poemKey': 'en:pending2',
          'language': 'en',
          'contentHash': '2' * 64,
          'shard_id': 'ps2',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
      ]);

      late PoetryRepository poetry;
      final poem2 = (await db.select(db.poems).get()).firstWhere(
        (p) => p.poemKey == 'en:pending2',
      );
      var startedPs2 = false;
      final loader = _CallbackShardLoader((lang, shardId) async {
        if (shardId == 'ps1' && !startedPs2) {
          startedPs2 = true;
          await poetry.ensurePoemBodyLoaded(poem2, language: 'en');
        }
        return ShardPayload(
          poemBodies: [
            (
              poemKey: shardId == 'ps1' ? 'en:pending1' : 'en:pending2',
              body: 'Loaded $shardId',
            ),
          ],
          passages: const [],
        );
      });
      poetry = PoetryRepository(db, language: 'en', shardLoader: loader);

      final progress = <(int, int)>[];
      await poetry.downloadAuthorPoems(
        'Pending Poet',
        languages: const ['en'],
        onProgress: (done, total) => progress.add((done, total)),
      );
      expect(progress, [(0, 2), (1, 2), (2, 2)]);
      await poetry.waitForPendingShardMerges();
    },
  );
}

class _ThrowingShardLoader implements CorpusShardLoader {
  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => throw StateError('network down');
}

class _CallbackShardLoader implements CorpusShardLoader {
  _CallbackShardLoader(this.onLoad);

  final Future<ShardPayload?> Function(String language, String shardId) onLoad;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) => onLoad(language, shardId);
}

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
  }) async => hits;
}
