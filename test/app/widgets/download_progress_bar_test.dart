import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _FakeSemanticSearch extends Mock implements SemanticSearchService {}

Widget _wrapApp(
  Widget home, {
  List<RepositoryProvider<dynamic>> providers = const [],
  AppPreferencesCubit? prefsCubit,
}) {
  Widget app = MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: home,
  );
  if (prefsCubit != null) {
    app = BlocProvider<AppPreferencesCubit>.value(
      value: prefsCubit,
      child: app,
    );
  }
  if (providers.isNotEmpty) {
    app = MultiRepositoryProvider(providers: providers, child: app);
  }
  return app;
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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() {
    registerFallbackValue(Uri.parse('https://example.com'));
  });

  group('DownloadProgressBar', () {
    testWidgets('renders indeterminate bar with label', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(body: DownloadProgressBar(label: 'Downloading…')),
        ),
      );
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull);
      expect(find.text('Downloading…'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
    });

    testWidgets('renders determinate bytes, percentage, and cancel', (
      tester,
    ) async {
      var canceled = false;
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: DownloadProgressBar(
              label: 'Model',
              receivedBytes: 10 * 1024 * 1024,
              totalBytes: 32 * 1024 * 1024,
              onCancel: () => canceled = true,
              cancelKey: const ValueKey('test-cancel'),
            ),
          ),
        ),
      );
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('10 of 32 MB'), findsOneWidget);
      expect(find.text('31%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('test-cancel')));
      expect(canceled, isTrue);
    });

    testWidgets('supports detailText and centered layout', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: DownloadProgressBar(
              label: 'Fetching corpus',
              progress: 0.5,
              detailText: '3 of 6 poems',
              centered: true,
              onCancel: () {},
            ),
          ),
        ),
      );
      expect(find.text('Fetching corpus'), findsOneWidget);
      expect(find.text('3 of 6 poems'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('renders queued state when isQueued without detailText', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: DownloadProgressBar(label: 'Queued item', isQueued: true),
          ),
        ),
      );
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, 0.0);
      expect(find.text('Queued'), findsOneWidget);
    });

    testWidgets(
      'renders extracting state with percent and no MB or top label',
      (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: DownloadProgressBar(
                label: 'Downloading…',
                receivedBytes: 50 * 1024 * 1024,
                totalBytes: 100 * 1024 * 1024,
                isExtracting: true,
              ),
            ),
          ),
        );
        final bar = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(bar.value, 0.5);
        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.text('50%'), findsOneWidget);
        expect(find.text('Downloading…'), findsNothing);
        expect(find.textContaining('MB'), findsNothing);

        // Explicit progress override and zero-total indeterminate fallback.
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: DownloadProgressBar(
                label: 'Downloading…',
                progress: 0.75,
                isExtracting: true,
              ),
            ),
          ),
        );
        expect(find.text('75%'), findsOneWidget);

        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: DownloadProgressBar(
                label: 'Downloading…',
                isExtracting: true,
              ),
            ),
          ),
        );
        final indetBar = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(indetBar.value, isNull);
        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.textContaining('%'), findsNothing);
      },
    );

    testWidgets('renders preparing state as indeterminate without percent', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: DownloadProgressBar(
              label: 'Downloading…',
              receivedBytes: 100,
              totalBytes: 100,
              isPreparing: true,
            ),
          ),
        ),
      );
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull);
      expect(find.text('Preparing…'), findsOneWidget);
      expect(find.text('Downloading…'), findsNothing);
      expect(find.textContaining('%'), findsNothing);
    });
  });

  group('HomePage search index DownloadProgressBar & cancel', () {
    testWidgets('streams progress and cancels without error', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Short Poem',
          'author_names': 'Test Author',
          'body': 'A bright star shines',
          'poemKey': 'poetree:en:1',
          'language': 'en',
          'contentHash': 'a' * 64,
        },
      ]);

      final poetry = PoetryRepository(db, userPoemsDb: studyDb);
      final study = StudyRepository(studyDb);
      final resources = _MockResourceRepository();
      final manifestClient = _MockCorpusManifestClient();
      final states = StreamController<ResourceState>.broadcast(sync: true);
      addTearDown(states.close);
      final installGate = Completer<File>();
      var canceledId = '';

      when(() => resources.states).thenAnswer((_) => states.stream);
      when(() => resources.cancel(any())).thenAnswer((inv) {
        canceledId = inv.positionalArguments.first as String;
        if (!installGate.isCompleted) {
          installGate.completeError(InstallCanceledException(canceledId));
        }
      });
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => installGate.future);
      when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
        (_) async => const CorpusManifest(
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: 'abc',
              sizeBytes: 1024,
              version: '1.0+1',
              modules: CorpusModulesInfo(
                fts: ResourceFileInfo(
                  file: 'en.fts.db.gz',
                  sha256: 'f1',
                  sizeBytes: 10 * 1024 * 1024,
                ),
              ),
            ),
          },
        ),
      );
      when(() => manifestClient.resourceUrl(any())).thenAnswer(
        (inv) => Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
      );
      when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<StudyRepository>.value(value: study),
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider<CorpusManifestClient>.value(
              value: manifestClient,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Short',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('search-index-install-fts')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('search-index-install-progress')),
        findsOneWidget,
      );

      states.add(
        const ResourceState(
          id: 'en.fts.db.gz',
          phase: ResourcePhase.downloading,
          receivedBytes: 5 * 1024 * 1024,
          totalBytes: 10 * 1024 * 1024,
        ),
      );
      await tester.pump();
      expect(find.text('5 of 10 MB'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);

      states.add(
        const ResourceState(
          id: 'en.fts.db.gz',
          phase: ResourcePhase.extracting,
          receivedBytes: 2 * 1024 * 1024,
          totalBytes: 10 * 1024 * 1024,
        ),
      );
      await tester.pump();
      expect(find.text('Extracting…'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(find.text('Downloading search index…'), findsNothing);

      states.add(
        const ResourceState(
          id: 'en.fts.db.gz',
          phase: ResourcePhase.preparing,
        ),
      );
      await tester.pump();
      expect(find.text('Preparing…'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('search-index-install-cancel')),
      );
      await tester.pumpAndSettle();

      expect(canceledId, 'en.fts.db.gz');
      expect(
        find.byKey(const ValueKey('search-index-install-progress')),
        findsNothing,
      );
      expect(find.textContaining('Could not download'), findsNothing);
    });
  });

  group('Settings structured sections, search, and module cancel', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('renders 5 section headers, filters live, and clears search', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      final resources = _MockResourceRepository();
      when(() => resources.states).thenAnswer((_) => const Stream.empty());
      when(() => resources.isModelPresent(any())).thenReturn(false);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);

      await tester.pumpWidget(
        _wrapApp(
          SettingsPage(
            language: 'ru',
            languages: const ['ru'],
            onToggleLanguage: (_, {required enabled}) async {},
          ),
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
          prefsCubit: prefsCubit,
        ),
      );
      await tester.pumpAndSettle();

      final listScrollable = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      expect(find.text('Appearance & reading'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Study'),
        150,
        scrollable: listScrollable,
      );
      expect(find.text('Study'), findsOneWidget);
      final dailySlider = find.byKey(
        const ValueKey('settings-daily-new-limit-slider'),
      );
      await tester.scrollUntilVisible(
        dailySlider,
        100,
        scrollable: listScrollable,
      );
      tester.widget<Slider>(dailySlider).onChanged!(8);
      await tester.pumpAndSettle();
      expect(prefsCubit.state.dailyNewChunkLimit, 8);
      // Dump-safe scroll via ScrollController on the vertical ListView.
      final scrollableState = tester.state<ScrollableState>(listScrollable);
      scrollableState.position.jumpTo(
        scrollableState.position.maxScrollExtent,
      );
      await tester.pumpAndSettle();
      expect(find.text('About & attribution'), findsOneWidget);
      scrollableState.position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Library & offline data'),
        150,
        scrollable: listScrollable,
      );
      expect(find.text('Library & offline data'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Speech recognition'),
        150,
        scrollable: listScrollable,
      );
      expect(find.text('Speech recognition'), findsOneWidget);
      scrollableState.position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')),
        'font',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-font-size-slider')),
        findsOneWidget,
      );
      expect(find.text('Speech recognition'), findsNothing);

      // Filter by "GigaAM".
      await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')),
        'GigaAM',
      );
      await tester.pumpAndSettle();
      expect(find.text('Speech recognition'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-font-size-slider')),
        findsNothing,
      );

      // Unmatched query shows empty state.
      await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')),
        'zzzz-no-such-setting',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-search-empty')),
        findsOneWidget,
      );

      // Clear restores all sections.
      await tester.tap(find.byKey(const ValueKey('settings-search-clear')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-search-empty')), findsNothing);
      expect(find.text('Appearance & reading'), findsOneWidget);
    });

    testWidgets('cancels in-flight offline module download from _ModuleRow', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      final manifestClient = _MockCorpusManifestClient();
      final states = StreamController<ResourceState>.broadcast();
      addTearDown(states.close);
      final gate = Completer<File>();
      String? canceledId;

      when(() => resources.states).thenAnswer((_) => states.stream);
      when(() => resources.cancel(any())).thenAnswer((inv) {
        canceledId = inv.positionalArguments.first as String;
        if (!gate.isCompleted) {
          gate.completeError(InstallCanceledException(canceledId!));
        }
      });
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(
        () => resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => gate.future);
      when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
        (_) async => const CorpusManifest(
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: 'abc',
              sizeBytes: 1024,
              version: '1.0+1',
              modules: CorpusModulesInfo(
                fts: ResourceFileInfo(
                  file: 'en.fts.db.gz',
                  sha256: 'f1',
                  sizeBytes: 8 * 1024 * 1024,
                ),
              ),
            ),
          },
        ),
      );
      when(() => manifestClient.resourceUrl(any())).thenAnswer(
        (inv) => Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
      );
      when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _wrapApp(
          const SettingsPage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider<CorpusManifestClient>.value(
              value: manifestClient,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final listScrollable = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      final expandEn = find.byKey(const ValueKey('settings-lang-expand-en'));
      await tester.scrollUntilVisible(
        expandEn,
        150,
        scrollable: listScrollable,
      );
      await tester.tap(expandEn);
      await tester.pumpAndSettle();

      final ftsRow = find.byKey(const ValueKey('settings-module-fts-en'));
      await tester.scrollUntilVisible(
        ftsRow,
        150,
        scrollable: listScrollable,
      );
      expect(ftsRow, findsOneWidget);
      await tester.tap(
        find.descendant(of: ftsRow, matching: find.byType(FilledButton)),
      );
      await tester.pump();

      states.add(
        const ResourceState(
          id: 'en.fts.db.gz',
          phase: ResourcePhase.downloading,
          receivedBytes: 2 * 1024 * 1024,
          totalBytes: 8 * 1024 * 1024,
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('2 of 8 MB'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('settings-module-cancel-fts-en')),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(
        find.byKey(const ValueKey('settings-module-cancel-fts-en')),
      );
      await tester.pumpAndSettle();
      expect(canceledId, 'en.fts.db.gz');
      expect(find.byKey(const ValueKey('settings-module-error')), findsNothing);
    });
  });

  group('In-study hybrid search regressions', () {
    test(
      'finds studied Russian poem with stuttered query and semantic hits',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        addTearDown(studyDb.close);

        const pushkinBody =
            'Я вас любил: любовь еще, быть может,\n'
            'В душе моей угасла не совсем;\n'
            'Но пусть она вас больше не тревожит;\n'
            'Я не хочу печалить вас ничем.';
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Я вас любил',
            'author_names': 'Александр Сергеевич Пушкин',
            'body': pushkinBody,
            'poemKey': 'poetree:ru:pu3-188',
            'language': 'ru',
            'contentHash': 'a' * 64,
          },
          {
            'id': 2,
            'title': 'Зимнее утро',
            'author_names': 'Александр Сергеевич Пушкин',
            'body': 'Мороз и солнце; день чудесный!',
            'poemKey': 'poetree:ru:pu3-189',
            'language': 'ru',
            'contentHash': 'b' * 64,
          },
        ]);

        final studyRepo = StudyRepository(studyDb);
        await studyRepo.addPoemToStudy(
          poemKey: 'poetree:ru:pu3-188',
          poemBody: pushkinBody,
        );
        await studyRepo.addPoemToStudy(
          poemKey: 'poetree:ru:pu3-189',
          poemBody: 'Мороз и солнце; день чудесный!',
        );

        final semantic = _FakeSemanticSearch();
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
            VectorSearchHit(poemKey: 'poetree:ru:pu3-188', score: 0.92),
          ],
        );

        final poetry = PoetryRepository(
          db,
          userPoemsDb: studyDb,
          semanticSearch: semantic,
        );
        final cubit = SearchCubit(
          poetry,
          study: studyRepo,
          debounce: Duration.zero,
        );
        addTearDown(cubit.close);

        const stutteredQuery =
            'Я вас любил. Любовь ещё, быть может. В душе моей угасла не совсем '
            'не совсем. Но пусть она вас больше не тревожит. Я не хочу не хочу '
            'я не хочу печалить вас ничем.';
        cubit.load(
          query: stutteredQuery,
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
          immediate: true,
        );
        final inStudyLoaded = await _waitLoaded(cubit);
        expect(inStudyLoaded.semanticActive, isTrue);
        expect(
          inStudyLoaded.poems.map((p) => p.poemKey),
          contains('poetree:ru:pu3-188'),
        );

        // Semantic-only query under inStudy resolves hit via allowedPoemKeys.
        when(
          () => semantic.search(
            any(),
            any(),
            limit: any(named: 'limit'),
            allowedPoemKeys: any(named: 'allowedPoemKeys'),
          ),
        ).thenAnswer(
          (_) async => const [
            VectorSearchHit(poemKey: 'poetree:ru:pu3-189', score: 0.88),
          ],
        );
        cubit.load(
          query: 'холодная солнечная погода',
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
          immediate: true,
        );
        final semanticLoaded = await _waitLoaded(cubit);
        expect(semanticLoaded.semanticActive, isTrue);
        expect(
          semanticLoaded.poems.map((p) => p.poemKey),
          ['poetree:ru:pu3-189'],
        );

        // Due chunk queue also uses hybrid search.
        cubit.load(
          query: stutteredQuery,
          activeLanguages: const ['ru'],
          filters: const PoemFilterState(),
          immediate: true,
        );
        final dueLoaded = await _waitLoaded(cubit);
        expect(dueLoaded.semanticActive, isTrue);
        expect(dueLoaded.chunks, isNotEmpty);
      },
    );
  });

  group('Author desktop persistent AppBar & pinned SearchBar', () {
    testWidgets('keeps desktop AppBar visible and pins SearchBar above stats', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await db.batchInsertAuthors([
        {'id': 1, 'name': 'William Shakespeare', 'poem_count': 1},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Sonnet 18',
          'author_names': 'William Shakespeare',
          'body': 'Shall I compare thee to a summer day?',
          'poemKey': 'poetree:en:18',
          'language': 'en',
          'contentHash': 'a' * 64,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final poetry = PoetryRepository(db, userPoemsDb: studyDb);
      final study = StudyRepository(studyDb);
      final resources = _MockResourceRepository();
      when(() => resources.states).thenAnswer((_) => const Stream.empty());
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(true);

      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<StudyRepository>.value(value: study),
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Open author via right preview pane link.
      await tester.tap(find.byKey(const ValueKey('reader-author-link')));
      await tester.pump();

      final searchFinder = find.byKey(const ValueKey('author-search-input'));
      expect(searchFinder, findsOneWidget);
      final topBeforeStats = tester.getTopLeft(searchFinder).dy;

      // Global actions and back button stay in the persistent desktop bar.
      expect(
        find.byKey(const ValueKey('author-back-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-import-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-settings-button')),
        findsOneWidget,
      );

      await tester.pumpAndSettle();
      final topAfterStats = tester.getTopLeft(searchFinder).dy;
      expect(topAfterStats, topBeforeStats);

      // SearchBar uses compact 36x48 clear button.
      await tester.enterText(searchFinder, 'summer');
      await tester.pump();
      final clearFinder = find.byKey(const ValueKey('author-search-clear'));
      expect(clearFinder, findsOneWidget);
      final clearSize = tester.getSize(clearFinder);
      expect(clearSize.width, 36.0);
      expect(clearSize.height, 48.0);
    });
  });
}
