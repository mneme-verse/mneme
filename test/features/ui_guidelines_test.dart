import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

void main() {
  setUpAll(() {
    registerFallbackValue(speechModelForLanguage('ru'));
    registerFallbackValue(
      const CorpusPackInfo(
        language: 'en',
        file: 'en.db.gz',
        sha256: '0',
        sizeBytes: 1,
        version: '1.0+1',
      ),
    );
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('AppPreferencesCubit', () {
    test('persists theme mode and clamps poem font size', () async {
      final prefs = await SharedPreferences.getInstance();
      final cubit = AppPreferencesCubit(prefs: Future.value(prefs));
      await cubit.load();
      expect(cubit.state.themeMode, ThemeMode.system);
      expect(cubit.state.poemFontSize, MnemeTypography.defaultPoemFontSize);
      expect(cubit.state.appLanguage, AppLanguage.system);
      expect(AppLanguage.system.locale, isNull);
      expect(AppLanguage.english.locale, const Locale('en'));
      expect(AppLanguage.russian.locale, const Locale('ru'));

      await cubit.setThemeMode(ThemeMode.dark);
      await cubit.setPoemFontSize(30);
      await cubit.setAppLanguage(AppLanguage.russian);
      expect(cubit.state.themeMode, ThemeMode.dark);
      expect(cubit.state.poemFontSize, MnemeTypography.maxPoemFontSize);
      expect(cubit.state.appLanguage, AppLanguage.russian);

      await cubit.setPoemFontSize(8);
      expect(cubit.state.poemFontSize, MnemeTypography.minPoemFontSize);

      final reloaded = AppPreferencesCubit(prefs: Future.value(prefs));
      await reloaded.load();
      expect(reloaded.state.themeMode, ThemeMode.dark);
      expect(reloaded.state.poemFontSize, MnemeTypography.minPoemFontSize);
      expect(reloaded.state.appLanguage, AppLanguage.russian);
      expect(reloaded.state, cubit.state);
      expect(reloaded.state.hashCode, cubit.state.hashCode);

      await reloaded.setAppLanguage(AppLanguage.english);
      expect(reloaded.state.appLanguage, AppLanguage.english);
      expect(reloaded.state, isNot(cubit.state));

      final reloadedEn = AppPreferencesCubit(prefs: Future.value(prefs));
      await reloadedEn.load();
      expect(reloadedEn.state.appLanguage, AppLanguage.english);

      await reloadedEn.setAppLanguage(AppLanguage.system);
      await reloadedEn.setLastVoiceLanguage('   ');
      await reloadedEn.setLastVoiceLanguage('ru');
      final reloadedSys = AppPreferencesCubit(prefs: Future.value(prefs));
      await reloadedSys.load();
      expect(reloadedSys.state.appLanguage, AppLanguage.system);
      expect(reloadedSys.state.lastVoiceLanguage, 'ru');

      await cubit.close();
      await reloaded.close();
      await reloadedEn.close();
      await reloadedSys.close();
    });
  });

  group('StudyDatabase v2 -> v3 & RecentPoems', () {
    test('migrates v2 database and creates recent_poems table', () async {
      final raw = sqlite3.sqlite3.openInMemory()
        ..execute('''
          CREATE TABLE study_cards (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            poem_key TEXT NOT NULL UNIQUE,
            state INTEGER NOT NULL,
            step INTEGER NULL,
            stability REAL NULL,
            difficulty REAL NULL,
            due_millis INTEGER NOT NULL,
            last_review_millis INTEGER NULL
          );
        ''')
        ..execute('''
          CREATE TABLE study_review_logs (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            card_id INTEGER NOT NULL REFERENCES study_cards (id),
            rating INTEGER NOT NULL,
            review_millis INTEGER NOT NULL,
            review_duration_millis INTEGER NULL,
            UNIQUE (card_id, review_millis)
          );
        ''')
        ..execute('''
          CREATE TABLE study_chunks (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            poem_key TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            start_line INTEGER NOT NULL,
            end_line INTEGER NOT NULL,
            excerpt TEXT NOT NULL,
            status TEXT NOT NULL,
            wrong_words_count INTEGER NOT NULL DEFAULT 0,
            total_words_count INTEGER NOT NULL,
            last_score REAL NOT NULL DEFAULT 0,
            last_mistakes_json TEXT NULL,
            state INTEGER NOT NULL,
            step INTEGER NULL,
            stability REAL NULL,
            difficulty REAL NULL,
            due_millis INTEGER NOT NULL,
            last_review_millis INTEGER NULL,
            updated_at_millis INTEGER NOT NULL,
            UNIQUE (poem_key, start_token, end_token)
          );
        ''')
        ..execute('PRAGMA user_version = 2;');

      final db = StudyDatabase(NativeDatabase.opened(raw));
      addTearDown(db.close);
      final repo = StudyRepository(db);

      await repo.recordRecentPoem(
        poemKey: 'ru:1',
        poemId: 1,
        title: 'Зимнее утро',
        authorNames: 'Пушкин',
        language: 'ru',
        openedAt: DateTime.utc(2026, 12),
      );
      await repo.recordRecentPoem(
        poemKey: 'en:1',
        poemId: 1,
        title: 'The Raven',
        authorNames: 'Poe',
        language: 'en',
        openedAt: DateTime.utc(2026, 12, 2),
      );
      // Re-open ru:1 later to verify deduplication and newest-first order.
      await repo.recordRecentPoem(
        poemKey: 'ru:1',
        poemId: 1,
        title: 'Зимнее утро',
        authorNames: 'Пушкин',
        language: 'ru',
        openedAt: DateTime.utc(2026, 12, 3),
      );

      final all = await repo.recentPoems();
      expect(all.map((p) => p.poemKey), ['ru:1', 'en:1']);

      final enOnly = await repo.recentPoems(activeLanguages: ['en']);
      expect(enOnly.map((p) => p.poemKey), ['en:1']);
    });

    test('removePoemFromStudy removes card, logs, and chunks', () async {
      final db = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = StudyRepository(db);

      await repo.addPoemToStudy(
        poemKey: 'en:raven',
        poemBody: 'Line one\nLine two\n\nLine three\nLine four',
      );
      expect(await repo.isStudyingPoem('en:raven'), isTrue);
      expect(await repo.chunksForPoem('en:raven'), hasLength(2));

      await repo.removePoemFromStudy('en:raven');
      expect(await repo.isStudyingPoem('en:raven'), isFalse);
      expect(await repo.chunksForPoem('en:raven'), isEmpty);
    });
  });

  group('OnboardingCubit multi-language', () {
    test('estimateOnboardingDownloadMb uses real model and corpus sizes', () {
      final ruFull = estimateOnboardingDownloadMb(
        languages: ['ru'],
        isWeb: false,
      );
      final ruEnFull = estimateOnboardingDownloadMb(
        languages: ['ru', 'en'],
        isWeb: false,
      );
      final ruLive = estimateOnboardingDownloadMb(
        languages: ['ru'],
        corpusPackBytes: const {'ru': 100 * 1024 * 1024},
        isWeb: true,
      );
      expect(ruFull, greaterThan(240));
      expect(ruEnFull, greaterThan(ruFull));
      expect(ruEnFull, lessThan(800));
      expect(
        estimateOnboardingDownloadMb(
          languages: ['ru', 'fr'],
          isWeb: false,
        ),
        greaterThan(ruFull + 400),
      );
      expect(ruLive, 100);
    });

    test(
      'deduplicates shared speech model across Russian and English',
      () async {
        final resources = _MockResourceRepository();
        final manifest = _MockCorpusManifestClient();
        final states = StreamController<ResourceState>.broadcast();
        addTearDown(states.close);
        when(() => resources.states).thenAnswer((_) => states.stream);
        when(
          () => resources.installCorpusPack(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async => File('/tmp/pack'));
        when(() => resources.installSpeechModel(any()))
            .thenAnswer((_) async => File('/tmp/model'));
        when(() => manifest.packFor('ru')).thenAnswer(
          (_) async => const CorpusPackInfo(
            language: 'ru',
            file: 'ru.db.gz',
            sha256: 'a',
            sizeBytes: 1000,
            version: '1.0+1',
          ),
        );
        when(() => manifest.packFor('en')).thenAnswer(
          (_) async => const CorpusPackInfo(
            language: 'en',
            file: 'en.db.gz',
            sha256: 'b',
            sizeBytes: 1000,
            version: '1.0+1',
          ),
        );
        when(() => manifest.packUrl(any()))
            .thenReturn(Uri.parse('https://example.test/pack.db.gz'));
        when(() => manifest.fallbackResourceUrl(any()))
            .thenReturn(Uri.parse('https://fallback.example.test/pack.db.gz'));

        final prefs = await SharedPreferences.getInstance();
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: manifest,
          prefs: prefs,
          isWeb: false,
        );
        addTearDown(cubit.close);

        expect(cubit.state.selectedLanguages, ['ru']);
        cubit
          ..toggleLanguage('en')
          ..toggleDeferSpeechModel(value: false);
        expect(cubit.state.selectedLanguages, ['ru', 'en']);

        await cubit.installLanguages(cubit.state.selectedLanguages);
        expect(cubit.state.phase, OnboardingPhase.completed);
        expect(cubit.state.installedLanguages, ['ru', 'en']);
        expect(prefs.getStringList('selected_languages'), ['ru', 'en']);
        verify(
          () => resources.installSpeechModel(speechModelForLanguage('ru')),
        ).called(1);
        verifyNever(() => resources.installSpeechModel(sileroVadModel));
      },
    );
  });

  group('Adaptive layouts & accessibility', () {
    testWidgets('FsrsGradeBar uses 4-col row normally and 2x2 grid at 1.5x', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MnemeTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(width: 400, child: FsrsGradeBar(onGrade: (_) {})),
            ),
          ),
        ),
      );
      final againY = tester
          .getTopLeft(find.byKey(const ValueKey('fsrs-grade-again')))
          .dy;
      final easyY = tester
          .getTopLeft(find.byKey(const ValueKey('fsrs-grade-easy')))
          .dy;
      expect(againY, equals(easyY));

      await tester.pumpWidget(
        MaterialApp(
          theme: MnemeTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 390,
                  child: FsrsGradeBar(onGrade: (_) {}),
                ),
              ),
            ),
          ),
        ),
      );
      final againY2 = tester
          .getTopLeft(find.byKey(const ValueKey('fsrs-grade-again')))
          .dy;
      final goodY2 = tester
          .getTopLeft(find.byKey(const ValueKey('fsrs-grade-good')))
          .dy;
      expect(goodY2, greaterThan(againY2));
      expect(
        tester.getSize(find.byKey(const ValueKey('fsrs-grade-again'))).height,
        greaterThanOrEqualTo(48),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'HomeView Desktop shows unified 2-pane layout without drawer or tabs',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        await seedDatabase(corpusDb, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);
        final poetryRepo = PoetryRepository(corpusDb, language: 'en');
        final resources = _MockResourceRepository();

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetryRepo),
              RepositoryProvider.value(value: studyRepo),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              theme: MnemeTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const HomePage(language: 'en', languages: ['en']),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-voice-search-button')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('home-recite-button')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-settings-button')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('nav-study')), findsNothing);
        expect(find.byKey(const ValueKey('nav-library')), findsNothing);
        expect(
          find.byKey(const ValueKey('filter-preset-bar')),
          findsOneWidget,
        );
        expect(find.text('Nothing due'), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_due')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Nothing due'), findsOneWidget);
        expect(
          find.text('Type a title, author, or line to search.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('SettingsView exposes radio Semantics and updates theme/font', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      final resources = _MockResourceRepository();
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(false);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);

      final semantics = tester.ensureSemantics();

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
          child: BlocProvider.value(
            value: prefsCubit,
            child: MaterialApp(
              theme: MnemeTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsPage(language: 'ru', prefs: prefs),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(prefsCubit.state.themeMode, ThemeMode.dark);

      final modelTile = find.byKey(
        const ValueKey('speech-model-$russianSpeechModelId'),
      );
      await tester.scrollUntilVisible(
        modelTile,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final tileNode = tester.getSemantics(modelTile);
      expect(tileNode.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
      expect(tileNode.flagsCollection.isSelected, Tristate.isTrue);
      semantics.dispose();
      expect(tester.takeException(), isNull);
    });

    testWidgets('ReaderView and StudyView render cleanly at 1.5x on 390x844', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final corpusDb = AppDatabase(NativeDatabase.memory());
      addTearDown(corpusDb.close);
      await seedDatabase(corpusDb, language: 'en');
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final studyRepo = StudyRepository(studyDb);
      final poetryRepo = PoetryRepository(corpusDb, language: 'en');

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: poetryRepo),
            RepositoryProvider.value(value: studyRepo),
          ],
          child: MaterialApp(
            theme: MnemeTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const MediaQuery(
              data: MediaQueryData(
                size: Size(390, 844),
                textScaler: TextScaler.linear(1.5),
              ),
              child: ReaderPage(poemId: 1),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader-recite-button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('reader-voice-search-button')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: poetryRepo),
            RepositoryProvider.value(value: studyRepo),
          ],
          child: MaterialApp(
            theme: MnemeTheme.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const MediaQuery(
              data: MediaQueryData(
                size: Size(390, 844),
                textScaler: TextScaler.linear(1.5),
              ),
              child: StudyPage(activeLanguages: ['en']),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nothing due'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
