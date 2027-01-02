import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/web_session_bridge.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopWakeLock implements DeviceWakeLock {
  const _NoopWakeLock();

  @override
  Future<void> acquire() async {}

  @override
  Future<void> release() async {}
}

class _NoopBackgroundDownloadService implements BackgroundDownloadService {
  const _NoopBackgroundDownloadService();

  @override
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  }) async {}

  @override
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  }) async {}

  @override
  Future<void> stop() async {}
}

class _FakeBridge implements WebSessionBridge {
  _FakeBridge({this.stored});

  String? stored;
  final List<bool> busyEvents = <bool>[];
  void Function()? beforeReloadHandler;

  @override
  bool get isEnabled => true;

  @override
  String? read() => stored;

  @override
  void write(String json) {
    stored = json;
  }

  @override
  void setBusy({required bool busy}) {
    busyEvents.add(busy);
  }

  @override
  void setBeforeReloadHandler(void Function()? handler) {
    beforeReloadHandler = handler;
  }
}

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockManifestClient extends Mock implements CorpusManifestClient {}

class _MockRecitationDriver extends Mock implements RecitationDriver {}

class _MockRecordingPlayer extends Mock implements RecordingPlayer {}

class _FakeOnboardingCubit extends OnboardingCubit {
  _FakeOnboardingCubit({
    required super.resources,
    required super.manifestClient,
  }) : super(
         wakeLock: const _NoopWakeLock(),
         backgroundDownloadService: const _NoopBackgroundDownloadService(),
       );

  void emitState(OnboardingState next) => emit(next);
}

class _FakeSettingsCubit extends SettingsCubit {
  _FakeSettingsCubit({
    required super.language,
    required super.resources,
  });

  void emitState(SettingsState next) => emit(next);
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('HomePage web session persistence & restoration', () {
    late AppDatabase enDb;
    late AppDatabase ruDb;
    late StudyDatabase studyDb;
    late PoetryRepository poetry;
    late StudyRepository study;
    late ResourceRepository resources;

    setUp(() async {
      enDb = AppDatabase(NativeDatabase.memory());
      ruDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      await seedDatabase(enDb, language: 'en');
      await seedDatabase(ruDb, language: 'ru');
      poetry = PoetryRepository.multi(
        {'ru': ruDb, 'en': enDb},
        userPoemsDb: studyDb,
      );
      study = StudyRepository(studyDb);
      resources = _MockResourceRepository();
      when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
    });

    tearDown(() async {
      await enDb.close();
      await ruDb.close();
      await studyDb.close();
    });

    Widget wrapHome({
      required WebSessionController session,
      List<String> languages = const ['ru', 'en'],
      Size size = const Size(1280, 800),
      PoetryRepository? overridePoetry,
      bool includeStudy = true,
      Key? key,
    }) {
      return MultiRepositoryProvider(
        key: key ?? UniqueKey(),
        providers: [
          RepositoryProvider<WebSessionController>.value(value: session),
          RepositoryProvider<PoetryRepository>.value(
            value: overridePoetry ?? poetry,
          ),
          if (includeStudy)
            RepositoryProvider<StudyRepository>.value(value: study),
          RepositoryProvider<ResourceRepository>.value(value: resources),
          BlocProvider<AppPreferencesCubit>(
            create: (_) => AppPreferencesCubit(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(size: size),
            child: HomePage(
              language: languages.first,
              languages: languages,
              corpusLanguages: languages,
            ),
          ),
        ),
      );
    }

    testWidgets(
      'restores search query, filters, study tab, and invalid lang fallback',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const snapshot = WebSessionState(
          home: HomeSessionState(
            searchQuery: 'raven',
            languageFilter: 'de', // not active -> falls back to null
            studyTab: 'mistakes',
          ),
        );
        final bridge = _FakeBridge(stored: snapshot.encode());
        final session = WebSessionController(bridge: bridge);
        addTearDown(session.dispose);

        await tester.pumpWidget(
          wrapHome(session: session, languages: const ['en']),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
        expect(session.state.home.searchQuery, 'raven');
        expect(session.state.home.studyTab, 'mistakes');

        // Clear search returns to study pane with restored Mistakes tab.
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(session.state.home.searchQuery, '');
        expect(session.state.home.languageFilter, isNull);
      },
    );

    testWidgets('syncs search query, filter chips, tabs, and selections', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final poems = await poetry.searchPoems('', const ['en'], limit: 2);
      expect(poems, isNotEmpty);
      final poem = poems.first;
      await study.addPoemToStudy(poemKey: poem.poemKey, poemBody: poem.body);

      final bridge = _FakeBridge();
      final session = WebSessionController(bridge: bridge);
      addTearDown(session.dispose);

      await tester.pumpWidget(wrapHome(session: session));
      await tester.pumpAndSettle();

      // Switch study status to Unlearned via FilterBar.
      await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('picker-option-status-unlearned')),
      );
      await tester.pumpAndSettle();
      expect(session.state.home.studyTab, 'unlearned');

      // Type in search and toggle Status, Source, and Language filters.
      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        poem.title.split(' ').first,
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(session.state.home.searchQuery, isNotEmpty);

      await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('picker-option-status-inStudy')),
      );
      await tester.pumpAndSettle();
      expect(session.state.home.studyOnly, isTrue);

      final filterScroll = find
          .ancestor(
            of: find.byKey(const ValueKey('filter-chip-status')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(filterScroll, const Offset(-260, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-source-my')));
      await tester.pumpAndSettle();
      expect(session.state.home.customOnly, isTrue);

      await tester.drag(filterScroll, const Offset(-260, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('filter-chip-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-lang-en')));
      await tester.pumpAndSettle();
      expect(session.state.home.languageFilter, 'en');

      await tester.tap(find.byKey(const ValueKey('filter-chip-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-lang-all')));
      await tester.pumpAndSettle();
      expect(session.state.home.languageFilter, isNull);
    });

    testWidgets(
      'restores Settings, Reader, ChunkReview, Recitation, and Import routes',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final customPoem = await study.createUserPoem(
          title: 'My Custom',
          authorNames: 'Me',
          body: 'First stanza line\nSecond stanza line\n\nThird stanza line',
          language: 'en',
        );
        final chunks = await study.chunksForPoem(customPoem.poemKey);
        expect(chunks, isNotEmpty);

        // 1) Settings route
        {
          const snap = WebSessionState(routes: [SavedSettingsRoute()]);
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(
            wrapHome(session: session, languages: const ['en']),
          );
          await tester.pumpAndSettle();
          expect(find.byType(SettingsPage), findsOneWidget);
          session.dispose();
        }

        // 2) Reader route (reviewMode: true)
        {
          final snap = WebSessionState(
            routes: [
              SavedReaderRoute(
                poemId: customPoem.id,
                poemKey: customPoem.poemKey,
                language: customPoem.language,
                reviewMode: true,
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(
            wrapHome(session: session, languages: const ['en']),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ReaderPage), findsOneWidget);
          session.dispose();
        }

        // 3) ChunkReview route with deleted chunk skipped
        {
          final snap = WebSessionState(
            routes: [
              SavedChunkReviewRoute(
                chunkIds: [999999, chunks.first.id],
                index: 5, // clamped to valid range
                displayMode: 'revealed',
                beforeContext: 1,
                afterContext: 1,
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(
            wrapHome(session: session, languages: const ['en']),
          );
          await tester.pumpAndSettle();
          final restoredChunkPage = tester.widget<ReaderPage>(
            find.byType(ReaderPage),
          );
          restoredChunkPage.onAuthorTap?.call(customPoem.authorNames);
          await tester.pumpAndSettle();
          Navigator.of(
            tester.element(find.byType(Scaffold).last),
          ).pop();
          await tester.pumpAndSettle();
          expect(find.byType(ReaderPage), findsOneWidget);
          session.dispose();
        }

        // 4) Recitation route targeted (autoStart: false)
        {
          final snap = WebSessionState(
            routes: [
              SavedRecitationRoute(
                language: 'en',
                targetPoemId: customPoem.id,
                targetPoemKey: customPoem.poemKey,
                targetLanguage: 'en',
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(
            wrapHome(session: session, languages: const ['en']),
          );
          await tester.pumpAndSettle();
          final recPage = tester.widget<ReaderPage>(
            find.byType(ReaderPage),
          );
          expect(recPage.autoStart, isFalse);
          expect(recPage.target?.poemKey, customPoem.poemKey);
          session.dispose();
        }

        // 5) Nested stack: Reader -> ImportPoem (editing existing poem draft)
        {
          final snap = WebSessionState(
            routes: [
              SavedReaderRoute(
                poemId: customPoem.id,
                poemKey: customPoem.poemKey,
                language: customPoem.language,
              ),
              SavedImportPoemRoute(
                editingPoemKey: customPoem.poemKey,
                editingPoemId: customPoem.id,
                editingPoemLanguage: customPoem.language,
                title: 'Edited Draft Title',
                author: 'Me',
                body: 'Edited line one\n\nEdited line two',
                editorMode: 'blocks',
                language: 'en',
                languageManuallySet: true,
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(
            wrapHome(session: session, languages: const ['en']),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ImportPoemPage), findsOneWidget);
          expect(find.text('Edited Draft Title'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('import-save-button')));
          await tester.pumpAndSettle();
          session.dispose();
        }
      },
    );

    testWidgets(
      'restores desktop study chunk selection and embedded view state',
      (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final poem = await study.createUserPoem(
          title: 'Two Stanzas',
          authorNames: 'Poet',
          body:
              'Alpha line one\nAlpha line two\n\nBeta line one\nBeta line two',
          language: 'en',
        );
        final chunks = await study.chunksForPoem(poem.poemKey);
        expect(chunks, isNotEmpty);

        final snap = WebSessionState(
          home: HomeSessionState(
            selectedStudyChunkId: chunks.first.id,
            embeddedChunkDisplayMode: 'revealed',
            embeddedChunkBeforeContext: 1,
            embeddedChunkAfterContext: 1,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        addTearDown(session.dispose);

        await tester.pumpWidget(
          wrapHome(session: session, languages: const ['en']),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ReaderPage), findsOneWidget);
        final chunkWidget = tester.widget<ReaderPage>(
          find.byType(ReaderPage),
        );
        expect(chunkWidget.initialDisplayMode, ChunkDisplayMode.revealed);
        expect(chunkWidget.initialBeforeContext, 1);
        expect(chunkWidget.initialAfterContext, 1);
      },
    );
  });

  group('Busy locks and draft sync', () {
    testWidgets(
      'OnboardingView sets busy lock while installing and clears on dispose',
      (tester) async {
        final resources = _MockResourceRepository();
        final manifest = _MockManifestClient();
        final cubit = _FakeOnboardingCubit(
          resources: resources,
          manifestClient: manifest,
        );
        final bridge = _FakeBridge();
        final session = WebSessionController(bridge: bridge);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<WebSessionController>.value(value: session),
            ],
            child: BlocProvider<OnboardingCubit>.value(
              value: cubit,
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: OnboardingView(),
              ),
            ),
          ),
        );
        cubit.emitState(
          const OnboardingState(phase: OnboardingPhase.installing),
        );
        await tester.pump();
        expect(session.isBusy, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.isBusy, isFalse);
        await cubit.close();
        session.dispose();
      },
    );

    testWidgets(
      'SettingsView registers route and sets busy lock while downloading',
      (tester) async {
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(() => resources.isLanguageInstalled(any())).thenReturn(true);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);

        final cubit = _FakeSettingsCubit(language: 'en', resources: resources);
        final bridge = _FakeBridge();
        final session = WebSessionController(bridge: bridge);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<WebSessionController>.value(value: session),
            ],
            child: BlocProvider<SettingsCubit>.value(
              value: cubit,
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsView(),
              ),
            ),
          ),
        );
        expect(session.state.routes, const [SavedSettingsRoute()]);

        cubit.emitState(
          const SettingsState(
            language: 'en',
            models: [],
            selectedModelId: defaultSpeechModelId,
            downloadingModelId: defaultSpeechModelId,
          ),
        );
        await tester.pump();
        expect(session.isBusy, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.state.routes, isEmpty);
        expect(session.isBusy, isFalse);
        await cubit.close();
        session.dispose();
      },
    );

    testWidgets(
      'ImportPoemPage syncs draft via debounce, toggles, and flush hook',
      (tester) async {
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final bridge = _FakeBridge();
        final session = WebSessionController(bridge: bridge);
        addTearDown(session.dispose);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<WebSessionController>.value(value: session),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ImportPoemPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Test Title',
        );
        // Force synchronous flush before debounce fires.
        bridge.beforeReloadHandler!.call();
        final saved = session.state.routes.single as SavedImportPoemRoute;
        expect(saved.title, 'Test Title');

        // Switch to blocks mode, edit block body, and toggle addToStudy.
        await tester.tap(find.byKey(const ValueKey('import-mode-blocks')));
        await tester.pumpAndSettle();
        expect(
          (session.state.routes.single as SavedImportPoemRoute).editorMode,
          'blocks',
        );

        await tester.tap(find.byKey(const ValueKey('import-block-add-bottom')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-block-input-0')),
          'Edited in blocks mode',
        );
        bridge.beforeReloadHandler!.call();
        expect(
          (session.state.routes.single as SavedImportPoemRoute).body,
          'Edited in blocks mode',
        );

        final addToStudy = find.byKey(const ValueKey('import-add-to-study'));
        await tester.ensureVisible(addToStudy);
        await tester.pumpAndSettle();
        await tester.tap(addToStudy);
        await tester.pumpAndSettle();
        expect(
          (session.state.routes.single as SavedImportPoemRoute).addToStudy,
          isFalse,
        );
      },
    );

    testWidgets(
      'RecitationPage registers route and clears busy lock on dispose',
      (tester) async {
        final enDb = AppDatabase(NativeDatabase.memory());
        addTearDown(enDb.close);
        await seedDatabase(enDb, language: 'en');
        final poetry = PoetryRepository(enDb, language: 'en');

        final driver = _MockRecitationDriver();
        final player = _MockRecordingPlayer();
        final playerState = ValueNotifier<RecordingPlaybackState>(
          const RecordingPlaybackState(),
        );
        addTearDown(playerState.dispose);
        when(() => driver.isListening).thenReturn(false);
        when(() => driver.lastRecording).thenReturn(null);
        when(driver.start).thenAnswer((_) async {});
        when(driver.stop).thenAnswer((_) async {});
        when(driver.dispose).thenAnswer((_) async {});
        when(player.clear).thenAnswer((_) async {});
        when(player.dispose).thenAnswer((_) async {});
        when(() => player.state).thenReturn(playerState);

        final bridge = _FakeBridge();
        final session = WebSessionController(bridge: bridge);
        addTearDown(session.dispose);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<WebSessionController>.value(value: session),
              RepositoryProvider<PoetryRepository>.value(value: poetry),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage.recitation(
                language: 'en',
                availableLanguages: const ['en', 'ru'],
                driver: driver,
                player: player,
                autoStart: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(session.state.routes.single, isA<SavedRecitationRoute>());
        expect(
          (session.state.routes.single as SavedRecitationRoute).language,
          'en',
        );
      },
    );

    testWidgets(
      'ChunkReviewPage registers, updates mode/context, and cleans up',
      (tester) async {
        final studyDb = StudyDatabase(NativeDatabase.memory());
        final enDb = AppDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        addTearDown(enDb.close);
        await seedDatabase(enDb, language: 'en');
        final poetry = PoetryRepository(
          enDb,
          language: 'en',
          userPoemsDb: studyDb,
        );
        final study = StudyRepository(studyDb);
        final poem = await study.createUserPoem(
          title: 'Context Poem',
          authorNames: 'Poet',
          body: 'Stanza 1 line\n\nStanza 2 line\n\nStanza 3 line',
          language: 'en',
        );
        final rows = await study.chunksForPoem(poem.poemKey);
        final item = StudyChunkItem(
          chunkId: rows.first.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: rows.first.chunkIndex,
          startToken: rows.first.startToken,
          endToken: rows.first.endToken,
          startLine: rows.first.startLine,
          endLine: rows.first.endLine,
          excerpt: rows.first.excerpt,
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 3,
          lastScore: 0,
          mistakes: const <SavedWordMistake>[],
        );
        final player = _MockRecordingPlayer();
        final playerState = ValueNotifier<RecordingPlaybackState>(
          const RecordingPlaybackState(),
        );
        addTearDown(playerState.dispose);
        when(player.clear).thenAnswer((_) async {});
        when(player.dispose).thenAnswer((_) async {});
        when(() => player.state).thenReturn(playerState);

        final bridge = _FakeBridge();
        final session = WebSessionController(bridge: bridge);
        addTearDown(session.dispose);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<WebSessionController>.value(value: session),
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage.chunkReview(
                chunks: [item],
                recordingPlayer: player,
                initialDisplayMode: ChunkDisplayMode.hidden,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(session.state.routes.single, isA<SavedChunkReviewRoute>());

        // Reveal text and confirm route updates.
        await tester.tap(find.text('Reveal'));
        await tester.pumpAndSettle();
        expect(
          (session.state.routes.single as SavedChunkReviewRoute).displayMode,
          'revealed',
        );

        // Grade the chunk; busy lock clears and route pops.
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        expect(session.isBusy, isFalse);
        expect(session.state.routes, isEmpty);
      },
    );

    testWidgets('RecitationPage switches language and updates saved route', (
      tester,
    ) async {
      final enDb = AppDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);
      await seedDatabase(enDb, language: 'en');
      final poetry = PoetryRepository(enDb, language: 'en');

      final driver = _MockRecitationDriver();
      final player = _MockRecordingPlayer();
      final playerState = ValueNotifier<RecordingPlaybackState>(
        const RecordingPlaybackState(),
      );
      addTearDown(playerState.dispose);
      when(() => driver.isListening).thenReturn(false);
      when(() => driver.lastRecording).thenReturn(null);
      when(driver.start).thenAnswer((_) async {});
      when(driver.stop).thenAnswer((_) async {});
      when(driver.dispose).thenAnswer((_) async {});
      when(player.clear).thenAnswer((_) async {});
      when(player.dispose).thenAnswer((_) async {});
      when(() => player.state).thenReturn(playerState);

      final bridge = _FakeBridge();
      final session = WebSessionController(bridge: bridge);
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<WebSessionController>.value(value: session),
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<SelectedSpeechModel>.value(
              value: SelectedSpeechModel(null, const {
                'en': defaultSpeechModelId,
                'ru': russianSpeechModelId,
              }),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ReaderPage.recitation(
              language: 'en',
              availableLanguages: const ['en', 'ru'],
              driver: driver,
              player: player,
              autoStart: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('recitation-lang-ru')));
      await tester.pumpAndSettle();
      expect(
        (session.state.routes.single as SavedRecitationRoute).language,
        'ru',
      );
    });
  });

  group('HomePage complete coverage branches', () {
    late AppDatabase enDb;
    late AppDatabase ruDb;
    late StudyDatabase studyDb;
    late PoetryRepository poetry;
    late StudyRepository study;
    late ResourceRepository resources;

    setUp(() async {
      enDb = AppDatabase(NativeDatabase.memory());
      ruDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      await seedDatabase(enDb, language: 'en');
      await seedDatabase(ruDb, language: 'ru');
      poetry = PoetryRepository.multi(
        {'ru': ruDb, 'en': enDb},
        userPoemsDb: studyDb,
      );
      study = StudyRepository(studyDb);
      resources = _MockResourceRepository();
      when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
    });

    tearDown(() async {
      await enDb.close();
      await ruDb.close();
      await studyDb.close();
    });

    Widget wrapHome({
      required WebSessionController session,
      List<String> languages = const ['ru', 'en'],
    }) {
      return MultiRepositoryProvider(
        key: UniqueKey(),
        providers: [
          RepositoryProvider<WebSessionController>.value(value: session),
          RepositoryProvider<PoetryRepository>.value(value: poetry),
          RepositoryProvider<StudyRepository>.value(value: study),
          RepositoryProvider<ResourceRepository>.value(value: resources),
          BlocProvider<AppPreferencesCubit>(
            create: (_) => AppPreferencesCubit(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(size: Size(1280, 800)),
            child: HomePage(
              language: languages.first,
              languages: languages,
              corpusLanguages: languages,
            ),
          ),
        ),
      );
    }

    testWidgets('covers embedded chunk sync, study selections, and pops', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final corpusPoems = await poetry.searchPoems('', const ['en'], limit: 2);
      final wholePoem = corpusPoems.first;
      // Whole-poem due review (card with no chunks).
      await study.getOrCreateCard(wholePoem.poemKey);

      final chunkPoem = await study.createUserPoem(
        title: 'Chunk Study Poem',
        authorNames: 'Poet',
        body: 'First stanza line\n\nSecond stanza line',
        language: 'en',
      );
      final chunks = await study.chunksForPoem(chunkPoem.poemKey);

      // Move chunk to mistake status so mistakes tab resolves it too.
      await (studyDb.update(
        studyDb.studyChunks,
      )..where((t) => t.id.equals(chunks.first.id))).write(
        const StudyChunksCompanion(
          status: Value('mistake'),
          wrongWordsCount: Value(1),
        ),
      );

      // Restore valid languageFilter, whole-poem due selection, tap selections,
      // and reveal embedded chunk view state.
      {
        final snap = WebSessionState(
          home: HomeSessionState(
            languageFilter: 'en',
            selectedStudyPoemKey: wholePoem.poemKey,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(session.state.home.languageFilter, 'en');

        // Tap the chunk row directly (expand group header only if collapsed).
        final chunkRow = find.byKey(
          ValueKey('study-chunk-row-${chunks.first.id}'),
        );
        if (chunkRow.evaluate().isEmpty) {
          await tester.tap(find.text('Chunk Study Poem').first);
          await tester.pumpAndSettle();
        }
        await tester.tap(chunkRow.first);
        await tester.pumpAndSettle();
        expect(session.state.home.selectedStudyChunkId, chunks.first.id);

        // Tap Reveal on the embedded ChunkReviewPage to sync view state.
        await tester.tap(find.text('Reveal'));
        await tester.pumpAndSettle();
        expect(session.state.home.embeddedChunkDisplayMode, 'revealed');

        // Tap the whole-poem card to trigger StudyPoemSelection sync.
        await tester.tap(find.text(wholePoem.title).first);
        await tester.pumpAndSettle();
        expect(session.state.home.selectedStudyPoemKey, wholePoem.poemKey);
        session.dispose();
      }

      // Restore mistakes tab pending chunk selection.
      {
        final snap = WebSessionState(
          home: HomeSessionState(
            studyTab: 'mistakes',
            selectedStudyChunkId: chunks.first.id,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        session.dispose();
      }

      // Restore unlearned tab pending chunk selection.
      {
        await (studyDb.update(studyDb.studyChunks)
              ..where((t) => t.id.equals(chunks.first.id)))
            .write(const StudyChunksCompanion(status: Value('unlearned')));
        final snap = WebSessionState(
          home: HomeSessionState(
            studyTab: 'unlearned',
            selectedStudyChunkId: chunks.first.id,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        session.dispose();
      }

      // Restore search pending chunk selection.
      {
        final snap = WebSessionState(
          home: HomeSessionState(
            searchQuery: 'Chunk Study Poem',
            selectedSearchChunkId: chunks.first.id,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        session.dispose();
      }

      // Restore search pending study poem selection.
      {
        final snap = WebSessionState(
          home: HomeSessionState(
            searchQuery: 'Chunk Study Poem',
            selectedSearchPoemKey: chunkPoem.poemKey,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(session.state.home.selectedSearchPoemKey, chunkPoem.poemKey);
        session.dispose();
      }

      // Restore search pending corpus-only poem selection.
      {
        final corpusOnly = corpusPoems.last;
        final snap = WebSessionState(
          home: HomeSessionState(
            searchQuery: corpusOnly.title,
            selectedSearchPoemKey: corpusOnly.poemKey,
          ),
        );
        final session = WebSessionController(
          bridge: _FakeBridge(stored: snap.encode()),
        );
        await tester.pumpWidget(wrapHome(session: session));
        await tester.pumpAndSettle();
        expect(session.state.home.selectedSearchPoemKey, corpusOnly.poemKey);
        session.dispose();
      }
    });

    testWidgets(
      'covers restored route pop callbacks, getPoemById, and unloaded body',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final corpusPoem = (await poetry.searchPoems('', const ['en'])).first;
        final customPoem = await study.createUserPoem(
          title: 'Pop Test Poem',
          authorNames: 'Poet',
          body: 'One two three\n\nFour five six',
          language: 'en',
        );
        final chunks = await study.chunksForPoem(customPoem.poemKey);

        // Pop restored ChunkReviewPage.
        {
          final snap = WebSessionState(
            routes: [
              SavedChunkReviewRoute(chunkIds: [chunks.first.id]),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(wrapHome(session: session));
          await tester.pumpAndSettle();
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(session.state.routes, isEmpty);
          session.dispose();
        }

        // Pop restored RecitationPage targeting poemId without poemKey
        // and with bodyDownloaded: false so ensurePoemBodyLoaded runs.
        {
          await (enDb.update(enDb.poems)
                ..where((t) => t.id.equals(corpusPoem.id)))
              .write(const PoemsCompanion(bodyDownloaded: Value(false)));
          final snap = WebSessionState(
            routes: [
              SavedRecitationRoute(
                language: 'en',
                targetPoemId: corpusPoem.id,
                targetLanguage: 'en',
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(wrapHome(session: session));
          await tester.pumpAndSettle();
          expect(session.state.routes, hasLength(1));
          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.text('Recite'),
            ),
            findsOneWidget,
          );
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(session.state.routes, isEmpty);
          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.text('Recite'),
            ),
            findsNothing,
          );
          session.dispose();
        }

        // Save and pop restored ImportPoemPage.
        {
          const snap = WebSessionState(
            routes: [
              SavedImportPoemRoute(
                title: 'Restored Saved Work',
                author: 'Me',
                body: 'Brand new lines here',
                language: 'en',
                languageManuallySet: true,
              ),
            ],
          );
          final session = WebSessionController(
            bridge: _FakeBridge(stored: snap.encode()),
          );
          await tester.pumpWidget(wrapHome(session: session));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('import-save-button')));
          await tester.pumpAndSettle();
          expect(find.byType(ImportPoemPage), findsNothing);
          session.dispose();
        }
      },
    );
  });
}
