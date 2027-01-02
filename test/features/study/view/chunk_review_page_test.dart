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
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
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
    registerFallbackValue(
      const LockedResource(
        id: 'fallback',
        url: 'https://example.com/fallback',
        sha256: '0',
        sizeBytes: 1,
      ),
    );
    when(
      () => bindings.openSession(any()),
    ).thenReturn((0, ffi.Pointer<ffi.Void>.fromAddress(1)));
    when(() => bindings.streamBegin(any())).thenReturn(0);
    when(
      () => bindings.streamSetVocabulary(
        any(),
        vocabulary: any(named: 'vocabulary'),
        language: any(named: 'language'),
      ),
    ).thenReturn(0);
    when(() => bindings.streamFeed(any(), any())).thenReturn(0);
    when(() => bindings.streamFinalize(any())).thenReturn(0);
    when(() => bindings.streamText(any())).thenReturn('Alpha beta gamma');
    when(() => bindings.tokens(any())).thenReturn(const []);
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

        await tester.tap(find.text('Alpha beta gamma'));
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
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('chunk-hidden-text')))
              .textSpan!
              .toPlainText(),
          '_____ ____ _____',
        );

        // Switch to Reveal mode -> full poem visible with active chunk.
        await tester.tap(find.text('Reveal'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-revealed-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-full-after-text')),
          findsOneWidget,
        );
        expect(find.textContaining('Delta epsilon zeta'), findsOneWidget);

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
                  ReaderPage.chunkReviewRoute(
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
        expect(
          find.byKey(const ValueKey('chunk-revealed-text')),
          findsOneWidget,
        );
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);

        // One-tap inline voice check via Search / recite mic: opens bottom
        // dock without pushing another screen or populating the search bar.
        expect(find.byKey(const ValueKey('chunk-check-voice')), findsNothing);
        expect(find.text('Search / recite'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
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
          findsNothing,
        );
        expect(find.text('Listening…'), findsOneWidget);
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-transcript')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('chunk-search-input')),
              )
              .controller
              .text,
          isEmpty,
        );

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsOneWidget,
        );
        expect(find.text('Perfect · 100%'), findsOneWidget);

        // Discard & retry clears the pending take without mutating study DB.
        await tester.tap(find.byKey(const ValueKey('chunk-discard-voice')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-voice-result')), findsNothing);
        expect(
          find.byKey(const ValueKey('chunk-revealed-text')),
          findsOneWidget,
        );

        // Start listening again in revealed mode to exercise live feedback and
        // grading while listening (auto-stops driver and advances to chunk 2).
        await tester.tap(find.text('Reveal'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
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
        when(() => bindings.supportsRescore).thenReturn(true);
        when(() => bindings.tokens(any())).thenReturn(const [
          TimedToken(text: 'Alpha ', t0Ms: 0, t1Ms: 160),
          TimedToken(text: 'wrong ', t0Ms: 160, t1Ms: 360),
          TimedToken(text: 'gamma', t0Ms: 360, t1Ms: 560),
        ]);
        when(() => bindings.supportsRedecode).thenReturn(true);
        when(
          () => bindings.gigaamRedecodeSpan(
            any(),
            t0Ms: any(named: 't0Ms'),
            t1Ms: any(named: 't1Ms'),
            leftContext: any(named: 'leftContext'),
            expectedSpan: any(named: 'expectedSpan'),
            rightContext: any(named: 'rightContext'),
            beamSize: any(named: 'beamSize'),
          ),
        ).thenReturn('alpha wrong gamma');
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: [item],
            recitationDriver: makeDriver(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 mistake · 67%'), findsOneWidget);
        verify(
          () => bindings.gigaamRedecodeSpan(
            any(),
            t0Ms: any(named: 't0Ms'),
            t1Ms: any(named: 't1Ms'),
            leftContext: any(named: 'leftContext'),
            expectedSpan: 'beta',
            rightContext: any(named: 'rightContext'),
          ),
        ).called(1);
        when(() => bindings.tokens(any())).thenReturn(const []);

        // 2) Partial take -> shows percentage banner.
        when(() => bindings.streamText(any())).thenReturn('Alpha beta');
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('67%'), findsOneWidget);

        // 3) Permission denied -> shows error message in dock.
        audio.permission = false;
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Microphone access is denied'),
          findsOneWidget,
        );
        audio.permission = true;

        // 4) Engine failure -> shows TranscribeEngineException message.
        when(
          () => bindings.openSession(any()),
        ).thenReturn((8, ffi.nullptr));
        when(() => bindings.statusString(any())).thenReturn('backend');
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('backend'), findsOneWidget);
        when(
          () => bindings.openSession(any()),
        ).thenReturn((0, ffi.Pointer<ffi.Void>.fromAddress(1)));

        // 5) Unexpected start error -> shows error.
        audio.startHook = () => Future<Stream<Uint8List>>.error(
          StateError('mic broken'),
        );
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('mic broken'), findsOneWidget);
        audio.startHook = null;

        // 6) Mid-take stream error -> surfaces via driver.onError.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.controller.addError(StateError('stream died'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('stream died'), findsOneWidget);

        // 7) Stop error -> surfaces without crashing.
        audio.stopHook = () => Future<void>.error(StateError('stop failed'));
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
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
          ReaderPage.chunkReview(
            chunks: const [item],
            recitationDriver: driver,
          ),
          studyOverride: failingStudy,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        driver.onPrepareProgress?.call(
          const TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: 4 * 1024 * 1024,
            totalBytes: 16 * 1024 * 1024,
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('voice-search-prepare-progress')),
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
              .widget<VoiceWaveform>(
                find.byKey(const ValueKey('voice-search-waveform')),
              )
              .audioLevel
              .value,
          closeTo(0.5, 0.001),
        );
        driver.onAudioLevel?.call(0);
        await tester.pump();
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsOneWidget,
        );
        verifyNever(
          () => failingStudy.recordRecitation(
            poemKey: any(named: 'poemKey'),
            normalizedText: any(named: 'normalizedText'),
            feedback: any(named: 'feedback'),
          ),
        );

        // Missing ResourceRepository when no driver override is provided.
        await pumpApp(
          tester,
          const ReaderPage.chunkReview(
            key: ValueKey('no-driver'),
            chunks: [item],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-dock')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-retry')),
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
        when(() => resources.isModelPresent(any())).thenReturn(true);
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
              home: ReaderPage.chunkReview(
                key: ValueKey('default-driver'),
                chunks: [item],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Microphone access is denied'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ChunkReviewPage handles submitChunkReview failure gracefully',
      (tester) async {
        final failingStudy = _MockStudyRepository();
        when(
          () => failingStudy.getChunkById(any()),
        ).thenAnswer((_) async => null);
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
          const ReaderPage.chunkReview(chunks: [item]),
          studyOverride: failingStudy,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        // Still on page because submit threw; SnackBar sits above grade bar.
        expect(find.text('Chunk 1 of 1'), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
        final snackBarRect = tester.getRect(find.byType(SnackBar));
        final gradeBarRect = tester.getRect(find.byType(FsrsGradeBar));
        expect(
          snackBarRect.bottom,
          lessThanOrEqualTo(gradeBarRect.top),
        );
        // Tapping a grade button while the SnackBar is visible is unobstructed.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-again')));
        await tester.pumpAndSettle();
        verify(
          () => failingStudy.submitChunkReview(
            chunkId: 1,
            rating: fsrs.Rating.again,
          ),
        ).called(1);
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

    testWidgets(
      'ReaderPage mic button opens dock with immediate Recite chip',
      (tester) async {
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
              home: ReaderPage(
                poemId: poem.id,
                voiceDriverFactory: ({required language, modelId}) =>
                    makeDriver(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('reader-recite-button')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-escalate-chip')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pump();
        // Suppress expected missing ResourceRepository error if any.
        tester.takeException();
      },
    );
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
        ReaderPage.recitation(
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
        ReaderPage.recitation(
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
        ReaderPage.recitation(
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
        () => failingStudy.recordRecitationWithSnapshot(
          poemKey: any(named: 'poemKey'),
          normalizedText: any(named: 'normalizedText'),
          feedback: any(named: 'feedback'),
        ),
      ).thenThrow(Exception('study db locked'));

      await pumpApp(
        tester,
        ReaderPage.recitation(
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
          ReaderPage.chunkReview(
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

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(32000));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(player.loaded.single.pcm16Bytes.length, 32000);
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsOneWidget,
        );

        // Start playback and verify grading clears playback.
        final playbackToggle = find.byKey(
          const ValueKey('recitation-playback-toggle'),
        );
        await tester.ensureVisible(playbackToggle);
        await tester.pumpAndSettle();
        await tester.tap(playbackToggle);
        await tester.pump();
        expect(player.plays, 1);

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

  group('ChunkReviewPage stanza context', () {
    Future<List<StudyChunkItem>> createItemsForPoem({
      required String poemKey,
      required String title,
      required String body,
    }) async {
      await corpusDb
          .into(corpusDb.poems)
          .insert(
            PoemsCompanion.insert(
              title: title,
              authorNames: 'Test Poet',
              body: body,
              poemKey: poemKey,
              language: 'en',
              contentHash: poemKey.padRight(64, '0').substring(0, 64),
            ),
          );
      final poem = (await poetry.getPoemByKey(poemKey))!;
      final rows = await study.addPoemToStudy(
        poemKey: poem.poemKey,
        poemBody: poem.body,
      );
      return [
        for (final row in rows)
          StudyChunkItem(
            chunkId: row.id,
            poemId: poem.id,
            poemKey: poem.poemKey,
            poemTitle: poem.title,
            authorNames: poem.authorNames,
            poemBody: poem.body,
            language: poem.language,
            chunkIndex: row.chunkIndex,
            startToken: row.startToken,
            endToken: row.endToken,
            startLine: row.startLine,
            endLine: row.endLine,
            excerpt: row.excerpt,
            status: StudyChunkStatus.fromValue(row.status),
            wrongWordsCount: row.wrongWordsCount,
            totalWordsCount: row.totalWordsCount,
            lastScore: row.lastScore,
            mistakes: decodeMistakesJson(row.lastMistakesJson),
          ),
      ];
    }

    testWidgets('hides context controls for a single-stanza poem', (
      tester,
    ) async {
      final items = await createItemsForPoem(
        poemKey: 'test:single-stanza',
        title: 'Single Stanza',
        body: 'Just one lonely stanza',
      );

      await pumpApp(tester, ReaderPage.chunkReview(chunks: items));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chunk-context-before-expand')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chunk-context-after-expand')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chunk-context-before-text')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chunk-context-after-text')),
        findsNothing,
      );
    });

    testWidgets(
      'expands before and after independently stepwise and hides in one click',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:four-stanzas',
          title: 'Four Stanzas',
          body:
              'One alpha beta\n\n'
              'Two gamma delta\n\n'
              'Three epsilon zeta\n\n'
              'Four eta theta',
        );

        // First stanza has no before control in Hide mode.
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            initialDisplayMode: ChunkDisplayMode.hidden,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-expand')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-after-expand')),
          findsOneWidget,
        );

        // Last stanza has no after control in Hide mode.
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            key: const ValueKey('last-stanza'),
            chunks: items,
            initialIndex: 3,
            initialDisplayMode: ChunkDisplayMode.hidden,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-expand')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-after-expand')),
          findsNothing,
        );

        // Middle stanza (index 2): collapsed by default on both sides.
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            key: const ValueKey('middle-stanza'),
            chunks: items,
            initialIndex: 2,
            initialDisplayMode: ChunkDisplayMode.hidden,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-after-text')),
          findsNothing,
        );
        expect(find.text('Show previous'), findsOneWidget);
        expect(find.text('Show next'), findsOneWidget);

        // Stepwise expand before: 1st stanza -> Show earlier + Hide.
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsOneWidget,
        );
        expect(find.text('Two gamma delta'), findsOneWidget);
        expect(find.text('One alpha beta'), findsNothing);
        expect(find.text('Show earlier'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-context-before-hide')),
          findsOneWidget,
        );
        // After stays collapsed independently.
        expect(
          find.byKey(const ValueKey('chunk-context-after-text')),
          findsNothing,
        );

        // 2nd click reaches start of poem.
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('One alpha beta\n\nTwo gamma delta'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-start-label')),
          findsOneWidget,
        );
        expect(find.text('Start of poem'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-context-before-expand')),
          findsNothing,
        );

        // Stepwise expand after: only 1 stanza exists after index 2.
        final afterExpand = find.byKey(
          const ValueKey('chunk-context-after-expand'),
        );
        await tester.ensureVisible(afterExpand);
        await tester.pumpAndSettle();
        await tester.tap(afterExpand);
        await tester.pumpAndSettle();
        expect(find.text('Four eta theta'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-context-end-label')),
          findsOneWidget,
        );
        expect(find.text('End of poem'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-context-after-expand')),
          findsNothing,
        );

        // One-click hide collapses only that side.
        final beforeHide = find.byKey(
          const ValueKey('chunk-context-before-hide'),
        );
        await tester.ensureVisible(beforeHide);
        await tester.pumpAndSettle();
        await tester.tap(beforeHide);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsNothing,
        );
        expect(find.text('Show previous'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-context-after-text')),
          findsOneWidget,
        );

        final afterHide = find.byKey(
          const ValueKey('chunk-context-after-hide'),
        );
        await tester.ensureVisible(afterHide);
        await tester.pumpAndSettle();
        await tester.tap(afterHide);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-after-text')),
          findsNothing,
        );
        expect(find.text('Show next'), findsOneWidget);
      },
    );

    testWidgets(
      'keeps full unmasked context across mode switches and voice check',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:context-modes',
          title: 'Context Modes',
          body: 'Before alpha beta\n\nTarget gamma delta\n\nAfter epsilon zeta',
        );
        final normalized = normalizeRecitationText(items.first.poemBody);
        await study.recordRecitation(
          poemKey: items.first.poemKey,
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 4, verdict: WordVerdict.wrong, heard: 'oops'),
            (tokenIndex: 5, verdict: WordVerdict.correct, heard: null),
          ],
        );
        final refreshed = await study.getChunkById(items[1].chunkId);
        final withMistake = items[1].copyFromChunk(refreshed!);
        when(() => bindings.streamText(any())).thenReturn('Target gamma delta');

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: [items[0], withMistake, items[2]],
            initialIndex: 1,
            initialDisplayMode: ChunkDisplayMode.hidden,
            recitationDriver: makeDriver(),
            recordingPlayer: _FakeRecordingPlayer(),
          ),
        );
        await tester.pumpAndSettle();

        // Expand both sides while in Hide mode.
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.pumpAndSettle();
        final afterExpand = find.byKey(
          const ValueKey('chunk-context-after-expand'),
        );
        await tester.ensureVisible(afterExpand);
        await tester.pumpAndSettle();
        await tester.tap(afterExpand);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('chunk-hidden-text')))
              .textSpan!
              .toPlainText(),
          '______ _____ _____',
        );
        expect(find.text('Before alpha beta'), findsOneWidget);
        expect(find.text('After epsilon zeta'), findsOneWidget);

        // Switch to Mistakes mode -> full poem context still visible.
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('chunk-display-mode')),
            matching: find.text('Mistakes'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Before alpha beta'), findsOneWidget);
        expect(find.text('After epsilon zeta'), findsOneWidget);

        // Switch to Reveal mode -> context still visible.
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('chunk-display-mode')),
            matching: find.text('Reveal'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Before alpha beta'), findsOneWidget);
        expect(find.text('After epsilon zeta'), findsOneWidget);

        // Voice check keeps expanded context visible.
        final checkVoice = find.byKey(
          const ValueKey('chunk-voice-search-button'),
        );
        await tester.tap(checkVoice);
        await tester.pumpAndSettle();
        expect(find.text('Before alpha beta'), findsOneWidget);
        expect(find.text('After epsilon zeta'), findsOneWidget);
        audio.controller.add(Uint8List(8));
        await tester.pumpAndSettle();
        final stopVoice = find.byKey(
          const ValueKey('chunk-voice-search-button'),
        );
        await tester.tap(stopVoice);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Before alpha beta'), findsOneWidget);
        expect(find.text('After epsilon zeta'), findsOneWidget);
      },
    );

    testWidgets(
      'resets expanded context when grading or switching embedded chunk',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:context-reset',
          title: 'Context Reset',
          body: 'First line\n\nSecond line\n\nThird line',
        );

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            initialIndex: 1,
            initialDisplayMode: ChunkDisplayMode.hidden,
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('chunk-context-after-expand')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-after-expand')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-after-text')),
          findsOneWidget,
        );

        // Grade -> advances to index 2 and resets context (switching to Hide
        // verifies context starts collapsed on the next chunk).
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('chunk-display-mode')),
            matching: find.text('Hide'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsNothing,
        );
        expect(find.text('Show previous'), findsOneWidget);

        // Embedded mode switch resets context as well.
        await pumpApp(
          tester,
          Scaffold(
            body: ReaderPage.chunkReview(
              chunks: items,
              initialIndex: 1,
              initialDisplayMode: ChunkDisplayMode.hidden,
              embedded: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-context-before-expand')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsOneWidget,
        );

        await pumpApp(
          tester,
          Scaffold(
            body: ReaderPage.chunkReview(
              chunks: items,
              initialIndex: 2,
              initialDisplayMode: ChunkDisplayMode.hidden,
              embedded: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-context-before-text')),
          findsNothing,
        );
        expect(find.text('Show previous'), findsOneWidget);
      },
    );

    testWidgets(
      'Search / recite bar highlights revealed, mistakes, and context matches '
      'without leaking hidden chunk words',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-search',
          title: 'Chunk Search',
          body:
              'Before lantern glow\n\n'
              'Middle lantern light lantern\n\n'
              'After lantern dusk',
        );
        final src = items[1];
        final middle = StudyChunkItem(
          chunkId: src.chunkId,
          poemId: src.poemId,
          poemKey: src.poemKey,
          poemTitle: src.poemTitle,
          authorNames: src.authorNames,
          language: src.language,
          poemBody: src.poemBody,
          chunkIndex: src.chunkIndex,
          startToken: src.startToken,
          endToken: src.endToken,
          startLine: src.startLine,
          endLine: src.endLine,
          excerpt: src.excerpt,
          status: StudyChunkStatus.mistake,
          wrongWordsCount: 1,
          totalWordsCount: src.totalWordsCount,
          lastScore: 0.67,
          mistakes: const <SavedWordMistake>[
            (tokenIndex: 4, heard: 'candle'),
          ],
        );

        await pumpApp(
          tester,
          Scaffold(
            body: ReaderPage.chunkReview(
              chunks: [middle],
              recitationDriver: makeDriver(),
              embedded: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chunk-search-input')),
          findsOneWidget,
        );
        expect(find.text('Search / recite'), findsOneWidget);

        // Ctrl+F focuses the search bar.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        // Search always spans the entire poem (before + chunk(2) + after = 4).
        await tester.enterText(
          find.byKey(const ValueKey('chunk-search-input')),
          'lantern',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-search-count')),
          findsOneWidget,
        );
        expect(find.text('1/4'), findsOneWidget);

        // Enter (onSubmitted) advances match, Shift+Enter goes back.
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('2/4'), findsOneWidget);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(find.text('1/4'), findsOneWidget);

        // Escape unfocuses the search bar.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // Switching to Hide while a search query is active keeps full poem
        // matches temporarily revealed.
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        expect(find.text('1/4'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-full-before-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-full-after-text')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('chunk-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('2/4'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('3/4'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('4/4'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('chunk-search-prev')));
        await tester.pumpAndSettle();
        expect(find.text('3/4'), findsOneWidget);

        // Clearing search restores collapsed Hide mode concealment.
        await tester.tap(find.byKey(const ValueKey('chunk-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-search-count')), findsNothing);
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-full-before-text')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-before-expand')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'cancelling voice dock aborts without saving result or loading player',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-cancel',
          title: 'Chunk Cancel',
          body: 'Alpha beta gamma',
        );
        final player = _FakeRecordingPlayer();
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            recitationDriver: makeDriver(),
            recordingPlayer: player,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-search-silence-progress')),
          findsNothing,
        );

        audio.controller.add(Uint8List(16000));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(find.byKey(const ValueKey('chunk-voice-result')), findsNothing);
        expect(player.loaded, isEmpty);

        // Tapping the search bar mic button while listening stops and
        // evaluates.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsOneWidget,
        );

        // Error state retry button restarts voice check.
        audio.permission = false;
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-search-retry')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.permission = true;
        await tester.tap(find.byKey(const ValueKey('voice-search-retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'cancelling active speech model download from search bar clears dock',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-dl-cancel',
          title: 'Download Cancel',
          body: 'Alpha beta gamma',
        );
        final resources = _MockResourceRepository();
        final states = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(states.close);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => states.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.cancel(any())).thenAnswer((invocation) {
          final id = invocation.positionalArguments.first as String;
          if (!installCompleter.isCompleted) {
            installCompleter.completeError(InstallCanceledException(id));
          }
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage.chunkReview(chunks: items),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('voice-search-prepare-progress')),
          findsOneWidget,
        );

        // Cancel via search bar button while downloading.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        verify(() => resources.cancel(any())).called(1);
      },
    );

    testWidgets(
      'external speech model download cancellation clears dock progress',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-dl-ext-cancel',
          title: 'External Download Cancel',
          body: 'Alpha beta gamma',
        );
        final resources = _MockResourceRepository();
        final states = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(states.close);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => states.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(value: poetry),
              RepositoryProvider.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage.chunkReview(chunks: items),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('voice-search-prepare-progress')),
          findsOneWidget,
        );

        installCompleter.completeError(
          const InstallCanceledException('ext-cancel'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(find.byKey(const ValueKey('chunk-voice-error')), findsNothing);
      },
    );

    testWidgets(
      'clean voice take on mistake chunk switches mode to revealed without '
      'SegmentedButton crash',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final normalized = normalizeRecitationText(poem.body);
        await study.recordRecitation(
          poemKey: poem.poemKey,
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'oops'),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
        );
        final rows = await study.chunksForPoem(poem.poemKey);
        final first = rows.first;
        final item = StudyChunkItem(
          chunkId: first.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: first.chunkIndex,
          startToken: first.startToken,
          endToken: first.endToken,
          startLine: first.startLine,
          endLine: first.endLine,
          excerpt: first.excerpt,
          status: StudyChunkStatus.fromValue(first.status),
          wrongWordsCount: first.wrongWordsCount,
          totalWordsCount: first.totalWordsCount,
          lastScore: first.lastScore,
          mistakes: decodeMistakesJson(first.lastMistakesJson),
        );
        final driver = makeDriver();
        addTearDown(driver.dispose);
        final player = _FakeRecordingPlayer();
        when(
          () => bindings.streamText(any()),
        ).thenReturn(
          poem.body.split('\n\n').first,
        );

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: [item],
            recitationDriver: driver,
            recordingPlayer: player,
            autoStopGraceDuration: const Duration(seconds: 10),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        audio.controller.add(Uint8List(320));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), equals(null));
        expect(find.byKey(const ValueKey('chunk-revealed-text')), findsOne);
      },
    );

    testWidgets(
      'author tap while listening stops mic and clears listening dock',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final rows = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final first = rows.first;
        final item = StudyChunkItem(
          chunkId: first.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: first.chunkIndex,
          startToken: first.startToken,
          endToken: first.endToken,
          startLine: first.startLine,
          endLine: first.endLine,
          excerpt: first.excerpt,
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: first.totalWordsCount,
          lastScore: 0,
          mistakes: const [],
        );
        String? tapped;
        final driver = makeDriver();
        addTearDown(driver.dispose);

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: [item],
            recitationDriver: driver,
            recordingPlayer: _FakeRecordingPlayer(),
            onAuthorTap: (a) => tapped = a,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isTrue);

        await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();

        expect(tapped, 'Test Poet');
        expect(driver.isListening, isFalse);
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
      },
    );

    testWidgets(
      'search match counter clamps when switching to hidden mode',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final rows = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final first = rows.first;
        final item = StudyChunkItem(
          chunkId: first.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: first.chunkIndex,
          startToken: first.startToken,
          endToken: first.endToken,
          startLine: first.startLine,
          endLine: first.endLine,
          excerpt: first.excerpt,
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: first.totalWordsCount,
          lastScore: 0,
          mistakes: const [],
        );
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: [item],
            initialDisplayMode: ChunkDisplayMode.revealed,
            recordingPlayer: _FakeRecordingPlayer(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('chunk-search-input')),
          'a',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chunk-search-next')));
        await tester.pumpAndSettle();

        // Hide mode with an active search query keeps full-poem matches
        // temporarily revealed, then restores concealment when cleared.
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        final count = tester.widget<Text>(
          find.byKey(const ValueKey('chunk-search-count')),
        );
        expect(count.data, '2/7');
        await tester.tap(find.byKey(const ValueKey('chunk-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);
      },
    );

    testWidgets(
      'embedded ChunkReviewPage keeps undo after grading and triggers '
      'onUndone',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final rows = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final items = [
          for (final r in rows)
            StudyChunkItem(
              chunkId: r.id,
              poemId: poem.id,
              poemKey: poem.poemKey,
              poemTitle: poem.title,
              authorNames: poem.authorNames,
              language: poem.language,
              poemBody: poem.body,
              chunkIndex: r.chunkIndex,
              startToken: r.startToken,
              endToken: r.endToken,
              startLine: r.startLine,
              endLine: r.endLine,
              excerpt: r.excerpt,
              status: StudyChunkStatus.unlearned,
              wrongWordsCount: 0,
              totalWordsCount: r.totalWordsCount,
              lastScore: 0,
              mistakes: const [],
            ),
        ];
        var currentIndex = 0;
        int? undoneId;
        late StateSetter outerSetState;
        await pumpApp(
          tester,
          StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              return Scaffold(
                body: ReaderPage.chunkReview(
                  key: const ValueKey('embedded-chunk-review'),
                  chunks: items,
                  initialIndex: currentIndex,
                  embedded: true,
                  recordingPlayer: _FakeRecordingPlayer(),
                  onCompleted: () {
                    outerSetState(() => currentIndex = 1);
                  },
                  onUndone: (id) => undoneId = id,
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('chunk-undo-grade')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chunk-undo-grade')));
        await tester.pumpAndSettle();
        expect(undoneId, items.first.chunkId);
      },
    );

    testWidgets(
      'remove clears undo so deleted chunk cannot be undone',
      (tester) async {
        final poem = (await poetry.getPoemByKey('test:two-stanzas'))!;
        final rows = await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        final items = [
          for (final r in rows)
            StudyChunkItem(
              chunkId: r.id,
              poemId: poem.id,
              poemKey: poem.poemKey,
              poemTitle: poem.title,
              authorNames: poem.authorNames,
              language: poem.language,
              poemBody: poem.body,
              chunkIndex: r.chunkIndex,
              startToken: r.startToken,
              endToken: r.endToken,
              startLine: r.startLine,
              endLine: r.endLine,
              excerpt: r.excerpt,
              status: StudyChunkStatus.unlearned,
              wrongWordsCount: 0,
              totalWordsCount: r.totalWordsCount,
              lastScore: 0,
              mistakes: const [],
            ),
        ];
        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            recordingPlayer: _FakeRecordingPlayer(),
          ),
        );
        await tester.pumpAndSettle();

        // Grade first chunk so undo button appears on chunk 2.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-undo-grade')), findsOneWidget);

        // Open overflow menu and remove chunk 2 -> undo cleared / pops back.
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-undo-grade')), findsNothing);
      },
    );

    testWidgets(
      'undo stops active voice listener and shorter hidden chunk disposes '
      'unused recognizers',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-undo-listening',
          title: 'Undo Listening',
          body: 'Alpha beta gamma delta\n\nSolo',
        );
        expect(items.length, 2);
        final driver = makeDriver();
        addTearDown(driver.dispose);

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            recitationDriver: driver,
            recordingPlayer: _FakeRecordingPlayer(),
          ),
        );
        await tester.pumpAndSettle();

        // Hide chunk 1 (4 hidden tokens -> 4 recognizers), then lower
        // concealment in place so unused recognizers are disposed.
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();
        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('chunk-concealment-slider')),
        );
        slider.onChanged!(0.1);
        await tester.pumpAndSettle();

        // Grade chunk 1 -> moves to chunk 2 with undo available.
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-undo-grade')), findsOneWidget);

        // Start listening on chunk 2, then tap Undo -> stops active driver.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isTrue);

        await tester.tap(find.byKey(const ValueKey('chunk-undo-grade')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isFalse);
        expect(find.text('Chunk 1 of 2'), findsOneWidget);
      },
    );

    testWidgets(
      'Hide mode reveals spoken words progressively via RecitationPoemText '
      'and supports line peeking while keeping dock closed',
      (tester) async {
        final items = await createItemsForPoem(
          poemKey: 'test:chunk-hide-live-reveal',
          title: 'Hide Live Reveal',
          body: 'Alpha beta\nGamma delta',
        );
        final driver = makeDriver();
        addTearDown(driver.dispose);

        await pumpApp(
          tester,
          ReaderPage.chunkReview(
            chunks: items,
            recitationDriver: driver,
            recordingPlayer: _FakeRecordingPlayer(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Hide'));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        final poemText = tester.widget<RecitationPoemText>(
          find.byType(RecitationPoemText),
        );
        expect(poemText.hidePending, isTrue);
        expect(poemText.deferTrailingError, isTrue);
        expect(poemText.peekedLines, isEmpty);

        // Tapping a masked line toggles peek state on RecitationPoemText.
        poemText.onTogglePeekLine?.call(0);
        await tester.pump();
        expect(
          tester
              .widget<RecitationPoemText>(find.byType(RecitationPoemText))
              .peekedLines,
          {0},
        );
        poemText.onTogglePeekLine?.call(0);
        await tester.pump();
        expect(
          tester
              .widget<RecitationPoemText>(find.byType(RecitationPoemText))
              .peekedLines,
          isEmpty,
        );

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isFalse);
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
