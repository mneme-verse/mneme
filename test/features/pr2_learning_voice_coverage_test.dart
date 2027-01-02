import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/l10n/gen/app_localizations_en.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockVoiceSearchController extends Mock
    implements VoiceSearchController {}

class _FakeDriver implements RecitationDriver {
  _FakeDriver({
    this.startError,
    this.stopCompleter,
  });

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

  Exception? startError;
  Completer<void>? stopCompleter;
  bool listening = false;
  int startCalls = 0;
  int stopCalls = 0;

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
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    startCalls++;
    final err = startError;
    if (err != null) throw err;
    listening = true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    final pending = stopCompleter;
    if (pending != null) {
      await pending.future;
    }
    listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {
    listening = false;
  }
}

Future<void> _seedCorpus(AppDatabase db) async {
  await db.batchInsertPoems([
    {
      'id': 1,
      'title': 'Sonnet 18',
      'author_names': 'William Shakespeare',
      'body':
          'Shall I compare thee to a summer day?\n'
          'Thou art more lovely and more temperate.\n\n'
          '1-14 Cf. n.\n'
          '8 untrimm’d: deprived of adornment',
      'year': '1609',
      'alt_titles': null,
      'poemKey': 'en:sonnet:18',
      'language': 'en',
      'contentHash': '1'.padLeft(64, '0'),
    },
    {
      'id': 2,
      'title': 'Other Poem',
      'author_names': 'Jane Doe',
      'body': 'Morning summer light across the sea\n\nWaves whisper quietly',
      'year': '1900',
      'alt_titles': null,
      'poemKey': 'en:other:2',
      'language': 'en',
      'contentHash': '2'.padLeft(64, '0'),
    },
  ]);
  await db.customStatement(
    'INSERT INTO authors (id, name, poem_count, popularity) '
    "VALUES (1, 'William Shakespeare', 1, 0)",
  );
  await db.customStatement(
    'INSERT INTO poem_authors (poem_id, author_id) VALUES (1, 1)',
  );
  await db.customStatement(
    'INSERT INTO poem_passages '
    '(id, poem_id, start_token, end_token, search_text) '
    "VALUES (1, 1, 0, 8, 'shall i compare thee to summer day')",
  );
  await db.customStatement(
    'INSERT INTO poem_passages '
    '(id, poem_id, start_token, end_token, search_text) '
    "VALUES (2, 2, 0, 5, 'morning summer light across the sea')",
  );
  await db.customStatement(
    'INSERT INTO passages_fts (rowid, search_text) '
    'SELECT id, search_text FROM poem_passages',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('PR 2 unit helpers', () {
    test('formatFsrsInterval covers all six duration buckets', () {
      final l10n = AppLocalizationsEn();
      expect(
        formatFsrsInterval(l10n, const Duration(seconds: 20)),
        l10n.intervalLessThanMinute,
      );
      expect(
        formatFsrsInterval(l10n, const Duration(minutes: 10)),
        l10n.intervalMinutes(10),
      );
      expect(
        formatFsrsInterval(l10n, const Duration(hours: 6)),
        l10n.intervalHours(6),
      );
      expect(
        formatFsrsInterval(l10n, const Duration(days: 5)),
        l10n.intervalDays(5),
      );
      expect(
        formatFsrsInterval(l10n, const Duration(days: 90)),
        l10n.intervalMonths(3),
      );
      expect(
        formatFsrsInterval(l10n, const Duration(days: 730)),
        l10n.intervalYears(2),
      );
    });

    test(
      'AppPreferencesCubit clamps and persists dailyNewChunkLimit',
      () async {
        final prefs = AppPreferencesCubit();
        addTearDown(prefs.close);
        await prefs.load();
        expect(
          prefs.state.dailyNewChunkLimit,
          AppPreferencesCubit.defaultDailyNewChunkLimit,
        );

        await prefs.setDailyNewChunkLimit(99);
        expect(
          prefs.state.dailyNewChunkLimit,
          AppPreferencesCubit.maxDailyNewChunkLimit,
        );
        await prefs.setDailyNewChunkLimit(0);
        expect(
          prefs.state.dailyNewChunkLimit,
          AppPreferencesCubit.minDailyNewChunkLimit,
        );
        await prefs.setDailyNewChunkLimit(7);
        expect(prefs.state.dailyNewChunkLimit, 7);
      },
    );

    test(
      'app_settings_launcher handles Android, non-Android, and errors',
      () async {
        expect(
          canOpenAppSettings(isWeb: false, platform: TargetPlatform.android),
          isTrue,
        );
        expect(
          canOpenAppSettings(isWeb: false, platform: TargetPlatform.iOS),
          isFalse,
        );
        expect(
          await openSystemAppSettings(
            isWeb: false,
            platform: TargetPlatform.linux,
          ),
          isFalse,
        );

        const channel = MethodChannel('test/app_settings');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(channel, (call) async {
                expect(call.method, 'openAppSettings');
                return true;
              });
        expect(
          await openSystemAppSettings(
            channel: channel,
            isWeb: false,
            platform: TargetPlatform.android,
          ),
          isTrue,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => null);
        expect(
          await openSystemAppSettings(
            channel: channel,
            isWeb: false,
            platform: TargetPlatform.android,
          ),
          isFalse,
        );

        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: 'ERR'),
        );
        expect(
          await openSystemAppSettings(
            channel: channel,
            isWeb: false,
            platform: TargetPlatform.android,
          ),
          isFalse,
        );

        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw MissingPluginException(),
        );
        expect(
          await openSystemAppSettings(
            channel: channel,
            isWeb: false,
            platform: TargetPlatform.android,
          ),
          isFalse,
        );
        messenger.setMockMethodCallHandler(channel, null);
      },
    );
  });

  group('PoetryRepository corpus overrides', () {
    late AppDatabase corpusDb;
    late StudyDatabase studyDb;
    late PoetryRepository poetry;
    late StudyRepository study;

    setUp(() async {
      corpusDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      await _seedCorpus(corpusDb);
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi(
        {'en': corpusDb},
        userPoemsDb: studyDb,
      );
    });

    tearDown(() async {
      await corpusDb.close();
      await studyDb.close();
    });

    test(
      'applies overrides across lookup, search, sort, author, and passages',
      () async {
        final original = (await poetry.getPoemById(1))!;
        await study.saveCorpusPoemOverride(
          poemKey: original.poemKey,
          originalBody: original.body,
          title: 'Sonnet 18 Clean',
          body: 'Shall I compare thee to a summer day?\nClean ending line',
          language: 'en',
          authorNames: 'William Shakespeare',
          year: '1609',
        );
        // Add an orphan override with no corpus row for override-only fallback.
        await study.saveCorpusPoemOverride(
          poemKey: 'en:orphan:99',
          originalBody: 'Orphan body',
          title: 'Orphan Work',
          body: 'Orphan body line',
          language: 'en',
          authorNames: 'William Shakespeare',
        );

        expect((await poetry.getPoemById(1))?.title, 'Sonnet 18 Clean');
        expect(
          (await poetry.getPoemByKey('en:sonnet:18'))?.title,
          'Sonnet 18 Clean',
        );
        expect(
          (await poetry.getOriginalCorpusPoemByKey('en:sonnet:18'))?.title,
          'Sonnet 18',
        );
        expect(
          (await poetry.getPoemByKey('en:orphan:99'))?.title,
          'Orphan Work',
        );

        final search = await poetry.searchPoemsWithConfidence(
          'summer',
          const ['en'],
        );
        expect(search.poems.map((p) => p.title), contains('Sonnet 18 Clean'));
        expect(search.poems.map((p) => p.title), contains('Other Poem'));

        final byAuthor = await poetry.getPoemsByAuthor('William Shakespeare');
        expect(
          byAuthor.where((p) => p.poemKey == 'en:sonnet:18').single.title,
          'Sonnet 18 Clean',
        );

        final libSort = await poetry.getPoemSortEntries(
          const ['en'],
          includeUser: false,
        );
        expect(
          libSort.any(
            (e) => e.poemKey == 'en:sonnet:18' && e.title == 'Sonnet 18 Clean',
          ),
          isTrue,
        );

        final ordered = await poetry.getPoemsByKeysOrdered(
          const ['en:sonnet:18', 'en:other:2'],
          const ['en'],
        );
        expect(ordered.first.title, 'Sonnet 18 Clean');

        final authors = await poetry.getAllAuthorItems(const ['en']);
        expect(
          authors
              .singleWhere((a) => a.author.name == 'William Shakespeare')
              .author
              .poemCount,
          1,
        );

        final hits = await poetry.findCandidatePassages(
          const ['compare', 'summer', 'day'],
          language: 'en',
        );
        expect(hits.where((h) => h.poemKey == 'en:sonnet:18'), hasLength(1));
      },
    );
  });

  group('PR 2 widgets and flows', () {
    late AppDatabase corpusDb;
    late StudyDatabase studyDb;
    late PoetryRepository poetry;
    late StudyRepository study;
    late AppPreferencesCubit prefs;
    late _MockResourceRepository resources;

    setUp(() async {
      corpusDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      await _seedCorpus(corpusDb);
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi({'en': corpusDb}, userPoemsDb: studyDb);
      prefs = AppPreferencesCubit();
      await prefs.load();
      resources = _MockResourceRepository();
      when(() => resources.states).thenAnswer((_) => const Stream.empty());
      when(() => resources.isLanguageInstalled(any())).thenReturn(true);
      when(() => resources.isModelPresent(any())).thenReturn(true);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
    });

    tearDown(() async {
      await prefs.close();
      await corpusDb.close();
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
          value: prefs,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: child,
          ),
        ),
      );
    }

    testWidgets(
      'ReaderPage edits corpus poem, shows edited badge, and reverts',
      (
        tester,
      ) async {
        await study.addPoemToStudy(
          poemKey: 'en:sonnet:18',
          poemBody: (await poetry.getPoemById(1))!.body,
        );
        final chunks = await study.chunksForPoem('en:sonnet:18');
        await study.submitChunkReview(
          chunkId: chunks.last.id,
          rating: fsrs.Rating.good,
        );

        var poemChangedCalls = 0;
        var studyChangedCalls = 0;
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: 1,
              poemKey: 'en:sonnet:18',
              language: 'en',
              onPoemChanged: () => poemChangedCalls++,
              onStudyChanged: () => studyChangedCalls++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Edit on corpus poem -> language locked -> edit body & save.
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-edit')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Sonnet 18 Edited',
        );
        await tester.tap(find.byKey(const ValueKey('import-mode-text')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Shall I compare thee to a summer day?\nChanged second line',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        final confirmReset = find.byKey(
          const ValueKey('import-confirm-edit-reset'),
        );
        if (confirmReset.evaluate().isNotEmpty) {
          await tester.tap(confirmReset);
          await tester.pumpAndSettle();
        }

        expect(
          find.byKey(const ValueKey('reader-edited-chip')),
          findsOneWidget,
        );
        expect(find.text('Sonnet 18 Edited'), findsWidgets);
        expect(poemChangedCalls, greaterThanOrEqualTo(1));

        // Study the edited chunk so reverting warns about resetting progress.
        await tester.runAsync(() async {
          final editedChunks = await study.chunksForPoem('en:sonnet:18');
          await study.submitChunkReview(
            chunkId: editedChunks.first.id,
            rating: fsrs.Rating.good,
          );
        });

        // Revert via menu -> cancel first -> revert & confirm.
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-revert')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-edited-chip')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-revert')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-revert')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('reader-edited-chip')), findsNothing);
        expect(studyChangedCalls, greaterThanOrEqualTo(1));

        // Title-only override -> revert shows non-warning revertWorkBody.
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-edit')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Sonnet 18 Title Only',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-revert')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-revert')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-edited-chip')), findsNothing);
      },
    );

    testWidgets(
      'PoemListTile and StudyPoemGroupTile omit edited badges while rendering '
      'language label',
      (tester) async {
        final poem = (await poetry.getPoemById(1))!;
        final group = StudyPoemGroup(
          poemId: poem.id,
          poemKey: poem.poemKey,
          title: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          isEdited: true,
          chunks: const [],
        );
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: ListView(
                children: [
                  PoemListTile(
                    poem: poem,
                    onTap: () {},
                  ),
                  StudyPoemGroupTile(
                    group: group,
                    statusFilter: PoemStatusFilter.all,
                    showLangBadge: true,
                    expanded: false,
                    onToggleExpanded: () {},
                    onPoemTap: () {},
                    onPracticePoem: () {},
                    onRemovePoem: () {},
                    onChunkTap: (_, _) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Edited'), findsNothing);
        expect(find.text('EN'), findsOneWidget);
      },
    );

    testWidgets('StudyPage shows stats, daily limit card, and unlocks more', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await prefs.setDailyNewChunkLimit(1);
        await study.addPoemToStudy(
          poemKey: 'en:other:2',
          poemBody:
              'Morning summer light across the sea\n\nWaves whisper quietly',
        );
      });
      await tester.pumpWidget(wrap(const StudyPage()));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('study-stats-bar')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('study-daily-limit-card')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('study-learn-more-button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('study-daily-limit-card')),
        findsNothing,
      );
    });

    testWidgets('SettingsPage daily new limit slider updates preferences', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          const SettingsPage(
            language: 'en',
            languages: ['en'],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final sliderFinder = find.byKey(
        const ValueKey('settings-daily-new-limit-slider'),
      );
      await tester.scrollUntilVisible(
        sliderFinder,
        150,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      await tester.ensureVisible(sliderFinder);
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(sliderFinder);
      slider.onChanged!(8);
      await tester.pumpAndSettle();
      expect(prefs.state.dailyNewChunkLimit, 8);
    });

    testWidgets(
      'ChunkReviewPage covers slider, tap-to-peek, undo, again requeue, '
      'auto-stop, finalizing, and settings',
      (
        tester,
      ) async {
        final poem = (await poetry.getPoemById(2))!;
        final chunks = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final items = [
          for (final c in chunks)
            StudyChunkItem(
              chunkId: c.id,
              poemId: poem.id,
              poemKey: poem.poemKey,
              poemTitle: poem.title,
              authorNames: poem.authorNames,
              language: poem.language,
              poemBody: poem.body,
              chunkIndex: c.chunkIndex,
              startToken: c.startToken,
              endToken: c.endToken,
              startLine: c.startLine,
              endLine: c.endLine,
              excerpt: c.excerpt,
              status: StudyChunkStatus.fromValue(c.status),
              wrongWordsCount: c.wrongWordsCount,
              totalWordsCount: c.totalWordsCount,
              lastScore: c.lastScore,
              mistakes: const [],
            ),
        ];

        final stopCompleter = Completer<void>();
        final driver = _FakeDriver(stopCompleter: stopCompleter);
        await tester.pumpWidget(
          wrap(
            ChunkReviewPage(
              chunks: items,
              recitationDriver: driver,
              autoStopGraceDuration: const Duration(milliseconds: 50),
              platform: TargetPlatform.android,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Set concealment slider to 0.1 so short word ('the') stays unmasked
        // while longer words are partially masked and tappable.
        final sliderFinder = find.byKey(
          const ValueKey('chunk-concealment-slider'),
        );
        tester.widget<Slider>(sliderFinder).onChanged!(0.1);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);

        // Tap a concealed word twice via its recognizer to peek and re-hide.
        final hiddenText = tester.widget<Text>(
          find.byKey(const ValueKey('chunk-hidden-text')),
        );
        final rootSpan = hiddenText.textSpan! as TextSpan;
        final tappableSpan = rootSpan.children!
            .whereType<TextSpan>()
            .firstWhere((s) => s.recognizer is TapGestureRecognizer);
        (tappableSpan.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();
        (tappableSpan.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();

        // Start voice check and reach final word to trigger auto-stop.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript('Morning summer light across the sea');
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Transcribing…'), findsWidgets);
        stopCompleter.complete();
        await tester.pumpAndSettle();

        // Grade Again -> re-queued, no SnackBar shown; undo via AppBar button.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-again')));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('Chunk 2 of 3'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-undo-grade')));
        await tester.pumpAndSettle();
        expect(find.text('Chunk 1 of 2'), findsOneWidget);

        // Grade Good -> no SnackBar shown; undo via AppBar icon button.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('Chunk 2 of 2'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-undo-grade')));
        await tester.pumpAndSettle();
        expect(find.text('Chunk 1 of 2'), findsOneWidget);

        // Embedded mode grade -> Undo icon button inside embedded header.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        var completedCalls = 0;
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: ChunkReviewPage(
                key: const ValueKey('embedded-undo'),
                chunks: [items.first],
                embedded: true,
                recitationDriver: _FakeDriver(),
                onCompleted: () => completedCalls++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(completedCalls, 1);
        expect(find.byKey(const ValueKey('chunk-undo-grade')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-undo-grade')));
        await tester.pumpAndSettle();
        expect(completedCalls, 2);

        // Permission denied on Android -> shows Open settings button in dock.
        final denyDriver = _FakeDriver(
          startError: const RecitationPermissionDenied(),
        );
        await tester.pumpWidget(
          wrap(
            ChunkReviewPage(
              key: const ValueKey('deny-chunk'),
              chunks: [items.first],
              recitationDriver: denyDriver,
              platform: TargetPlatform.android,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-open-settings')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('voice-search-open-settings')),
        );
        await tester.pump();
      },
    );

    testWidgets(
      'RecitationPage shows finalizing spinner and Open settings button',
      (
        tester,
      ) async {
        final stopCompleter = Completer<void>();
        final driver = _FakeDriver(stopCompleter: stopCompleter);
        await tester.pumpWidget(
          wrap(
            RecitationPage(
              driver: driver,
              platform: TargetPlatform.android,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('recitation-voice-button')),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        stopCompleter.complete();
        await tester.pumpAndSettle();

        final denyDriver = _FakeDriver(
          startError: const RecitationPermissionDenied(),
        );
        await tester.pumpWidget(
          wrap(
            RecitationPage(
              key: const ValueKey('recitation-deny'),
              driver: denyDriver,
              platform: TargetPlatform.android,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-open-app-settings')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('recitation-open-app-settings')),
        );
        await tester.pump();
      },
    );

    testWidgets(
      'VoiceSearchDock shows open-settings button on Android permission denied',
      (
        tester,
      ) async {
        final mockVoice = _MockVoiceSearchController();
        when(() => mockVoice.isOpen).thenReturn(true);
        when(() => mockVoice.phase).thenReturn(VoiceSearchPhase.error);
        when(() => mockVoice.prepareProgress).thenReturn(null);
        when(() => mockVoice.locatedMatch).thenReturn(null);
        when(() => mockVoice.availableLanguages).thenReturn(const <String>[]);
        when(() => mockVoice.activeLanguage).thenReturn('en');
        when(() => mockVoice.errorMessage)
            .thenReturn('Microphone permission denied');
        when(() => mockVoice.isPermissionDenied).thenReturn(true);
        when(
          () => mockVoice.silenceProgress,
        ).thenReturn(ValueNotifier<double?>(0.5));
        when(() => mockVoice.addListener(any())).thenReturn(null);
        when(() => mockVoice.removeListener(any())).thenReturn(null);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: VoiceSearchDock(
                controller: mockVoice,
                platform: TargetPlatform.android,
                onCancel: () {},
                onRetry: () {},
                onLanguageSelected: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-open-settings')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('voice-search-open-settings')),
        );
        await tester.pump();
      },
    );
  });
}
