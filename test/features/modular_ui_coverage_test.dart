import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/view/app.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockSettingsCubit extends Mock implements SettingsCubit {}

class _MockOnboardingCubit extends Mock implements OnboardingCubit {}

class _MockReaderCubit extends Mock implements ReaderCubit {}

class _MockSearchCubit extends Mock implements SearchCubit {}

class _FakeFtsDatabase implements FtsDatabase {
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async => const [];
}

class _MapShardLoader implements CorpusShardLoader {
  _MapShardLoader(this.data);
  final Map<String, ShardPayload> data;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => data['$language/$shardId'];
}

Widget _wrap(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

Poem _samplePoem({
  int id = 1,
  String title = 'Test Poem',
  String poemKey = 'en:1',
  String language = 'en',
  bool bodyDownloaded = false,
}) {
  return Poem(
    id: id,
    title: title,
    authorNames: 'Poet',
    body: bodyDownloaded ? 'Line one' : '',
    year: '1850',
    poemKey: poemKey,
    language: language,
    contentHash: 'a' * 64,
    shardId: 'a1',
    bodyDownloaded: bodyDownloaded,
  );
}

void main() {
  final validSha = 'a' * 64;

  group('SettingsPage offline modules section', () {
    late _MockSettingsCubit cubit;
    late AppPreferencesCubit prefsCubit;
    late StreamController<SettingsState> controller;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      cubit = _MockSettingsCubit();
      controller = StreamController<SettingsState>.broadcast();
      when(() => cubit.stream).thenAnswer((_) => controller.stream);
      when(() => cubit.installSemanticSearch(any())).thenAnswer((_) async {});
      when(() => cubit.removeSemanticSearch(any())).thenAnswer((_) async {});
      when(() => cubit.installFtsModule(any())).thenAnswer((_) async {});
      when(() => cubit.removeFtsModule(any())).thenAnswer((_) async {});
      when(() => cubit.hasLegacyFullCorpus(any())).thenReturn(false);
    });

    tearDown(() async {
      await controller.close();
      await prefsCubit.close();
    });

    void useTallViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Widget buildSettings() {
      return BlocProvider<AppPreferencesCubit>.value(
        value: prefsCubit,
        child: BlocProvider<SettingsCubit>.value(
          value: cubit,
          child: _wrap(const SettingsView()),
        ),
      );
    }

    testWidgets(
      'renders unified semantic search install button, descriptions, and FTS',
      (tester) async {
        useTallViewport(tester);
        final manifest = CorpusManifest(
          packs: {
            'ru': CorpusPackInfo(
              language: 'ru',
              file: 'ru.catalog.db.gz',
              sha256: validSha,
              sizeBytes: 1024,
              version: '1.0+7',
              schemaVersion: 3,
              modules: CorpusModulesInfo(
                fts: ResourceFileInfo(
                  file: 'ru.fts.db.gz',
                  sha256: validSha,
                  sizeBytes: 2 * 1024 * 1024,
                ),
                vectors: CorpusVectorInfo(
                  file: 'ru.vec.bin.gz',
                  sha256: validSha,
                  sizeBytes: 5 * 1024 * 1024,
                  modelId: defaultEmbeddingModelId,
                  dims: 256,
                ),
              ),
            ),
          },
          embeddingModel: EmbeddingModelInfo(
            id: defaultEmbeddingModelId,
            file: defaultEmbeddingModelId,
            sha256: validSha,
            sizeBytes: 33 * 1024 * 1024,
            dims: 256,
          ),
        );
        when(() => cubit.state).thenReturn(
          SettingsState(
            language: 'ru',
            languages: const ['ru'],
            models: const [],
            selectedModelId: 'm',
            manifest: manifest,
            poemDownloadStats: const {'ru': (downloaded: 10, total: 100)},
          ),
        );

        await tester.pumpWidget(buildSettings());
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-lang-expand-ru')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-offline-poems-ru')),
          findsOne,
        );
        expect(
          find.text('Find poems by meaning, mood, or theme'),
          findsOne,
        );
        expect(
          find.text('Find exact words and quotes inside poem lines'),
          findsOne,
        );
        // Combined size when shared model is not yet installed: 33 + 5 = 38 MB.
        expect(find.text('38 MB'), findsOne);

        final semanticInstall = find.descendant(
          of: find.byKey(const ValueKey('settings-module-semantic-ru')),
          matching: find.byType(FilledButton),
        );
        await tester.tap(semanticInstall);
        verify(() => cubit.installSemanticSearch('ru')).called(1);

        final ftsInstall = find.descendant(
          of: find.byKey(const ValueKey('settings-module-fts-ru')),
          matching: find.byType(FilledButton),
        );
        await tester.tap(ftsInstall);
        verify(() => cubit.installFtsModule('ru')).called(1);

        // When shared model is already installed (even if manifest omits it),
        // row remains installable and shows only the language vector size.
        final vecOnlyState = SettingsState(
          language: 'ru',
          languages: const ['ru'],
          models: const [],
          selectedModelId: 'm',
          embeddingModelInstalled: true,
          manifest: CorpusManifest(packs: manifest.packs),
        );
        when(() => cubit.state).thenReturn(vecOnlyState);
        controller.add(vecOnlyState);
        await tester.pump();
        expect(find.text('5.0 MB'), findsOne);
      },
    );

    testWidgets(
      'renders installed remove buttons, module error card, and progress',
      (tester) async {
        useTallViewport(tester);
        when(() => cubit.state).thenReturn(
          const SettingsState(
            language: 'en',
            languages: ['en'],
            models: [],
            selectedModelId: 'm',
            embeddingModelInstalled: true,
            ftsInstalledByLanguage: {'en': true},
            vectorsInstalledByLanguage: {'en': true},
            moduleErrors: {'en.fts.db.gz': 'DNS failure'},
          ),
        );

        await tester.pumpWidget(buildSettings());
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-lang-expand-en')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-module-error')),
          findsOne,
        );
        expect(find.byIcon(Icons.wifi_off_outlined), findsNWidgets(2));
        expect(
          find.text(
            'No internet connection. Check your connection and try again.',
          ),
          findsWidgets,
        );
        expect(find.textContaining('DNS failure'), findsNothing);

        final semanticRemove = find.descendant(
          of: find.byKey(const ValueKey('settings-module-semantic-en')),
          matching: find.byType(TextButton),
        );
        await tester.tap(semanticRemove);
        verify(() => cubit.removeSemanticSearch('en')).called(1);

        final ftsRemove = find.descendant(
          of: find.byKey(const ValueKey('settings-module-fts-en')),
          matching: find.byType(TextButton),
        );
        await tester.tap(ftsRemove);
        verify(() => cubit.removeFtsModule('en')).called(1);

        // Emit downloading state (determinate and indeterminate progress bars).
        const downloadingState = SettingsState(
          language: 'en',
          languages: ['en'],
          models: [],
          selectedModelId: 'm',
          ftsInstalledByLanguage: {'en': true},
          vectorsInstalledByLanguage: {'en': true},
          activeModules: {
            'en.fts.db.zst': ModuleDownloadProgress(
              receivedBytes: 50,
              totalBytes: 100,
            ),
          },
        );
        when(() => cubit.state).thenReturn(downloadingState);
        controller.add(downloadingState);
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOne);

        const indeterminate = SettingsState(
          language: 'en',
          languages: ['en'],
          models: [],
          selectedModelId: 'm',
          ftsInstalledByLanguage: {'en': true},
          activeModules: {'semantic:en': ModuleDownloadProgress()},
        );
        when(() => cubit.state).thenReturn(indeterminate);
        controller.add(indeterminate);
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsNothing);

        const semanticDownloading = SettingsState(
          language: 'en',
          languages: ['en'],
          models: [],
          selectedModelId: 'm',
          vectorsInstalledByLanguage: {'en': true},
          activeModules: {'semantic:en': ModuleDownloadProgress()},
        );
        when(() => cubit.state).thenReturn(semanticDownloading);
        controller.add(semanticDownloading);
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOne);

        // Both semantic and FTS rows show independent progress bars at once.
        const concurrent = SettingsState(
          language: 'en',
          languages: ['en'],
          models: [],
          selectedModelId: 'm',
          embeddingModelInstalled: true,
          activeModules: {
            'semantic:en': ModuleDownloadProgress(
              receivedBytes: 10 * 1024 * 1024,
              totalBytes: 40 * 1024 * 1024,
            ),
            'en.fts.db.gz': ModuleDownloadProgress(
              receivedBytes: 25 * 1024 * 1024,
              totalBytes: 100 * 1024 * 1024,
            ),
          },
          manifest: CorpusManifest(
            embeddingModel: EmbeddingModelInfo(
              id: 'm',
              file: 'm.bin',
              sha256: 'a',
              sizeBytes: 10,
              dims: 32,
            ),
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'a',
                sizeBytes: 100,
                version: '1.0+1',
                schemaVersion: 3,
                modules: CorpusModulesInfo(
                  vectors: CorpusVectorInfo(
                    file: 'en.vec.bin.gz',
                    sha256: 'a',
                    sizeBytes: 40 * 1024 * 1024,
                    modelId: 'm',
                    dims: 32,
                  ),
                  fts: ResourceFileInfo(
                    file: 'en.fts.db.gz',
                    sha256: 'a',
                    sizeBytes: 100 * 1024 * 1024,
                  ),
                ),
              ),
            },
          ),
        );
        when(() => cubit.state).thenReturn(concurrent);
        controller.add(concurrent);
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
        expect(find.text('10 of 40 MB'), findsOne);
        expect(find.text('25 of 100 MB'), findsOne);

        await tester.tap(
          find.byKey(const ValueKey('settings-module-cancel-semantic-en')),
        );
        verify(() => cubit.cancelModuleDownload('semantic:en')).called(1);
        await tester.tap(
          find.byKey(const ValueKey('settings-module-cancel-fts-en')),
        );
        verify(() => cubit.cancelModuleDownload('en.fts.db.gz')).called(1);
      },
    );

    testWidgets(
      'hides offline modules section when manifest has no modules',
      (tester) async {
        final manifest = CorpusManifest(
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: validSha,
              sizeBytes: 1024,
              version: '1.0+5',
            ),
          },
        );
        when(() => cubit.state).thenReturn(
          SettingsState(
            language: 'en',
            languages: const ['en'],
            models: const [],
            selectedModelId: 'm',
            manifest: manifest,
          ),
        );
        await tester.pumpWidget(buildSettings());
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-module-semantic-en')),
          findsNothing,
        );
      },
    );
  });

  group('SettingsCubit error paths', () {
    test(
      'SettingsCubit emits moduleError (not error) when installModule throws',
      () async {
        SharedPreferences.setMockInitialValues({});
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final manifest = CorpusManifest(
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: validSha,
              sizeBytes: 10,
              version: '1.0+7',
              schemaVersion: 3,
              modules: CorpusModulesInfo(
                vectors: CorpusVectorInfo(
                  file: 'en.vec.bin.gz',
                  sha256: validSha,
                  sizeBytes: 10,
                  modelId: defaultEmbeddingModelId,
                  dims: 256,
                ),
              ),
            ),
          },
          embeddingModel: EmbeddingModelInfo(
            id: defaultEmbeddingModelId,
            file: defaultEmbeddingModelId,
            sha256: validSha,
            sizeBytes: 10,
            dims: 256,
          ),
        );
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.isLanguageInstalled(any())).thenReturn(false);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);
        when(
          () => manifestClient.fetchManifest(retry: any(named: 'retry')),
        ).thenAnswer((_) async => manifest);
        when(
          () => manifestClient.resourceUrl(any()),
        ).thenReturn(Uri.parse('https://example.com/$defaultEmbeddingModelId'));
        when(
          () => manifestClient.fallbackResourceUrl(any()),
        ).thenReturn(null);
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenThrow(StateError('boom'));

        final cubit = SettingsCubit(
          language: 'en',
          resources: resources,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();
        await cubit.installSemanticSearch('en');
        expect(cubit.state.moduleError, isA<StateError>());
        expect(cubit.state.error, isNull);
        expect(cubit.state.activeModuleId, isNull);
      },
    );

    test(
      'SettingsCubit uninstalls stale vectors when installing a new model',
      () async {
        SharedPreferences.setMockInitialValues({});
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final manifest = CorpusManifest(
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: validSha,
              sizeBytes: 10,
              version: '1.0+7',
              schemaVersion: 3,
              modules: CorpusModulesInfo(
                vectors: CorpusVectorInfo(
                  file: 'en.vec.bin.gz',
                  sha256: validSha,
                  sizeBytes: 10,
                  modelId: defaultEmbeddingModelId,
                  dims: 320,
                ),
              ),
            ),
          },
          embeddingModel: EmbeddingModelInfo(
            id: defaultEmbeddingModelId,
            file: defaultEmbeddingModelId,
            sha256: validSha,
            sizeBytes: 10,
            dims: 320,
          ),
        );
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.isLanguageInstalled(any())).thenReturn(true);
        when(
          () => resources.isModulePresent(
            defaultEmbeddingModelId,
            isModel: true,
          ),
        ).thenReturn(false);
        when(
          () => resources.isModulePresent(any()),
        ).thenAnswer((inv) => inv.positionalArguments.first == 'en.vec.bin.gz');
        when(
          () =>
              resources.uninstallModule(any(), isModel: any(named: 'isModel')),
        ).thenAnswer((_) async {});
        when(
          () => manifestClient.fetchManifest(retry: any(named: 'retry')),
        ).thenAnswer((_) async => manifest);
        when(
          () => manifestClient.resourceUrl(any()),
        ).thenReturn(Uri.parse('https://example.com/file'));
        when(
          () => manifestClient.fallbackResourceUrl(any()),
        ).thenReturn(null);
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async => File('dummy'));

        final cubit = SettingsCubit(
          language: 'en',
          resources: resources,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();
        await cubit.installSemanticSearch('en');

        verify(() => resources.uninstallModule('en.vec.bin.gz')).called(1);
        verify(
          () => resources.installModule(
            defaultEmbeddingModelId,
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: true,
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).called(1);
        verify(
          () => resources.installModule(
            'en.vec.bin.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).called(1);
      },
    );
  });

  group(
    'HomeView, ReaderPage, and OnboardingPage modular UI',
    () {
      testWidgets('ReaderPage renders ReaderDownloading state', (tester) async {
        final cubit = _MockReaderCubit();
        final poem = Poem(
          id: 1,
          title: 'Loading Verse',
          authorNames: 'Sergei Yesenin',
          body: '',
          year: '1913',
          poemKey: 'ru:1',
          language: 'ru',
          contentHash: 'a' * 64,
          bodyDownloaded: false,
          firstLine: 'White birch beneath my window',
        );
        when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
        when(() => cubit.state).thenReturn(ReaderDownloading(poem));

        await tester.pumpWidget(
          BlocProvider<ReaderCubit>.value(
            value: cubit,
            child: _wrap(const ReaderView(reviewMode: false)),
          ),
        );
        await tester.pump();
        expect(find.text('Loading Verse'), findsOne);
        expect(find.text('Sergei Yesenin'), findsOne);
        expect(find.text('1913'), findsOne);
        expect(find.text('White birch beneath my window'), findsOne);
        expect(find.text('Downloading poem text…'), findsOne);
      });

      testWidgets(
        'HomeView hides hybrid search chip and shows undownloaded cloud icon',
        (tester) async {
          registerFallbackValue(const PoemFilterState());
          final cubit = _MockSearchCubit();
          when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
          when(
            () => cubit.load(
              query: any(named: 'query'),
              activeLanguages: any(named: 'activeLanguages'),
              filters: any(named: 'filters'),
              poemLimit: any(named: 'poemLimit'),
              immediate: any(named: 'immediate'),
            ),
          ).thenReturn(null);
          when(() => cubit.state).thenReturn(
            SearchLoaded(
              [_samplePoem()],
              queryText: 'moon',
              semanticActive: true,
            ),
          );

          await tester.pumpWidget(
            BlocProvider<SearchCubit>.value(
              value: cubit,
              child: _wrap(const HomeView(language: 'en', languages: ['en'])),
            ),
          );
          await tester.enterText(
            find.byKey(const ValueKey('home-search-input')),
            'moon',
          );
          await tester.pump();
          expect(
            find.byKey(const ValueKey('search-hybrid-chip')),
            findsNothing,
          );
          expect(find.byIcon(Icons.cloud_download_outlined), findsOne);
        },
      );

      testWidgets(
        'OnboardingPage renders expandable resource tree and toggles modules',
        (tester) async {
          final cubit = _MockOnboardingCubit();
          final controller = StreamController<OnboardingState>.broadcast();
          addTearDown(controller.close);
          when(() => cubit.stream).thenAnswer((_) => controller.stream);
          when(() => cubit.toggleLanguage(any())).thenReturn(null);
          when(
            () => cubit.toggleModule(
              any(),
              fts: any(named: 'fts'),
              semantic: any(named: 'semantic'),
              speechModel: any(named: 'speechModel'),
            ),
          ).thenReturn(null);

          const s1 = OnboardingState.languageSelection(
            selectedLanguages: ['en'],
            selections: {
              'en': LanguageDownloadSelection(
                enabled: true,
                fts: true,
                semantic: true,
                speechModel: true,
              ),
              'ru': LanguageDownloadSelection(),
            },
            catalogPackBytes: {'en': 5 * 1024 * 1024},
          );
          when(() => cubit.state).thenReturn(s1);

          await tester.pumpWidget(
            BlocProvider<OnboardingCubit>.value(
              value: cubit,
              child: _wrap(const OnboardingView(isWeb: false)),
            ),
          );
          await tester.pump();

          await tester.tap(
            find.byKey(const ValueKey('onboarding-expand-en')),
          );
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('onboarding-mod-en-fts')),
          );
          verify(() => cubit.toggleModule('en', fts: false)).called(1);

          final speechRow = find.byKey(
            const ValueKey('onboarding-mod-en-speech'),
          );
          await tester.ensureVisible(speechRow);
          await tester.tap(speechRow);
          verify(() => cubit.toggleModule('en', speechModel: false)).called(1);

          const s3 = OnboardingState.languageSelection(
            catalogPackBytes: {'en': 5 * 1024 * 1024},
          );
          when(() => cubit.state).thenReturn(s3);
          controller.add(s3);
          await tester.pump();
          final expectedRuMb = (fallbackCatalogPackBytes['ru']! / (1024 * 1024))
              .round();
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('onboarding-lang-ru')),
              matching: find.textContaining('Catalog ~$expectedRuMb MB'),
            ),
            findsOne,
          );

          // Exercise fallbackCatalogPackBytes in estimateOnboardingDownloadMb.
          expect(
            estimateOnboardingDownloadMb(
              languages: const ['ru'],
              fastStart: true,
              deferSpeechModel: true,
            ),
            expectedRuMb,
          );
        },
      );
    },
  );

  group('App FTS/semantic wiring and PoetryRepository helpers', () {
    test(
      'PoetryRepository.isSemanticSearchReady and onProgress callback',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Author', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'P',
            'author_names': 'Author',
            'body': '',
            'year': null,
            'alt_titles': null,
            'poemKey': 'en:1',
            'language': 'en',
            'contentHash': validSha,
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
              poemBodies: [(poemKey: 'en:1', body: 'Body')],
              passages: [],
            ),
          }),
        );
        expect(repo.isSemanticSearchReady(const ['en']), isTrue);

        final progress = <(int, int)>[];
        await repo.downloadAuthorPoems(
          'Author',
          onProgress: (done, total) => progress.add((done, total)),
        );
        expect(progress, [(0, 1), (1, 1)]);
      },
    );

    testWidgets(
      'App wires ftsDatabaseOpener, closes removed FTS, and handles unmount',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_languages': ['en', 'ru'],
          'installed_corpus_version': corpusDataVersion,
          'speech_model_deferred': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final ftsByLang = <String, _FakeFtsDatabase>{
          'en': _FakeFtsDatabase(),
          'ru': _FakeFtsDatabase(),
        };
        final modelBytes = StaticEmbedder.encodeBytes(
          vocab: const ['hi'],
          dims: 32,
          scales: Float32List.fromList([1]),
          weights: Int8List.fromList(List<int>.filled(32, 1)),
        );

        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isLanguageInstalled(any())).thenReturn(true);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(true);
        when(
          () => resources.readGunzippedModuleBytes(
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenAnswer((_) async => modelBytes);
        when(manifestClient.fetchManifest).thenAnswer(
          (_) async => const CorpusManifest(packs: {}),
        );
        when(manifestClient.resolveTargetVersion).thenAnswer(
          (_) async => corpusDataVersion,
        );
        when(() => manifestClient.activeVersion).thenReturn(corpusDataVersion);

        final openedDbs = <AppDatabase>[];
        await tester.pumpWidget(
          App(
            prefs: Future.value(prefs),
            resources: resources,
            manifestClient: manifestClient,
            databaseOpener: (_) {
              final db = AppDatabase(NativeDatabase.memory());
              openedDbs.add(db);
              return db;
            },
            ftsDatabaseOpener: (lang) async => ftsByLang[lang],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Invoke semanticSearch callbacks via the mounted PoetryRepository.
        final element = tester.element(find.byType(Scaffold).first);
        final repo = element.read<PoetryRepository>();
        expect(repo.isSemanticSearchReady(const ['en']), isTrue);
        await repo.semanticSearch?.search('hi', const ['en']);

        verify(
          () => resources.isModulePresent(
            defaultEmbeddingModelId,
            isModel: true,
          ),
        ).called(greaterThan(0));
        verify(
          () => resources.readGunzippedModuleBytes(
            defaultEmbeddingModelId,
            isModel: true,
          ),
        ).called(greaterThan(0));

        // Disabling 'ru' closes its FTS database in _syncFtsDatabases.
        final home = tester.widget<HomePage>(find.byType(HomePage));
        await home.onToggleLanguage!('ru', enabled: false);
        await tester.pump();
        expect(ftsByLang['ru']!.closed, isTrue);

        // Unmount closes remaining open FTS db.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(ftsByLang['en']!.closed, isTrue);
        for (final db in openedDbs) {
          await db.close();
        }
      },
    );

    testWidgets(
      'App closes late-opened FTS database if unmounted during open',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_languages': ['en'],
          'installed_corpus_version': corpusDataVersion,
          'speech_model_deferred': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final completer = Completer<FtsDatabase?>();
        final lateFts = _FakeFtsDatabase();

        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isLanguageInstalled('en')).thenReturn(true);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(manifestClient.fetchManifest).thenAnswer(
          (_) async => const CorpusManifest(packs: {}),
        );
        when(manifestClient.resolveTargetVersion).thenAnswer(
          (_) async => corpusDataVersion,
        );
        when(() => manifestClient.activeVersion).thenReturn(corpusDataVersion);

        final openedDbs = <AppDatabase>[];
        await tester.pumpWidget(
          App(
            prefs: Future.value(prefs),
            resources: resources,
            manifestClient: manifestClient,
            databaseOpener: (_) {
              final db = AppDatabase(NativeDatabase.memory());
              openedDbs.add(db);
              return db;
            },
            ftsDatabaseOpener: (_) => completer.future,
          ),
        );
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        completer.complete(lateFts);
        await tester.pump();
        expect(lateFts.closed, isTrue);
        for (final db in openedDbs) {
          await db.close();
        }
      },
    );

    testWidgets(
      'App reloads FTS database on onFtsModuleChanged and closes on unmount',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_languages': ['en'],
          'installed_corpus_version': corpusDataVersion,
          'speech_model_deferred': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isLanguageInstalled('en')).thenReturn(true);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(manifestClient.fetchManifest).thenAnswer(
          (_) async => const CorpusManifest(packs: {}),
        );
        when(manifestClient.resolveTargetVersion).thenAnswer(
          (_) async => corpusDataVersion,
        );
        when(() => manifestClient.activeVersion).thenReturn(corpusDataVersion);

        final first = _FakeFtsDatabase();
        final second = _FakeFtsDatabase();
        final third = _FakeFtsDatabase();
        final lateCompleter = Completer<FtsDatabase?>();
        var calls = 0;
        final openedDbs = <AppDatabase>[];

        await tester.pumpWidget(
          App(
            prefs: Future.value(prefs),
            resources: resources,
            manifestClient: manifestClient,
            databaseOpener: (_) {
              final db = AppDatabase(NativeDatabase.memory());
              openedDbs.add(db);
              return db;
            },
            ftsDatabaseOpener: (_) async {
              calls++;
              if (calls == 1) return first;
              if (calls == 2) return second;
              return lateCompleter.future;
            },
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final home = tester.widget<HomePage>(find.byType(HomePage));
        await home.onFtsModuleChanged!('en');
        await tester.pump();
        expect(first.closed, isTrue);
        expect(second.closed, isFalse);

        final pendingReload = home.onFtsModuleChanged!('en');
        await tester.pump();
        expect(second.closed, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        lateCompleter.complete(third);
        await pendingReload;
        expect(third.closed, isTrue);

        for (final db in openedDbs) {
          await db.close();
        }
      },
    );
  });
}
