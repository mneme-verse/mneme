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

  int redecodeCalls = 0;
  String? redecodeReply;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async {
    redecodeCalls++;
    return redecodeReply;
  }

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

        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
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
                _FakeDriver(language: language)
                  ..startError = const RecitationPermissionDenied(),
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
      'desktop HomePage shows inline recitation in right pane without back '
      'button and closes it when switching in left pane',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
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
        expect(
          tester.getRect(find.byType(RecitationPage)).left,
          greaterThanOrEqualTo(396),
        );
        expect(
          find.byKey(const ValueKey('recitation-back-to-search')),
          findsNothing,
        );

        // Switching preset in the left pane closes inline recitation cleanly.
        await tester.tap(find.text('Due'));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);
      },
    );

    testWidgets(
      'HomePage inline recitation clears search bar on Next poem and does not '
      'restore old query on back',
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
        final searchBar = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('home-search-input')),
            matching: find.byType(TextField),
          ),
        );
        expect(searchBar.controller?.text, isNotEmpty);

        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byType(RecitationPage), findsOneWidget);
        expect(searchBar.controller?.text, isEmpty);
        expect(
          tester
              .widget<TextField>(
                find.descendant(
                  of: find.byKey(const ValueKey('home-search-input')),
                  matching: find.byType(TextField),
                ),
              )
              .decoration
              ?.hintText,
          'Listening…',
        );

        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(RecitationPage), findsNothing);
        expect(searchBar.controller?.text, isEmpty);
      },
    );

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
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );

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
        driver!.onAudioLevel?.call(0.6);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();

        expect(await study.isStudyingPoem('en:poem:1'), isTrue);

        // Restart inline recitation directly from VoiceSearchBar, cancel, then
        // close via Clear when idle.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);
      },
    );

    testWidgets(
      'language chips switch voice search language and persist preference',
      (tester) async {
        final createdLanguages = <String>[];
        final holder = SelectedSpeechModel(defaultSpeechModelId, {
          'en': defaultSpeechModelId,
          'ru': russianSpeechModelId,
        });
        await tester.pumpWidget(
          RepositoryProvider<SelectedSpeechModel>.value(
            value: holder,
            child: wrap(
              HomePage(
                language: 'en',
                languages: const ['en', 'ru'],
                voiceDriverFactory: ({required language, modelId}) {
                  createdLanguages.add(language);
                  return _FakeDriver(language: language);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(createdLanguages, ['en']);
        // Distinct-model dock renders only the language switcher chips.
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('voice-search-dock')),
            matching: find.byType(IconButton),
          ),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('voice-search-lang-ru')));
        await tester.pumpAndSettle();
        expect(createdLanguages, ['en', 'ru']);
        expect(prefsCubit.state.lastVoiceLanguage, 'ru');

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('AuthorPage mic button records in bar and escalates cleanly', (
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
      expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
      expect(
        find.byKey(const ValueKey('voice-search-waveform')),
        findsOneWidget,
      );

      await driver!.onTranscript(
        'golden sunlight warms the quiet morning hills',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(RecitationPage), findsOneWidget);
      expect(find.text('Morning Song'), findsOneWidget);
    });

    testWidgets(
      'AuthorPage inline recitation clears search bar on Next poem and does '
      'not restore old query on back',
      (tester) async {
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
        final searchBar = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('author-search-input')),
            matching: find.byType(TextField),
          ),
        );
        expect(searchBar.controller?.text, isNotEmpty);

        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byType(RecitationPage), findsOneWidget);
        expect(searchBar.controller?.text, isEmpty);
        expect(
          tester
              .widget<TextField>(
                find.descendant(
                  of: find.byKey(const ValueKey('author-search-input')),
                  matching: find.byType(TextField),
                ),
              )
              .decoration
              ?.hintText,
          'Listening…',
        );

        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(RecitationPage), findsNothing);
        expect(searchBar.controller?.text, isEmpty);
      },
    );

    testWidgets(
      'covers dock error/retry, waveform, cancel/stop, '
      'SelectedSpeechModel, and persisted lastVoiceLanguage on HomePage',
      (tester) async {
        await tester.runAsync(() => prefsCubit.setLastVoiceLanguage('ru'));
        expect(prefsCubit.state.lastVoiceLanguage, 'ru');

        final holder = SelectedSpeechModel(defaultSpeechModelId, {
          'en': defaultSpeechModelId,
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

        // Triggers error state with query -> Clear cancels error dock.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'old',
        );
        await tester.pump();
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
        await tester.tap(find.byKey(const ValueKey('home-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Triggers error state in dock -> Retry succeeds.
        failFirst = true;
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-retry')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-cancel')),
          findsOneWidget,
        );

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

        // Toggle mic button stops while listening; in-bar cancel clears query.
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
        expect(find.byKey(const ValueKey('home-search-clear')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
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
      'AuthorView covers cancel/stop/retry/language switch, '
      'back-to-search, download dialog, and author switch cancellation',
      (tester) async {
        _FakeDriver? driver;
        var failFirst = true;
        var authorName = 'Alice Poet';
        late StateSetter outerSetState;
        final holder = SelectedSpeechModel(defaultSpeechModelId, {
          'en': defaultSpeechModelId,
          'ru': russianSpeechModelId,
        });

        await tester.pumpWidget(
          RepositoryProvider<SelectedSpeechModel>.value(
            value: holder,
            child: StatefulBuilder(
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
          ),
        );
        await tester.pumpAndSettle();

        // Error with query -> Clear cancels error dock.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'old',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('author-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Error -> dock Cancel closes dock.
        failFirst = true;
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Error -> Retry -> Language switch -> Stop.
        failFirst = true;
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

        // Accent stop button stops listening and closes dock.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Start again and cancel via in-bar X.
        await tester.tap(
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver!.onTranscript('Morning');
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const ValueKey('author-search-clear')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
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

        // Escalate -> Stop triggers onStudyChanged; Clear closes inline view.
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
          find.byKey(const ValueKey('author-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('author-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);

        // Escalate -> typing exits inline recitation back to author search.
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
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('author-search-input')),
            matching: find.byType(TextField),
          ),
          'sunlight',
        );
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);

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
        expect(handoffCubit.redecodeSpan, isNull);
        final handoffDriver = _FakeDriver()
          ..listening = true
          ..redecodeReply = 'morning hills';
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
        expect(handoffCubit.redecodeSpan, isNotNull);
        expect(
          await handoffCubit.redecodeSpan!(
            t0Ms: 0,
            t1Ms: 200,
            leftContext: '',
            expectedSpan: 'morning',
            rightContext: 'hills',
          ),
          'morning hills',
        );
        expect(handoffDriver.redecodeCalls, 1);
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
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Song',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsNothing,
        );

        // 3. VoiceSearchDock with preparing phase and null prepareProgress.
        final mockVoice = _MockVoiceSearchController();
        when(() => mockVoice.isOpen).thenReturn(true);
        when(() => mockVoice.phase).thenReturn(VoiceSearchPhase.preparing);
        when(() => mockVoice.prepareProgress).thenReturn(null);
        when(() => mockVoice.locatedMatch).thenReturn(null);
        when(() => mockVoice.availableLanguages).thenReturn(const <String>[]);
        when(() => mockVoice.activeLanguage).thenReturn('en');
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

    test('languagesRequireModelSwitcher checks distinct models and web', () {
      expect(
        languagesRequireModelSwitcher(
          const ['ru'],
          resolveModelId: speechModelIdForLanguage,
          isWeb: false,
        ),
        isFalse,
      );
      expect(
        languagesRequireModelSwitcher(
          const ['ru', 'en'],
          resolveModelId: speechModelIdForLanguage,
          isWeb: false,
        ),
        isFalse,
      );
      expect(
        languagesRequireModelSwitcher(
          const ['ru', 'fr'],
          resolveModelId: speechModelIdForLanguage,
          isWeb: false,
        ),
        isTrue,
      );
      expect(
        languagesRequireModelSwitcher(
          const ['ru', 'en'],
          resolveModelId: (lang) =>
              lang == 'ru' ? russianSpeechModelId : defaultSpeechModelId,
          isWeb: false,
        ),
        isTrue,
      );
      expect(
        languagesRequireModelSwitcher(
          const ['ru', 'en'],
          resolveModelId: speechModelIdForLanguage,
          isWeb: true,
        ),
        isTrue,
      );
    });

    testWidgets(
      'VoiceSearchBar supports multi-line wrapping, accent states, leading '
      'waveform, single cancel button, and silence progress',
      (tester) async {
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        final externalFocusNode = FocusNode();
        addTearDown(externalFocusNode.dispose);
        final audioLevel = ValueNotifier<double>(0.6);
        addTearDown(audioLevel.dispose);
        final silence = ValueNotifier<double?>(0.4);
        addTearDown(silence.dispose);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchBar(
                controller: controller,
                voiceButtonKey: const ValueKey('test-mic-btn'),
                onVoicePressed: () {},
              ),
            ),
          ),
        );
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.minLines, 1);
        expect(field.maxLines, 3);
        expect(field.keyboardType, TextInputType.text);
        expect(field.textInputAction, TextInputAction.search);
        expect(field.decoration?.border, InputBorder.none);
        expect(field.decoration?.enabledBorder, InputBorder.none);
        expect(field.decoration?.focusedBorder, InputBorder.none);
        expect(field.decoration?.disabledBorder, InputBorder.none);
        expect(field.decoration?.errorBorder, InputBorder.none);
        expect(field.decoration?.focusedErrorBorder, InputBorder.none);

        final scheme = Theme.of(
          tester.element(find.byKey(const ValueKey('test-mic-btn'))),
        ).colorScheme;
        final idleBg = tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(const ValueKey('test-mic-btn')),
                matching: find.byType(IconButton),
              ),
            )
            .style
            ?.backgroundColor
            ?.resolve({});
        expect(idleBg, scheme.primaryContainer);
        expect(find.byIcon(Icons.mic), findsOneWidget);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchBar(
                controller: controller,
                focusNode: externalFocusNode,
                voiceState: VoiceButtonVisualState.listening,
                audioLevel: audioLevel,
                silenceProgress: silence,
                voiceButtonKey: const ValueKey('test-mic-btn'),
                onVoicePressed: () {},
                onVoiceCancel: () {},
              ),
            ),
          ),
        );
        final listeningBg = tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(const ValueKey('test-mic-btn')),
                matching: find.byType(IconButton),
              ),
            )
            .style
            ?.backgroundColor
            ?.resolve({});
        expect(listeningBg, scheme.primary);
        expect(find.byIcon(Icons.stop), findsOneWidget);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-cancel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-silence-progress')),
          findsOneWidget,
        );

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchBar(
                controller: controller,
                focusNode: externalFocusNode,
                voiceState: VoiceButtonVisualState.busy,
                isFinalizing: true,
                voiceButtonKey: const ValueKey('test-mic-btn'),
              ),
            ),
          ),
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byKey(const ValueKey('voice-search-cancel')), findsNothing);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceWaveform(audioLevel: audioLevel, barCount: 7),
            ),
          ),
        );
        expect(find.byType(VoiceWaveform), findsOneWidget);
      },
    );

    testWidgets(
      'VoiceSearchDock defers brief preparing flash, preserves footer state '
      'across preparing->listening, and handles controller swaps',
      (tester) async {
        final listenersA = <VoidCallback>[];
        var phaseA = VoiceSearchPhase.idle;
        final mockA = _MockVoiceSearchController();
        when(() => mockA.phase).thenAnswer((_) => phaseA);
        when(() => mockA.isOpen)
            .thenAnswer((_) => phaseA != VoiceSearchPhase.idle);
        when(() => mockA.prepareProgress).thenReturn(null);
        when(() => mockA.availableLanguages).thenReturn(const <String>['en']);
        when(() => mockA.activeLanguage).thenReturn('en');
        when(() => mockA.errorMessage).thenReturn(null);
        when(() => mockA.downloadError).thenReturn(null);
        when(() => mockA.isPermissionDenied).thenReturn(false);
        when(() => mockA.addListener(any())).thenAnswer((inv) {
          listenersA.add(inv.positionalArguments.first as VoidCallback);
        });
        when(() => mockA.removeListener(any())).thenAnswer((inv) {
          listenersA.remove(inv.positionalArguments.first as VoidCallback);
        });

        void setPhaseA(VoiceSearchPhase next) {
          phaseA = next;
          for (final l in List<VoidCallback>.of(listenersA)) {
            l();
          }
        }

        var footerInitCount = 0;
        Widget buildFooter(
          BuildContext context,
          String lang,
          VoiceDockShellBuilder? shellBuilder,
        ) {
          return _InitCounterProbe(
            onInit: () => footerInitCount++,
            label: 'footer-$lang',
            shellBuilder: shellBuilder,
          );
        }

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchDock(
                controller: mockA,
                onCancel: () {},
                onRetry: () {},
                onLanguageSelected: (_) {},
                footerBuilder: buildFooter,
              ),
            ),
          ),
        );
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // Fast idle -> preparing -> listening never flashes the dock.
        setPhaseA(VoiceSearchPhase.preparing);
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        setPhaseA(VoiceSearchPhase.listening);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('footer-en'), findsOneWidget);
        expect(footerInitCount, 1);

        // Slow idle -> preparing reveals dock after the grace delay.
        setPhaseA(VoiceSearchPhase.idle);
        await tester.pumpAndSettle();
        footerInitCount = 0;
        setPhaseA(VoiceSearchPhase.preparing);
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        await tester.pump(VoiceSearchDock.preparingShowDelay);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        expect(find.text('footer-en'), findsOneWidget);
        expect(footerInitCount, 1);

        // Reparenting footer from preparing dock -> listening preserves State.
        setPhaseA(VoiceSearchPhase.listening);
        await tester.pumpAndSettle();
        expect(find.text('footer-en'), findsOneWidget);
        expect(footerInitCount, 1);

        // Controller swap rebinds listeners cleanly.
        final mockB = _MockVoiceSearchController();
        when(() => mockB.phase).thenReturn(VoiceSearchPhase.downloading);
        when(() => mockB.isOpen).thenReturn(true);
        when(() => mockB.prepareProgress).thenReturn(null);
        when(() => mockB.availableLanguages).thenReturn(const <String>['ru']);
        when(() => mockB.activeLanguage).thenReturn('ru');
        when(() => mockB.errorMessage).thenReturn(null);
        when(() => mockB.downloadError).thenReturn(null);
        when(() => mockB.isPermissionDenied).thenReturn(false);
        when(() => mockB.addListener(any())).thenReturn(null);
        when(() => mockB.removeListener(any())).thenReturn(null);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchDock(
                controller: mockB,
                onCancel: () {},
                onRetry: () {},
                onLanguageSelected: (_) {},
                footerBuilder: buildFooter,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('footer-ru'), findsOneWidget);
        expect(listenersA, isEmpty);
      },
    );

    testWidgets(
      'HomePage keeps loaded list visible without spinner when voice search '
      'clears query on start',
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
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-all')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Morning Song'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pump();

        expect(find.text('Morning Song'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AnimatedSwitcher),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        await tester.pumpAndSettle();
        expect(find.text('Morning Song'), findsOneWidget);
        expect(driver!.isListening, isTrue);
      },
    );
  });
}

class _InitCounterProbe extends StatefulWidget {
  const _InitCounterProbe({
    required this.onInit,
    required this.label,
    this.shellBuilder,
  });

  final VoidCallback onInit;
  final String label;
  final VoiceDockShellBuilder? shellBuilder;

  @override
  State<_InitCounterProbe> createState() => _InitCounterProbeState();
}

class _InitCounterProbeState extends State<_InitCounterProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) {
    final child = Text(widget.label);
    final shell = widget.shellBuilder;
    return shell != null ? shell(context, child) : child;
  }
}
