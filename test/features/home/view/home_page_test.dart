import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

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

    testWidgets('mobile idle state shows search bar and calm study hint', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject(languages: const ['en']));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-recite-fab')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('home-settings-button')),
        findsOneWidget,
      );
      expect(find.byType(TabBar), findsNothing);
      expect(find.byType(Drawer), findsNothing);
      expect(find.text('Nothing due'), findsOneWidget);
      expect(
        find.text(
          'Search for a poem above or tap Recite to start spaced repetition.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('mobile inline search groups In study, Authors, and Poems', (
      tester,
    ) async {
      final raven = (await poetry.searchPoems('Raven', ['en'])).first;
      await study.addPoemToStudy(poemKey: raven.poemKey, poemBody: raven.body);

      await tester.pumpWidget(buildSubject(languages: const ['en']));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Poe',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('search-filter-study')),
        findsOneWidget,
      );
      expect(find.text('In study'), findsNWidgets(2));
      expect(find.text('Authors'), findsOneWidget);
      expect(find.text('Poems'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('search-author-result-Edgar Allan Poe')),
        findsOneWidget,
      );

      // Tap chunk in search results opens ChunkReviewPage.
      await tester.tap(find.byIcon(Icons.school_outlined).first);
      await tester.pumpAndSettle();
      expect(find.byType(ChunkReviewPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Tap enrolled poem in search results opens ReaderPage.
      await tester.tap(find.text('The Raven').first);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Tap corpus poem opens ReaderPage with clickable author link.
      await tester.tap(find.text('Annabel Lee'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-author-link')));
      await tester.pumpAndSettle();

      // Back on HomePage with author filter active and search text cleared.
      expect(find.byKey(const ValueKey('search-author-chip')), findsOneWidget);
      expect(find.text('Search in Edgar Allan Poe…'), findsOneWidget);

      // Remove author filter chip returns to Study.
      final chip = tester.widget<InputChip>(
        find.byKey(const ValueKey('search-author-chip')),
      );
      chip.onDeleted!.call();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-author-chip')), findsNothing);
    });

    testWidgets(
      'mobile study filter, fallback, language chips, and clear button',
      (tester) async {
        await tester.pumpWidget(
          buildSubject(language: 'ru', languages: const ['ru', 'en']),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Raven',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // Language badge EN appears when multiple languages active.
        expect(find.text('EN'), findsOneWidget);

        // Toggle In study filter -> empty state with fallback button.
        await tester.tap(find.byKey(const ValueKey('search-filter-study')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-fallback-library')),
          findsOneWidget,
        );

        // Fallback clears studyOnly and shows corpus result again.
        await tester.tap(find.byKey(const ValueKey('search-fallback-library')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);

        // Filter by Russian hides English poem.
        await tester.tap(find.byKey(const ValueKey('search-lang-ru')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('No matches found'), findsOneWidget);

        // Filter by English shows it again.
        await tester.tap(find.byKey(const ValueKey('search-lang-en')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);

        // Reset language filter to All.
        await tester.tap(find.byKey(const ValueKey('search-lang-all')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('EN'), findsOneWidget);

        // Clear search button resets everything and returns to Study.
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(find.text('Nothing due'), findsOneWidget);
      },
    );

    testWidgets(
      'desktop 2-pane previews search poem, chunk, and updates author filter',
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

        await tester.pumpWidget(
          buildSubject(
            languages: const ['en'],
            size: const Size(1280, 800),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Poe',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // Tap enrolled poem and corpus poem in left pane.
        await tester.tap(find.text('The Raven').first);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ReaderView),
            matching: find.text('Once upon a midnight dreary...'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Annabel Lee'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ReaderView),
            matching: find.text('It was many and many a year ago...'),
          ),
          findsOneWidget,
        );

        // Click author link in right preview pane -> sets filter in left pane.
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-author-chip')),
          findsOneWidget,
        );

        // Tap a chunk in search results previews ChunkReviewPage on right.
        await tester.tap(find.byIcon(Icons.school_outlined).first);
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);

        // Clear author filter and verify Study queue returns.
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search-author-chip')), findsNothing);
        expect(
          find.byKey(const ValueKey('study-tab-selector')),
          findsOneWidget,
        );

        // Header settings button opens SettingsPage.
        await tester.tap(find.byKey(const ValueKey('home-settings-button')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'taps Recite FAB honoring language and speechModelId override',
      (
        tester,
      ) async {
        await tester.pumpWidget(buildSubject(languages: const ['en']));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('home-recite-fab')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecitationPage), findsOneWidget);
        expect(find.text('Start reciting any poem aloud.'), findsOneWidget);
        expect(find.text('Ready to recite'), findsNothing);
        verify(() => resources.modelFile(defaultSpeechModelId)).called(1);

        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          buildSubject(
            language: 'ru',
            languages: const ['ru'],
            speechModelId: defaultSpeechModelId,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-recite-fab')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        verify(() => resources.modelFile(defaultSpeechModelId)).called(1);
      },
    );

    testWidgets('taps Recite FAB for Russian uses GigaAM-v4 model', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildSubject(language: 'ru', languages: const ['ru']),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('home-recite-fab')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      verify(() => resources.modelFile(russianSpeechModelId)).called(1);
    });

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
      expect(
        find.text(
          'Search for a poem above or tap Recite to start spaced repetition.',
        ),
        findsOneWidget,
      );

      // Desktop without StudyRepository also shows placeholder.
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        buildSubject(
          languages: const ['en'],
          includeStudy: false,
          size: const Size(1280, 800),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Type a title, author, or line to search.'),
        findsOneWidget,
      );

      // Route helper pushes HomePage.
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

    testWidgets('resets stale languageFilter when active languages shrink', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildSubject(language: 'ru', languages: const ['ru', 'en']),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Raven',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-lang-en')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // Shrink active languages to Russian only -> resets stale 'en' filter.
      await tester.pumpWidget(
        buildSubject(language: 'ru', languages: const ['ru']),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-lang-en')), findsNothing);
    });

    testWidgets(
      'covers desktop study selection and edge cases',
      (
        tester,
      ) async {
        // 1) HomeView with languages == null uses [language].
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: BlocProvider(
              create: (_) => SearchCubit(poetry),
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: HomeView(language: 'en'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);

        // 2) ReaderPage without StudyRepository handles ProviderNotFound.
        await tester.pumpWidget(
          RepositoryProvider<PoetryRepository>.value(
            value: poetry,
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage(poemId: 1, language: 'en'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);

        // 3) Mobile StudyView whole-poem review forwards onAuthorTap & pops.
        final raven = (await poetry.searchPoems('Raven', ['en'])).first;
        await study.getOrCreateCard(raven.poemKey);
        final ozymandias = (await poetry.searchPoems('Ozymandias', [
          'en',
        ])).first;
        await study.addPoemToStudy(
          poemKey: ozymandias.poemKey,
          poemBody: ozymandias.body,
        );
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));
        await tester.pumpWidget(
          buildSubject(languages: const ['en']),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('The Raven'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-author-chip')),
          findsOneWidget,
        );

        // 4) Desktop 2-pane: select chunk, whole poem, tab switch, empty/chunk search.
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
        // Clear author filter to return to Study queue.
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        // Tap due chunk card in left master pane.
        await tester.tap(find.text('Ozymandias').first);
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);
        // Tap whole-poem card in left master pane.
        await tester.tap(find.text('The Raven').first);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderView), findsOneWidget);
        // Switch Study tab chip in master-only mode.
        await tester.tap(find.textContaining('Mistakes'));
        await tester.pumpAndSettle();
        expect(find.text('Select a chunk or poem to review'), findsOneWidget);

        // Empty search results on desktop show searchEmptyPrompt on right pane.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'zzzznonexistent',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.text('Type a title, author, or line to search.'),
          findsOneWidget,
        );

        // Search matching ONLY a study chunk (no studyPoems, no poems)
        // auto-previews chunk.
        final chunkRows = await study.studyChunks(limit: 1);
        expect(chunkRows, isNotEmpty);
        await study.removePoemFromStudy(ozymandias.poemKey);
        await studyDb
            .into(studyDb.studyChunks)
            .insert(
              StudyChunksCompanion.insert(
                poemKey: ozymandias.poemKey,
                chunkIndex: 0,
                startToken: 0,
                endToken: 3,
                startLine: 0,
                endLine: 0,
                excerpt: 'uniquechunktokenxyz',
                status: 'unlearned',
                totalWordsCount: 3,
                state: 0,
                dueMillis: 0,
                updatedAtMillis: 0,
              ),
            );
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'uniquechunktokenxyz',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);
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

        // 1) Global search: author + italic first line for distinct title,
        //    no duplicate when first_line is null, and fallback for user poem.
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

        // 2) Tap author chip to enter author filter.
        await tester.tap(
          find.byKey(const ValueKey('search-author-result-Test Poet')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Opening line from catalog'), findsOneWidget);
        expect(find.text('Frost and sun'), findsOneWidget);
        expect(find.text('I loved you'), findsOneWidget);

        // 3) Search inside author for a word in downloaded body shows snippet.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'marvelous',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('A marvelous day'), findsOneWidget);
      },
    );
  });
}
