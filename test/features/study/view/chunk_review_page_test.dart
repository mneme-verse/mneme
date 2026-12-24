import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mocktail/mocktail.dart';

class _MockBindings extends Mock implements TranscribeBindings {}

class _NoopWakeLock implements DeviceWakeLock {
  const _NoopWakeLock();

  @override
  Future<void> acquire() async {}

  @override
  Future<void> release() async {}
}

class _NoopBackgroundRecitationService implements BackgroundRecitationService {
  const _NoopBackgroundRecitationService();

  @override
  Future<void> start({required String title, required String text}) async {}

  @override
  Future<void> stop() async {}
}

class _MockStudyRepository extends Mock implements StudyRepository {}

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _FakeAudioInput implements AudioInput {
  final StreamController<Uint8List> controller =
      StreamController<Uint8List>.broadcast();
  bool permission = true;
  Future<Stream<Uint8List>> Function()? startHook;
  Future<void> Function()? stopHook;

  @override
  Future<bool> ensurePermission() async => permission;

  @override
  Future<Stream<Uint8List>> startPcm16() async =>
      startHook != null ? startHook!() : controller.stream;

  @override
  Future<void> stop() async {
    await stopHook?.call();
  }

  @override
  void dispose() {
    unawaited(controller.close());
  }
}

void main() {
  late AppDatabase corpusDb;
  late StudyDatabase studyDb;
  late PoetryRepository poetry;
  late StudyRepository study;
  late _MockBindings bindings;
  late _FakeAudioInput audio;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    corpusDb = AppDatabase(NativeDatabase.memory());
    addTearDown(corpusDb.close);
    await seedDatabase(corpusDb, language: 'en');
    await corpusDb
        .into(corpusDb.poems)
        .insert(
          PoemsCompanion.insert(
            title: 'Two Stanzas',
            authorNames: 'Test Poet',
            body: 'Alpha beta gamma\n\nDelta epsilon zeta',
            poemKey: 'test:two-stanzas',
            language: 'en',
            contentHash: 'a' * 64,
          ),
        );
    poetry = PoetryRepository(corpusDb);

    studyDb = StudyDatabase(NativeDatabase.memory());
    addTearDown(studyDb.close);
    study = StudyRepository(
      studyDb,
      scheduler: fsrs.Scheduler(enableFuzzing: false),
    );

    bindings = _MockBindings();
    audio = _FakeAudioInput();
    addTearDown(audio.dispose);
    registerFallbackValue(Float32List(0));
    registerFallbackValue((0, ffi.Pointer<ffi.Void>.fromAddress(0)));
    registerFallbackValue(ffi.Pointer<ffi.Void>.fromAddress(0));
    registerFallbackValue(fsrs.Rating.good);
    registerFallbackValue(normalizeRecitationText(''));
    when(
      () => bindings.openSession(any()),
    ).thenReturn((0, ffi.Pointer<ffi.Void>.fromAddress(1)));
    when(() => bindings.streamBegin(any())).thenReturn(0);
    when(() => bindings.streamFeed(any(), any())).thenReturn(0);
    when(() => bindings.streamFinalize(any())).thenReturn(0);
    when(() => bindings.streamText(any())).thenReturn('Alpha beta gamma');
  });

  RecitationDriver makeDriver() => RecitationDriver(
    modelPath: 'model.gguf',
    audio: audio,
    openEngine: (path) => TranscribeEngine(path, open: () => bindings),
    wakeLock: const _NoopWakeLock(),
    backgroundService: const _NoopBackgroundRecitationService(),
  );

  Future<void> pumpApp(
    WidgetTester tester,
    Widget home, {
    StudyRepository? studyOverride,
  }) {
    return tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider.value(value: poetry),
          RepositoryProvider.value(value: studyOverride ?? study),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        ),
      ),
    );
  }

  group('StudyPage and ChunkReviewPage', () {
    testWidgets('switches tabs and shows empty states for mistakes/unlearned', (
      tester,
    ) async {
      await pumpApp(tester, const StudyPage());
      await tester.pumpAndSettle();

      expect(find.text('Nothing due'), findsOneWidget);

      await tester.tap(find.text('Mistakes (0)'));
      await tester.pumpAndSettle();
      expect(find.text('No chunks with mistakes'), findsOneWidget);

      await tester.tap(find.text('Unlearned (0)'));
      await tester.pumpAndSettle();
      expect(find.text('No unlearned chunks'), findsOneWidget);
    });

    testWidgets(
      'reviews mistake and unlearned chunks, toggles modes, and grades queue',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final normalized = normalizeRecitationText(poem.body);
        await study.recordRecitation(
          poemKey: poem.poemKey,
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'wrong'),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
        );

        await pumpApp(tester, const StudyPage());
        await tester.pumpAndSettle();

        expect(find.text('Due (2)'), findsOneWidget);
        expect(find.text('Mistakes (1)'), findsOneWidget);
        expect(find.text('Unlearned (1)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('study-practice-all')),
          findsOneWidget,
        );

        // Switch to Mistakes tab and tap the chunk card.
        await tester.tap(find.text('Mistakes (1)'));
        await tester.pumpAndSettle();
        expect(find.text('Two Stanzas'), findsOneWidget);

        await tester.tap(find.text('Two Stanzas'));
        await tester.pumpAndSettle();

        // Starts in mistakes mode for a chunk with mistakes.
        expect(
          find.byKey(const ValueKey('chunk-mistake-badge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('recitation-poem-body')),
          findsOneWidget,
        );

        // Switch to Hide mode -> masked text.
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);
        expect(find.text('Alpha ____ ____'), findsOneWidget);

        // Switch to Reveal mode -> full chunk text.
        await tester.tap(find.text('Reveal'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-revealed-text')),
          findsOneWidget,
        );

        // Open full poem from chunk review.
        await tester.tap(find.byKey(const ValueKey('chunk-open-full-poem')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Delta epsilon zeta'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Grade Good -> finishes single-chunk session and refreshes StudyPage.
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        expect(find.text('Mistakes (0)'), findsOneWidget);
      },
    );

    testWidgets(
      'practice all advances through multiple chunks and supports voice check',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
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
              mistakes: decodeMistakesJson(c.lastMistakesJson),
            ),
        ];

        bool? poppedResult;
        await pumpApp(
          tester,
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                poppedResult = await Navigator.of(context).push(
                  ChunkReviewPage.route(
                    chunks: items,
                    recitationDriver: makeDriver(),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('Chunk 1 of 2'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-unlearned-badge')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);

        // One-tap inline voice check: starts listening immediately without
        // pushing another screen.
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-stop-voice')), findsOneWidget);
        expect(find.text('Listening…'), findsOneWidget);

        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        expect(find.text('Alpha beta gamma'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chunk-study-saved')),
          findsOneWidget,
        );
        expect(find.text('Saved · 1 chunks mastered'), findsOneWidget);

        // Start listening again in revealed mode to exercise live feedback and
        // grading while listening (auto-stops driver and advances to chunk 2).
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-poem-body')),
          findsOneWidget,
        );

        await tester.tap(find.text('Good'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Chunk 2 of 2'), findsOneWidget);

        // Pop early via back button returns dirty flag cleanly.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(poppedResult, isTrue);
      },
    );

    testWidgets(
      'inline voice check records mistakes, partial takes, and surfaces errors',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final chunks = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final item = StudyChunkItem(
          chunkId: chunks.first.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: chunks.first.chunkIndex,
          startToken: chunks.first.startToken,
          endToken: chunks.first.endToken,
          startLine: chunks.first.startLine,
          endLine: chunks.first.endLine,
          excerpt: chunks.first.excerpt,
          status: StudyChunkStatus.fromValue(chunks.first.status),
          wrongWordsCount: chunks.first.wrongWordsCount,
          totalWordsCount: chunks.first.totalWordsCount,
          lastScore: chunks.first.lastScore,
          mistakes: const [],
        );

        // 1) Take with a mistake -> shows mistakes banner.
        when(() => bindings.streamText(any())).thenReturn('Alpha wrong gamma');
        await pumpApp(
          tester,
          ChunkReviewPage(
            chunks: [item],
            recitationDriver: makeDriver(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Saved · 1 chunks with mistakes'), findsOneWidget);

        // 2) Partial take -> shows generic saved banner.
        when(() => bindings.streamText(any())).thenReturn('Alpha beta');
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Saved to spaced repetition'), findsOneWidget);

        // 3) Permission denied -> shows error message.
        audio.permission = false;
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(find.text('Microphone permission denied'), findsOneWidget);
        audio.permission = true;

        // 4) Engine failure -> shows TranscribeEngineException message.
        when(
          () => bindings.openSession(any()),
        ).thenReturn((8, ffi.nullptr));
        when(() => bindings.statusString(any())).thenReturn('backend');
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(find.textContaining('backend'), findsOneWidget);
        when(
          () => bindings.openSession(any()),
        ).thenReturn((0, ffi.Pointer<ffi.Void>.fromAddress(1)));

        // 5) Unexpected start error -> shows error.
        audio.startHook = () => Future<Stream<Uint8List>>.error(
          StateError('mic broken'),
        );
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(find.textContaining('mic broken'), findsOneWidget);
        audio.startHook = null;

        // 6) Mid-take stream error -> surfaces via driver.onError.
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        audio.controller.addError(StateError('stream died'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('stream died'), findsOneWidget);

        // 7) Stop error -> surfaces without crashing.
        audio.stopHook = () => Future<void>.error(StateError('stop failed'));
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('stop failed'), findsOneWidget);
        audio.stopHook = null;
      },
    );

    testWidgets(
      'ChunkReviewPage surfaces default driver and persist errors cleanly',
      (tester) async {
        final failingStudy = _MockStudyRepository();
        when(
          () => failingStudy.recordRecitation(
            poemKey: any(named: 'poemKey'),
            normalizedText: any(named: 'normalizedText'),
            feedback: any(named: 'feedback'),
          ),
        ).thenThrow(Exception('persist failed'));

        const item = StudyChunkItem(
          chunkId: 1,
          poemId: 1,
          poemKey: 'test:two-stanzas',
          poemTitle: 'Two Stanzas',
          authorNames: 'Test Poet',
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

        // Persist failure on stop.
        final driver = makeDriver();
        await pumpApp(
          tester,
          ChunkReviewPage(chunks: const [item], recitationDriver: driver),
          studyOverride: failingStudy,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-audio-level')), findsOneWidget);
        driver.onPrepareProgress?.call(
          const TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: 4 * 1024 * 1024,
            totalBytes: 16 * 1024 * 1024,
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('chunk-prepare-progress')),
          findsOneWidget,
        );
        expect(
          find.text('Downloading speech model · 4 of 16 MB'),
          findsOneWidget,
        );
        driver.onPrepareProgress?.call(null);
        await tester.pump();
        driver.onAudioLevel?.call(0.5);
        await tester.pump();
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(const ValueKey('chunk-audio-level')),
              )
              .value,
          closeTo(0.5, 0.001),
        );
        driver.onAudioLevel?.call(0);
        await tester.pump();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('persist failed'), findsOneWidget);

        // Missing ResourceRepository when no driver override is provided.
        await pumpApp(
          tester,
          const ChunkReviewPage(key: ValueKey('no-driver'), chunks: [item]),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-error')),
          findsOneWidget,
        );

        // ResourceRepository provided: builds default RecitationDriver with
        // modelPath and vadModelPath, then surfaces denied permission cleanly.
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
        when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider.value(
                value: SelectedSpeechModel(russianSpeechModelId),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ChunkReviewPage(
                key: ValueKey('default-driver'),
                chunks: [item],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Microphone permission denied'), findsOneWidget);
      },
    );

    testWidgets(
      'ChunkReviewPage handles submitChunkReview failure gracefully',
      (tester) async {
        final failingStudy = _MockStudyRepository();
        when(
          () => failingStudy.submitChunkReview(
            chunkId: any(named: 'chunkId'),
            rating: any(named: 'rating'),
          ),
        ).thenThrow(Exception('db error'));

        const item = StudyChunkItem(
          chunkId: 1,
          poemId: 1,
          poemKey: 'test:two-stanzas',
          poemTitle: 'Two Stanzas',
          authorNames: 'Test Poet',
          language: 'en',
          poemBody: 'Alpha beta gamma',
          chunkIndex: 0,
          startToken: 0,
          endToken: 3,
          startLine: 0,
          endLine: 0,
          excerpt: 'Alpha beta gamma',
          status: StudyChunkStatus.mastered,
          wrongWordsCount: 0,
          totalWordsCount: 3,
          lastScore: 1,
          mistakes: [],
        );

        await pumpApp(
          tester,
          const ChunkReviewPage(chunks: [item]),
          studyOverride: failingStudy,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        // Still on page because submit threw.
        expect(find.text('Chunk 1 of 1'), findsOneWidget);
      },
    );

    testWidgets('StudyPage Practice all button launches ChunkReviewPage', (
      tester,
    ) async {
      final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
      await study.addPoemToStudy(
        poemKey: poem.poemKey,
        poemBody: poem.body,
      );
      await pumpApp(tester, const StudyPage());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('study-practice-all')));
      await tester.pumpAndSettle();
      expect(find.text('Chunk 1 of 2'), findsOneWidget);
    });

    testWidgets('StudyPage renders mastered due chunk card with Due badge', (
      tester,
    ) async {
      final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
      final normalized = normalizeRecitationText(poem.body);
      final past = DateTime.utc(2020);
      await study.recordRecitation(
        poemKey: poem.poemKey,
        normalizedText: normalized,
        feedback: const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
        ],
        now: past,
      );
      await pumpApp(tester, const StudyPage());
      await tester.pumpAndSettle();

      expect(find.text('Due'), findsOneWidget);
    });

    testWidgets('ReaderPage recite button pushes targeted RecitationPage', (
      tester,
    ) async {
      final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: poetry),
            RepositoryProvider.value(value: study),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ReaderPage(poemId: poem.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify recite button is present and triggers navigation route builder.
      expect(
        find.byKey(const ValueKey('reader-recite-button')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader-recite-button')));
      await tester.pump();
      // Suppress expected missing ResourceRepository error from default driver.
      tester.takeException();
    });
  });

  group('RecitationCubit target mode and RecitationPage study saving', () {
    test('RecitationCubit aligns directly against RecitationTarget', () async {
      final cubit = RecitationCubit(
        poetryRepository: poetry,
        target: const RecitationTarget(
          poemId: 99,
          poemKey: 'test:two-stanzas',
          poemTitle: 'Two Stanzas',
          poemAuthorNames: 'Test Poet',
          poemBody: 'Alpha beta gamma\n\nDelta epsilon zeta',
          startToken: 3,
          endToken: 6,
        ),
      );
      addTearDown(cubit.close);
      cubit.start();
      await cubit.onTranscript('Delta wrong zeta');
      expect(cubit.state.located?.poemKey, 'test:two-stanzas');
      expect(cubit.state.located?.startToken, 3);
      expect(cubit.state.feedback[1].verdict, WordVerdict.wrong);
      expect(cubit.state.feedback[1].heard, 'wrong');
    });

    test('RecitationCubit target mode handles empty poem body', () async {
      final cubit = RecitationCubit(
        poetryRepository: poetry,
        target: const RecitationTarget(
          poemId: 99,
          poemKey: 'test:empty',
          poemTitle: 'Empty',
          poemBody: '',
        ),
      );
      addTearDown(cubit.close);
      cubit.start();
      await cubit.onTranscript('hello world');
      expect(cubit.state.score, 0);
    });

    testWidgets('RecitationPage shows mistakes banner when take has errors', (
      tester,
    ) async {
      when(() => bindings.streamText(any())).thenReturn('Alpha wrong gamma');
      await pumpApp(
        tester,
        RecitationPage(
          driver: makeDriver(),
          target: const RecitationTarget(
            poemId: 1,
            poemKey: 'test:two-stanzas',
            poemTitle: 'Two Stanzas',
            poemAuthorNames: 'Test Poet',
            poemBody: 'Alpha beta gamma\n\nDelta epsilon zeta',
            startToken: 0,
            endToken: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      audio.controller.add(Uint8List(8));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Saved · 1 chunks with mistakes'), findsOneWidget);
    });

    testWidgets('RecitationPage shows mastered banner when take is clean', (
      tester,
    ) async {
      when(() => bindings.streamText(any())).thenReturn('Alpha beta gamma');
      await pumpApp(
        tester,
        RecitationPage(
          driver: makeDriver(),
          target: const RecitationTarget(
            poemId: 1,
            poemKey: 'test:two-stanzas',
            poemTitle: 'Two Stanzas',
            poemBody: 'Alpha beta gamma',
            startToken: 0,
            endToken: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      audio.controller.add(Uint8List(8));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Saved · 1 chunks mastered'), findsOneWidget);
    });

    testWidgets('RecitationPage shows generic saved banner for partial chunk', (
      tester,
    ) async {
      when(() => bindings.streamText(any())).thenReturn('Alpha beta');
      await pumpApp(
        tester,
        RecitationPage(
          driver: makeDriver(),
          target: const RecitationTarget(
            poemId: 1,
            poemKey: 'test:two-stanzas',
            poemTitle: 'Two Stanzas',
            poemBody: 'Alpha beta gamma',
            startToken: 0,
            endToken: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      audio.controller.add(Uint8List(8));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Saved to spaced repetition'), findsOneWidget);
    });

    testWidgets('RecitationPage surfaces study save error without crashing', (
      tester,
    ) async {
      final failingStudy = _MockStudyRepository();
      when(
        () => failingStudy.recordRecitation(
          poemKey: any(named: 'poemKey'),
          normalizedText: any(named: 'normalizedText'),
          feedback: any(named: 'feedback'),
        ),
      ).thenThrow(Exception('study db locked'));

      await pumpApp(
        tester,
        RecitationPage(
          driver: makeDriver(),
          target: const RecitationTarget(
            poemId: 1,
            poemKey: 'test:two-stanzas',
            poemTitle: 'Two Stanzas',
            poemBody: 'Alpha beta gamma',
            startToken: 0,
            endToken: 3,
          ),
        ),
        studyOverride: failingStudy,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      audio.controller.add(Uint8List(8));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('study db locked'), findsOneWidget);
    });

    testWidgets(
      'ChunkReviewPage loads playback after voice check, pauses on full poem, '
      'and clears on restart or grade',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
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
              poemBody: poem.body,
              language: poem.language,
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
              mistakes: decodeMistakesJson(c.lastMistakesJson),
            ),
        ];

        final player = _FakeRecordingPlayer();
        await pumpApp(
          tester,
          ChunkReviewPage(
            chunks: items,
            recitationDriver: makeDriver(),
            recordingPlayer: player,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('chunk-check-voice')));
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(32000));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-stop-voice')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(player.loaded.single.pcm16Bytes.length, 32000);
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsOneWidget,
        );

        // Start playback and open full poem -> playback pauses.
        await tester.tap(
          find.byKey(const ValueKey('recitation-playback-toggle')),
        );
        await tester.pump();
        expect(player.plays, 1);

        await tester.tap(find.byKey(const ValueKey('chunk-open-full-poem')));
        await tester.pumpAndSettle();
        expect(player.pauses, 1);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Grading to the next chunk clears playback.
        final clearsBeforeGrade = player.clears;
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        expect(player.clears, greaterThan(clearsBeforeGrade));
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsNothing,
        );
      },
    );
  });
}

class _FakeRecordingPlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());
  final List<RecordedAudio> loaded = [];
  int plays = 0;
  int pauses = 0;
  int clears = 0;

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> load(RecordedAudio recording) async {
    loaded.add(recording);
    _state.value = RecordingPlaybackState(
      hasRecording: !recording.isEmpty,
      duration: recording.duration,
    );
  }

  @override
  Future<void> play() async {
    plays++;
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.playing,
    );
  }

  @override
  Future<void> pause() async {
    pauses++;
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.paused,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> clear() async {
    clears++;
    _state.value = const RecordingPlaybackState();
  }

  @override
  Future<void> dispose() async {
    _state.dispose();
  }
}
