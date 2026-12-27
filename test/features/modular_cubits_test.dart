import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MapShardLoader implements CorpusShardLoader {
  _MapShardLoader(this.data);
  final Map<String, ShardPayload> data;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => data['$language/$shardId'];
}

void main() {
  late Directory tempDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('mneme-modular-cubits-');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  test('ReaderCubit emits ReaderDownloading then hydrates poem body', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.batchInsertPoems([
      {
        'id': 1,
        'title': 'Poem One',
        'author_names': 'Author',
        'body': '',
        'year': null,
        'alt_titles': null,
        'poemKey': 'ru:1',
        'language': 'ru',
        'contentHash': 'a' * 64,
        'shard_id': 'b001',
        'body_downloaded': 0,
      },
    ]);

    final repo = PoetryRepository(
      db,
      shardLoader: _MapShardLoader({
        'ru/b001': const ShardPayload(
          poemBodies: [(poemKey: 'ru:1', body: 'Loaded verse')],
          passages: [],
        ),
      }),
    );

    final cubit = ReaderCubit(repo);
    addTearDown(cubit.close);
    final states = <ReaderState>[];
    final sub = cubit.stream.listen(states.add);
    addTearDown(sub.cancel);

    await cubit.load(1, language: 'ru', poemKey: 'ru:1');
    await Future<void>.delayed(Duration.zero);
    expect(states[0], isA<ReaderLoading>());
    expect(states[1], isA<ReaderDownloading>());
    expect(states[2], isA<ReaderLoaded>());
    expect((states[2] as ReaderLoaded).poem.body, 'Loaded verse');
    expect((states[2] as ReaderLoaded).poem.bodyDownloaded, isTrue);
  });

  test(
    'PoetryRepository.downloadAuthorPoems and SearchCubit semanticActive',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Poet', 'poem_count': 1},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Verse',
          'author_names': 'Poet',
          'body': '',
          'year': null,
          'alt_titles': null,
          'poemKey': 'en:1',
          'language': 'en',
          'contentHash': 'b' * 64,
          'shard_id': 'a1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final semantic = SemanticSearchService(
        isModulePresent: (_) => true,
        readModuleBytes: (_) async => null,
      );
      final repo = PoetryRepository(
        db,
        language: 'en',
        semanticSearch: semantic,
        shardLoader: _MapShardLoader({
          'en/a1': const ShardPayload(
            poemBodies: [(poemKey: 'en:1', body: 'Full poem text')],
            passages: [],
          ),
        }),
      );

      final before = await repo.getPoemsByAuthor('Poet');
      expect(before.single.bodyDownloaded, isFalse);

      await repo.downloadAuthorPoems('Poet');
      final after = await repo.getPoemsByAuthor('Poet');
      expect(after.single.bodyDownloaded, isTrue);
      expect(after.single.body, 'Full poem text');

      final search = SearchCubit(repo, debounce: Duration.zero);
      addTearDown(search.close);
      search.load(
        query: 'Verse',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(search.state, isA<SearchLoaded>());
      expect((search.state as SearchLoaded).semanticActive, isTrue);
    },
  );

  test(
    'OnboardingCubit fastStart and deferSpeechModel install catalog only',
    () async {
      final catalogBytes = utf8.encode('catalog-data');
      final catalogSha = sha256.convert(catalogBytes).toString();
      final fullBytes = utf8.encode('full-data');
      final fullSha = sha256.convert(fullBytes).toString();

      final requestedFiles = <String>[];
      final httpClient = MockClient((request) async {
        final name = request.url.pathSegments.last;
        requestedFiles.add(name);
        if (name == 'manifest.json') {
          final body = jsonEncode({
            'ru': {
              'file': 'ru.db.gz',
              'size': fullBytes.length,
              'sha256': fullSha,
              'version': corpusDataVersion,
              'schema_version': 3,
              'modules': {
                'catalog': {
                  'file': 'ru.catalog.db.gz',
                  'size': catalogBytes.length,
                  'sha256': catalogSha,
                },
              },
            },
          });
          return http.Response(body, 200);
        }
        if (name == 'ru.catalog.db.gz') {
          return http.Response.bytes(catalogBytes, 200);
        }
        return http.Response('unexpected: $name', 404);
      });

      final resources = ResourceRepository(
        modelDir: Directory('${tempDir.path}/models'),
        corpusDir: Directory('${tempDir.path}/corpora'),
        client: httpClient,
      );
      addTearDown(resources.dispose);
      final manifestClient = CorpusManifestClient(
        client: httpClient,
        manifestUrl: Uri.parse('https://example.com/data/manifest.json'),
      );
      final prefs = await SharedPreferences.getInstance();

      final cubit = OnboardingCubit(
        resources: resources,
        manifestClient: manifestClient,
        prefs: prefs,
        isWeb: false,
      );
      addTearDown(cubit.close);

      await cubit.loadCorpusSizes();
      expect(cubit.state.catalogPackBytes['ru'], catalogBytes.length);
      expect(cubit.state.fastStart, isTrue);

      cubit.toggleDeferSpeechModel(value: true);

      expect(
        estimateOnboardingDownloadMb(
          languages: const ['ru'],
          fastStart: true,
          deferSpeechModel: true,
          catalogPackBytes: const {'ru': 4 * 1024 * 1024},
          isWeb: false,
        ),
        4,
      );

      final staleFull = File('${tempDir.path}/corpora/ru.db.gz')
        ..createSync(recursive: true)
        ..writeAsStringSync('stale-full');

      await cubit.installLanguages(const ['ru']);
      expect(cubit.state.phase, OnboardingPhase.completed);
      expect(resources.isCorpusPackPresent('ru.catalog.db.gz'), isTrue);
      expect(staleFull.existsSync(), isFalse);
      expect(resources.isCorpusPackPresent('ru.db.gz'), isFalse);
      expect(
        prefs.getString(installedCorpusVersionPrefKeyForLanguage('ru')),
        corpusDataVersion,
      );
      expect(prefs.getBool('speech_model_deferred'), isTrue);
      expect(requestedFiles, contains('ru.catalog.db.gz'));

      // Explicit opt-out before loadCorpusSizes preserves fastStart: false.
      final optedOut = OnboardingCubit(
        resources: resources,
        manifestClient: manifestClient,
        prefs: prefs,
        isWeb: false,
      );
      addTearDown(optedOut.close);
      optedOut.toggleFastStart(value: false);
      await optedOut.loadCorpusSizes();
      expect(optedOut.state.fastStart, isFalse);
    },
  );

  test(
    'SettingsCubit installs and removes FTS, vector, and embedding modules',
    () async {
      final embBytes = utf8.encode('emb');
      final ftsBytes = utf8.encode('fts');
      final vecBytes = utf8.encode('vec');
      final vecEnBytes = utf8.encode('vec-en');
      final dbBytes = utf8.encode('db');
      final requestedUrls = <String>[];
      var failNext = false;

      final httpClient = MockClient((request) async {
        requestedUrls.add(request.url.toString());
        if (failNext) {
          return http.Response('unavailable', 404);
        }
        final name = request.url.pathSegments.last;
        if (name == 'manifest.json') {
          return http.Response(
            jsonEncode({
              'embedding_model': {
                'id': defaultEmbeddingModelId,
                'file': defaultEmbeddingModelId,
                'size': embBytes.length,
                'sha256': sha256.convert(embBytes).toString(),
                'dims': 32,
              },
              'ru': {
                'file': 'ru.db.gz',
                'size': dbBytes.length,
                'sha256': sha256.convert(dbBytes).toString(),
                'version': corpusDataVersion,
                'schema_version': 3,
                'modules': {
                  'fts': {
                    'file': 'ru.fts.db.gz',
                    'size': ftsBytes.length,
                    'sha256': sha256.convert(ftsBytes).toString(),
                  },
                  'vectors': {
                    'file': 'ru.vec.bin.gz',
                    'size': vecBytes.length,
                    'sha256': sha256.convert(vecBytes).toString(),
                    'model_id': defaultEmbeddingModelId,
                    'dims': 32,
                  },
                },
              },
              'en': {
                'file': 'en.db.gz',
                'size': dbBytes.length,
                'sha256': sha256.convert(dbBytes).toString(),
                'version': corpusDataVersion,
                'schema_version': 3,
                'modules': {
                  'vectors': {
                    'file': 'en.vec.bin.gz',
                    'size': vecEnBytes.length,
                    'sha256': sha256.convert(vecEnBytes).toString(),
                    'model_id': defaultEmbeddingModelId,
                    'dims': 32,
                  },
                },
              },
            }),
            200,
          );
        }
        if (name == defaultEmbeddingModelId) {
          return http.Response.bytes(embBytes, 200);
        }
        if (name == 'ru.fts.db.gz') {
          return http.Response.bytes(ftsBytes, 200);
        }
        if (name == 'ru.vec.bin.gz') {
          return http.Response.bytes(vecBytes, 200);
        }
        if (name == 'en.vec.bin.gz') {
          return http.Response.bytes(vecEnBytes, 200);
        }
        return http.Response('not found', 404);
      });

      final resources = ResourceRepository(
        modelDir: Directory('${tempDir.path}/models'),
        corpusDir: Directory('${tempDir.path}/corpora'),
        client: httpClient,
      );
      addTearDown(resources.dispose);
      final manifestClient = CorpusManifestClient(
        client: httpClient,
        manifestUrl: Uri.parse('https://example.com/data/manifest.json'),
      );
      final ftsReloaded = <String>[];

      final cubit = SettingsCubit(
        language: 'ru',
        languages: const ['ru', 'en'],
        resources: resources,
        manifestClient: manifestClient,
        onFtsModuleChanged: (lang) async => ftsReloaded.add(lang),
        isWeb: false,
      );
      addTearDown(cubit.close);

      await cubit.load();
      expect(cubit.state.manifest?.embeddingModel?.dims, 32);
      expect(cubit.state.embeddingModelInstalled, isFalse);

      // No-op when installing missing language manifest entry.
      await cubit.installSemanticSearch('uk');
      expect(cubit.state.activeModuleId, isNull);

      final states = <SettingsState>[];
      final sub = cubit.stream.listen(states.add);
      addTearDown(sub.cancel);

      // First language installs shared model + vectors together.
      await cubit.installSemanticSearch('ru');
      expect(cubit.state.embeddingModelInstalled, isTrue);
      expect(cubit.state.vectorsInstalledByLanguage['ru'], isTrue);
      expect(
        states.any(
          (s) =>
              s.activeModuleId == 'semantic:ru' &&
              s.moduleTotalBytes == embBytes.length + vecBytes.length,
        ),
        isTrue,
      );
      expect(
        states.any(
          (s) => s.moduleReceivedBytes == embBytes.length + vecBytes.length,
        ),
        isTrue,
      );

      // Second language skips already-installed shared model.
      requestedUrls.clear();
      await cubit.installSemanticSearch('en');
      expect(cubit.state.vectorsInstalledByLanguage['en'], isTrue);
      expect(
        requestedUrls.any((u) => u.endsWith(defaultEmbeddingModelId)),
        isFalse,
      );

      // Calling again when both model and vectors exist is a no-op.
      requestedUrls.clear();
      await cubit.installSemanticSearch('en');
      expect(requestedUrls, isEmpty);

      // Removing one language keeps the shared model for the other language.
      await cubit.removeSemanticSearch('ru');
      expect(cubit.state.vectorsInstalledByLanguage['ru'], isFalse);
      expect(cubit.state.embeddingModelInstalled, isTrue);

      // Removing the last language removes the shared model automatically.
      await cubit.removeSemanticSearch('en');
      expect(cubit.state.vectorsInstalledByLanguage['en'], isFalse);
      expect(cubit.state.embeddingModelInstalled, isFalse);

      // Module download failure populates moduleError, not speech error.
      failNext = true;
      await cubit.installFtsModule('ru');
      expect(cubit.state.moduleError, isNotNull);
      expect(cubit.state.error, isNull);

      // Successful FTS install clears moduleError.
      failNext = false;
      await cubit.installFtsModule('ru');
      expect(cubit.state.ftsInstalledByLanguage['ru'], isTrue);
      expect(cubit.state.moduleError, isNull);
      expect(ftsReloaded, ['ru']);

      await cubit.removeFtsModule('ru');
      expect(cubit.state.ftsInstalledByLanguage['ru'], isFalse);
      expect(ftsReloaded, ['ru', 'ru']);
    },
  );

  test(
    'SettingsCubit.load purges stale FTS and vector modules on SHA mismatch',
    () async {
      final ftsBytes = utf8.encode('fts-v12');
      final vecBytes = utf8.encode('vec-v12');
      final dbBytes = utf8.encode('db-v12');
      final ftsReloaded = <String>[];
      final tempDir = Directory.systemTemp.createTempSync('mneme_stale_mod_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final corporaDir = Directory('${tempDir.path}/corpora')
        ..createSync(recursive: true);
      final staleFts = File('${corporaDir.path}/ru.fts.db.gz')
        ..writeAsStringSync('stale-fts');
      final staleVec = File('${corporaDir.path}/ru.vec.bin.gz')
        ..writeAsStringSync('stale-vec');

      final httpClient = MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name == 'manifest.json') {
          return http.Response(
            jsonEncode({
              'ru': {
                'file': 'ru.db.gz',
                'size': dbBytes.length,
                'sha256': sha256.convert(dbBytes).toString(),
                'version': corpusDataVersion,
                'schema_version': 3,
                'modules': {
                  'fts': {
                    'file': 'ru.fts.db.gz',
                    'size': ftsBytes.length,
                    'sha256': sha256.convert(ftsBytes).toString(),
                  },
                  'vectors': {
                    'file': 'ru.vec.bin.gz',
                    'size': vecBytes.length,
                    'sha256': sha256.convert(vecBytes).toString(),
                    'model_id': defaultEmbeddingModelId,
                    'dims': 32,
                  },
                },
              },
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final resources = ResourceRepository(
        modelDir: Directory('${tempDir.path}/models'),
        corpusDir: corporaDir,
        client: httpClient,
      );
      addTearDown(resources.dispose);
      final manifestClient = CorpusManifestClient(
        client: httpClient,
        manifestUrl: Uri.parse('https://example.com/data/manifest.json'),
      );
      final semantic = SemanticSearchService(
        isModulePresent: (_) => false,
        readModuleBytes: (_) async => null,
      );
      final cubit = SettingsCubit(
        language: 'ru',
        languages: const ['ru'],
        resources: resources,
        manifestClient: manifestClient,
        semanticSearch: semantic,
        onFtsModuleChanged: (lang) async => ftsReloaded.add(lang),
        prefs: await SharedPreferences.getInstance(),
        isWeb: false,
      );
      addTearDown(cubit.close);

      await cubit.load();
      expect(staleFts.existsSync(), isFalse);
      expect(staleVec.existsSync(), isFalse);
      expect(ftsReloaded, ['ru']);
      expect(cubit.state.ftsInstalledByLanguage['ru'], isFalse);
      expect(cubit.state.vectorsInstalledByLanguage['ru'], isFalse);
    },
  );

  test(
    'SettingsCubit.toggleLanguage filters progress, guards concurrency, '
    'and cancels',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('mneme_lang_cubit_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final statesController = StreamController<ResourceState>.broadcast();
      addTearDown(statesController.close);

      final dbBytes = utf8.encode('db');
      final catBytes = utf8.encode('cat');
      final httpClient = MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name == 'manifest.json') {
          return http.Response(
            jsonEncode({
              'en': {
                'file': 'en.db.gz',
                'size': dbBytes.length,
                'sha256': sha256.convert(dbBytes).toString(),
                'version': corpusDataVersion,
                'schema_version': 3,
                'modules': {
                  'catalog': {
                    'file': 'en.catalog.db.gz',
                    'size': catBytes.length,
                    'sha256': sha256.convert(catBytes).toString(),
                  },
                },
              },
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final resources = _DelegatingResourceRepository(
        modelDir: Directory('${tempDir.path}/models'),
        corpusDir: Directory('${tempDir.path}/corpora'),
        client: httpClient,
        statesOverride: statesController.stream,
      );
      addTearDown(resources.dispose);
      final manifestClient = CorpusManifestClient(
        client: httpClient,
        manifestUrl: Uri.parse('https://example.com/data/manifest.json'),
      );

      final cubit = SettingsCubit(
        language: 'ru',
        languages: const ['ru'],
        resources: resources,
        manifestClient: manifestClient,
        isWeb: false,
      );
      addTearDown(cubit.close);
      await cubit.load();

      // Cancel when idle is a no-op.
      cubit.cancelLanguageInstall();

      final pending = Completer<void>();
      var callCount = 0;
      final first = cubit.toggleLanguage(
        'en',
        enabled: true,
        onToggleLanguage: (lang, {required enabled}) async {
          callCount++;
          await pending.future;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.installingLanguage, 'en');
      expect(cubit.state.languageTotalBytes, catBytes.length);

      // Guard ignores concurrent toggleLanguage calls.
      await cubit.toggleLanguage(
        'en',
        enabled: true,
        onToggleLanguage: (lang, {required enabled}) async => callCount++,
      );
      expect(callCount, 1);

      // Unrelated resource updates are ignored.
      statesController.add(
        const ResourceState(
          id: 'unrelated.bin',
          phase: ResourcePhase.downloading,
          receivedBytes: 999,
          totalBytes: 1000,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.languageReceivedBytes, 0);

      // Update with totalBytes == 0 keeps previous expectedTotal.
      statesController.add(
        const ResourceState(
          id: 'en.catalog.db.gz',
          phase: ResourcePhase.downloading,
          receivedBytes: 2,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.languageReceivedBytes, 2);
      expect(cubit.state.languageTotalBytes, catBytes.length);

      // Cancel cancels both catalog and full pack ids.
      cubit.cancelLanguageInstall();
      expect(resources.canceledIds, ['en.catalog.db.gz', 'en.db.gz']);

      pending.completeError(const InstallCanceledException('en.catalog.db.gz'));
      await first;
      expect(cubit.state.installingLanguage, isNull);
    },
  );

  group('Author recognition and author-scoped hybrid search', () {
    Future<AppDatabase> buildAuthorDb() async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Михаил Юрьевич Лермонтов', 'poem_count': 473},
        {'id': 2, 'name': 'Анна Андреевна Ахматова', 'poem_count': 500},
        {
          'id': 3,
          'name': 'Владимир Владимирович Маяковский',
          'poem_count': 300,
        },
        {'id': 4, 'name': 'Андрей Белый', 'poem_count': 502},
        {'id': 5, 'name': 'Лев Николаевич Толстой', 'poem_count': 100},
        {'id': 6, 'name': 'Алексей Константинович Толстой', 'poem_count': 50},
        {'id': 7, 'name': 'Ли Бо', 'poem_count': 10},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Парус',
          'author_names': 'Михаил Юрьевич Лермонтов',
          'body': 'Белеет парус одинокой в тумане моря голубом.',
          'year': 1832,
          'alt_titles': 'Одинокий корабль',
          'poemKey': 'ru:lerm:sail',
          'language': 'ru',
          'contentHash': '1' * 64,
        },
        {
          'id': 2,
          'title': 'Смерть поэта',
          'author_names': 'Михаил Юрьевич Лермонтов',
          'body': 'Погиб поэт! невольник чести.',
          'year': 1837,
          'alt_titles': null,
          'poemKey': 'ru:lerm:poet',
          'language': 'ru',
          'contentHash': '2' * 64,
        },
        {
          'id': 3,
          'title': 'Морская буря',
          'author_names': 'Анна Андреевна Ахматова',
          'body': 'Море и одиночество над берегом.',
          'year': 1912,
          'alt_titles': null,
          'poemKey': 'ru:akhm:sea',
          'language': 'ru',
          'contentHash': '3' * 64,
        },
        {
          'id': 4,
          'title': 'Петербург',
          'author_names': 'Андрей Белый',
          'body': 'Белый снег и туман.',
          'year': 1913,
          'alt_titles': null,
          'poemKey': 'ru:bely:spb',
          'language': 'ru',
          'contentHash': '4' * 64,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
        {'poem_id': 3, 'author_id': 2},
        {'poem_id': 4, 'author_id': 4},
      ]);
      return db;
    }

    test('recognizeAuthorInQuery handles inflections and guards', () async {
      final db = await buildAuthorDb();
      final repo = PoetryRepository(db);

      expect(await repo.recognizeAuthorInQuery('Лермонтов', ['ru']), isNull);
      expect(await repo.recognizeAuthorInQuery('   ', ['ru']), isNull);

      final exact = await repo.recognizeAuthorInQuery('море Лермонтов', [
        'ru',
      ]);
      expect(exact?.author.author.name, 'Михаил Юрьевич Лермонтов');
      expect(exact?.remainingQuery, 'море');

      final genitive = await repo.recognizeAuthorInQuery('Парус Лермонтова', [
        'ru',
      ]);
      expect(genitive?.author.author.name, 'Михаил Юрьевич Лермонтов');
      expect(genitive?.remainingQuery, 'Парус');

      final vowel = await repo.recognizeAuthorInQuery('стихи Ахматовой', [
        'ru',
      ]);
      expect(vowel?.author.author.name, 'Анна Андреевна Ахматова');
      expect(vowel?.remainingQuery, 'стихи');

      final adj = await repo.recognizeAuthorInQuery('облако Маяковского', [
        'ru',
      ]);
      expect(adj?.author.author.name, 'Владимир Владимирович Маяковский');
      expect(adj?.remainingQuery, 'облако');

      final nonMatch = await repo.recognizeAuthorInQuery(
        'парус Лермонтовский',
        ['ru'],
      );
      expect(nonMatch, isNull);

      final nonMatchVowel = await repo.recognizeAuthorInQuery(
        'стихи Ахматовский',
        ['ru'],
      );
      expect(nonMatchVowel, isNull);

      final nonMatchAdj = await repo.recognizeAuthorInQuery(
        'облако Маяковскиx',
        ['ru'],
      );
      expect(nonMatchAdj, isNull);

      // Entire query is an author name -> returns null.
      expect(
        await repo.recognizeAuthorInQuery('Михаил Лермонтов', ['ru']),
        isNull,
      );

      // Short 2-char surname ignored.
      expect(await repo.recognizeAuthorInQuery('стихи Бо', ['ru']), isNull);

      // Ambiguous common-word surname skipped on single-token match.
      expect(await repo.recognizeAuthorInQuery('белый снег', ['ru']), isNull);

      // First + last name matches even for ambiguous surname.
      final fullAmbiguous = await repo.recognizeAuthorInQuery(
        'Андрей Белый петербург',
        ['ru'],
      );
      expect(fullAmbiguous?.author.author.name, 'Андрей Белый');
      expect(fullAmbiguous?.remainingQuery, 'петербург');

      // Prefers author matching more tokens over higher poem count.
      final multiToken = await repo.recognizeAuthorInQuery(
        'Алексей Толстой море',
        ['ru'],
      );
      expect(multiToken?.author.author.name, 'Алексей Константинович Толстой');
      expect(multiToken?.remainingQuery, 'море');

      // English possessive works too.
      final enDb = AppDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);
      await enDb.batchInsertAuthors([
        {'id': 1, 'name': 'Edgar Allan Poe', 'poem_count': 50},
      ]);
      final enRepo = PoetryRepository(enDb, language: 'en');
      final possessive = await enRepo.recognizeAuthorInQuery("Poe's raven", [
        'en',
      ]);
      expect(possessive?.author.author.name, 'Edgar Allan Poe');
      expect(possessive?.remainingQuery, 'raven');
    });

    test('searchPoemsByAuthor supports lexical fallback and hybrid', () async {
      final db = await buildAuthorDb();
      final enDb = AppDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);
      final weights = Int8List(2 * 32)
        ..[0] = 100
        ..[33] = 100;
      final modelBytes = StaticEmbedder.encodeBytes(
        vocab: ['море', 'одиночество'],
        dims: 32,
        scales: Float32List.fromList([0.01, 0.01]),
        weights: weights,
      );
      final vecBytes = VectorIndex.encode(
        entries: [
          (poemKey: 'ru:akhm:sea', vector: Float32List(32)..[0] = 1.0),
          (poemKey: 'ru:lerm:sail', vector: Float32List(32)..[0] = 0.9),
          (poemKey: 'ru:lerm:poet', vector: Float32List(32)..[1] = 1.0),
        ],
        dims: 32,
      );
      final files = <String, Uint8List>{
        defaultEmbeddingModelId: modelBytes,
        vectorIndexFileFor('ru'): vecBytes,
      };
      final semantic = SemanticSearchService(
        isModulePresent: files.containsKey,
        readModuleBytes: (id) async => files[id],
      );

      final lexicalRepo = PoetryRepository.multi({'ru': db, 'en': enDb});
      expect(
        await lexicalRepo.searchPoemsByAuthor('Unknown', 'море', ['de']),
        isEmpty,
      );
      expect(
        await lexicalRepo.searchPoemsByAuthor('Unknown', 'море', ['ru']),
        isEmpty,
      );
      expect(
        (await lexicalRepo.searchPoemsByAuthor('Михаил Юрьевич Лермонтов', '', [
          'ru',
        ])).length,
        2,
      );
      // Substring fallback on altTitles & body.
      final byAlt = await lexicalRepo.searchPoemsByAuthor(
        'Михаил Юрьевич Лермонтов',
        'инокий кораб',
        ['ru'],
      );
      expect(byAlt.map((p) => p.poemKey), ['ru:lerm:sail']);
      final byBody = await lexicalRepo.searchPoemsByAuthor(
        'Михаил Юрьевич Лермонтов',
        'невольник чес',
        ['ru'],
      );
      expect(byBody.map((p) => p.poemKey), ['ru:lerm:poet']);
      // Limit capping.
      final capped = await lexicalRepo.searchPoemsByAuthor(
        'Михаил Юрьевич Лермонтов',
        'п',
        ['ru'],
        limit: 1,
      );
      expect(capped, hasLength(1));

      // Hybrid mode scopes vectors to author (excludes Akhmatova) and drops
      // orthogonal low-similarity semantic hits.
      final hybridRepo = PoetryRepository.multi({
        'ru': db,
        'en': enDb,
      }, semanticSearch: semantic);
      final hybridHits = await hybridRepo.searchPoemsByAuthor(
        'Михаил Юрьевич Лермонтов',
        'море',
        ['ru'],
      );
      expect(hybridHits.map((p) => p.poemKey).toList(), ['ru:lerm:sail']);
      final lonelinessHits = await hybridRepo.searchPoemsByAuthor(
        'Михаил Юрьевич Лермонтов',
        'одиночество',
        ['ru'],
      );
      expect(lonelinessHits.map((p) => p.poemKey).toList(), ['ru:lerm:poet']);
    });

    test('SearchCubit uses author-scoped hybrid and implicit chip', () async {
      final db = await buildAuthorDb();
      final modelBytes = StaticEmbedder.encodeBytes(
        vocab: ['море'],
        dims: 32,
        scales: Float32List.fromList([0.01]),
        weights: Int8List(32)..[0] = 100,
      );
      final vecBytes = VectorIndex.encode(
        entries: [
          (poemKey: 'ru:akhm:sea', vector: Float32List(32)..[0] = 1.0),
          (poemKey: 'ru:lerm:sail', vector: Float32List(32)..[0] = 0.8),
        ],
        dims: 32,
      );
      final files = <String, Uint8List>{
        defaultEmbeddingModelId: modelBytes,
        vectorIndexFileFor('ru'): vecBytes,
      };
      final semantic = SemanticSearchService(
        isModulePresent: files.containsKey,
        readModuleBytes: (id) async => files[id],
      );
      final repo = PoetryRepository(db, semanticSearch: semantic);
      final cubit = SearchCubit(repo, debounce: Duration.zero);
      addTearDown(cubit.close);

      // Short queries (< 3 normalized chars) disable semantic search.
      cubit.load(
        query: 'мо',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((cubit.state as SearchLoaded).semanticActive, isFalse);

      cubit.load(
        query: 'п!',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((cubit.state as SearchLoaded).semanticActive, isFalse);

      // Explicit author filter with non-empty query runs hybrid search.
      cubit.load(
        query: 'море',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(
          status: PoemStatusFilter.all,
          author: 'Михаил Юрьевич Лермонтов',
        ),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final explicit = cubit.state as SearchLoaded;
      expect(explicit.semanticActive, isTrue);
      expect(explicit.poems.map((p) => p.poemKey), ['ru:lerm:sail']);

      // Implicit author recognition prepends author chip and scopes results.
      cubit.load(
        query: 'море Лермонтов',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final implicit = cubit.state as SearchLoaded;
      expect(implicit.semanticActive, isTrue);
      expect(
        implicit.authors.first.author.name,
        'Михаил Юрьевич Лермонтов',
      );
      expect(implicit.poems.map((p) => p.poemKey), ['ru:lerm:sail']);

      // Fallback to global searchPoems when author-scoped query has no matches.
      cubit.load(
        query: 'Лермонтов несуществующееслово',
        activeLanguages: const ['ru'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final fallback = cubit.state as SearchLoaded;
      expect(
        fallback.authors.first.author.name,
        'Михаил Юрьевич Лермонтов',
      );
    });
  });
}

class _DelegatingResourceRepository extends ResourceRepository {
  _DelegatingResourceRepository({
    required super.modelDir,
    required super.corpusDir,
    required this.statesOverride,
    super.client,
  });

  final Stream<ResourceState> statesOverride;
  final List<String> canceledIds = [];

  @override
  Stream<ResourceState> get states => statesOverride;

  @override
  void cancel(String id) {
    canceledIds.add(id);
    super.cancel(id);
  }
}
