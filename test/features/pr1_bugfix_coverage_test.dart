import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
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

class _FakeDriver implements RecitationDriver {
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

  bool listening = false;
  int stopCalls = 0;

  @override
  bool get isListening => listening;
  @override
  bool get isPreparing => false;
  @override
  Future<void> start() async => listening = true;
  @override
  Future<void> stop() async {
    stopCalls++;
    listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}
  @override
  Future<void> dispose() async => listening = false;
}

class _FailingGradeStudyRepo extends StudyRepository {
  _FailingGradeStudyRepo(super._db);

  @override
  Future<({fsrs.Card card, fsrs.ReviewLog log})> submitReview({
    required String poemKey,
    required fsrs.Rating rating,
    DateTime? reviewDateTime,
    int? reviewDuration,
  }) async {
    throw StateError('grade failed');
  }

  @override
  Future<StudyChunk> submitChunkReview({
    required int chunkId,
    required fsrs.Rating rating,
    List<SavedWordMistake>? voiceMistakes,
    double? voiceScore,
    DateTime? reviewDateTime,
  }) async {
    throw StateError('chunk grade failed');
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(speechModelForLanguage('en'));
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('PR 1 bugfix coverage', () {
    testWidgets(
      'ReaderView grade failure shows SnackBar without popping',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        await seedDatabase(corpusDb, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = _FailingGradeStudyRepo(studyDb);
        final poetry = PoetryRepository(corpusDb, language: 'en');
        await study.addPoemToStudy(poemKey: 'poetree:en:1', poemBody: '');
        var completed = false;

        final cubit = ReaderCubit(poetry, study);
        addTearDown(cubit.close);
        await cubit.load(1);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: BlocProvider.value(
                value: cubit,
                child: ReaderView(
                  reviewMode: true,
                  onReviewCompleted: () => completed = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();

        expect(completed, isFalse);
        expect(
          find.text("Couldn't save review. Please try again."),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ChunkReviewPage prompts missing model download (cancel, success, '
      'error), handles no-words voice take, and stops driver on embedded '
      'chunk switch',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        await seedDatabase(corpusDb, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(corpusDb, language: 'en');

        const enItem = StudyChunkItem(
          chunkId: 1,
          poemId: 1,
          poemKey: 'en:one',
          poemTitle: 'Poem One',
          authorNames: 'Poet',
          language: 'en',
          poemBody: 'Alpha beta gamma',
          chunkIndex: 0,
          startToken: 0,
          endToken: 3,
          startLine: 0,
          endLine: 0,
          excerpt: 'Alpha beta gamma',
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 3,
          lastScore: 0,
          mistakes: [],
        );
        const ruItem = StudyChunkItem(
          chunkId: 2,
          poemId: 2,
          poemKey: 'ru:two',
          poemTitle: 'Стих',
          authorNames: 'Поэт',
          language: 'ru',
          poemBody: 'Мороз и солнце',
          chunkIndex: 0,
          startToken: 0,
          endToken: 3,
          startLine: 0,
          endLine: 0,
          excerpt: 'Мороз и солнце',
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 3,
          lastScore: 0,
          mistakes: [],
        );

        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(recordChannel, (call) async {
              if (call.method == 'hasPermission') return false;
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(recordChannel, null),
        );

        final resources = _MockResourceRepository();
        final stateController = StreamController<ResourceState>.broadcast();
        addTearDown(stateController.close);
        var present = false;
        var shouldFailInstall = false;
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.isModelPresent(any())).thenAnswer((_) => present);
        when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
        when(() => resources.installSpeechModel(any())).thenAnswer((inv) async {
          stateController.add(
            const ResourceState(
              id: defaultSpeechModelId,
              phase: ResourcePhase.downloading,
              receivedBytes: 1024,
              totalBytes: 2048,
            ),
          );
          if (shouldFailInstall) {
            throw StateError('download failed');
          }
          present = true;
          return File('model.gguf');
        });

        Widget wrapWithResources(Widget child) => MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: poetry),
            RepositoryProvider.value(value: study),
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider.value(
              value: SelectedSpeechModel(defaultSpeechModelId),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: child),
          ),
        );

        await tester.pumpWidget(
          wrapWithResources(
            const ChunkReviewPage(chunks: [enItem, ruItem]),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Missing model -> cancel returns cleanly without error.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-download-confirm-dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('voice-download-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        // 2) Missing model -> confirm, install fails -> surfaces error.
        shouldFailInstall = true;
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Download failed'), findsOneWidget);

        // 3) Missing model -> confirm, install succeeds -> starts listening.
        shouldFailInstall = false;
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Microphone access is denied'),
          findsOneWidget,
        );

        // 4) Switch chunk language (en -> ru) with injected driver omitted
        //    covers _resolvedModelIdFor + driver replacement branch.
        present = true;
        final created = _FakeDriver();
        await tester.pumpWidget(
          wrapWithResources(
            ChunkReviewPage(
              key: const ValueKey('embedded-switch'),
              chunks: const [enItem],
              embedded: true,
              speechModelId: defaultSpeechModelId,
              recitationDriver: created,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(created.listening, isTrue);

        // Stopping with no transcript (located == null) shows No words matched.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('No words matched yet'), findsOneWidget);

        // Switching embedded chunk while listening stops active driver via
        // didUpdateWidget.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(created.listening, isTrue);
        await tester.pumpWidget(
          wrapWithResources(
            ChunkReviewPage(
              key: const ValueKey('embedded-switch'),
              chunks: const [ruItem],
              embedded: true,
              speechModelId: defaultSpeechModelId,
              recitationDriver: created,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(created.listening, isFalse);
        expect(created.stopCalls, greaterThanOrEqualTo(2));

        // Stopping with located != null and mismatched span (eval == null)
        // also shows No words matched yet.
        const mismatchItem = StudyChunkItem(
          chunkId: 77,
          poemId: 1,
          poemKey: 'en:one',
          poemTitle: 'Poem One',
          authorNames: 'Poet',
          language: 'en',
          poemBody: 'Alpha beta gamma',
          chunkIndex: 0,
          startToken: 0,
          endToken: 1,
          startLine: 0,
          endLine: 0,
          excerpt: 'Alpha',
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 1,
          lastScore: 0,
          mistakes: [],
        );
        await tester.pumpWidget(
          wrapWithResources(
            ChunkReviewPage(
              key: const ValueKey('mismatch-span'),
              chunks: const [mismatchItem],
              embedded: true,
              speechModelId: defaultSpeechModelId,
              recitationDriver: created,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await created.onTranscript('Alpha');
        });
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('No words matched yet'), findsOneWidget);
      },
    );

    testWidgets(
      'ChunkReviewPage rebuilds non-injected driver on language change',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        await seedDatabase(corpusDb, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(corpusDb, language: 'en');
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));

        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(recordChannel, (call) async {
              if (call.method == 'hasPermission') return false;
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(recordChannel, null),
        );

        final inserted = await study.addPoemToStudy(
          poemKey: 'en:first',
          poemBody: 'Alpha beta',
        );
        final enChunk = StudyChunkItem(
          chunkId: inserted.first.id,
          poemId: 1,
          poemKey: 'en:first',
          poemTitle: 'First',
          authorNames: 'Poet',
          language: 'en',
          poemBody: 'Alpha beta',
          chunkIndex: 0,
          startToken: 0,
          endToken: 2,
          startLine: 0,
          endLine: 0,
          excerpt: 'Alpha beta',
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 2,
          lastScore: 0,
          mistakes: const [],
        );
        const ruChunk = StudyChunkItem(
          chunkId: 999,
          poemId: 2,
          poemKey: 'ru:second',
          poemTitle: 'Второй',
          authorNames: 'Поэт',
          language: 'ru',
          poemBody: 'Мороз и солнце',
          chunkIndex: 0,
          startToken: 0,
          endToken: 3,
          startLine: 0,
          endLine: 0,
          excerpt: 'Мороз и солнце',
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: 3,
          lastScore: 0,
          mistakes: [],
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider.value(
                value: SelectedSpeechModel(defaultSpeechModelId),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ChunkReviewPage(
                chunks: [enChunk, ruChunk],
                speechModelId: defaultSpeechModelId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Microphone access is denied'),
          findsOneWidget,
        );

        // Advance to Russian chunk -> forces driver dispose & rebuild.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(find.text('Chunk 2 of 2'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Microphone access is denied'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'HomePage desktop advances chunks, resets view state, and grades '
      'whole-poem due items in reviewMode',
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
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(corpusDb, language: 'en');
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);

        await corpusDb.batchInsertPoems([
          {
            'id': 99,
            'title': 'Two Stanza Test',
            'author_names': 'Test Poet',
            'body': 'One two\n\nThree four',
            'year': '1900',
            'poemKey': 'poetree:en:99',
            'language': 'en',
            'contentHash': '9' * 64,
            'body_downloaded': 1,
          },
        ]);
        await study.addPoemToStudy(
          poemKey: 'poetree:en:99',
          poemBody: 'One two\n\nThree four',
        );
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: HomePage(language: 'en', languages: ['en']),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First chunk loads automatically in desktop detail pane.
        expect(find.text('Chunk 1 of 2'), findsOneWidget);
        // Hide chunk 1, then grade Good -> advances & resets to revealed for
        // the unlearned second chunk.
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-revealed-text')),
          findsOneWidget,
        );

        // Add a whole-poem due card without chunks for poem 2.
        final poem2 = (await poetry.getPoemById(2))!;
        await study.addPoemToStudy(poemKey: poem2.poemKey, poemBody: '');
        await studyDb
            .update(studyDb.studyCards)
            .write(const StudyCardsCompanion(dueMillis: Value(0)));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: HomePage(language: 'en', languages: ['en']),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap the whole-poem due group tile -> opens embedded ReaderView with
        // reviewMode=true and FsrsGradeBar.
        final titleFinder = find.text(poem2.title).first;
        await tester.ensureVisible(titleFinder);
        await tester.pumpAndSettle();
        await tester.tap(titleFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('fsrs-grade-good')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'App persists installed_corpus_version when enabling language after skip',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'corpus_skipped': true,
          'selected_languages': <String>[],
          installedCorpusVersionPrefKeyForLanguage('en'): corpusDataVersion,
        });
        final prefs = await SharedPreferences.getInstance();
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        when(() => resources.isLanguageInstalled('en')).thenReturn(true);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(manifestClient.fetchManifest).thenAnswer(
          (_) async => const CorpusManifest(packs: {}),
        );
        when(manifestClient.resolveTargetVersion).thenAnswer(
          (_) async => corpusDataVersion,
        );
        when(() => manifestClient.activeVersion).thenReturn(corpusDataVersion);

        final openedDbs = <AppDatabase>[];
        await tester.pumpWidget(
          App(
            prefs: Future.value(prefs),
            resources: resources,
            manifestClient: manifestClient,
            databaseOpener: (_) {
              final db = AppDatabase(NativeDatabase.memory());
              openedDbs.add(db);
              return db;
            },
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final home = tester.widget<HomePage>(find.byType(HomePage));
        await home.onToggleLanguage!('en', enabled: true);
        await tester.pump();

        expect(prefs.getString('installed_corpus_version'), corpusDataVersion);
        expect(prefs.getBool('onboarding_completed'), isTrue);
        expect(prefs.getBool('corpus_skipped'), isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        for (final db in openedDbs) {
          await db.close();
        }
      },
    );
  });
}
