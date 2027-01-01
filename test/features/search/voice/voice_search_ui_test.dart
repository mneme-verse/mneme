import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockVoiceSearchController extends Mock
    implements VoiceSearchController {}

class _FakeDriver implements RecitationDriver {
  _FakeDriver({this.language = 'en'});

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
  String get modelPath => '/tmp/model';

  @override
  String? get vadModelPath => null;

  @override
  final String? language;

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;
  int stopCalls = 0;
  Exception? startError;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    final err = startError;
    if (err != null) throw err;
    listening = true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {
    listening = false;
  }
}

Future<void> _seedPoem(
  AppDatabase db, {
  required int id,
  required String title,
  required String author,
  required String body,
  required String language,
  required String searchText,
}) async {
  await db.batchInsertPoems([
    {
      'id': id,
      'title': title,
      'author_names': author,
      'body': body,
      'year': '1900',
      'alt_titles': null,
      'poemKey': '$language:poem:$id',
      'language': language,
      'contentHash': id.toString().padLeft(64, '0'),
    },
  ]);
  final tokenCount = searchText.split(RegExp(r'\s+')).length;
  await db.customStatement(
    'INSERT INTO poem_passages (id, poem_id, start_token, end_token, '
    'search_text) VALUES (?, ?, 0, ?, ?)',
    [id, id, tokenCount, searchText],
  );
  await db.customStatement(
    'INSERT INTO passages_fts (rowid, search_text) VALUES (?, ?)',
    [id, searchText],
  );
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const LockedResource(
        id: 'fallback',
        url: 'https://example.com/fallback',
        sha256: '0',
        sizeBytes: 1,
      ),
    );
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('VoiceSearch UI', () {
    late AppDatabase enDb;
    late AppDatabase ruDb;
    late StudyDatabase studyDb;
    late PoetryRepository poetry;
    late StudyRepository study;
    late _MockResourceRepository resources;
    late AppPreferencesCubit prefsCubit;

    setUp(() async {
      enDb = AppDatabase(NativeDatabase.memory());
      ruDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      await _seedPoem(
        enDb,
        id: 1,
        title: 'Morning Song',
        author: 'Alice Poet',
        body: 'golden sunlight warms the quiet morning hills today',
        language: 'en',
        searchText: 'golden sunlight warms the quiet morning hills today',
      );
      await _seedPoem(
        enDb,
        id: 2,
        title: 'Evening Echo',
        author: 'Bob Bard',
        body: 'silent shadows drift along the silver garden wall',
        language: 'en',
        searchText: 'silent shadows drift along the silver garden wall',
      );
      await _seedPoem(
        ruDb,
        id: 10,
        title: 'Зима',
        author: 'Пушкин',
        body: 'мороз и солнце день чудесный еще ты дремлешь друг',
        language: 'ru',
        searchText: 'мороз и солнце день чудесный еще ты дремлешь друг',
      );
      poetry = PoetryRepository.multi({'en': enDb, 'ru': ruDb});
      study = StudyRepository(studyDb);
      resources = _MockResourceRepository();
      when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      prefsCubit = AppPreferencesCubit();
      await prefsCubit.load();
    });

    tearDown(() async {
      await prefsCubit.close();
      await enDb.close();
      await ruDb.close();
      await studyDb.close();
    });

    Widget wrap(Widget child) {
      return MultiRepositoryProvider(
        providers: [
          RepositoryProvider<PoetryRepository>.value(value: poetry),
          RepositoryProvider<StudyRepository>.value(value: study),
          RepositoryProvider<ResourceRepository>.value(value: resources),
        ],
        child: BlocProvider<AppPreferencesCubit>.value(
          value: prefsCubit,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: child,
          ),
        ),
      );
    }

    testWidgets(
      'mobile HomePage clears query, opens dock, updates results, and stops '
      'when opening a poem',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        _FakeDriver? driver;
        await tester.pumpWidget(
          wrap(
            HomePage(
              language: 'en',
              languages: const ['en'],
              voiceDriverFactory: ({required language, modelId}) {
                driver = _FakeDriver(language: language);
                return driver!;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('home-recite-fab')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'old text',
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Search / recite'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        final searchBar = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('home-search-input')),
            matching: find.byType(TextField),
          ),
        );
        expect(searchBar.controller?.text, isEmpty);

        await driver!.onTranscript('Morning');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(searchBar.controller?.text, 'Morning');
        expect(find.text('Morning Song'), findsOneWidget);

        await tester.tap(find.text('Morning Song'));
        await tester.pumpAndSettle();

        expect(driver!.stopCalls, 1);
      },
    );

    testWidgets('desktop HomePage docks VoiceSearchDock inside left column', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        wrap(
          HomePage(
            language: 'en',
            languages: const ['en'],
            voiceDriverFactory: ({required language, modelId}) =>
                _FakeDriver(language: language),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('home-recite-button')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('home-voice-search-button')));
      await tester.pumpAndSettle();

      final dockBox = tester.getRect(
        find.byKey(const ValueKey('voice-search-dock')),
      );
      expect(dockBox.width, lessThanOrEqualTo(396));
      await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets(
      'voice dock warns about a missing full-text index even after the home '
      'index card was dismissed and installs it in place',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.runAsync(prefsCubit.dismissSearchIndexPrompt);

        final manifestClient = _MockCorpusManifestClient();
        when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
          (_) async => const CorpusManifest(
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'abc',
                sizeBytes: 10 * 1024 * 1024,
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
          (inv) =>
              Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
        );
        when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

        var ftsInstalled = false;
        var failNextInstall = false;
        Completer<File>? pendingInstall;
        final ftsCallbacks = <String>[];
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenAnswer(
          (inv) =>
              inv.positionalArguments.first == 'en.fts.db.gz' && ftsInstalled,
        );
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) async {
          if (failNextInstall) {
            failNextInstall = false;
            throw Exception('network failed');
          }
          final pending = pendingInstall = Completer<File>();
          final file = await pending.future;
          ftsInstalled = true;
          return file;
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
            child: wrap(
              HomePage(
                language: 'en',
                languages: const ['en'],
                onFtsModuleChanged: (lang) async => ftsCallbacks.add(lang),
                voiceDriverFactory: ({required language, modelId}) =>
                    _FakeDriver(language: language),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-fts-hint')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('voice-search-fts-hint')),
          findsOneWidget,
        );
        expect(
          find.text(
            'To recognize poems while you recite, download the full-text '
            'search index.',
          ),
          findsOneWidget,
        );
        expect(find.text('Download (8 MB)'), findsOneWidget);

        // A failed download shows the error inside the dock.
        failNextInstall = true;
        await tester.tap(
          find.byKey(const ValueKey('voice-search-install-fts')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('voice-search-fts-hint')),
            matching: find.text(
              'No internet connection. Check your connection and try again.',
            ),
          ),
          findsOneWidget,
        );

        // While downloading, the button is replaced by a progress bar.
        await tester.tap(
          find.byKey(const ValueKey('voice-search-install-fts')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('voice-search-fts-progress')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-install-fts')),
          findsNothing,
        );

        pendingInstall!.complete(File('/tmp/en.fts.db.gz'));
        await tester.pumpAndSettle();
        expect(ftsCallbacks, ['en']);
        expect(
          find.byKey(const ValueKey('voice-search-fts-hint')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'missing speech model shows confirmation dialog; declining keeps dock '
      'closed and confirming shows progress bar',
      (tester) async {
        final stateController = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(stateController.close);

        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.cancel(any())).thenAnswer((_) {
          if (!installCompleter.isCompleted) {
            installCompleter.completeError(
              const InstallCanceledException(russianSpeechModelId),
            );
          }
        });

        await tester.pumpWidget(
          wrap(const HomePage(language: 'en', languages: ['en'])),
        );
        await tester.pumpAndSettle();

        // Decline download.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-download-confirm-dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('GigaAM'), findsOneWidget);
        expect(find.textContaining('MB'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('voice-download-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Confirm download, verify progress bar, then cancel cleanly.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('voice-search-prepare-progress')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
      },
    );

    testWidgets(
      'auto-escalation back-to-search skips Study save and Stop saves normally',
      (tester) async {
        _FakeDriver? driver;
        await tester.pumpWidget(
          wrap(
            HomePage(
              language: 'en',
              languages: const ['en'],
              voiceDriverFactory: ({required language, modelId}) {
                driver = _FakeDriver(language: language);
                return driver!;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First escalation -> return to search without saving.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript(
          'golden sunlight warms the quiet morning hills',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(RecitationPage), findsNothing);
        expect(await study.isStudyingPoem('en:poem:1'), isFalse);

        final searchBar = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('home-search-input')),
            matching: find.byType(TextField),
          ),
        );
        expect(
          searchBar.controller?.text,
          'golden sunlight warms the quiet morning hills',
        );

        // Second escalation -> normal Stop saves to Study.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript(
          'golden sunlight warms the quiet morning hills',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.tap(find.byTooltip('Stop'));
        await tester.pumpAndSettle();

        expect(await study.isStudyingPoem('en:poem:1'), isTrue);
      },
    );

    testWidgets(
      'language chips switch voice search language and persist preference',
      (tester) async {
        final createdLanguages = <String>[];
        await tester.pumpWidget(
          wrap(
            HomePage(
              language: 'en',
              languages: const ['en', 'ru'],
              voiceDriverFactory: ({required language, modelId}) {
                createdLanguages.add(language);
                return _FakeDriver(language: language);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(createdLanguages, ['en']);

        await tester.tap(find.byKey(const ValueKey('voice-search-lang-ru')));
        await tester.pumpAndSettle();
        expect(createdLanguages, ['en', 'ru']);
        expect(prefsCubit.state.lastVoiceLanguage, 'ru');

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('AuthorPage mic button opens dock and escalates cleanly', (
      tester,
    ) async {
      _FakeDriver? driver;
      await tester.pumpWidget(
        wrap(
          AuthorPage(
            authorName: 'Alice Poet',
            activeLanguages: const ['en'],
            voiceDriverFactory: ({required language, modelId}) {
              driver = _FakeDriver(language: language);
              return driver!;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Search / recite'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('author-voice-search-button')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);

      await driver!.onTranscript(
        'golden sunlight warms the quiet morning hills',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(RecitationPage), findsOneWidget);
      expect(find.text('Morning Song'), findsOneWidget);
    });

    testWidgets(
      'covers dock error/retry, early check chip, waveform, clear/stop, '
      'SelectedSpeechModel, and persisted lastVoiceLanguage on HomePage',
      (tester) async {
        await tester.runAsync(() => prefsCubit.setLastVoiceLanguage('ru'));
        expect(prefsCubit.state.lastVoiceLanguage, 'ru');

        final holder = SelectedSpeechModel(defaultSpeechModelId, {
          'ru': russianSpeechModelId,
        });
        _FakeDriver? driver;
        var failFirst = true;
        await tester.pumpWidget(
          RepositoryProvider<SelectedSpeechModel>.value(
            value: holder,
            child: wrap(
              HomePage(
                language: 'en',
                languages: const ['en', 'ru'],
                voiceDriverFactory: ({required language, modelId}) {
                  driver = _FakeDriver(language: language)
                    ..startError = failFirst
                        ? const RecitationPermissionDenied()
                        : null;
                  failFirst = false;
                  return driver!;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Triggers error state in dock -> Retry succeeds.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Microphone permission denied'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('voice-search-retry')),
          findsOneWidget,
        );
        expect(driver!.language, 'ru');

        await tester.tap(find.byKey(const ValueKey('voice-search-retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-stop')), findsOneWidget);

        // Active audio level lights up waveform bars.
        driver!.onAudioLevel?.call(0.5);
        await tester.pump(const Duration(milliseconds: 100));

        // 2 words keep searching; once the poem is located (4 matched words)
        // voice search escalates straight into RecitationPage mid-recitation.
        await driver!.onTranscript('golden sunlight');
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(RecitationPage), findsNothing);
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        await driver!.onTranscript('golden sunlight warms the');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecitationPage), findsOneWidget);

        // Back to search works cleanly.
        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);

        // Toggle mic button stops while open, clear cancels while open,
        // and dock Stop button stops cleanly.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript('Morning');
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-stop')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // HomePage browse-mode author link works cleanly.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alice Poet').first);
        await tester.pumpAndSettle();
        expect(find.byType(AuthorView), findsOneWidget);
      },
    );

    testWidgets(
      'AuthorView covers clear/stop/cancel/retry/language switch, '
      'back-to-search, download dialog, and author switch cancellation',
      (tester) async {
        _FakeDriver? driver;
        var failFirst = true;
        var authorName = 'Alice Poet';
        late StateSetter outerSetState;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              return wrap(
                AuthorPage(
                  authorName: authorName,
                  activeLanguages: const ['en', 'ru'],
                  voiceDriverFactory: ({required language, modelId}) {
                    driver = _FakeDriver(language: language)
                      ..startError = failFirst
                          ? const RecitationPermissionDenied()
                          : null;
                    failFirst = false;
                    return driver!;
                  },
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        // Error -> Retry -> Stop.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-retry')));
        await tester.pumpAndSettle();

        // Language switch persists preference.
        await tester.tap(find.byKey(const ValueKey('voice-search-lang-ru')));
        await tester.pumpAndSettle();
        expect(prefsCubit.state.lastVoiceLanguage, 'ru');

        // Stop button closes dock.
        await tester.tap(find.byKey(const ValueKey('voice-search-stop')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Toggle mic button stops while open; Cancel closes dock.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();

        // Clear button while open cancels and clears query.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript('Morning');
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byKey(const ValueKey('author-search-clear')));
        await tester.pumpAndSettle();

        // Escalate -> Back to search keeps query.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript(
          'golden sunlight warms the quiet morning hills',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();

        // Author switch cancels active voice search cleanly.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        outerSetState(() => authorName = 'Bob Bard');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Missing model shows download confirmation dialog on AuthorPage.
        when(() => resources.isModelPresent(any())).thenReturn(false);
        await tester.pumpWidget(
          wrap(
            const AuthorPage(
              authorName: 'Alice Poet',
              activeLanguages: ['en'],
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-download-confirm-dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('voice-download-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'covers handoff initialQuery fallback, AuthorPage without prefs and '
      'stop-on-input, and dock preparing label fallback',
      (tester) async {
        // 1. RecitationPage falls back to handoff.initialQuery when empty.
        final handoffCubit = RecitationCubit(poetryRepository: poetry);
        final handoffDriver = _FakeDriver()..listening = true;
        String? returnedQuery;
        await tester.pumpWidget(
          wrap(
            RecitationPage(
              handoff: RecitationHandoff(
                driver: handoffDriver,
                cubit: handoffCubit,
                initialQuery: 'morning hills',
              ),
              language: 'en',
              escalatedFromSearch: true,
              onBackToSearch: (q) => returnedQuery = q,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pump();
        expect(returnedQuery, 'morning hills');

        // 2. AuthorPage without AppPreferencesCubit + stop voice on typing.
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: AuthorPage(
                authorName: 'Alice Poet',
                activeLanguages: const ['en'],
                voiceDriverFactory: ({required language, modelId}) {
                  return _FakeDriver(language: language);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Song',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // 3. VoiceSearchDock with preparing phase and null prepareProgress.
        final mockVoice = _MockVoiceSearchController();
        when(() => mockVoice.isOpen).thenReturn(true);
        when(() => mockVoice.phase).thenReturn(VoiceSearchPhase.preparing);
        when(() => mockVoice.prepareProgress).thenReturn(null);
        when(() => mockVoice.locatedMatch).thenReturn(null);
        when(() => mockVoice.availableLanguages).thenReturn(const <String>[]);
        when(() => mockVoice.activeLanguage).thenReturn('en');
        when(() => mockVoice.transcript).thenReturn('');
        when(() => mockVoice.errorMessage).thenReturn(null);
        when(() => mockVoice.downloadError).thenReturn(null);
        when(() => mockVoice.isPermissionDenied).thenReturn(false);
        when(
          () => mockVoice.silenceProgress,
        ).thenReturn(ValueNotifier<double?>(null));
        when(() => mockVoice.addListener(any())).thenReturn(null);
        when(() => mockVoice.removeListener(any())).thenReturn(null);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchDock(
                controller: mockVoice,
                onStop: () {},
                onCancel: () {},
                onRetry: () {},
                onLanguageSelected: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Loading speech model…'), findsOneWidget);

        // 4. VoiceSearchDock formats raw downloadError instead of leaking it.
        when(() => mockVoice.phase).thenReturn(VoiceSearchPhase.error);
        when(
          () => mockVoice.errorMessage,
        ).thenReturn("SocketException: Failed host lookup: 'huggingface.co'");
        when(() => mockVoice.downloadError).thenReturn(
          const SocketException("Failed host lookup: 'huggingface.co'"),
        );
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchDock(
                controller: mockVoice,
                onStop: () {},
                onCancel: () {},
                onRetry: () {},
                onLanguageSelected: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.text(
            'No internet connection. Check your connection and try again.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('huggingface.co'), findsNothing);
      },
    );

    testWidgets(
      'VoiceDockPanel renders only one Cancel control in downloading and '
      'error phases',
      (tester) async {
        for (final phase in [
          VoiceSearchPhase.downloading,
          VoiceSearchPhase.error,
        ]) {
          await tester.pumpWidget(
            wrap(
              Scaffold(
                body: VoiceDockPanel(
                  isOpen: true,
                  phase: phase,
                  statusLabel: 'Status',
                  transcript: '',
                  onStop: () {},
                  onCancel: () {},
                  onRetry: () {},
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.byTooltip('Cancel'), findsOneWidget);
          expect(find.text('Cancel'), findsNothing);
        }
      },
    );
  });
}
