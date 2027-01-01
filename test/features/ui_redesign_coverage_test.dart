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
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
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
    bool customOnly = false,
  }) async {
    throw StateError('search boom');
  }

  @override
  Future<SearchPoemsResult> searchPoemsWithConfidence(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async {
    throw StateError('search boom');
  }

  @override
  Future<List<PoemSortEntry>> getPoemSortEntries(
    List<String> activeLanguages, {
    bool includeLibrary = true,
    bool includeUser = true,
    bool offlineOnly = false,
  }) async {
    throw StateError('search boom');
  }
}

class _TestSettingsCubit extends SettingsCubit {
  _TestSettingsCubit({required super.language, required super.resources});

  void forceState(SettingsState next) => emit(next);
}

class _AppTestHarness {
  _AppTestHarness({bool withCatalog = false}) : speechModel = null {
    final dir = Directory.systemTemp.createTempSync('mneme_cov_app_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final enBytes = utf8.encode('en-pack');
    final ruBytes = utf8.encode('ru-pack');
    final ruCatBytes = utf8.encode('ru-cat');
    enSha = sha256.convert(enBytes).toString();
    ruSha = sha256.convert(ruBytes).toString();
    final ruCatSha = sha256.convert(ruCatBytes).toString();
    manifestClient = CorpusManifestClient(
      manifestUrl: Uri.parse('https://example.test/manifest.json'),
      fallbackManifestUrl: Uri.parse(
        'https://fallback.example.test/manifest.json',
      ),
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
              'ru': withCatalog
                  ? {
                      'schema_version': 3,
                      'file': 'ru.db.gz',
                      'sha256': ruSha,
                      'size': ruBytes.length,
                      'version': corpusDataVersion,
                      'modules': {
                        'catalog': {
                          'file': 'ru.catalog.db.gz',
                          'sha256': ruCatSha,
                          'size': ruCatBytes.length,
                        },
                      },
                    }
                  : {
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
        if (path.endsWith('ru.catalog.db.gz')) {
          return http.Response.bytes(ruCatBytes, 200);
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
        fallbackUrl: any(named: 'fallbackUrl'),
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
      studyDatabaseOpener: () => StudyDatabase(NativeDatabase.memory()),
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
    registerFallbackValue(speechModelForLanguage('ru'));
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
        infoContainer: Colors.lightBlue,
        onInfoContainer: Colors.indigo,
      );
      expect(copied.success, Colors.green);
      expect(copied.onSuccess, Colors.white);
      expect(copied.successContainer, Colors.lightGreen);
      expect(copied.onSuccessContainer, Colors.black);
      expect(copied.warning, Colors.orange);
      expect(copied.warningContainer, Colors.amber);
      expect(copied.onWarningContainer, Colors.brown);
      expect(copied.infoContainer, Colors.lightBlue);
      expect(copied.onInfoContainer, Colors.indigo);
      final defaults = MnemeSemanticColors.light.copyWith();
      expect(defaults.success, MnemeSemanticColors.light.success);
      expect(defaults.infoContainer, MnemeSemanticColors.light.infoContainer);
      expect(
        defaults.onInfoContainer,
        MnemeSemanticColors.light.onInfoContainer,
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

  group('SettingsCubit & SettingsView coverage', () {
    test(
      'SelectedSpeechModel, resolveSelectedLanguages, updateLanguages',
      () async {
        final holder = SelectedSpeechModel();
        expect(holder.forLanguage('en'), speechModelIdForLanguage('en'));
        holder.setForLanguage('en', russianSpeechModelId);
        expect(holder.forLanguage('en'), russianSpeechModelId);
        expect(holder.value, russianSpeechModelId);

        SharedPreferences.setMockInitialValues({
          selectedLanguagesPrefKey: ['ru', 'en'],
        });
        final prefs = await SharedPreferences.getInstance();
        expect(resolveSelectedLanguages(prefs), ['ru', 'en']);

        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(() => resources.isLanguageInstalled(any())).thenReturn(true);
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
        await cubit.selectModel(defaultSpeechModelId, language: 'en');
        expect(cubit.state.selectedIdFor('en'), defaultSpeechModelId);

        // Switch secondary language model when download is required.
        when(() => resources.isModelPresent(russianSpeechModelId))
            .thenReturn(false);
        when(() => resources.installSpeechModel(any()))
            .thenAnswer((_) async => File('/tmp/fake'));
        await cubit.selectModel(russianSpeechModelId, language: 'en');
        expect(cubit.state.selectedIdFor('en'), russianSpeechModelId);
        await cubit.close();
      },
    );

    testWidgets('SettingsView font slider and language toggles', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      final resources = _MockResourceRepository();
      final statesController = StreamController<ResourceState>.broadcast();
      addTearDown(statesController.close);
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled('ru')).thenReturn(true);
      when(() => resources.isLanguageInstalled('en')).thenReturn(false);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(() => resources.states).thenAnswer((_) => statesController.stream);
      when(() => resources.cancel(any())).thenReturn(null);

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
                  if (enabled) {
                    when(
                      () => resources.isLanguageInstalled(lang),
                    ).thenReturn(true);
                  }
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
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-ru')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(SettingsView)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      // Uninstalled English shows Install button, catalog-only description,
      // and fallback catalog size.
      expect(
        find.byKey(const ValueKey('settings-lang-install-en')),
        findsOneWidget,
      );
      final enBytes = fallbackCatalogPackBytes['en']!;
      final expectedEnMb = formatDownloadSizeMb(enBytes);
      expect(find.text('Not downloaded · $expectedEnMb MB'), findsOneWidget);

      // Tap Install with pending Completer -> indeterminate -> determinate ->
      // cancel without error SnackBar.
      pendingToggle = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('settings-lang-install-en')));
      await tester.pump();
      expect(find.text('Downloading English catalog…'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      statesController.add(
        const ResourceState(
          id: 'en.catalog.db.gz',
          phase: ResourcePhase.downloading,
          receivedBytes: 2 * 1024 * 1024,
          totalBytes: 5 * 1024 * 1024,
        ),
      );
      await tester.pump();
      expect(find.text('2 of 5 MB'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-lang-cancel-en')));
      verify(() => resources.cancel('en.catalog.db.gz')).called(1);
      verify(() => resources.cancel('en.db.gz')).called(1);
      pendingToggle.completeError(
        const InstallCanceledException('en.catalog.db.gz'),
      );
      pendingToggle = null;
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(SnackBar), findsNothing);

      // Install English successfully -> turns into checked Checkbox.
      await tester.tap(find.byKey(const ValueKey('settings-lang-install-en')));
      await tester.pumpAndSettle();
      expect(toggled, [('en', true)]);
      expect(
        tester
            .widget<Checkbox>(
              find.byKey(const ValueKey('settings-lang-check-en')),
            )
            .value,
        isTrue,
      );

      // Disable Russian while both active, re-enable, then disable English.
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-ru')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-ru')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-en')));
      await tester.pumpAndSettle();
      expect(toggled, [
        ('en', true),
        ('ru', false),
        ('ru', true),
        ('en', false),
      ]);

      // Error path when re-enabling English throws.
      shouldThrow = true;
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-en')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Not enough free space on your device. '
          'Free up some storage and try again.',
        ),
        findsOneWidget,
      );
      ScaffoldMessenger.of(
        tester.element(find.byType(SettingsView)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      // Schema v2 manifest (no catalog) displays Full offline corpus label and
      // "Downloading English pack…" while installing.
      final v2Cubit =
          _TestSettingsCubit(
            language: 'ru',
            resources: resources,
          )..forceState(
            SettingsState(
              language: 'ru',
              languages: const ['ru'],
              models: const <SpeechModelOption>[],
              selectedModelId: russianSpeechModelId,
              installedLanguages: const {'ru': true, 'en': false},
              installingLanguage: 'en',
              manifest: CorpusManifest(
                packs: {
                  'en': CorpusPackInfo(
                    language: 'en',
                    file: 'en.db.gz',
                    sha256: 'a' * 64,
                    sizeBytes: 10 * 1024 * 1024,
                    version: '1.0+5',
                  ),
                },
              ),
            ),
          );
      addTearDown(v2Cubit.close);
      await tester.pumpWidget(
        BlocProvider<SettingsCubit>.value(
          value: v2Cubit,
          child: _wrapApp(
            SettingsView(
              onToggleLanguage: (_, {required enabled}) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(
          'Not downloaded · '
          '${formatDownloadSizeMb(fallbackCatalogPackBytes['en']!)} MB',
        ),
        findsOneWidget,
      );
      expect(find.text('Downloading English catalog…'), findsOneWidget);

      // Schema v3 manifest with catalog shows exact catalog sizeBytes.
      v2Cubit.forceState(
        v2Cubit.state.copyWith(
          clearInstallingLanguage: true,
          manifest: CorpusManifest(
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'a' * 64,
                sizeBytes: 100 * 1024 * 1024,
                version: '1.0+7',
                schemaVersion: 3,
                modules: CorpusModulesInfo(
                  catalog: ResourceFileInfo(
                    file: 'en.catalog.db.gz',
                    sha256: 'b' * 64,
                    sizeBytes: 7 * 1024 * 1024,
                  ),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Not downloaded · 7.0 MB'), findsOneWidget);

      // Schema v2 toggleLanguage uses pack.sizeBytes when catalog is absent.
      when(() => resources.isLanguageInstalled('en')).thenReturn(false);
      v2Cubit.forceState(
        v2Cubit.state.copyWith(
          manifest: CorpusManifest(
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'a' * 64,
                sizeBytes: 10 * 1024 * 1024,
                version: '1.0+5',
              ),
            },
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-lang-install-en')));
      await tester.pumpAndSettle();

      // Empty languages fallback in SettingsView.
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
      await tester.tap(find.byKey(const ValueKey('settings-lang-check-ru')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
    });
  });

  group('Onboarding coverage', () {
    testWidgets(
      'fallback retry/cancel with state.language',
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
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

  group('SearchCubit coverage', () {
    test(
      'SearchCubit studyOnly matches chunks and poems & filters lang/author',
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
        cubit.load(
          query: enPoem.title,
          activeLanguages: const ['ru', 'en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.inStudy,
            language: 'en',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final loaded = cubit.state as SearchLoaded;
        expect(loaded.isEmpty, isFalse);
        expect(loaded.studyPoems.map((p) => p.poemKey), [enPoem.poemKey]);
        expect(loaded.poems.map((p) => p.poemKey), [enPoem.poemKey]);
        expect(loaded.chunks, isNotEmpty);

        // Author filter with non-matching author filters out study items.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            author: 'No Such Author',
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final emptyAuthor = cubit.state as SearchLoaded;
        expect(emptyAuthor.isEmpty, isTrue);

        // Study-only search matches poem altTitles.
        await enDb.batchInsertPoems([
          {
            'id': 999,
            'title': 'Plain Title',
            'author_names': 'Someone',
            'body': 'Simple body text',
            'year': 1900,
            'alt_titles': 'Secret Alternate Name',
            'poemKey': 'en:alt:999',
            'language': 'en',
            'contentHash': '9' * 64,
          },
        ]);
        await study.addPoemToStudy(
          poemKey: 'en:alt:999',
          poemBody: 'Simple body text',
        );
        cubit.load(
          query: 'Secret Alternate',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final altMatch = cubit.state as SearchLoaded;
        expect(altMatch.studyPoems.map((p) => p.poemKey), ['en:alt:999']);
      },
    );

    testWidgets('HomePage shows search error cleanly', (tester) async {
      final enDb = await _seededDb('en');
      addTearDown(enDb.close);

      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(
              value: _FailingSearchPoetryRepository(enDb),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'boom',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.textContaining('search boom'), findsOneWidget);
    });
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
                  {'en': russianSpeechModelId},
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
                  {'en': russianSpeechModelId},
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
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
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
                  {'en': russianSpeechModelId},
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
        expect(find.byType(HomePage), findsOneWidget);
      },
    );
  });

  group('RecitationPage coverage', () {
    testWidgets(
      'desktop 2-col layout, welcome browse, targeted header, lang switch',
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
        expect(find.text('Start reciting any poem aloud.'), findsOneWidget);
        expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const ValueKey('recitation-lang-en')),
              )
              .selected,
          isTrue,
        );

        // Targeted desktop shows poem title once without a duplicate target
        // banner or language chip.
        await tester.pumpWidget(
          _wrapApp(
            RecitationPage(
              key: const ValueKey('targeted-recitation'),
              language: 'en',
              driver: _FakeRecitationDriver(),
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
        expect(find.text('Target Poem'), findsOneWidget);
        expect(find.text('Author'), findsOneWidget);
        expect(find.byIcon(Icons.menu_book_outlined), findsNothing);
        expect(find.text('EN'), findsNothing);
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
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('recitation-lang-en')), findsOneWidget);
    });
  });

  group('App multi-language toggle coverage', () {
    testWidgets(
      'enables second language (v2 full pack) without auto-downloading speech '
      'model, uses PoetryRepository.multi, disables it',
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
        when(() => harness.resources.isModelPresent(defaultSpeechModelId))
            .thenReturn(false);

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();
        expect(harness.openedLanguages, ['en']);

        final home = tester.widget<HomePage>(find.byType(HomePage));
        // Change speech model via callback.
        home.onSpeechModelChanged?.call(defaultSpeechModelId);
        await tester.pumpAndSettle();

        // Enable Russian (v2 manifest -> downloads ru.db.gz, no speech model).
        await home.onToggleLanguage!('ru', enabled: true);
        await tester.pumpAndSettle();
        expect(harness.installedPacks, ['ru.db.gz']);
        expect(harness.installedModels, isEmpty);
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

    testWidgets(
      'enables second language (v3 catalog only) and restores multi-language '
      'without requiring dedicated speech model',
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
        final harness = _AppTestHarness(withCatalog: true);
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

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();
        final home = tester.widget<HomePage>(find.byType(HomePage));

        await home.onToggleLanguage!('ru', enabled: true);
        await tester.pumpAndSettle();
        expect(harness.installedPacks, ['ru.catalog.db.gz']);
        expect(harness.installedModels, isEmpty);

        // Relaunch restores both languages even though Russian speech model
        // is not installed.
        final relaunch = _AppTestHarness(withCatalog: true);
        when(() => relaunch.resources.isLanguageInstalled('en'))
            .thenReturn(true);
        when(() => relaunch.resources.isLanguageInstalled('ru'))
            .thenReturn(true);
        when(() => relaunch.resources.isModelPresent(enModel.id))
            .thenReturn(true);
        when(() => relaunch.resources.isModelPresent(russianSpeechModelId))
            .thenReturn(false);
        when(
          () => relaunch.resources.isModulePresent(
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenReturn(false);

        await tester.pumpWidget(
          KeyedSubtree(
            key: const ValueKey('relaunch-app'),
            child: relaunch.build(),
          ),
        );
        await tester.pumpAndSettle();
        expect(relaunch.openedLanguages, ['en', 'ru']);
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
