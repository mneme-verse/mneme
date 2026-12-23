import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/bloc/home_cubit.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/view/search_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockStudyRepository extends Mock implements StudyRepository {}

class _FakeRecitationDriver implements RecitationDriver {
  @override
  FutureOr<void> Function(String text) onTranscript = (_) {};

  @override
  void Function(Object error) onError = (_) {};

  @override
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  @override
  void Function(double level)? onAudioLevel;

  @override
  String get modelPath => '/tmp/fake-model';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;
  bool disposed = false;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    listening = true;
  }

  @override
  Future<void> stop() async {
    listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  void setContext({String? title, String? text}) {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeRecordingPlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async {
    _state.dispose();
  }

  @override
  Future<void> load(RecordedAudio recording) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seek(Duration position) async {}
}

class _TestOnboardingCubit extends OnboardingCubit {
  _TestOnboardingCubit({
    required super.resources,
    required super.manifestClient,
    required super.prefs,
  }) : super(isWeb: false);

  void forceState(OnboardingState next) => emit(next);
}

class _FailingSearchPoetryRepository extends PoetryRepository {
  _FailingSearchPoetryRepository(super.db);

  @override
  Future<List<Poem>> searchPoems(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
  }) async {
    throw StateError('search boom');
  }
}

class _TestSettingsCubit extends SettingsCubit {
  _TestSettingsCubit({required super.language, required super.resources});

  void forceState(SettingsState next) => emit(next);
}

class _AppTestHarness {
  _AppTestHarness() : speechModel = null {
    final dir = Directory.systemTemp.createTempSync('mneme_cov_app_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final enBytes = utf8.encode('en-pack');
    final ruBytes = utf8.encode('ru-pack');
    enSha = sha256.convert(enBytes).toString();
    ruSha = sha256.convert(ruBytes).toString();
    manifestClient = CorpusManifestClient(
      manifestUrl: Uri.parse('https://example.test/manifest.json'),
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('manifest.json')) {
          return http.Response(
            jsonEncode({
              'en': {
                'schema_version': 2,
                'file': 'en.db.gz',
                'sha256': enSha,
                'size': enBytes.length,
                'version': corpusDataVersion,
              },
              'ru': {
                'schema_version': 2,
                'file': 'ru.db.gz',
                'sha256': ruSha,
                'size': ruBytes.length,
                'version': corpusDataVersion,
              },
            }),
            200,
          );
        }
        if (path.endsWith('en.db.gz')) {
          return http.Response.bytes(enBytes, 200);
        }
        if (path.endsWith('ru.db.gz')) {
          return http.Response.bytes(ruBytes, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    resources = _MockResourceRepository();
    when(() => resources.isModelPresent(any())).thenReturn(true);
    when(() => resources.isCorpusPackPresent(any())).thenReturn(false);
    when(() => resources.isLanguageInstalled(any())).thenReturn(false);
    when(
      () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
    ).thenReturn(false);
    when(
      () => resources.installCorpusPack(
        any(),
        any(),
        any(),
        sizeBytes: any(named: 'sizeBytes'),
      ),
    ).thenAnswer((inv) async {
      final file = inv.positionalArguments[0] as String;
      installedPacks.add(file);
      when(() => resources.isCorpusPackPresent(file)).thenReturn(true);
      final lang = file.split('.').first;
      when(() => resources.isLanguageInstalled(lang)).thenReturn(true);
      return File('${dir.path}/$file');
    });
    when(() => resources.installSpeechModel(any())).thenAnswer((inv) async {
      final res = inv.positionalArguments[0] as LockedResource;
      installedModels.add(res.id);
      when(() => resources.isModelPresent(res.id)).thenReturn(true);
      return File('${dir.path}/${res.id}');
    });
    when(() => resources.states).thenAnswer((_) => const Stream.empty());
  }

  final LockedResource? speechModel;
  late final String enSha;
  late final String ruSha;
  late final CorpusManifestClient manifestClient;
  late final _MockResourceRepository resources;
  final List<String> openedLanguages = <String>[];
  final List<String> installedPacks = <String>[];
  final List<String> installedModels = <String>[];

  App build() {
    return App(
      databaseOpener: (lang) {
        openedLanguages.add(lang);
        return AppDatabase(NativeDatabase.memory());
      },
      resources: resources,
      manifestClient: manifestClient,
      speechModel: speechModel,
    );
  }
}

Widget _wrapApp(
  Widget home, {
  Key? appKey,
  List<RepositoryProvider<dynamic>> providers = const [],
  ThemeData? theme,
  MediaQueryData? mediaQuery,
}) {
  final content = mediaQuery == null
      ? home
      : MediaQuery(data: mediaQuery, child: home);
  final app = MaterialApp(
    key: appKey,
    theme: theme ?? MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: content,
  );
  if (providers.isEmpty) return app;
  return MultiRepositoryProvider(providers: providers, child: app);
}

Future<AppDatabase> _seededDb(String language) async {
  final db = AppDatabase(NativeDatabase.memory());
  await seedDatabase(db, language: language);
  return db;
}

void main() {
  setUpAll(() {
    registerFallbackValue(tinyAsrEnRuUkModel);
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('Core theme, prefs, logo', () {
    test(
      'AppPreferencesState hashCode and AppPreferencesCubit defaults',
      () async {
        final prefs = await SharedPreferences.getInstance();
        const a = AppPreferencesState(
          themeMode: ThemeMode.light,
          poemFontSize: 20,
        );
        const b = AppPreferencesState(
          themeMode: ThemeMode.light,
          poemFontSize: 20,
        );
        expect(a, equals(b));
        expect(a.hashCode, equals(b.hashCode));

        final cubit = AppPreferencesCubit();
        await cubit.load();
        await cubit.setThemeMode(ThemeMode.system);
        expect(prefs.getString(AppPreferencesCubit.themeModeKey), 'system');
        await cubit.close();
      },
    );

    test('MnemeSemanticColors and MnemeTypography copyWith', () {
      final copied = MnemeSemanticColors.light.copyWith(
        success: Colors.green,
        onSuccess: Colors.white,
        successContainer: Colors.lightGreen,
        onSuccessContainer: Colors.black,
        warning: Colors.orange,
        warningContainer: Colors.amber,
        onWarningContainer: Colors.brown,
      );
      expect(copied.success, Colors.green);
      expect(copied.onSuccess, Colors.white);
      expect(copied.successContainer, Colors.lightGreen);
      expect(copied.onSuccessContainer, Colors.black);
      expect(copied.warning, Colors.orange);
      expect(copied.warningContainer, Colors.amber);
      expect(copied.onWarningContainer, Colors.brown);
      expect(
        MnemeSemanticColors.light.copyWith().success,
        MnemeSemanticColors.light.success,
      );

      const typo = MnemeTypography(poemFontSize: 20);
      expect(typo.copyWith(poemFontSize: 22).poemFontSize, 22);
      expect(typo.copyWith().poemFontSize, 20);
    });

    testWidgets('MnemeLogo repaints when colors change', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: MnemeLogo(
            backgroundColor: Colors.blue,
          ),
        ),
      );
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: MnemeLogo(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.yellow,
          ),
        ),
      );
      expect(find.byType(MnemeLogo), findsOneWidget);
    });
  });

  group('PoetryRepository.multi & StudyRepository helpers', () {
    test('multi-database queries across ru and en corpora', () async {
      final ruDb = await _seededDb('ru');
      final enDb = await _seededDb('en');
      addTearDown(ruDb.close);
      addTearDown(enDb.close);

      final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
      expect(multi.activeLanguages, ['ru', 'en']);

      final allAuthors = await multi.getAuthorItems(limit: 2);
      expect(allAuthors, hasLength(2));
      final pagedAuthors = await multi.getAuthorItems(limit: 2, offset: 1);
      expect(pagedAuthors, isNotEmpty);
      final pastEndAuthors = await multi.getAuthorItems(limit: 2, offset: 999);
      expect(pastEndAuthors, isEmpty);

      final filteredNames = await multi.getAuthors(language: 'en');
      expect(filteredNames, isNotEmpty);

      final allPoems = await multi.searchPoems('', ['ru', 'en'], limit: 10);
      expect(allPoems.length, greaterThanOrEqualTo(2));
      final pagedPoems = await multi.searchPoems(
        '',
        ['ru', 'en'],
        limit: 2,
        offset: 1,
      );
      expect(pagedPoems, hasLength(2));
      final pastEndPoems = await multi.searchPoems(
        '',
        ['ru', 'en'],
        limit: 2,
        offset: 999,
      );
      expect(pastEndPoems, isEmpty);

      final randomPoem = await multi.getRandomPoem(['en']);
      expect(randomPoem, isNotNull);

      final firstPoem = allPoems.first;
      final ownedLang = await multi.languageForPoemKey(firstPoem.poemKey);
      expect(ownedLang, isNotNull);
      expect(await multi.languageOfPoem(firstPoem), equals(ownedLang));
      expect(await multi.languageForPoemKey('missing:key'), isNull);

      final byId = await multi.getPoemById(firstPoem.id, language: ownedLang);
      expect(byId?.poemKey, firstPoem.poemKey);

      final byAuthor = await multi.getPoemsByAuthor(
        firstPoem.authorNames,
        language: ownedLang,
      );
      expect(byAuthor, isNotEmpty);

      // Passage lookup across both DBs.
      final firstToken = firstPoem.body
          .split(RegExp(r'\s+'))
          .firstWhere((w) => w.isNotEmpty);
      await multi.findCandidatePassages([firstToken], limit: 3);
      await multi.findCandidatePassages(
        [firstToken],
        limit: 3,
        language: ownedLang,
      );
    });

    test('StudyRepository dueCount, hasDueItems, studiedPoemKeys', () async {
      final db = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = StudyRepository(db);

      // Whole poem with chunks.
      await repo.addPoemToStudy(
        poemKey: 'en:chunked',
        poemBody: 'Alpha beta\nGamma delta\n\nEpsilon zeta\nEta theta',
      );
      // Whole poem card without chunks.
      await repo.addPoemToStudy(poemKey: 'ru:whole', poemBody: '');
      // Make both due in the future check.
      final future = DateTime.now().toUtc().add(const Duration(days: 365));
      expect(await repo.studiedPoemKeys(), {'en:chunked', 'ru:whole'});
      final countAll = await repo.dueCount(asOf: future);
      expect(countAll, equals(3)); // 2 chunks + 1 whole poem without chunks
      final countRu = await repo.dueCount(
        asOf: future,
        activePoemKeys: {'ru:whole'},
      );
      expect(countRu, equals(1));
      expect(
        await repo.hasDueItems(asOf: future, activePoemKeys: {'ru:whole'}),
        isTrue,
      );
      expect(
        await repo.hasDueItems(asOf: future, activePoemKeys: {'other:x'}),
        isFalse,
      );
    });
  });

  group('HomeCubit & HomeView coverage', () {
    test('HomeCubit multiLanguage & languageFilter', () async {
      final ruDb = await _seededDb('ru');
      final enDb = await _seededDb('en');
      addTearDown(ruDb.close);
      addTearDown(enDb.close);
      final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});

      final cubit = HomeCubit(multi, multiLanguage: true);
      expect(cubit.languageFilter, isNull);
      await cubit.fetchAuthors();
      expect(cubit.state, isA<HomeLoaded>());
      expect((cubit.state as HomeLoaded).authorItems, isNotEmpty);

      await cubit.setLanguageFilter('en');
      expect(cubit.languageFilter, 'en');
      expect(
        (cubit.state as HomeLoaded).authorItems.every(
          (i) => i.language == 'en',
        ),
        isTrue,
      );

      await cubit.setLanguageFilter(null);
      expect(cubit.languageFilter, isNull);
      await cubit.close();
    });

    testWidgets('HomeView mobile drawer, multi-lang chips, smart start', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ruDb = await _seededDb('ru');
      final enDb = await _seededDb('en');
      addTearDown(ruDb.close);
      addTearDown(enDb.close);
      final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final studyRepo = StudyRepository(studyDb);
      final resources = _MockResourceRepository();
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(() => resources.modelFile(any())).thenReturn(File('/tmp/fake'));

      final ruPoems = await multi.searchPoems('', ['ru'], limit: 1);
      final ruPoem = ruPoems.first;
      // Add a due chunk so smart-start switches to Study tab with due badge.
      await studyRepo.addPoemToStudy(
        poemKey: ruPoem.poemKey,
        poemBody: ruPoem.body,
      );
      await studyDb
          .update(studyDb.studyChunks)
          .write(
            const StudyChunksCompanion(
              dueMillis: Value(0),
            ),
          );
      await studyRepo.recordRecentPoem(
        poemKey: ruPoem.poemKey,
        poemId: ruPoem.id,
        title: ruPoem.title,
        authorNames: ruPoem.authorNames,
        language: ruPoem.language,
      );

      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'ru', languages: ['ru', 'en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: multi),
            RepositoryProvider<StudyRepository>.value(value: studyRepo),
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Open drawer, toggle recent poems (not shown if <=4, tap recent & nav).
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-library')));
      await tester.pumpAndSettle();

      // Tap language filter ChoiceChips on mobile.
      await tester.tap(find.widgetWithText(ChoiceChip, 'English'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
      await tester.pumpAndSettle();

      // Open drawer -> Recent poem -> back.
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ruPoem.title).first);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Open drawer -> Recite -> back.
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text('Recite'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Open drawer -> Settings -> back.
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-settings-button')));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Tap mobile author tile -> AuthorPage -> back.
      await tester.tap(find.byType(ListTile).first);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Trigger didUpdateWidget by passing new languages list.
      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: multi),
            RepositoryProvider<StudyRepository>.value(value: studyRepo),
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Open Search from Study tab (hint uses searchInStudyHint).
      await tester.tap(find.byKey(const ValueKey('home-search-trigger')));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'HomeView desktop two-pane, empty authors, single monogram',
      (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final authorId = await db
            .into(db.authors)
            .insert(
              AuthorsCompanion.insert(name: 'Homer', poemCount: 1),
            );
        final poemId = await db
            .into(db.poems)
            .insert(
              PoemsCompanion.insert(
                poemKey: 'en:homer-1',
                title: 'Iliad Excerpt',
                body: 'Sing goddess the wrath\nOf Achilles son of Peleus',
                authorNames: 'Homer',
                contentHash: 'a' * 64,
                language: 'en',
              ),
            );
        await db
            .into(db.poemAuthors)
            .insert(
              PoemAuthorsCompanion.insert(poemId: poemId, authorId: authorId),
            );
        final repo = PoetryRepository(db, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: repo),
              RepositoryProvider<StudyRepository>.value(value: studyRepo),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Single-word monogram 'HO'.
        expect(find.text('HO'), findsOneWidget);
        // Select author in desktop master pane.
        await tester.tap(find.text('Homer').first);
        await tester.pumpAndSettle();
        // Open poem from AuthorPoemsBody.onPoemSelected.
        await tester.tap(find.text('Iliad Excerpt').first);
        await tester.pumpAndSettle();
        expect(
          find.text('Sing goddess the wrath\nOf Achilles son of Peleus'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Switch to Study tab on desktop to exercise search hint.
        await tester.tap(find.byKey(const ValueKey('nav-study')));
        await tester.pumpAndSettle();
        expect(find.text('Search in study…'), findsOneWidget);

        // Empty authors desktop detail pane.
        final emptyDb = AppDatabase(NativeDatabase.memory());
        addTearDown(emptyDb.close);
        final emptyRepo = PoetryRepository(emptyDb, language: 'en');
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(
              key: ValueKey('empty-home'),
              language: 'en',
              languages: ['en'],
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: emptyRepo),
              RepositoryProvider<StudyRepository>.value(value: studyRepo),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('No authors found'), findsNWidgets(2));
      },
    );

    testWidgets('HomeView mobile drawer toggle show all recent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final enDb = await _seededDb('en');
      addTearDown(enDb.close);
      final repo = PoetryRepository(enDb, language: 'en');
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final studyRepo = StudyRepository(studyDb);
      for (var i = 1; i <= 5; i++) {
        await studyRepo.recordRecentPoem(
          poemKey: 'en:r$i',
          poemId: 1,
          title: 'R $i',
          authorNames: 'Poet',
          language: 'en',
          openedAt: DateTime.utc(2026, 12, i),
        );
      }

      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: repo),
            RepositoryProvider<StudyRepository>.value(value: studyRepo),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recent-poems-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Show less'), findsOneWidget);
    });
  });

  group('SettingsCubit & SettingsView coverage', () {
    test(
      'SelectedSpeechModel, resolveSelectedLanguages, updateLanguages',
      () async {
        final holder = SelectedSpeechModel();
        expect(holder.forLanguage('en'), speechModelIdForLanguage('en'));
        holder.setForLanguage('en', tinyAsrEnRuUkModelId);
        expect(holder.forLanguage('en'), tinyAsrEnRuUkModelId);
        expect(holder.value, tinyAsrEnRuUkModelId);

        SharedPreferences.setMockInitialValues({
          selectedLanguagesPrefKey: ['ru', 'en'],
        });
        final prefs = await SharedPreferences.getInstance();
        expect(resolveSelectedLanguages(prefs), ['ru', 'en']);

        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru'],
          initialModelsByLanguage: const {'ru': russianSpeechModelId},
          resources: resources,
          prefs: prefs,
        )..updateLanguages(const ['ru', 'en']);
        expect(cubit.state.languages, ['ru', 'en']);

        // Switch secondary language model when already installed.
        await cubit.selectModel(tinyAsrEnRuUkModelId, language: 'en');
        expect(cubit.state.selectedIdFor('en'), tinyAsrEnRuUkModelId);

        // Switch secondary language model when download is required.
        when(() => resources.isModelPresent(defaultSpeechModelId))
            .thenReturn(false);
        when(() => resources.installSpeechModel(any()))
            .thenAnswer((_) async => File('/tmp/fake'));
        await cubit.selectModel(defaultSpeechModelId, language: 'en');
        expect(cubit.state.selectedIdFor('en'), defaultSpeechModelId);
        await cubit.close();
      },
    );

    testWidgets('SettingsView font slider and language toggles', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      final resources = _MockResourceRepository();
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(() => resources.states).thenAnswer((_) => const Stream.empty());

      var shouldThrow = false;
      Completer<void>? pendingToggle;
      final toggled = <(String, bool)>[];

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
          child: BlocProvider.value(
            value: prefsCubit,
            child: _wrapApp(
              SettingsPage(
                language: 'ru',
                languages: const ['ru'],
                prefs: prefs,
                onToggleLanguage: (lang, {required enabled}) async {
                  if (pendingToggle != null) {
                    await pendingToggle.future;
                  }
                  if (shouldThrow) throw StateError('disk full');
                  toggled.add((lang, enabled));
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drag font size slider.
      final slider = find.byKey(const ValueKey('settings-font-size-slider'));
      await tester.drag(slider, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(
        prefsCubit.state.poemFontSize,
        isNot(MnemeTypography.defaultPoemFontSize),
      );

      // Attempt to disable the last remaining language -> SnackBar guard.
      await tester.tap(find.byKey(const ValueKey('settings-lang-ru')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(SettingsView)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      // Enable English with pending Completer -> covers downloading subtitle.
      pendingToggle = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('settings-lang-en')));
      await tester.pump();
      expect(find.textContaining('Downloading'), findsOneWidget);
      pendingToggle.complete();
      pendingToggle = null;
      await tester.pumpAndSettle();
      expect(toggled, [('en', true)]);
      expect(find.textContaining('English'), findsWidgets);

      // Disable Russian while both active with pending Completer -> ru label.
      pendingToggle = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('settings-lang-ru')));
      await tester.pump();
      expect(find.textContaining('Downloading'), findsOneWidget);
      pendingToggle.complete();
      pendingToggle = null;
      await tester.pumpAndSettle();
      // Re-enable Russian then disable English.
      await tester.tap(find.byKey(const ValueKey('settings-lang-ru')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-lang-en')));
      await tester.pumpAndSettle();

      // Error path when enabling English throws.
      shouldThrow = true;
      await tester.tap(find.byKey(const ValueKey('settings-lang-en')));
      await tester.pumpAndSettle();
      expect(find.textContaining('disk full'), findsOneWidget);

      // Empty languages fallback in SettingsView (lines 165 & 206).
      final emptyLangCubit =
          _TestSettingsCubit(
            language: 'ru',
            resources: resources,
          )..forceState(
            const SettingsState(
              language: 'ru',
              models: <SpeechModelOption>[],
              selectedModelId: russianSpeechModelId,
            ),
          );
      addTearDown(emptyLangCubit.close);
      await tester.pumpWidget(
        BlocProvider<SettingsCubit>.value(
          value: emptyLangCubit,
          child: _wrapApp(
            SettingsView(
              onToggleLanguage: (_, {required enabled}) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-lang-ru')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
    });
  });

  group('Onboarding coverage', () {
    testWidgets(
      'compact switch and fallback retry/cancel with state.language',
      (tester) async {
        final resources = _MockResourceRepository();
        final manifest = _MockCorpusManifestClient();
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.cancel(any())).thenReturn(null);
        final prefs = await SharedPreferences.getInstance();
        final cubit = _TestOnboardingCubit(
          resources: resources,
          manifestClient: manifest,
          prefs: prefs,
        );
        addTearDown(cubit.close);

        await tester.pumpWidget(
          BlocProvider<OnboardingCubit>.value(
            value: cubit,
            child: _wrapApp(const OnboardingView(isWeb: false)),
          ),
        );
        await tester.pumpAndSettle();

        // Toggle compact model switch.
        await tester.tap(
          find.byKey(const ValueKey('onboarding-compact-model-switch')),
        );
        await tester.pumpAndSettle();
        expect(cubit.state.useCompactModel, isTrue);

        // Cover cancel() fallback when selectedLanguages is empty.
        cubit
          ..forceState(
            const OnboardingState(
              phase: OnboardingPhase.failed,
              selectedLanguages: <String>[],
              language: 'ru',
              error: 'network error',
            ),
          )
          ..cancel();
        await tester.pumpAndSettle();
        verify(() => resources.cancel('ru.db.gz')).called(1);

        // Cover retry button fallback when selectedLanguages is empty.
        when(() => manifest.packFor('ru')).thenThrow(StateError('retry fail'));
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
      },
    );
  });

  group('ReaderCubit & ReaderView coverage', () {
    test('ReaderCubit removeFromStudy', () async {
      final db = await _seededDb('en');
      addTearDown(db.close);
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final poetry = PoetryRepository(db, language: 'en');
      final study = StudyRepository(studyDb);
      final poems = await poetry.searchPoems('', ['en'], limit: 1);
      final poem = poems.first;

      final cubit = ReaderCubit(poetry, study);
      await cubit.load(poem.id);
      expect(await cubit.addToStudy(), isTrue);
      expect((cubit.state as ReaderLoaded).isInStudy, isTrue);
      expect(await cubit.removeFromStudy(), isTrue);
      expect((cubit.state as ReaderLoaded).isInStudy, isFalse);
      await cubit.close();
    });

    testWidgets(
      'ReaderView overflow remove cancel/confirm, practice, embedded review',
      (tester) async {
        final db = await _seededDb('en');
        addTearDown(db.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final poetry = PoetryRepository(db, language: 'en');
        final study = StudyRepository(studyDb);
        final poems = await poetry.searchPoems('', ['en'], limit: 1);
        final poem = poems.first;

        final resources = _MockResourceRepository();
        when(() => resources.modelFile(any())).thenReturn(File('/tmp/fake'));
        when(() => resources.isModelPresent(any())).thenReturn(true);

        // Without StudyRepository, Practice falls back to Recite.
        final cubitNoStudy = ReaderCubit(poetry, study);
        await cubitNoStudy.load(poem.id);
        await cubitNoStudy.addToStudy();
        await tester.pumpWidget(
          _wrapApp(
            BlocProvider.value(
              value: cubitNoStudy,
              child: const ReaderView(reviewMode: false),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // With StudyRepository and chunks -> opens ChunkReviewPage.
        await tester.pumpWidget(
          _wrapApp(
            BlocProvider.value(
              value: cubitNoStudy,
              child: const ReaderView(reviewMode: false),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Overflow menu -> Remove -> Cancel.
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect((cubitNoStudy.state as ReaderLoaded).isInStudy, isTrue);

        // Overflow menu -> Remove -> Confirm.
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect((cubitNoStudy.state as ReaderLoaded).isInStudy, isFalse);

        // Practice with no chunks falls back to Recite.
        await study.addPoemToStudy(poemKey: poem.poemKey, poemBody: '');
        await cubitNoStudy.load(poem.id);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Embedded reviewMode invokes onReviewCompleted.
        var completed = false;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: BlocProvider.value(
                value: cubitNoStudy,
                child: ReaderView(
                  reviewMode: true,
                  embedded: true,
                  onReviewCompleted: () => completed = true,
                ),
              ),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        await cubitNoStudy.close();
      },
    );
  });

  group('SearchCubit & SearchView coverage', () {
    test(
      'SearchCubit SearchScope.study matches chunks and poems & filters lang',
      () async {
        final ruDb = await _seededDb('ru');
        final enDb = await _seededDb('en');
        addTearDown(ruDb.close);
        addTearDown(enDb.close);
        final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final enPoem = (await multi.searchPoems('', ['en'], limit: 1)).first;
        final ruPoem = (await multi.searchPoems('', ['ru'], limit: 1)).first;
        await study.addPoemToStudy(
          poemKey: enPoem.poemKey,
          poemBody: enPoem.body,
        );
        await study.addPoemToStudy(
          poemKey: ruPoem.poemKey,
          poemBody: ruPoem.body,
        );
        await study.addPoemToStudy(poemKey: 'missing:poem', poemBody: 'ghost');

        final cubit = SearchCubit(
          multi,
          study: study,
          debounce: Duration.zero,
        );
        addTearDown(cubit.close);
        cubit.query(enPoem.title, const ['en'], scope: SearchScope.study);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final loaded = cubit.state as SearchLoaded;
        expect(loaded.isEmpty, isFalse);
        expect(loaded.poems.map((p) => p.poemKey), [enPoem.poemKey]);
        expect(loaded.chunks, isNotEmpty);
      },
    );

    testWidgets(
      'SearchView scope chips, clear, fallback, chunk tap, lang badge',
      (tester) async {
        final ruDb = await _seededDb('ru');
        final enDb = await _seededDb('en');
        addTearDown(ruDb.close);
        addTearDown(enDb.close);
        final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final enPoem = (await multi.searchPoems('', ['en'], limit: 1)).first;
        await study.addPoemToStudy(
          poemKey: enPoem.poemKey,
          poemBody: enPoem.body,
        );

        await tester.pumpWidget(
          _wrapApp(
            const SearchPage(
              activeLanguages: ['ru', 'en'],
              initialScope: SearchScope.study,
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multi),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Search unmatched query in study -> empty fallback to library.
        await tester.enterText(
          find.byKey(const ValueKey('search-bar-input')),
          'zzzznonexistent',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-fallback-library')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('search-fallback-library')));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // Switch back to Study scope, search enrolled poem, tap chunk.
        await tester.tap(find.byKey(const ValueKey('search-scope-study')));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('search-bar-input')),
          enPoem.title,
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.text('EN'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.school_outlined).first);
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Switch directly to Library scope chip (covers line 170).
        await tester.tap(find.byKey(const ValueKey('search-scope-library')));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // Clear button resets query.
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        expect(
          find.text('Type a title, author, or line to search.'),
          findsOneWidget,
        );

        // SearchPage without StudyRepository hides chips and shows error.
        await tester.pumpWidget(
          _wrapApp(
            const SearchPage(activeLanguages: ['en']),
            providers: [
              RepositoryProvider<PoetryRepository>.value(
                value: _FailingSearchPoetryRepository(enDb),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search-scope-study')), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('search-bar-input')),
          'boom',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.textContaining('search boom'), findsOneWidget);
      },
    );
  });

  group('StudyCubit, StudyView & ChunkReviewPage coverage', () {
    test('StudyCubit counts paused items and catches errors', () async {
      final enDb = await _seededDb('en');
      addTearDown(enDb.close);
      final poetry = PoetryRepository(enDb, language: 'en');
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);
      final enPoem = (await poetry.searchPoems('', ['en'], limit: 1)).first;
      await study.addPoemToStudy(
        poemKey: enPoem.poemKey,
        poemBody: enPoem.body,
      );
      await study.addPoemToStudy(poemKey: 'ru:paused', poemBody: '');

      final cubit = StudyCubit(study, poetry, activeLanguages: const ['en']);
      await cubit.load();
      final loaded = cubit.state as StudyLoaded;
      expect(loaded.pausedCount, equals(1));

      final ruDb = await _seededDb('ru');
      addTearDown(ruDb.close);
      final multi = PoetryRepository.multi({'ru': ruDb, 'en': enDb});
      final ruPoem = (await multi.searchPoems('', ['ru'], limit: 1)).first;
      await study.addPoemToStudy(
        poemKey: ruPoem.poemKey,
        poemBody: ruPoem.body,
      );
      await cubit.load();
      expect((cubit.state as StudyLoaded).pausedCount, greaterThanOrEqualTo(2));
      await cubit.close();

      final mockStudy = _MockStudyRepository();
      when(() => mockStudy.studyChunks(dueOnly: true))
          .thenThrow(StateError('db error'));
      final errCubit = StudyCubit(mockStudy, poetry);
      await errCubit.load();
      expect(errCubit.state, isA<StudyError>());
      await errCubit.close();
    });

    testWidgets(
      'StudyView desktop two-pane, paused banner, embedded & 1.5x',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final enDb = await _seededDb('en');
        final ruDb = await _seededDb('ru');
        addTearDown(enDb.close);
        addTearDown(ruDb.close);
        final multi = PoetryRepository.multi({'en': enDb, 'ru': ruDb});
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final enPoem = (await multi.searchPoems('', ['en'], limit: 1)).first;
        final ruPoem = (await multi.searchPoems('', ['ru'], limit: 1)).first;
        await study.addPoemToStudy(
          poemKey: enPoem.poemKey,
          poemBody: enPoem.body,
        );
        await study.addPoemToStudy(poemKey: ruPoem.poemKey, poemBody: '');
        // Make chunk due and add a whole-poem card for desktop.
        await studyDb
            .update(studyDb.studyChunks)
            .write(
              const StudyChunksCompanion(dueMillis: Value(0)),
            );
        await study.addPoemToStudy(poemKey: 'en:whole-only', poemBody: '');
        await enDb
            .into(enDb.poems)
            .insert(
              PoemsCompanion.insert(
                poemKey: 'en:whole-only',
                title: 'Whole Only',
                body: 'A single line',
                authorNames: 'Anon',
                contentHash: 'b' * 64,
                language: 'en',
              ),
            );

        var openedSettings = false;
        // Push StudyPage.route so its builder runs.
        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  StudyPage.route(
                    activeLanguages: const ['en'],
                    onOpenSettings: () => openedSettings = true,
                  ),
                ),
                child: const Text('Open Study'),
              ),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multi),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(
                  null,
                  {'en': tinyAsrEnRuUkModelId},
                ),
              ),
            ],
          ),
        );
        await tester.tap(find.text('Open Study'));
        await tester.pumpAndSettle();

        // Paused banner Settings button.
        await tester.tap(find.text('Settings').first);
        await tester.pumpAndSettle();
        expect(openedSettings, isTrue);

        // Select whole poem in desktop pane -> embedded ReaderView -> grade it.
        await tester.tap(find.text('Whole Only').first);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderView), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();

        // Select chunk card in desktop pane -> embedded ChunkReviewPage.
        await tester.tap(find.text(enPoem.title).first);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-open-full-poem')),
          findsOneWidget,
        );

        // Open full poem from embedded chunk review.
        await tester.tap(find.byKey(const ValueKey('chunk-open-full-poem')));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Grade embedded ChunkReviewPage inside StudyPage.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();

        // Switch to empty Mistakes tab -> empty desktop detail pane.
        await tester.tap(find.textContaining('Mistakes'));
        await tester.pumpAndSettle();
        expect(find.text('Select a chunk or poem to review'), findsOneWidget);
        await tester.ensureVisible(find.textContaining('Unlearned'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.textContaining('Unlearned'),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.textContaining('Due'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Due'));
        await tester.pumpAndSettle();

        // Embedded ChunkReviewPage grade calls onCompleted and didUpdateWidget.
        final realChunks = await study.chunksForPoem(enPoem.poemKey);
        final chunks = [
          StudyChunkItem(
            chunkId: realChunks.first.id,
            poemId: enPoem.id,
            poemKey: enPoem.poemKey,
            poemTitle: enPoem.title,
            authorNames: enPoem.authorNames,
            language: 'en',
            poemBody: enPoem.body,
            chunkIndex: 0,
            startToken: 0,
            endToken: 3,
            startLine: 0,
            endLine: 0,
            excerpt: 'first words',
            status: StudyChunkStatus.mistake,
            wrongWordsCount: 1,
            totalWordsCount: 3,
            lastScore: 0.66,
            mistakes: const <SavedWordMistake>[
              (tokenIndex: 0, heard: 'fast'),
            ],
          ),
          StudyChunkItem(
            chunkId: realChunks.last.id,
            poemId: enPoem.id,
            poemKey: enPoem.poemKey,
            poemTitle: enPoem.title,
            authorNames: enPoem.authorNames,
            language: 'en',
            poemBody: enPoem.body,
            chunkIndex: 1,
            startToken: 0,
            endToken: 3,
            startLine: 0,
            endLine: 0,
            excerpt: 'second words',
            status: StudyChunkStatus.mastered,
            wrongWordsCount: 0,
            totalWordsCount: 3,
            lastScore: 1,
            mistakes: const [],
          ),
        ];
        var completed = false;
        final driver = _FakeRecitationDriver();
        final chunkKey = UniqueKey();
        final chunkAppKey = UniqueKey();
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              key: chunkKey,
              body: ChunkReviewPage(
                chunks: chunks,
                embedded: true,
                recitationDriver: driver,
                recordingPlayer: _FakeRecordingPlayer(),
                onCompleted: () => completed = true,
              ),
            ),
            appKey: chunkAppKey,
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multi),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(
                  null,
                  {'en': tinyAsrEnRuUkModelId},
                ),
              ),
            ],
            mediaQuery: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.5),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1.5x ChoiceChip taps (Hide, Mistakes, Reveal).
        await tester.tap(find.widgetWithText(ChoiceChip, 'Hide'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Mistakes'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Reveal'));
        await tester.pumpAndSettle();

        // Trigger _ensureDriver -> _maybeReadSelectedModel byLanguage lookup.
        await tester.tap(find.text('Check by voice'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Stop'));
        await tester.pumpAndSettle();

        // Grade -> calls onCompleted in embedded mode.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(completed, isTrue);

        // Update initialIndex -> triggers didUpdateWidget.
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              key: chunkKey,
              body: ChunkReviewPage(
                chunks: chunks,
                initialIndex: 1,
                embedded: true,
                recitationDriver: driver,
                recordingPlayer: _FakeRecordingPlayer(),
              ),
            ),
            appKey: chunkAppKey,
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multi),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(
                  null,
                  {'en': tinyAsrEnRuUkModelId},
                ),
              ),
            ],
            mediaQuery: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.5),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Desktop HomePage smart-start lowers due count on grade.
        await studyDb
            .update(studyDb.studyChunks)
            .write(
              const StudyChunksCompanion(dueMillis: Value(0)),
            );
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(
              key: ValueKey('home-due-callback'),
              language: 'en',
              languages: ['en'],
            ),
            appKey: UniqueKey(),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multi),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-easy')));
        await tester.pump();
        await tester.pumpAndSettle();
        // Verify StudyView listener updates drawer due badge.
        final studyView = tester.widget<StudyView>(find.byType(StudyView));
        studyView.onDueCountChanged?.call(99);
        await tester.pump();
      },
    );
  });

  group('RecitationPage coverage', () {
    testWidgets(
      'desktop 2-col layout, welcome browse, target badge, lang switch',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final db = await _seededDb('en');
        addTearDown(db.close);
        final poetry = PoetryRepository(db, language: 'en');
        final driver = _FakeRecitationDriver();

        // Untargeted desktop with availableLanguages and injected driver.
        await tester.pumpWidget(
          _wrapApp(
            RecitationPage(
              language: 'ru',
              availableLanguages: const ['ru', 'en'],
              driver: driver,
              player: _FakeRecordingPlayer(),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(
                  null,
                  {'ru': russianSpeechModelId, 'en': defaultSpeechModelId},
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Browse library'));
        await tester.pumpAndSettle();

        // Targeted desktop shows target banner with language chip.
        await tester.pumpWidget(
          _wrapApp(
            RecitationPage(
              key: const ValueKey('targeted-recitation'),
              language: 'en',
              driver: driver,
              player: _FakeRecordingPlayer(),
              target: const RecitationTarget(
                poemId: 1,
                poemKey: 'en:1',
                poemTitle: 'Target Poem',
                poemAuthorNames: 'Author',
                poemBody: 'One two three',
              ),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel('fallback-model'),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Target Poem'), findsWidgets);
        expect(find.text('EN'), findsOneWidget);
      },
    );

    testWidgets('RecitationPage switches language without injected driver', (
      tester,
    ) async {
      final db = await _seededDb('en');
      addTearDown(db.close);
      final poetry = PoetryRepository(db, language: 'en');
      final resources = _MockResourceRepository();
      final modelFile = File('/tmp/nonexistent-model');
      when(() => resources.modelFile(any())).thenReturn(modelFile);

      await tester.pumpWidget(
        _wrapApp(
          const RecitationPage(
            language: 'ru',
            availableLanguages: ['ru', 'en'],
          ),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider<SelectedSpeechModel>.value(
              value: SelectedSpeechModel(
                null,
                {'ru': russianSpeechModelId, 'en': defaultSpeechModelId},
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('recitation-lang-en')), findsOneWidget);
    });
  });

  group('App multi-language toggle coverage', () {
    testWidgets(
      'enables second language, uses PoetryRepository.multi, disables it',
      (tester) async {
        final enModel = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          selectedLanguagesPrefKey: ['en'],
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': enModel.id,
          'installed_model_sha256': enModel.sha256,
        });
        final harness = _AppTestHarness();
        when(() => harness.resources.isCorpusPackPresent('en.db.gz'))
            .thenReturn(true);
        when(() => harness.resources.isLanguageInstalled('en'))
            .thenReturn(true);
        when(() => harness.resources.isLanguageInstalled('ru'))
            .thenReturn(false);
        when(
          () => harness.resources.isModulePresent(
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenReturn(false);
        when(() => harness.resources.isModelPresent(russianSpeechModelId))
            .thenReturn(false);
        when(() => harness.resources.isModelPresent(tinyAsrEnRuUkModelId))
            .thenReturn(true);
        when(() => harness.resources.isModelPresent(tinyAsrVadModelId))
            .thenReturn(false);

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();
        expect(harness.openedLanguages, ['en']);

        final home = tester.widget<HomePage>(find.byType(HomePage));
        // Change speech model via callback.
        home.onSpeechModelChanged?.call(tinyAsrEnRuUkModelId);
        await tester.pumpAndSettle();

        // Enable Russian (downloads pack + russianSpeechModelId + sileroVad).
        await home.onToggleLanguage!('ru', enabled: true);
        await tester.pumpAndSettle();
        expect(harness.installedPacks, contains('ru.db.gz'));
        expect(harness.installedModels, contains(russianSpeechModelId));
        expect(harness.installedModels, contains(sileroVadModel.id));
        // Calling enable again when already present is a no-op.
        await home.onToggleLanguage!('ru', enabled: true);
        await tester.pumpAndSettle();

        // Disable Russian closes its DB.
        await home.onToggleLanguage!('ru', enabled: false);
        await tester.pumpAndSettle();
        // Disabling last language is a no-op.
        await home.onToggleLanguage!('en', enabled: false);
        await tester.pumpAndSettle();
      },
    );

    testWidgets('App onCompleted callback installs when speechModel is null', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final harness = _AppTestHarness();
      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      final onboarding = tester.widget<OnboardingPage>(
        find.byType(OnboardingPage),
      );
      onboarding.onCompleted?.call('en');
      await tester.pumpAndSettle();
      expect(harness.openedLanguages, ['en']);
    });
  });
}
