import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockResourceRepository extends Mock implements ResourceRepository {}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('HomePage', () {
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
      poetry = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
      study = StudyRepository(studyDb);
      resources = MockResourceRepository();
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

    Widget buildSubject({
      String language = 'en',
      List<String>? languages,
      String? speechModelId,
      PoetryRepository? overridePoetry,
      bool includeStudy = true,
      Size size = const Size(390, 844),
    }) {
      return MultiRepositoryProvider(
        providers: [
          RepositoryProvider<PoetryRepository>.value(
            value: overridePoetry ?? poetry,
          ),
          if (includeStudy)
            RepositoryProvider<StudyRepository>.value(
              value: study,
            ),
          RepositoryProvider<ResourceRepository>.value(value: resources),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(size: size),
            child: HomePage(
              language: language,
              languages: languages,
              speechModelId: speechModelId,
            ),
          ),
        ),
      );
    }

    testWidgets(
      'mobile idle state shows search bar, filter bar, and calm empty due',
      (tester) async {
        await tester.pumpWidget(buildSubject(languages: const ['en']));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('filter-chip-status')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('filter-chip-author')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('filter-chip-source')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('filter-chip-sort')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-voice-search-button')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('home-recite-fab')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-settings-button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('filter-preset-bar')),
          findsOneWidget,
        );
        // Empty study auto-lands on All (shows poems instead of empty
        // queue).
        expect(find.text('Nothing due'), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_due')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Nothing due'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-empty-show-all')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('study-empty-import-button')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Eugene Onegin scenario: long poem collapses (>3 chunks), author search '
      'auto-selects Authors tab with strict banner',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final localStudyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(localStudyDb.close);
        final localStudy = StudyRepository(localStudyDb);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Александр Пушкин', 'poem_count': 3},
        ]);
        const oneginBody =
            'Мой дядя самых честных правил\n\n'
            'Когда не в шутку занемог\n\n'
            'Он уважать себя заставил\n\n'
            'И лучше выдумать не мог\n\n'
            'Его пример другим наука';
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Евгений Онегин',
            'author_names': 'Александр Пушкин',
            'body': oneginBody,
            'year': '1833',
            'alt_titles': null,
            'poemKey': 'ru:onegin',
            'language': 'ru',
            'contentHash': '1' * 64,
          },
          {
            'id': 2,
            'title': 'Зимнее утро',
            'author_names': 'Александр Пушкин',
            'body': 'Мороз и солнце\n\nДень чудесный',
            'year': '1829',
            'alt_titles': null,
            'poemKey': 'ru:winter',
            'language': 'ru',
            'contentHash': '2' * 64,
          },
          {
            'id': 3,
            'title': 'Пророк',
            'author_names': 'Александр Пушкин',
            'body': 'Духовной жаждою томим',
            'year': '1826',
            'alt_titles': null,
            'poemKey': 'ru:prophet',
            'language': 'ru',
            'contentHash': '3' * 64,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
          {'poem_id': 3, 'author_id': 1},
        ]);

        await localStudy.addPoemToStudy(
          poemKey: 'ru:onegin',
          poemBody: oneginBody,
        );
        await localStudy.addPoemToStudy(
          poemKey: 'ru:winter',
          poemBody: 'Мороз и солнце\n\nДень чудесный',
        );
        await localStudyDb
            .update(localStudyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        final localPoetry = PoetryRepository(db);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: localPoetry),
              RepositoryProvider<StudyRepository>.value(value: localStudy),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: HomePage(language: 'ru', languages: ['ru']),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Onegin (5 chunks > 3) starts collapsed; Winter (2 chunks <= 3) open.
        expect(find.text('Евгений Онегин'), findsOneWidget);
        expect(find.text('5 due'), findsOneWidget);
        expect(find.text('Мой дядя самых честных правил'), findsNothing);
        expect(find.text('Зимнее утро'), findsOneWidget);
        expect(find.text('Мороз и солнце'), findsOneWidget);

        // Expand Onegin group on tap.
        await tester.tap(find.byKey(const ValueKey('study-group-ru:onegin')));
        await tester.pumpAndSettle();
        expect(find.text('Мой дядя самых честных правил'), findsOneWidget);

        // Search "Пушкин" under default Due filter -> unified feed shows
        // Passages and Authors sections with strict "Search everywhere" banner.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Пушкин',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        final searchScrollable = find
            .descendant(
              of:
                  find
                      .byKey(const ValueKey('home-search-input'))
                      .evaluate()
                      .isEmpty
                  ? find.byType(HomePage)
                  : find.byType(Scaffold),
              matching: find.byType(Scrollable),
            )
            .last;
        expect(
          find.byKey(const ValueKey('search-section-passages')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-fallback-library')),
          findsOneWidget,
        );
        expect(find.text('Евгений Онегин'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('search-author-result-Александр Пушкин')),
          200,
          scrollable: searchScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-section-authors')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-section-poems')),
          findsNothing,
        );
        expect(find.byType(PoemListTile), findsNothing);

        // Tap "Search everywhere" -> clears strict status/source filters,
        // keeping query and revealing all 3 Pushkin poems.
        final fallbackBtn = find.byKey(
          const ValueKey('search-fallback-library'),
        );
        await tester.scrollUntilVisible(
          fallbackBtn,
          -200,
          scrollable: searchScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(fallbackBtn);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Пророк'),
          200,
          scrollable: searchScrollable,
        );
        expect(find.text('Пророк'), findsOneWidget);
        expect(find.text('Евгений Онегин'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text('Зимнее утро'),
          200,
          scrollable: searchScrollable,
        );
        expect(find.text('Зимнее утро'), findsOneWidget);
      },
    );

    testWidgets(
      'mobile search categories, filter sheets, author picker, and AuthorPage '
      'stack navigation',
      (tester) async {
        final raven = (await poetry.searchPoems('Raven', ['en'])).first;
        await study.addPoemToStudy(
          poemKey: raven.poemKey,
          poemBody: raven.body,
        );
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        await tester.pumpWidget(
          buildSubject(language: 'ru', languages: const ['ru', 'en']),
        );
        await tester.pumpAndSettle();

        // Switch status to All via bottom sheet.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();

        // Filter language to EN via bottom sheet.
        final langChip = find.byKey(const ValueKey('filter-chip-language'));
        await tester.ensureVisible(langChip);
        await tester.tap(langChip);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('picker-option-lang-en')));
        await tester.pumpAndSettle();

        // Open searchable Author picker (studied author pinned at top).
        final authorChip = find.byKey(const ValueKey('filter-chip-author'));
        await tester.ensureVisible(authorChip);
        await tester.tap(authorChip);
        await tester.pumpAndSettle();
        expect(find.text('Studied authors'), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey('author-picker-search')),
          'Poe',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('author-picker-item-Edgar Allan Poe')),
        );
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);
        expect(find.text('Annabel Lee'), findsOneWidget);

        // Sort by Title A-Z via bottom sheet.
        final sortChip = find.byKey(const ValueKey('filter-chip-sort'));
        await tester.ensureVisible(sortChip);
        await tester.tap(sortChip);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-sort-title')),
        );
        await tester.pumpAndSettle();

        // Filter Source to My (empty) then Reset.
        final sourceChip = find.byKey(const ValueKey('filter-chip-source'));
        await tester.ensureVisible(sourceChip);
        await tester.tap(sourceChip);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('picker-option-source-my')));
        await tester.pumpAndSettle();
        expect(find.text('No matches found'), findsOneWidget);
        final resetChip = find.byKey(const ValueKey('filter-chip-reset'));
        await tester.ensureVisible(resetChip);
        await tester.tap(resetChip);
        await tester.pumpAndSettle();
        expect(find.text('Status'), findsOneWidget);

        // Switch back to Due preset and tap author link on study group ->
        // pushes AuthorPage.
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_due')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('group-author-link-${raven.poemKey}')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AuthorPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Search Poe, open Reader, tap author -> pushes
        // AuthorPage on top of ReaderPage (Back returns to ReaderPage).
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Poe',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('search-fallback-library')));
        await tester.pumpAndSettle();
        final annabelLee = find.text('Annabel Lee');
        await tester.scrollUntilVisible(
          annabelLee,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(annabelLee);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthorPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
      },
    );

    testWidgets(
      'desktop 2-pane previews poems/chunks and opens AuthorView in left pane '
      'keeping right preview live',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final raven = (await poetry.searchPoems('Raven', ['en'])).first;
        await study.addPoemToStudy(
          poemKey: raven.poemKey,
          poemBody: raven.body,
        );
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        await tester.pumpWidget(
          buildSubject(
            languages: const ['en'],
            size: const Size(1280, 800),
          ),
        );
        await tester.pumpAndSettle();

        // Filter dialog opens on Desktop.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();

        // Search Poe, select Annabel Lee on right pane.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Poe',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Annabel Lee').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Annabel Lee').first);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ReaderView),
            matching: find.text('It was many and many a year ago...'),
          ),
          findsOneWidget,
        );

        // Tap author link inside right preview pane -> opens AuthorView in
        // left column while keeping ReaderView preview live on the right.
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthorView), findsOneWidget);
        expect(find.byType(ReaderView), findsOneWidget);

        // Back button exits embedded AuthorView.
        await tester.tap(find.byKey(const ValueKey('author-back-button')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthorView), findsNothing);

        // Header settings button opens SettingsPage.
        await tester.tap(find.byKey(const ValueKey('home-settings-button')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'taps voice search mic honoring language and speechModelId override',
      (tester) async {
        await tester.pumpWidget(buildSubject(languages: const ['en']));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        verify(() => resources.modelFile(speechModelIdForLanguage('en')))
            .called(1);

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          buildSubject(
            language: 'ru',
            languages: const ['ru'],
            speechModelId: defaultSpeechModelId,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 250));
        verify(() => resources.modelFile(defaultSpeechModelId)).called(1);

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('renders cleanly without StudyRepository and routes cleanly', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildSubject(
          languages: const ['en'],
          includeStudy: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('The Raven'), findsOneWidget);

      await tester.pumpWidget(
        RepositoryProvider<PoetryRepository>.value(
          value: poetry,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  HomePage.route(language: 'en'),
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
    });

    testWidgets('resets stale language filter when active languages shrink', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildSubject(language: 'ru', languages: const ['ru', 'en']),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('filter-chip-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-lang-en')));
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        buildSubject(language: 'ru', languages: const ['ru']),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('filter-chip-language')), findsNothing);
    });

    testWidgets(
      'HomeView with languages null defaults to language and handles chunk '
      'and whole-poem selection',
      (tester) async {
        final raven = (await poetry.searchPoems('Raven', ['en'])).first;
        await study.getOrCreateCard(raven.poemKey);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: BlocProvider(
              create: (_) => SearchCubit(poetry, study: study),
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: HomeView(language: 'en'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);
        expect(find.text('Whole poem · Due'), findsOneWidget);
      },
    );

    testWidgets(
      'displays deduplicated italic first line across global search, '
      'author filter, catalog poems, and user poems',
      (tester) async {
        final testRuDb = AppDatabase(NativeDatabase.memory());
        addTearDown(testRuDb.close);
        await testRuDb.batchInsertAuthors([
          {'id': 1, 'name': 'Test Poet', 'poem_count': 3},
        ]);
        await testRuDb.batchInsertPoems([
          {
            'id': 1,
            'title': 'Winter Morning',
            'author_names': 'Test Poet',
            'body': 'Frost and sun\nA marvelous day',
            'year': '1829',
            'alt_titles': null,
            'poemKey': 'poetree:ru:wm',
            'language': 'ru',
            'contentHash': 'a' * 64,
            'shard_id': 'a1',
            'body_downloaded': 1,
            'first_line': 'Frost and sun',
          },
          {
            'id': 2,
            'title': 'I loved you',
            'author_names': 'Test Poet',
            'body': 'I loved you\nSecond line',
            'year': '1829',
            'alt_titles': null,
            'poemKey': 'poetree:ru:ily',
            'language': 'ru',
            'contentHash': 'b' * 64,
            'shard_id': 'a1',
            'body_downloaded': 1,
            'first_line': null,
          },
          {
            'id': 3,
            'title': 'Catalog Only',
            'author_names': 'Test Poet',
            'body': '',
            'year': '1830',
            'alt_titles': null,
            'poemKey': 'poetree:ru:cat',
            'language': 'ru',
            'contentHash': 'c' * 64,
            'shard_id': 'a1',
            'body_downloaded': 0,
            'first_line': 'Opening line from catalog',
          },
        ]);
        await testRuDb.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
          {'poem_id': 3, 'author_id': 1},
        ]);

        await study.createUserPoem(
          title: 'My Draft',
          authorNames: 'Test Poet',
          body: 'User opening line\nUser second line',
          language: 'ru',
        );

        final repo = PoetryRepository.multi(
          {'ru': testRuDb},
          userPoemsDb: studyDb,
        );

        tester.view.physicalSize = const Size(390, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildSubject(
            language: 'ru',
            languages: const ['ru'],
            overridePoetry: repo,
            size: const Size(390, 1200),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Switch Status filter to All, then search for Test Poet.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Test Poet',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Frost and sun'), findsOneWidget);
        final firstLineWidget = tester.widget<Text>(find.text('Frost and sun'));
        expect(firstLineWidget.style?.fontStyle, FontStyle.italic);

        expect(find.text('Opening line from catalog'), findsOneWidget);
        expect(find.text('User opening line'), findsWidgets);
        // Deduplicated title "I loved you" should appear only once (no repeat).
        expect(find.text('I loved you'), findsOneWidget);

        // 2) Tap author in the Authors section to enter author filter.
        final authorResult = find.byKey(
          const ValueKey('search-author-result-Test Poet'),
        );
        await tester.ensureVisible(authorResult);
        await tester.pumpAndSettle();
        await tester.tap(authorResult);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Opening line from catalog'), findsOneWidget);
        expect(find.text('Frost and sun'), findsOneWidget);
        expect(find.text('I loved you'), findsOneWidget);

        // 3) Search inside author for a word in downloaded body matches poem.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'marvelous',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Winter Morning'), findsOneWidget);
        expect(find.text('Frost and sun'), findsOneWidget);

        // 4) Search inside author for a word only in catalog first_line.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Opening line',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Catalog Only'), findsOneWidget);
      },
    );

    testWidgets(
      'mobile puts import/settings in AppBar and keeps compact clear in search '
      'bar',
      (tester) async {
        await tester.pumpWidget(buildSubject(languages: const ['en']));
        await tester.pumpAndSettle();

        final searchBarFinder = find.byKey(const ValueKey('home-search-input'));
        final appBarFinder = find.byType(AppBar);
        final importFinder = find.descendant(
          of: appBarFinder,
          matching: find.byKey(const ValueKey('home-import-button')),
        );
        final settingsFinder = find.descendant(
          of: appBarFinder,
          matching: find.byKey(const ValueKey('home-settings-button')),
        );

        expect(importFinder, findsOneWidget);
        expect(settingsFinder, findsOneWidget);
        expect(
          find.descendant(
            of: searchBarFinder,
            matching: find.byKey(const ValueKey('home-import-button')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: searchBarFinder,
            matching: find.byKey(const ValueKey('home-settings-button')),
          ),
          findsNothing,
        );

        await tester.enterText(searchBarFinder, 'frost');
        await tester.pump();

        final clearFinder = find.descendant(
          of: searchBarFinder,
          matching: find.byKey(const ValueKey('home-search-clear')),
        );
        expect(clearFinder, findsOneWidget);
        final clearRect = tester.getRect(clearFinder);
        expect(clearRect.width, 36.0);
        expect(clearRect.height, 48.0);
      },
    );

    testWidgets(
      'cellular auto-download callbacks trigger on SearchCubit and '
      'VoiceSearchController',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'CelestialStarfish',
            'author_names': 'Test Poet',
            'body': '',
            'year': '1900',
            'poemKey': 'en:starfish',
            'language': 'en',
            'contentHash': '9' * 64,
            'shard_id': 'cs1',
            'body_downloaded': 0,
          },
        ]);
        await db.batchInsertPassages([
          {
            'poem_id': 1,
            'start_token': 0,
            'end_token': 10,
            'search_text': 'unique cellular passage words here today',
          },
        ]);
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
          ['unique cellular passage words here today'],
        );
        final cellPoetry = PoetryRepository(
          db,
          language: 'en',
          shardLoader: _NoopShardLoader(),
        );

        final prefs = AppPreferencesCubit(
          isWeb: false,
          targetPlatform: TargetPlatform.android,
        );
        addTearDown(prefs.close);
        await prefs.load();
        final guard = AutoDownloadGuard(
          preferences: prefs,
          checkNetwork: () async => NetworkConnectionType.cellular,
          isWeb: false,
          targetPlatform: TargetPlatform.android,
        );

        late _HomeFakeRecitationDriver fakeDriver;
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: cellPoetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<AutoDownloadGuard>.value(value: guard),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefs,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: HomePage(
                  language: 'en',
                  languages: const ['en'],
                  voiceDriverFactory: ({required language, modelId}) =>
                      fakeDriver = _HomeFakeRecitationDriver(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger SearchCubit cellular callback via text search.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'CelestialStarfish',
        );
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pumpAndSettle();
        expect(
          find.text('Auto-download is available on Wi-Fi only'),
          findsOneWidget,
        );

        // Trigger VoiceSearchController cellular callback via voice transcript.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        fakeDriver.emitTranscript('unique cellular passage words here today');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'desktop left pane resizes with persistence, handles 840dp and 1280dp '
      'without overflow, and resets on double-tap',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Widget buildWithPrefs(AppPreferencesCubit cubit, Size size) {
          return MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: cubit,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: MediaQuery(
                  data: MediaQueryData(size: size),
                  child: const HomePage(language: 'en', languages: ['en']),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildWithPrefs(prefsCubit, const Size(1280, 800)),
        );
        await tester.pumpAndSettle();

        final leftPane = find.byKey(const ValueKey('home-left-pane'));
        final handle = find.byKey(const ValueKey('home-pane-resize-handle'));
        expect(tester.getSize(leftPane).width, 396);

        // Widen to ~600dp with ReaderView preview active.
        await tester.drag(handle, const Offset(204, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(leftPane).width, 600);
        expect(prefsCubit.state.leftPaneWidth, 600);
        expect(tester.takeException(), isNull);

        // Open embedded AuthorView in left pane while resized.
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthorView), findsOneWidget);
        expect(tester.getSize(leftPane).width, 600);
        expect(tester.takeException(), isNull);

        // Narrow viewport to 840dp and drag down to minLeftPaneWidth (280dp).
        tester.view.physicalSize = const Size(840, 800);
        await tester.pumpWidget(
          buildWithPrefs(prefsCubit, const Size(840, 800)),
        );
        await tester.pumpAndSettle();
        // Dynamically clamped to 840 - 360 - 1 = 479.
        expect(tester.getSize(leftPane).width, 479);
        expect(tester.takeException(), isNull);

        await tester.drag(handle, const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(leftPane).width, 280);
        expect(prefsCubit.state.leftPaneWidth, 280);
        expect(tester.takeException(), isNull);

        // Reload in a fresh AppPreferencesCubit -> persists 280.
        final reloaded = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(reloaded.close);
        await reloaded.load();
        await tester.pumpWidget(
          buildWithPrefs(reloaded, const Size(1280, 800)),
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(leftPane).width, 280);

        // Double-tap resets back to default 396.
        await tester.tap(handle);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(handle);
        await tester.pumpAndSettle();
        expect(tester.getSize(leftPane).width, 396);
        expect(reloaded.state.leftPaneWidth, 396);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'desktop left pane resizes locally when AppPreferencesCubit is absent',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildSubject(
            languages: const ['en'],
            size: const Size(1280, 800),
          ),
        );
        await tester.pumpAndSettle();

        final leftPane = find.byKey(const ValueKey('home-left-pane'));
        final handle = find.byKey(const ValueKey('home-pane-resize-handle'));
        expect(tester.getSize(leftPane).width, 396);

        await tester.drag(handle, const Offset(84, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(leftPane).width, 480);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'desktop AuthorView keeps selected chunk open when Home is on All '
      'and resets to ReaderView on poem select',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final raven = (await poetry.searchPoems('Raven', ['en'])).first;
        await study.addPoemToStudy(
          poemKey: raven.poemKey,
          poemBody: raven.body,
        );
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        await tester.pumpWidget(
          buildSubject(
            languages: const ['en'],
            size: const Size(1280, 800),
          ),
        );
        await tester.pumpAndSettle();

        // Switch Home status filter to All so state.chunks is empty.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('The Raven').first);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderView), findsOneWidget);

        // Open embedded AuthorView in left pane.
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthorView), findsOneWidget);

        // Filter AuthorView to Due and select a chunk; right pane should show
        // ChunkReviewPage even though Home is still on All.
        await tester.tap(
          find.descendant(
            of: find.byType(AuthorView),
            matching: find.byKey(const ValueKey('filter-chip-status')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-due')),
        );
        await tester.pumpAndSettle();

        final chunkTile = find.descendant(
          of: find.byType(AuthorView),
          matching: find.textContaining('Once upon a midnight'),
        );
        expect(chunkTile, findsWidgets);
        await tester.ensureVisible(chunkTile.first);
        await tester.tap(chunkTile.first);
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);

        // Grade and undo to exercise desktop embedded onUndone callback.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        final undoBtn = find.byKey(const ValueKey('chunk-undo-grade'));
        if (undoBtn.evaluate().isNotEmpty) {
          await tester.tap(undoBtn);
          await tester.pumpAndSettle();
        }

        // Switch AuthorView back to All and select Annabel Lee -> ReaderView.
        await tester.tap(
          find.descendant(
            of: find.byType(AuthorView),
            matching: find.byKey(const ValueKey('filter-chip-status')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();
        final annabel = find.descendant(
          of: find.byType(AuthorView),
          matching: find.text('Annabel Lee'),
        );
        await tester.ensureVisible(annabel.first);
        await tester.tap(annabel.first);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderView), findsOneWidget);
      },
    );

    testWidgets(
      'Due unified search renders whole-poem matches once without section '
      'headers and shows all items when Passages is the only section',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final localStudyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(localStudyDb.close);
        final localStudy = StudyRepository(localStudyDb);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Александр Александрович Блок', 'poem_count': 4},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Девушка пела в церковном хоре',
            'author_names': 'Александр Александрович Блок',
            'body': 'Девушка пела в церковном хоре',
            'year': '1905',
            'alt_titles': null,
            'poemKey': 'ru:blok:choir',
            'language': 'ru',
            'contentHash': 'a' * 64,
          },
          for (var i = 2; i <= 5; i++)
            {
              'id': i,
              'title': 'Звёздный напев $i',
              'author_names': 'Александр Александрович Блок',
              'body': 'Звёздный напев строка $i',
              'year': '190$i',
              'alt_titles': null,
              'poemKey': 'ru:blok:star:$i',
              'language': 'ru',
              'contentHash': '$i' * 64,
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (var i = 1; i <= 5; i++) {'poem_id': i, 'author_id': 1},
        ]);

        // Seed whole-poem due cards without chunks.
        for (final key in [
          'ru:blok:choir',
          'ru:blok:star:2',
          'ru:blok:star:3',
          'ru:blok:star:4',
          'ru:blok:star:5',
        ]) {
          await localStudyDb
              .into(localStudyDb.studyCards)
              .insert(
                StudyCardsCompanion.insert(
                  poemKey: key,
                  state: 1,
                  dueMillis: 0,
                ),
              );
        }

        final localPoetry = PoetryRepository(db);
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: localPoetry),
              RepositoryProvider<StudyRepository>.value(value: localStudy),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: HomePage(language: 'ru', languages: ['ru']),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Single whole-poem due match appears once with no duplicate tile or
        // redundant section headers.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Девушка пела в цер',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Девушка пела в церковном хоре'), findsOneWidget);
        expect(find.byType(StudyPoemGroupTile), findsOneWidget);
        expect(find.byType(PoemListTile), findsNothing);
        expect(
          find.byKey(const ValueKey('search-section-passages')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-section-poems')),
          findsNothing,
        );

        // Four due matches with no matching authors display in full without
        // a redundant Show all truncation button.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Звёздный напев',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-section-passages')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-section-passages-show-all')),
          findsNothing,
        );
        expect(find.byType(StudyPoemGroupTile), findsNWidgets(4));
        expect(find.byType(PoemListTile), findsNothing);
      },
    );
  });
}

class _NoopShardLoader implements CorpusShardLoader {
  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => null;
}

class _HomeFakeRecitationDriver implements RecitationDriver {
  @override
  List<TimedToken> get lastTokens => const [];

  @override
  bool get isFinalTranscript => false;

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  FutureOr<void> Function(String text) onTranscript = (_) {};

  @override
  void Function(Object error) onError = (_) {};

  @override
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  @override
  void Function(double level)? onAudioLevel;

  @override
  String notificationText = '';

  @override
  String get modelPath => 'fake';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool _listening = false;

  @override
  bool get isListening => _listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async => _listening = true;

  @override
  Future<void> stop() async => _listening = false;

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async => _listening = false;

  void emitTranscript(String text) {
    unawaited(Future.value(onTranscript(text)));
  }
}
