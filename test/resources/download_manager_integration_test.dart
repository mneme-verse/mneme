import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockSemanticSearch extends Mock implements SemanticSearchService {}

class _FakeRecordingPlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  @override
  ValueNotifier<RecordingPlaybackState> get state => _state;

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async => _state.dispose();

  @override
  Future<void> load(RecordedAudio audio) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seek(Duration position) async {}
}

class _MapShardLoader implements CorpusShardLoader {
  _MapShardLoader(this.payloads, {this.onLoad});

  final Map<String, ShardPayload?> payloads;
  final Future<void> Function(String key)? onLoad;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    final key = '$language/$shardId';
    if (onLoad != null) await onLoad!(key);
    return payloads[key];
  }
}

const _fullManifest = CorpusManifest(
  embeddingModel: EmbeddingModelInfo(
    id: 'rubert-mini-frida',
    file: defaultEmbeddingModelId,
    sha256: 'emb',
    sizeBytes: 28 * 1024 * 1024,
    dims: 312,
  ),
  packs: {
    'ru': CorpusPackInfo(
      language: 'ru',
      file: 'ru.catalog.db.gz',
      sha256: 'cat',
      sizeBytes: 11 * 1024 * 1024,
      version: '1.0+16',
      modules: CorpusModulesInfo(
        catalog: ResourceFileInfo(
          file: 'ru.catalog.db.gz',
          sha256: 'cat',
          sizeBytes: 11 * 1024 * 1024,
        ),
        fts: ResourceFileInfo(
          file: 'ru.fts.db.gz',
          sha256: 'fts',
          sizeBytes: 73 * 1024 * 1024,
        ),
        vectors: CorpusVectorInfo(
          file: 'ru.vec.bin.gz',
          sha256: 'vec',
          sizeBytes: 20 * 1024 * 1024,
          modelId: 'rubert-mini-frida',
          dims: 312,
        ),
      ),
    ),
    'en': CorpusPackInfo(
      language: 'en',
      file: 'en.catalog.db.gz',
      sha256: 'cat-en',
      sizeBytes: 9 * 1024 * 1024,
      version: '1.0+16',
      modules: CorpusModulesInfo(
        catalog: ResourceFileInfo(
          file: 'en.catalog.db.gz',
          sha256: 'cat-en',
          sizeBytes: 9 * 1024 * 1024,
        ),
        fts: ResourceFileInfo(
          file: 'en.fts.db.gz',
          sha256: 'fts-en',
          sizeBytes: 40 * 1024 * 1024,
        ),
        vectors: CorpusVectorInfo(
          file: 'en.vec.bin.gz',
          sha256: 'vec-en',
          sizeBytes: 18 * 1024 * 1024,
          modelId: 'rubert-mini-frida',
          dims: 312,
        ),
      ),
    ),
  },
);

typedef _ManagerEnv = ({
  _MockResourceRepository resources,
  _MockCorpusManifestClient manifestClient,
  StreamController<ResourceState> states,
  DownloadManagerCubit manager,
});

_ManagerEnv _createManagerEnv({CorpusManifest manifest = _fullManifest}) {
  final resources = _MockResourceRepository();
  final manifestClient = _MockCorpusManifestClient();
  final states = StreamController<ResourceState>.broadcast();
  when(() => resources.states).thenAnswer((_) => states.stream);
  when(() => resources.cancel(any())).thenReturn(null);
  when(
    () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
  ).thenReturn(false);
  when(
    () => resources.uninstallModule(any(), isModel: any(named: 'isModel')),
  ).thenAnswer((_) async {});
  when(() => resources.isModelPresent(any())).thenReturn(false);
  when(() => resources.isLanguageInstalled(any())).thenReturn(true);
  when(() => resources.isCorpusPackPresent(any())).thenReturn(false);
  when(() => resources.modelFile(any())).thenReturn(File('/tmp/model'));
  when(() => manifestClient.fetchManifest(retry: false))
      .thenAnswer((_) async => manifest);
  when(() => manifestClient.fetchManifestPreferCache(retry: false))
      .thenAnswer((_) async => manifest);
  when(() => manifestClient.resourceUrl(any())).thenAnswer(
    (inv) => Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
  );
  when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

  final manager = DownloadManagerCubit(
    resources: resources,
    manifestClient: manifestClient,
    resolvePrefs: SharedPreferences.getInstance,
    isWeb: false,
  );
  addTearDown(manager.close);
  addTearDown(states.close);
  return (
    resources: resources,
    manifestClient: manifestClient,
    states: states,
    manager: manager,
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() {
    registerFallbackValue(speechModelForLanguage('ru'));
    registerFallbackValue(Uri.parse('https://example.test'));
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SettingsCubit & SettingsPage with DownloadManagerCubit', () {
    test('SettingsCubit delegates downloads, syncs all kinds, '
        'and cancels', () async {
      final env = _createManagerEnv();
      final semantic = _MockSemanticSearch();
      when(semantic.invalidate).thenReturn(null);
      when(() => semantic.warmUp(any())).thenAnswer((_) async {});

      var enInstalled = false;
      when(() => env.resources.isLanguageInstalled('en'))
          .thenAnswer((_) => enInstalled);
      when(() => env.resources.isLanguageInstalled('ru')).thenReturn(true);

      final prefs = await SharedPreferences.getInstance();
      String? modelChanged;
      String? langModelChanged;
      final cubit = SettingsCubit(
        language: 'ru',
        languages: const ['ru'],
        resources: env.resources,
        manifestClient: env.manifestClient,
        semanticSearch: semantic,
        downloadManager: env.manager,
        prefs: prefs,
        onModelChanged: (m) => modelChanged = m,
        onLanguageModelChanged: (l, m) => langModelChanged = '$l:$m',
        isWeb: false,
      );
      addTearDown(cubit.close);
      await cubit.load();

      // 1. Sync all DownloadTaskKind active & failed states.
      env.manager.emit(
        DownloadManagerState(
          tasks: {
            'ru.fts.db.gz': DownloadTask(
              id: 'ru.fts.db.gz',
              kind: DownloadTaskKind.fts,
              language: 'ru',
              status: DownloadTaskStatus.downloading,
              priority: DownloadPriority.fts,
              receivedBytes: 100,
              totalBytes: 200,
              createdAt: DateTime(2026),
            ),
            'semantic:ru': DownloadTask(
              id: 'semantic:ru',
              kind: DownloadTaskKind.semantic,
              language: 'ru',
              status: DownloadTaskStatus.failed,
              priority: DownloadPriority.semantic,
              error: const SocketException('sem err'),
              createdAt: DateTime(2026),
            ),
            'speech:$russianSpeechModelId': DownloadTask(
              id: 'speech:$russianSpeechModelId',
              kind: DownloadTaskKind.speechModel,
              language: 'ru',
              modelId: russianSpeechModelId,
              status: DownloadTaskStatus.downloading,
              priority: DownloadPriority.speechModel,
              receivedBytes: 50,
              totalBytes: 100,
              createdAt: DateTime(2026),
            ),
            'catalog:en': DownloadTask(
              id: 'catalog:en',
              kind: DownloadTaskKind.languageCatalog,
              language: 'en',
              status: DownloadTaskStatus.downloading,
              priority: DownloadPriority.urgent,
              receivedBytes: 10,
              totalBytes: 20,
              createdAt: DateTime(2026),
            ),
            'author:ru:Pushkin': DownloadTask(
              id: 'author:ru:Pushkin',
              kind: DownloadTaskKind.authorPoems,
              language: 'ru',
              authorName: 'Pushkin',
              status: DownloadTaskStatus.downloading,
              priority: DownloadPriority.authorPoems,
              createdAt: DateTime(2026),
            ),
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.activeModules.containsKey('ru.fts.db.gz'), isTrue);
      expect(cubit.state.moduleErrors.containsKey('semantic:ru'), isTrue);
      expect(cubit.state.downloadingModelId, russianSpeechModelId);
      expect(cubit.state.installingLanguage, 'en');

      // Failed speechModel and failed languageCatalog sync.
      env.manager.emit(
        DownloadManagerState(
          tasks: {
            'speech:$russianSpeechModelId': DownloadTask(
              id: 'speech:$russianSpeechModelId',
              kind: DownloadTaskKind.speechModel,
              language: 'ru',
              modelId: russianSpeechModelId,
              status: DownloadTaskStatus.failed,
              priority: DownloadPriority.speechModel,
              error: const SocketException('speech err'),
              createdAt: DateTime(2026),
            ),
            'catalog:en': DownloadTask(
              id: 'catalog:en',
              kind: DownloadTaskKind.languageCatalog,
              language: 'en',
              status: DownloadTaskStatus.failed,
              priority: DownloadPriority.urgent,
              error: const SocketException('cat err'),
              createdAt: DateTime(2026),
            ),
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.lastFailedSpeechModelId, russianSpeechModelId);
      expect(cubit.state.moduleErrors.containsKey('catalog:en'), isTrue);
      env.manager.emit(const DownloadManagerState());
      await Future<void>.delayed(Duration.zero);

      // 2. toggleLanguage installs catalog via manager & cancelLanguageInstall.
      final catGate = Completer<void>();
      final toggleFuture = cubit.toggleLanguage(
        'en',
        enabled: true,
        onToggleLanguage: (lang, {required enabled}) async {
          await catGate.future;
          enInstalled = true;
        },
      );
      await Future<void>.delayed(Duration.zero);
      cubit.cancelLanguageInstall();
      catGate.complete();
      await toggleFuture;

      final toggleOk = cubit.toggleLanguage(
        'en',
        enabled: true,
        onToggleLanguage: (lang, {required enabled}) async {
          enInstalled = true;
        },
      );
      await toggleOk;
      expect(cubit.state.languages, contains('en'));

      // 3. FTS, semantic, cancelModuleDownload, and removeSemanticSearch.
      final modGate = Completer<File>();
      when(
        () => env.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => modGate.future);
      when(() => env.resources.cancel(any())).thenAnswer((_) {
        if (!modGate.isCompleted) {
          modGate.completeError(const InstallCanceledException('mod'));
        }
      });

      final ftsFuture = cubit.installFtsModule('ru');
      final semFuture = cubit.installSemanticSearch('ru');
      await Future<void>.delayed(Duration.zero);
      cubit.cancelModuleDownload(DownloadManagerCubit.ftsTaskId('ru'));
      await ftsFuture;
      await cubit.removeSemanticSearch('en');
      cubit.cancelModuleDownload();
      await semFuture;

      // 4. selectModel via manager & cancelDownload.
      final spGate = Completer<File>();
      when(() => env.resources.installSpeechModel(any()))
          .thenAnswer((_) => spGate.future);
      when(() => env.resources.cancel(russianSpeechModelId)).thenAnswer((_) {
        if (!spGate.isCompleted) {
          spGate.completeError(
            const InstallCanceledException(russianSpeechModelId),
          );
        }
      });
      final cancelSpeech = cubit.selectModel(russianSpeechModelId);
      await Future<void>.delayed(Duration.zero);
      cubit.cancelDownload();
      await cancelSpeech;

      when(() => env.resources.installSpeechModel(any()))
          .thenAnswer((_) async => File('/tmp/model'));
      await cubit.selectModel(russianSpeechModelId);
      expect(modelChanged, russianSpeechModelId);
      expect(langModelChanged, 'ru:$russianSpeechModelId');
      await cubit.selectModel(defaultSpeechModelId, language: 'en');
      expect(langModelChanged, 'en:$defaultSpeechModelId');
    });

    testWidgets(
      'SettingsPage renders DownloadManagerCubit errors and retries them',
      (tester) async {
        final env = _createManagerEnv();
        when(() => env.resources.isLanguageInstalled('ru')).thenReturn(true);
        when(() => env.resources.isLanguageInstalled('en')).thenReturn(false);
        when(
          () => env.resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenThrow(const SocketException('offline'));
        when(() => env.resources.installSpeechModel(any()))
            .thenThrow(const SocketException('offline'));

        var catalogRetried = false;
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
              RepositoryProvider<CorpusManifestClient>.value(
                value: env.manifestClient,
              ),
            ],
            child: BlocProvider<DownloadManagerCubit>.value(
              value: env.manager,
              child: MaterialApp(
                theme: MnemeTheme.light(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: SettingsPage(
                  language: 'ru',
                  languages: const ['ru'],
                  prefs: prefs,
                  isWeb: false,
                  onToggleLanguage: (lang, {required enabled}) async {
                    catalogRetried = true;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Emit failed tasks for FTS, semantic, catalog, and speech model.
        env.manager.emit(
          DownloadManagerState(
            tasks: {
              'ru.fts.db.gz': DownloadTask(
                id: 'ru.fts.db.gz',
                kind: DownloadTaskKind.fts,
                language: 'ru',
                status: DownloadTaskStatus.failed,
                priority: DownloadPriority.fts,
                error: const SocketException('fts failed'),
                createdAt: DateTime(2026),
              ),
              'semantic:ru': DownloadTask(
                id: 'semantic:ru',
                kind: DownloadTaskKind.semantic,
                language: 'ru',
                status: DownloadTaskStatus.failed,
                priority: DownloadPriority.semantic,
                error: const SocketException('sem failed'),
                createdAt: DateTime(2026),
              ),
              'catalog:en': DownloadTask(
                id: 'catalog:en',
                kind: DownloadTaskKind.languageCatalog,
                language: 'en',
                status: DownloadTaskStatus.failed,
                priority: DownloadPriority.urgent,
                error: const SocketException('cat failed'),
                createdAt: DateTime(2026),
              ),
              'speech:$russianSpeechModelId': DownloadTask(
                id: 'speech:$russianSpeechModelId',
                kind: DownloadTaskKind.speechModel,
                language: 'ru',
                modelId: russianSpeechModelId,
                status: DownloadTaskStatus.failed,
                priority: DownloadPriority.speechModel,
                error: const SocketException('speech failed'),
                createdAt: DateTime(2026),
              ),
            },
          ),
        );
        await tester.pumpAndSettle();

        // Expand ru card to reveal FTS & semantic retry buttons.
        final mainScroll = find.byType(Scrollable).last;
        final expandRu = find.byKey(const ValueKey('settings-lang-expand-ru'));
        await tester.scrollUntilVisible(expandRu, 200, scrollable: mainScroll);
        await tester.tap(expandRu);
        await tester.pumpAndSettle();

        final retryFts = find.byKey(
          const ValueKey('settings-module-retry-fts-ru'),
        );
        await tester.scrollUntilVisible(retryFts, 200, scrollable: mainScroll);
        await tester.tap(retryFts);
        await tester.pump();

        final retrySem = find.byKey(
          const ValueKey('settings-module-retry-semantic-ru'),
        );
        await tester.scrollUntilVisible(retrySem, 200, scrollable: mainScroll);
        await tester.tap(retrySem);
        await tester.pump();

        // Retry catalog error on en card.
        final enCard = find.byKey(const ValueKey('settings-lang-en'));
        await tester.scrollUntilVisible(enCard, 200, scrollable: mainScroll);
        final retryEn = find.descendant(
          of: enCard,
          matching: find.text('Retry'),
        );
        await tester.tap(retryEn);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(catalogRetried, isTrue);

        // Retry speech model error card.
        final retrySpeech = find.byKey(const ValueKey('settings-speech-retry'));
        await tester.scrollUntilVisible(
          retrySpeech,
          200,
          scrollable: mainScroll,
        );
        await tester.tap(retrySpeech);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      },
    );
  });

  group('HomePage with DownloadManagerCubit', () {
    testWidgets('installs, cancels, and retries FTS and semantic via manager', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Poem One',
          'author_names': 'Author',
          'body': 'Body lines',
          'poemKey': 'poetree:ru:1',
          'language': 'ru',
          'contentHash': 'a' * 64,
        },
      ]);
      final poetry = PoetryRepository(db, userPoemsDb: studyDb);
      final study = StudyRepository(studyDb);
      final env = _createManagerEnv();
      final prefsCubit = AppPreferencesCubit();
      addTearDown(prefsCubit.close);

      var gate = Completer<File>();
      when(
        () => env.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => gate.future);
      when(() => env.resources.cancel(any())).thenAnswer((inv) {
        if (!gate.isCompleted) {
          gate.completeError(
            InstallCanceledException(inv.positionalArguments[0] as String),
          );
        }
      });

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<StudyRepository>.value(value: study),
            RepositoryProvider<ResourceRepository>.value(value: env.resources),
            RepositoryProvider<CorpusManifestClient>.value(
              value: env.manifestClient,
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<AppPreferencesCubit>.value(value: prefsCubit),
              BlocProvider<DownloadManagerCubit>.value(value: env.manager),
            ],
            child: MaterialApp(
              theme: MnemeTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: const HomePage(
                language: 'ru',
                corpusLanguages: ['ru'],
                speechModelId: russianSpeechModelId,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter a query so the search-index prompt card appears.
      await tester.enterText(find.byType(TextField).first, 'Poem');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // 0. Cancel a pre-existing manager FTS task before _indexLastLang is set.
      unawaited(env.manager.enqueueFts('ru'));
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-cancel')),
      );
      await tester.pumpAndSettle();

      // 1. Install FTS -> cancel via manager.
      gate = Completer<File>();
      await tester.tap(find.byKey(const ValueKey('search-index-install-fts')));
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('search-index-install-progress')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-cancel')),
      );
      await tester.pumpAndSettle();

      // 2. Install semantic -> cancel via manager.
      gate = Completer<File>();
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-semantic')),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-cancel')),
      );
      await tester.pumpAndSettle();

      // 3. Fail FTS -> tap retry via manager -> succeeds; then direct FTS ok.
      var attempt = 0;
      when(
        () => env.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) throw const SocketException('offline');
        return File('/tmp/fts');
      });

      await tester.tap(find.byKey(const ValueKey('search-index-install-fts')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-index-install-retry')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-retry')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(attempt, 2);

      // Direct FTS install succeeding through _installFtsFromPrompt.
      await tester.tap(find.byKey(const ValueKey('search-index-install-fts')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();

      // 4. Succeed semantic via manager.
      await tester.tap(
        find.byKey(const ValueKey('search-index-install-semantic')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    });

    testWidgets(
      'retries failed unmanaged FTS and semantic installs from prompt',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        addTearDown(studyDb.close);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Poem One',
            'author_names': 'Author',
            'body': 'Body lines',
            'poemKey': 'poetree:ru:1',
            'language': 'ru',
            'contentHash': 'a' * 64,
          },
        ]);
        final poetry = PoetryRepository(db, userPoemsDb: studyDb);
        final study = StudyRepository(studyDb);
        final env = _createManagerEnv();
        var calls = 0;
        when(
          () => env.resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          calls++;
          throw const SocketException('offline');
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
              RepositoryProvider<CorpusManifestClient>.value(
                value: env.manifestClient,
              ),
            ],
            child: MaterialApp(
              theme: MnemeTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: const HomePage(
                language: 'ru',
                corpusLanguages: ['ru'],
                speechModelId: russianSpeechModelId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'Poem');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // Fail FTS then tap unmanaged retry.
        await tester.tap(
          find.byKey(const ValueKey('search-index-install-fts')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('search-index-install-retry')),
        );
        await tester.pumpAndSettle();

        // Fail semantic then tap unmanaged retry.
        await tester.tap(
          find.byKey(const ValueKey('search-index-install-semantic')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('search-index-install-retry')),
        );
        await tester.pumpAndSettle();
        expect(calls, 4);
      },
    );
  });

  group('VoiceFtsIndexHint with DownloadManagerCubit', () {
    testWidgets('installs, cancels, and shows failed error via manager', (
      tester,
    ) async {
      final env = _createManagerEnv();
      final gate = Completer<File>();
      when(
        () => env.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => gate.future);
      when(() => env.resources.cancel(any())).thenAnswer((inv) {
        if (!gate.isCompleted) {
          gate.completeError(
            InstallCanceledException(inv.positionalArguments[0] as String),
          );
        }
      });

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: env.resources),
            RepositoryProvider<CorpusManifestClient>.value(
              value: env.manifestClient,
            ),
          ],
          child: BlocProvider<DownloadManagerCubit>.value(
            value: env.manager,
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: VoiceFtsIndexHint(language: 'ru')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('voice-search-install-fts')));
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('voice-search-fts-progress')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('voice-search-fts-cancel')));
      await tester.pumpAndSettle();

      when(
        () => env.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenThrow(const SocketException('offline'));
      await tester.tap(find.byKey(const ValueKey('voice-search-install-fts')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('No internet'), findsOneWidget);
    });
  });

  group('VoiceSearchController with DownloadManagerCubit', () {
    test(
      'handles managed download success, failure, external cancel, detach, '
      'cancel, and dispose',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => false);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });

        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final poetry = PoetryRepository(db);
        final env = _createManagerEnv();

        // 1. Success with progress stream (no driverFactory so download runs).
        final gate1 = Completer<File>();
        when(() => env.resources.installSpeechModel(any())).thenAnswer((
          inv,
        ) async {
          final r = inv.positionalArguments[0] as LockedResource;
          env.states.add(
            ResourceState(
              id: r.id,
              phase: ResourcePhase.downloading,
              receivedBytes: 1024,
              totalBytes: r.sizeBytes,
            ),
          );
          return gate1.future;
        });

        final c1 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(c1.dispose);
        final f1 = c1.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        expect(c1.phase, VoiceSearchPhase.downloading);
        gate1.complete(File('/tmp/model'));
        await f1;

        // 2. Failure sets downloadError.
        when(() => env.resources.installSpeechModel(any()))
            .thenThrow(const SocketException('offline'));
        final c2 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(c2.dispose);
        await c2.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(c2.downloadError, isA<SocketException>());

        // 3. External cancel resets to idle.
        final gate3 = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate3.future);
        final c3 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(c3.dispose);
        final f3 = c3.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        env.manager.cancelTask(
          DownloadManagerCubit.speechModelTaskId(russianSpeechModelId),
        );
        gate3.completeError(
          const InstallCanceledException(russianSpeechModelId),
        );
        await f3;
        expect(c3.phase, VoiceSearchPhase.idle);

        // 4. stopAndKeepQuery detaches; cancel() cancels the task.
        final gate4 = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate4.future);
        when(() => env.resources.cancel(any())).thenAnswer((_) {
          if (!gate4.isCompleted) {
            gate4.completeError(
              const InstallCanceledException(russianSpeechModelId),
            );
          }
        });
        final c4 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(c4.dispose);
        final f4 = c4.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        await c4.stopAndKeepQuery();
        expect(c4.phase, VoiceSearchPhase.idle);
        expect(env.manager.state.hasActiveDownloads, isTrue);

        // Attach a second controller and cancel via controller.cancel().
        final c5 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(c5.dispose);
        final f5 = c5.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        await c5.cancel();
        await f4;
        await f5;
        expect(env.manager.state.hasActiveDownloads, isFalse);

        // 5. dispose() during active managed download clears waiter.
        final gate6 = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate6.future);
        final c6 = VoiceSearchController(
          poetryRepository: poetry,
          resources: env.resources,
          downloadManager: env.manager,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        final f6 = c6.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        c6.dispose();
        gate6.complete(File('/tmp/model'));
        await f6;
      },
    );
  });

  group('AuthorPage with DownloadManagerCubit and cancel', () {
    Future<({AppDatabase db, StudyDatabase studyDb, PoetryRepository poetry})>
    seedAuthor({Future<void> Function(String key)? onLoad}) async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Pushkin', 'poem_count': 3},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Poem 1',
          'author_names': 'Pushkin',
          'body': 'Ready',
          'poemKey': 'ru:1',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': null,
          'body_downloaded': 1,
        },
        {
          'id': 2,
          'title': 'Poem 2',
          'author_names': 'Pushkin',
          'body': '',
          'poemKey': 'ru:2',
          'language': 'ru',
          'contentHash': '2' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
        {
          'id': 3,
          'title': 'Poem 3',
          'author_names': 'Pushkin',
          'body': '',
          'poemKey': 'ru:3',
          'language': 'ru',
          'contentHash': '3' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
        {'poem_id': 3, 'author_id': 1},
      ]);
      final loader = _MapShardLoader(
        const {
          'ru/s1': ShardPayload(
            poemBodies: [(poemKey: 'ru:2', body: 'Downloaded body')],
            passages: [],
          ),
          'ru/s2': ShardPayload(
            poemBodies: [(poemKey: 'ru:3', body: 'Downloaded body 3')],
            passages: [],
          ),
        },
        onLoad: onLoad,
      );
      final poetry = PoetryRepository(
        db,
        userPoemsDb: studyDb,
        shardLoader: loader,
      );
      return (db: db, studyDb: studyDb, poetry: poetry);
    }

    testWidgets('cancels unmanaged download cleanly', (tester) async {
      final prefs = AppPreferencesCubit();
      addTearDown(prefs.close);
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);
      final guard = AutoDownloadGuard(preferences: prefs);
      final gate = Completer<void>();
      final s = await seedAuthor(onLoad: (_) => gate.future);
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: s.poetry),
            RepositoryProvider<AutoDownloadGuard>.value(value: guard),
          ],
          child: BlocProvider<AppPreferencesCubit>.value(
            value: prefs,
            child: MaterialApp(
              theme: MnemeTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: const AuthorPage(
                authorName: 'Pushkin',
                activeLanguages: ['ru'],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('author-download-all')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('author-download-cancel')));
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('author-download-all')), findsOneWidget);
    });

    testWidgets(
      'downloads, cancels, and reports error via DownloadManagerCubit',
      (tester) async {
        final prefs = AppPreferencesCubit();
        addTearDown(prefs.close);
        await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);
        final guard = AutoDownloadGuard(preferences: prefs);
        final env = _createManagerEnv();
        var gate = Completer<void>();
        var shouldFail = false;
        final s = await seedAuthor(
          onLoad: (_) async {
            await gate.future;
            if (shouldFail) throw const SocketException('offline');
          },
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: s.poetry),
              RepositoryProvider<AutoDownloadGuard>.value(value: guard),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider<AppPreferencesCubit>.value(value: prefs),
                BlocProvider<DownloadManagerCubit>.value(value: env.manager),
              ],
              child: MaterialApp(
                theme: MnemeTheme.light(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: const AuthorPage(
                  authorName: 'Pushkin',
                  activeLanguages: ['ru'],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Start managed download -> cancel via button.
        await tester.tap(find.byKey(const ValueKey('author-download-all')));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('author-download-cancel')));
        gate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();

        // 2. Fail managed download -> shows SnackBar.
        gate = Completer<void>();
        shouldFail = true;
        await tester.tap(find.byKey(const ValueKey('author-download-all')));
        await tester.pump();
        gate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        // 3. Succeed managed download -> updates stats.
        gate = Completer<void>();
        shouldFail = false;
        await tester.tap(find.byKey(const ValueKey('author-download-all')));
        await tester.pump();
        gate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('author-download-all')), findsNothing);
      },
    );
  });

  group('RecitationPage with DownloadManagerCubit', () {
    testWidgets(
      'handles dialog decline, unmanaged cancel, and managed lifecycle',
      (tester) async {
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });

        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'ru');
        final poetry = PoetryRepository(db);
        final env = _createManagerEnv();

        // 1. Decline confirmation dialog (without manager) + unmanaged cancel.
        var gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate.future);
        when(() => env.resources.cancel(any())).thenAnswer((inv) {
          if (!gate.isCompleted) {
            gate.completeError(
              InstallCanceledException(inv.positionalArguments[0] as String),
            );
          }
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                autoStart: false,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-cancel')));
        await tester.pumpAndSettle();

        // Confirm then cancel unmanaged download.
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('recitation-download-cancel')),
        );
        await tester.pumpAndSettle();

        // 2. Managed download: progress + fail, then cancel, then dispose.
        gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any())).thenAnswer((
          inv,
        ) async {
          final r = inv.positionalArguments[0] as LockedResource;
          env.states.add(
            ResourceState(
              id: r.id,
              phase: ResourcePhase.downloading,
              receivedBytes: 2048,
              totalBytes: r.sizeBytes,
            ),
          );
          return gate.future;
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
            ],
            child: BlocProvider<DownloadManagerCubit>.value(
              value: env.manager,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: RecitationPage(
                  key: const ValueKey('managed-rec'),
                  language: 'ru',
                  autoStart: false,
                  player: _FakeRecordingPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        gate.completeError(const SocketException('offline'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-retry-download')),
          findsOneWidget,
        );

        // Managed cancel via button.
        gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate.future);
        await tester.tap(
          find.byKey(const ValueKey('recitation-retry-download')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('recitation-download-cancel')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();

        // Managed dispose while active clears foreground waiter.
        gate = Completer<File>();
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        gate.complete(File('/tmp/model'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      },
    );
  });

  group('ChunkReviewPage with DownloadManagerCubit', () {
    testWidgets(
      'handles managed progress, failure, cancel, and dispose detach',
      (tester) async {
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => false);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });

        final corpusDb = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        addTearDown(studyDb.close);
        await seedDatabase(corpusDb, language: 'ru');
        await corpusDb
            .into(corpusDb.poems)
            .insert(
              PoemsCompanion.insert(
                title: 'Test',
                authorNames: 'Author',
                body: 'Alpha beta gamma',
                poemKey: 'test:chunk-managed',
                language: 'ru',
                contentHash: 'b' * 64,
              ),
            );
        final poetry = PoetryRepository(corpusDb);
        final study = StudyRepository(studyDb);
        final poem = (await poetry.getPoemByKey('test:chunk-managed'))!;
        final rows = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final items = [
          for (final row in rows)
            StudyChunkItem(
              chunkId: row.id,
              poemId: poem.id,
              poemKey: poem.poemKey,
              poemTitle: poem.title,
              authorNames: poem.authorNames,
              poemBody: poem.body,
              language: poem.language,
              chunkIndex: row.chunkIndex,
              startToken: row.startToken,
              endToken: row.endToken,
              startLine: row.startLine,
              endLine: row.endLine,
              excerpt: row.excerpt,
              status: StudyChunkStatus.fromValue(row.status),
              wrongWordsCount: row.wrongWordsCount,
              totalWordsCount: row.totalWordsCount,
              lastScore: row.lastScore,
              mistakes: decodeMistakesJson(row.lastMistakesJson),
            ),
        ];

        final env = _createManagerEnv();
        var gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any())).thenAnswer((
          inv,
        ) async {
          final r = inv.positionalArguments[0] as LockedResource;
          env.states.add(
            ResourceState(
              id: r.id,
              phase: ResourcePhase.downloading,
              receivedBytes: 2048,
              totalBytes: r.sizeBytes,
            ),
          );
          return gate.future;
        });
        when(() => env.resources.cancel(any())).thenAnswer((inv) {
          if (!gate.isCompleted) {
            gate.completeError(
              InstallCanceledException(inv.positionalArguments[0] as String),
            );
          }
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
            ],
            child: BlocProvider<DownloadManagerCubit>.value(
              value: env.manager,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ChunkReviewPage(
                  chunks: items,
                  recordingPlayer: _FakeRecordingPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Progress + failure.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        gate.completeError(const SocketException('offline'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('No internet'), findsOneWidget);

        // 2. Cancel via search bar button.
        gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate.future);
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();

        // 3. External cancel (non-failed).
        gate = Completer<File>();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        env.manager.cancelTask(
          DownloadManagerCubit.speechModelTaskId(russianSpeechModelId),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();

        // 4. Success path returning true from _ensureSpeechModelReady.
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) async => File('/tmp/model'));
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        // 5. Dispose detach path while managed download is active.
        gate = Completer<File>();
        when(() => env.resources.installSpeechModel(any()))
            .thenAnswer((_) => gate.future);
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(
                value: env.resources,
              ),
            ],
            child: BlocProvider<DownloadManagerCubit>.value(
              value: env.manager,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ChunkReviewPage(
                  key: const ValueKey('chunk-dispose-detach'),
                  chunks: items,
                  recordingPlayer: _FakeRecordingPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        gate.complete(File('/tmp/model'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      },
    );
  });
}
