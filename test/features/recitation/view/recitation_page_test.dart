import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockBindings extends Mock implements TranscribeBindings {}

class _MockResourceRepository extends Mock implements ResourceRepository {}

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

/// Scripted microphone for page takes.
class FakeAudioInput implements AudioInput {
  final StreamController<Uint8List> controller = StreamController<Uint8List>();

  /// Permission answer.
  bool permission = true;

  /// Overrides start, null for the default stream behavior.
  Future<Stream<Uint8List>> Function()? startHook;

  /// Overrides stop, null for success.
  Future<void> Function()? stopHook;

  /// Pushes one PCM16 chunk into the take.
  void pushChunk(Uint8List chunk) => controller.add(chunk);

  /// Fails the take's stream with [error].
  void pushError(Object error) => controller.addError(error);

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
  late MockBindings bindings;
  late FakeAudioInput audio;
  late PoetryRepository poetry;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedDatabase(db, language: 'en');
    await db.customStatement(
      'INSERT INTO poem_passages '
      '(poem_id, start_token, end_token, search_text) '
      "VALUES (1, 0, 12, 'once upon midnight dreary while')",
    );
    await db.customStatement(
      'INSERT INTO passages_fts (rowid, search_text) '
      'SELECT id, search_text FROM poem_passages',
    );
    poetry = PoetryRepository(db);

    bindings = MockBindings();
    audio = FakeAudioInput();
    addTearDown(audio.dispose);
    registerFallbackValue(Float32List(0));
    registerFallbackValue((0, ffi.Pointer<ffi.Void>.fromAddress(0)));
    registerFallbackValue(ffi.Pointer<ffi.Void>.fromAddress(0));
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
    when(
      () => bindings.streamText(any()),
    ).thenReturn('Once upon a midnight dreary');
    when(() => bindings.tokens(any())).thenReturn(const []);
  });

  RecitationDriver openDriver() => RecitationDriver(
    modelPath: 'model.gguf',
    onTranscript: (_) {},
    audio: audio,
    openEngine: (path) => TranscribeEngine(path, open: () => bindings),
    wakeLock: const _NoopWakeLock(),
    backgroundService: const _NoopBackgroundRecitationService(),
  );

  Future<void> pumpPage(
    WidgetTester tester,
    RecitationDriver driver, {
    bool autoStart = true,
  }) {
    return tester.pumpWidget(
      RepositoryProvider.value(
        value: poetry,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: RecitationPage(driver: driver, autoStart: autoStart),
        ),
      ),
    );
  }

  /// Little-endian PCM16 bytes for [samples].
  Uint8List pcm16(int samples) {
    final bytes = Uint8List(samples * 2);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < samples; i++) {
      data.setInt16(i * 2, 1000, Endian.little);
    }
    return bytes;
  }

  group('RecitationPage', () {
    testWidgets('idle page offers the microphone', (tester) async {
      await pumpPage(tester, openDriver(), autoStart: false);
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(find.text('Recite'), findsWidgets);
      expect(find.text('Start reciting any poem aloud.'), findsOneWidget);
      expect(find.text('Ready to recite'), findsNothing);
    });

    testWidgets('auto-starts listening on open without an extra tap', (
      tester,
    ) async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      expect(find.text('Listening…'), findsOneWidget);
      expect(find.byIcon(Icons.stop), findsOneWidget);
      expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
      expect(find.text('Start reciting any poem aloud.'), findsOneWidget);
      expect(find.text('Ready to recite'), findsNothing);
    });

    testWidgets('denied permission renders instead of crashing', (
      tester,
    ) async {
      audio.permission = false;
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Microphone access is denied'),
        findsOneWidget,
      );
    });

    testWidgets('engine failure renders instead of crashing', (
      tester,
    ) async {
      when(
        () => bindings.openSession(any()),
      ).thenReturn((8, ffi.nullptr));
      when(() => bindings.statusString(any())).thenReturn('backend');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      expect(find.textContaining('backend'), findsOneWidget);
    });

    testWidgets('partial transcript leaves pending words', (tester) async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pump();
      await tester.pump();
      when(
        () => bindings.streamText(any()),
      ).thenReturn('Once upon a midnight');
      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tally-pending')), findsNothing);
      expect(find.byKey(const ValueKey('tally-skipped')), findsNothing);
      expect(find.byKey(const ValueKey('tally-substituted')), findsNothing);
      expect(find.byKey(const ValueKey('tally-correct')), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
    });

    testWidgets('a wrong word renders the wrong tally', (tester) async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      when(() => bindings.supportsRescore).thenReturn(true);
      when(() => bindings.tokens(any())).thenReturn(const [
        TimedToken(text: 'Once ', t0Ms: 0, t1Ms: 120),
        TimedToken(text: 'upon ', t0Ms: 120, t1Ms: 240),
        TimedToken(text: 'a ', t0Ms: 240, t1Ms: 320),
        TimedToken(text: 'banana ', t0Ms: 320, t1Ms: 560),
        TimedToken(text: 'dreary', t0Ms: 560, t1Ms: 800),
      ]);
      when(
        () => bindings.gigaamRescoreSpan(
          any(),
          t0Ms: any(named: 't0Ms'),
          t1Ms: any(named: 't1Ms'),
          expectedSpan: any(named: 'expectedSpan'),
          heardSpan: any(named: 'heardSpan'),
          leftContext: any(named: 'leftContext'),
          rightContext: any(named: 'rightContext'),
        ),
      ).thenReturn(
        const AcousticRescoreResult(
          expectedScore: -4,
          heardScore: -1,
          deltaScore: -3,
          expectedMinTokenLogp: -4.5,
          heardMinTokenLogp: -0.5,
          expectedTokenCount: 1,
          heardTokenCount: 1,
          frameCount: 6,
        ),
      );
      await pumpPage(tester, driver);
      await tester.pump();
      await tester.pump();
      when(
        () => bindings.streamText(any()),
      ).thenReturn('Once upon a banana dreary');
      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tally-substituted')), findsOneWidget);
      verify(
        () => bindings.gigaamRescoreSpan(
          any(),
          t0Ms: any(named: 't0Ms'),
          t1Ms: any(named: 't1Ms'),
          expectedSpan: 'midnight',
          heardSpan: 'banana',
          leftContext: any(named: 'leftContext'),
          rightContext: any(named: 'rightContext'),
        ),
      ).called(1);
    });

    testWidgets(
      'defers trailing partial word in summary until next word or stop',
      (tester) async {
        final driver = openDriver();
        addTearDown(driver.dispose);
        await pumpPage(tester, driver);
        await tester.pump();
        await tester.pump();

        // Trailing half-recognized word is deferred in both poem body and
        // summary header while listening.
        when(
          () => bindings.streamText(any()),
        ).thenReturn('Once upon a mid');
        audio.pushChunk(pcm16(1600));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tally-substituted')), findsNothing);
        expect(find.text('100%'), findsOneWidget);
        expect(find.byKey(const ValueKey('heard-3')), findsNothing);

        // Once another word arrives after a mistake, both update.
        when(
          () => bindings.streamText(any()),
        ).thenReturn('Once upon a banana mid');
        audio.pushChunk(pcm16(1600));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tally-substituted')), findsOneWidget);
        expect(find.text('75%'), findsOneWidget);
        expect(find.byKey(const ValueKey('heard-4')), findsNothing);

        // Stopping finalizes recognition so the trailing word is reported.
        await tester.tap(find.byIcon(Icons.stop));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tally-substituted')), findsOneWidget);
        expect(find.text('60%'), findsOneWidget);
        expect(find.byKey(const ValueKey('heard-4')), findsOneWidget);
      },
    );

    testWidgets('a take locates the poem and reports feedback', (
      tester,
    ) async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      expect(find.text('Listening…'), findsOneWidget);

      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      expect(find.textContaining('midnight dreary'), findsOneWidget);
      expect(find.textContaining('The Raven'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.stop));
      // The stop chain drains on real event-loop turns (subscription
      // cancel, recorder stop) that settle does not await.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.mic), findsOneWidget);
    });

    testWidgets('final transcript emitted on stop stays visible', (
      tester,
    ) async {
      // Simulate a streaming model that buffers until finalize(): empty
      // while listening, then returns the full transcript when stopped.
      var finalized = false;
      when(() => bindings.streamFinalize(any())).thenAnswer((_) {
        finalized = true;
        return 0;
      });
      when(
        () => bindings.streamText(any()),
      ).thenAnswer((_) => finalized ? 'Once upon a midnight dreary' : '');

      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();

      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      expect(find.textContaining('midnight dreary'), findsNothing);

      await tester.tap(find.byIcon(Icons.stop));
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(find.textContaining('midnight dreary'), findsOneWidget);
      expect(find.textContaining('The Raven'), findsOneWidget);
    });

    testWidgets('unexpected start failure renders and recovers', (
      tester,
    ) async {
      audio.startHook = () => throw StateError('mic gone');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      // A platform fault renders like the known cases, and the page is
      // idle enough to retry.
      expect(find.textContaining('mic gone'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsOneWidget);

      audio.startHook = null;
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      expect(find.text('Listening…'), findsOneWidget);
    });

    testWidgets('mid-take engine failure surfaces and ends the take', (
      tester,
    ) async {
      when(
        () => bindings.streamFeed(any(), any()),
      ).thenThrow(const TranscribeEngineException('overrun fault'));
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      audio.pushChunk(pcm16(1600));
      // The teardown chain (subscription cancel, recorder stop) drains
      // on real event-loop turns that settle does not await.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('overrun fault'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(driver.isListening, isFalse);
    });

    testWidgets('microphone stream error surfaces', (tester) async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      expect(find.text('Listening…'), findsOneWidget);
      audio.pushError(StateError('mic died'));
      // Same real-turn drain as above: the error teardown cancels the
      // subscription before reporting.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('mic died'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsOneWidget);
    });

    testWidgets('stop failure renders and keeps the attempt', (
      tester,
    ) async {
      audio.stopHook = () => throw StateError('stop stuck');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      expect(find.textContaining('midnight dreary'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.stop));
      // The failing stop still drains subscription cancel first.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('stop stuck'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsOneWidget);
      // The attempt stays visible even though stopping failed.
      expect(find.textContaining('midnight dreary'), findsOneWidget);
    });

    testWidgets('silent engine keeps listening without crashing', (
      tester,
    ) async {
      when(() => bindings.streamText(any())).thenReturn('');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();
      // No speech recognized is not an error: the take stays open and
      // no failure renders.
      expect(find.text('Listening…'), findsOneWidget);
      expect(find.byIcon(Icons.stop), findsOneWidget);
      await tester.tap(find.byIcon(Icons.stop));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.mic), findsOneWidget);
    });

    testWidgets(
      'displays located multi-line poem with author and inline errors',
      (tester) async {
        final ruDb = AppDatabase(NativeDatabase.memory());
        addTearDown(ruDb.close);
        await seedDatabase(ruDb, language: 'ru');
        await ruDb.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (5, 0, 8, 'я помню чудное мгновенье передо мной явилась ты')",
        );
        await ruDb.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );
        poetry = PoetryRepository(ruDb);

        when(() => bindings.streamText(any())).thenReturn(
          'Я помню странное мгновенье передо явилась ты',
        );
        final driver = openDriver();
        addTearDown(driver.dispose);
        await pumpPage(tester, driver);
        await tester.pumpAndSettle();
        audio.pushChunk(pcm16(1600));
        await tester.pumpAndSettle();

        // Poem header matches ReaderPage: title + author.
        expect(find.text('Я помню чудное мгновенье'), findsOneWidget);
        expect(find.text('Александр Пушкин'), findsOneWidget);

        // Original line break and punctuation render in the poem body.
        expect(
          find.byKey(const ValueKey('recitation-poem-body')),
          findsOneWidget,
        );
        expect(
          find.textContaining('мгновенье:\nПередо'),
          findsOneWidget,
        );

        // Substituted word ('странное' for 'чудное') renders inline.
        expect(find.text('странное'), findsOneWidget);
        expect(find.byKey(const ValueKey('heard-2')), findsOneWidget);

        // Skipped word ('мной') is highlighted inline with a dashed underline.
        final poemText = tester.widget<Text>(
          find.byKey(const ValueKey('recitation-poem-body')),
        );
        final spans = (poemText.textSpan! as TextSpan).children!
            .whereType<TextSpan>();
        final skipped = spans.firstWhere((span) => span.text == 'мной');
        expect(skipped.style?.decorationStyle, TextDecorationStyle.dashed);
      },
    );

    testWidgets('shows live transcript text before a poem is located', (
      tester,
    ) async {
      when(() => bindings.streamText(any())).thenReturn('Once upon');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await pumpPage(tester, driver);
      await tester.pumpAndSettle();
      audio.pushChunk(pcm16(1600));
      await tester.pumpAndSettle();

      expect(find.text('Once upon'), findsOneWidget);
      expect(find.byKey(const ValueKey('recitation-poem-body')), findsNothing);
    });

    testWidgets(
      'leaving page during delayed offline finalization does not throw',
      (tester) async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        final finalizeGate = Completer<String>();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          openEngine: (path) => TranscribeEngine(
            path,
            open: () => bindings,
            runOffline: (session, pcm) => finalizeGate.future,
          ),
          wakeLock: const _NoopWakeLock(),
          backgroundService: const _NoopBackgroundRecitationService(),
        );
        addTearDown(driver.dispose);

        await pumpPage(tester, driver);
        await tester.pump();
        await tester.pump();
        audio.pushChunk(pcm16(1600));
        await tester.pump();

        // Trigger stop while offline inference stays pending, then unmount
        // the page (closing the cubit and disposing the driver).
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pump();
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();

        finalizeGate.complete('Once upon a midnight dreary');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        expect(tester.takeException(), null);
        verify(() => bindings.freeSession(any())).called(1);
      },
    );

    testWidgets(
      'shows prepare progress bar and live audio level meter on RecitationPage',
      (tester) async {
        final driver = openDriver();
        addTearDown(driver.dispose);

        await pumpPage(tester, driver);
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(
          find.byKey(const ValueKey('recitation-audio-level')),
          findsOneWidget,
        );

        // Emit prepare progress snapshots directly through driver callbacks.
        driver.onPrepareProgress?.call(
          const TranscribePrepareProgress(
            stage: TranscribePrepareStage.loading,
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsOneWidget,
        );
        expect(find.text('Loading speech model…'), findsOneWidget);

        driver.onPrepareProgress?.call(
          const TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
          ),
        );
        await tester.pump();
        expect(find.text('Downloading speech model…'), findsOneWidget);

        driver.onPrepareProgress?.call(
          const TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: 10 * 1024 * 1024,
            totalBytes: 32 * 1024 * 1024,
          ),
        );
        await tester.pump();
        expect(find.text('Downloading speech model…'), findsOneWidget);
        expect(find.text('10 of 32 MB'), findsOneWidget);
        final progressBar = tester.widget<LinearProgressIndicator>(
          find.descendant(
            of: find.byKey(const ValueKey('recitation-prepare-progress')),
            matching: find.byType(LinearProgressIndicator),
          ),
        );
        expect(progressBar.value, closeTo(10 / 32, 0.001));

        // Clear prepare progress and confirm audio level meter updates.
        driver.onPrepareProgress?.call(null);
        await tester.pump();
        driver.onAudioLevel?.call(0.6);
        await tester.pump();
        final levelWave = tester.widget<VoiceWaveform>(
          find.byKey(const ValueKey('recitation-audio-level')),
        );
        expect(levelWave.audioLevel.value, closeTo(0.6, 0.001));

        // Mid-take error resets audio level and prepare progress cleanly.
        driver.onError(const TranscribeEngineException('mic lost'));
        await tester.pump();
        expect(find.textContaining('mic lost'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'refreshes sliding-window vocabulary as reading frontier advances',
      (tester) async {
        final words = List<String>.generate(300, (i) => 'слово$i');
        final body = words.join(' ');
        final capturedVocabularies = <List<String>>[];
        final driver = _RecordingVocabDriver(
          onVocab: capturedVocabularies.add,
          audio: audio,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RepositoryProvider<PoetryRepository>.value(
              value: poetry,
              child: RecitationPage(
                driver: driver,
                target: RecitationTarget(
                  poemId: 99,
                  poemKey: 'onegin-ch1',
                  poemTitle: 'Евгений Онегин',
                  poemBody: body,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Initial window starts at 0..96.
        expect(capturedVocabularies, isNotEmpty);
        expect(capturedVocabularies.last, contains('слово0'));
        expect(capturedVocabularies.last, contains('слово0 слово1'));
        expect(capturedVocabularies.last, isNot(contains('слово120')));

        final beforeRefresh = capturedVocabularies.length;

        // Advance frontier to token 80 (>= 20 tokens past initial frontier 0).
        // Window moves to [64, 176), near window to [72, 124).
        await driver.onTranscript(words.sublist(0, 81).join(' '));
        await tester.pump();
        expect(capturedVocabularies.length, greaterThan(beforeRefresh));
        expect(capturedVocabularies.last, contains('слово160'));
        expect(capturedVocabularies.last, contains('слово80 слово81'));
        expect(capturedVocabularies.last, isNot(contains('слово150 слово151')));
        expect(capturedVocabularies.last, isNot(contains('слово10')));
      },
    );

    testWidgets(
      'shows playback bar after stop, supports play/pause/seek, clears on '
      'restart, and disposes player on close',
      (tester) async {
        final driver = openDriver();
        final player = _FakeRecordingPlayer();
        addTearDown(driver.dispose);

        await tester.pumpWidget(
          RepositoryProvider.value(
            value: poetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(driver: driver, player: player),
            ),
          ),
        );
        await tester.pumpAndSettle();
        audio.pushChunk(pcm16(16000));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsNothing,
        );

        await tester.tap(find.byIcon(Icons.stop));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpAndSettle();

        expect(player.loaded.single.pcm16Bytes.length, 32000);
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('recitation-playback-toggle')),
        );
        await tester.pump();
        expect(player.plays, 1);
        await tester.tap(
          find.byKey(const ValueKey('recitation-playback-toggle')),
        );
        await tester.pump();
        expect(player.pauses, 1);

        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('recitation-playback-slider')),
        );
        slider.onChangeEnd!(500);
        await tester.pump();
        expect(player.seeks, [const Duration(milliseconds: 500)]);

        // Starting another take clears the playback bar.
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pumpAndSettle();
        expect(player.clears, greaterThanOrEqualTo(2));
        expect(
          find.byKey(const ValueKey('recitation-playback-bar')),
          findsNothing,
        );

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        expect(player.disposed, isTrue);
      },
    );

    testWidgets(
      'auto-transitions across two poems without stopping, resets ASR biasing, '
      'persists both to StudyRepository, and shows expandable history',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        await db.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (1, 0, 5, 'once upon midnight dreary')",
        );
        await db.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (2, 0, 8, 'it was many and year ago')",
        );
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );
        final multiPoetry = PoetryRepository(db);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);

        final vocabCalls = <List<String>>[];
        final driver = _RecordingVocabDriver(
          onVocab: vocabCalls.add,
          audio: audio,
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multiPoetry),
              RepositoryProvider<StudyRepository>.value(value: studyRepo),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(driver: driver),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Recite Poem 1 ("The Raven").
        await driver.onTranscript('Once upon a midnight dreary');
        await tester.pumpAndSettle();
        expect(find.text('The Raven'), findsOneWidget);
        expect(vocabCalls.last, contains('midnight'));

        // Start trailing into Poem 2 (2 words) -> clears biasing.
        await driver.onTranscript('Once upon a midnight dreary It was');
        await tester.pumpAndSettle();
        expect(vocabCalls.last, isEmpty);

        // 3+ words of Poem 2 ("Annabel Lee") -> auto-transitions.
        await driver.onTranscript(
          'Once upon a midnight dreary It was many and many a year ago',
        );
        await tester.pumpAndSettle();
        expect(find.text('Annabel Lee'), findsOneWidget);
        expect(vocabCalls.last, contains('many'));
        final completedSection = find.byKey(
          const ValueKey('recitation-completed-section'),
        );
        await tester.scrollUntilVisible(
          completedSection,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(completedSection, findsOneWidget);
        expect(find.text('1 poem recited'), findsOneWidget);

        // Expand completed Poem 1 card and check feedback + text.
        final card = find.byKey(const ValueKey('completed-recitation-0'));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.textContaining('midnight dreary'), findsOneWidget);

        // Stop -> persists Poem 2 too and renders multi-poem saved banner.
        await tester.tap(find.byIcon(Icons.stop));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();

        expect(await studyRepo.isStudyingPoem('poetree:en:raven'), isTrue);
        expect(
          await studyRepo.isStudyingPoem('poetree:en:annabel-lee'),
          isTrue,
        );
        await tester.drag(find.byType(ListView), const Offset(0, 600));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Saved 2 poems · 2 chunks mastered'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'manual Next poem commits poem 1, clears biasing, shows prompt, '
      'and supports mistakes banner and responsive layouts',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        await db.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (1, 0, 5, 'once upon midnight dreary')",
        );
        await db.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (2, 0, 8, 'it was many and year ago')",
        );
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );
        final multiPoetry = PoetryRepository(db);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);

        final vocabCalls = <List<String>>[];
        final driver = _RecordingVocabDriver(
          onVocab: vocabCalls.add,
          audio: audio,
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multiPoetry),
              RepositoryProvider<StudyRepository>.value(value: studyRepo),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
                child: RecitationPage(driver: driver),
              ),
            ),
          ),
        );

        // Mobile narrow layout with 1.5x text scale.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-next-poem')),
          findsNothing,
        );

        // Recite Poem 1 with a substitution mistake for mistakes banner.
        await driver.onTranscript('Once upon a banana dreary');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-next-poem')),
          findsOneWidget,
        );

        // Tap manual "Next poem" while keeping recording active.
        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isTrue);
        expect(vocabCalls.last, isEmpty);
        expect(
          find.byKey(const ValueKey('recitation-next-poem-prompt')),
          findsOneWidget,
        );
        expect(find.text('Listening for next poem…'), findsOneWidget);
        expect(find.text('1 poem recited'), findsOneWidget);

        // Recite Poem 2, then stop right after advancing to a 3rd poem slot.
        await driver.onTranscript(
          'Once upon a banana dreary It was many and many a year ago',
        );
        await tester.pumpAndSettle();
        expect(find.text('Annabel Lee'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        expect(find.text('2 poems recited'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.stop));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('recitation-next-poem-prompt')),
          findsNothing,
        );
        expect(
          find.textContaining('Saved 2 poems · 1 chunks with mistakes'),
          findsOneWidget,
        );
        expect(tester.takeException(), null);

        // Switch to Desktop width (>= 840) to verify no layout overflow.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpAndSettle();
        expect(tester.takeException(), null);
      },
    );

    testWidgets('hides Next poem button in targeted recitation mode', (
      tester,
    ) async {
      final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);
      await tester.pumpWidget(
        RepositoryProvider<PoetryRepository>.value(
          value: poetry,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RecitationPage(
              driver: driver,
              target: const RecitationTarget(
                poemId: 1,
                poemKey: 'poetree:en:raven',
                poemTitle: 'The Raven',
                poemBody: 'Once upon a midnight dreary',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await driver.onTranscript('Once upon a midnight dreary');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('recitation-next-poem')), findsNothing);
    });

    testWidgets(
      'masks upcoming lines in targeted mode and supports tap-to-peek lines',
      (tester) async {
        final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);
        await tester.pumpWidget(
          RepositoryProvider<PoetryRepository>.value(
            value: poetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                driver: driver,
                target: const RecitationTarget(
                  poemId: 1,
                  poemKey: 'poetree:en:raven',
                  poemTitle: 'The Raven',
                  poemBody: 'Once upon\na midnight\ndreary night',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript('Once');
        await tester.pumpAndSettle();

        expect(find.text('The Raven'), findsOneWidget);
        expect(find.byIcon(Icons.menu_book_outlined), findsNothing);
        expect(
          find.byKey(const ValueKey('recitation-peek-line')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('recitation-read-aloud-toggle')),
          findsNothing,
        );
        String bodyText() => tester
            .widget<Text>(find.byKey(const ValueKey('recitation-poem-body')))
            .textSpan!
            .toPlainText();
        List<TapGestureRecognizer> lineRecognizers() {
          final root =
              tester
                      .widget<Text>(
                        find.byKey(const ValueKey('recitation-poem-body')),
                      )
                      .textSpan!
                  as TextSpan;
          final result = <TapGestureRecognizer>[];
          for (final span in root.children!.whereType<TextSpan>()) {
            final rec = span.recognizer;
            if (rec is TapGestureRecognizer && !result.contains(rec)) {
              result.add(rec);
            }
          }
          return result;
        }

        expect(bodyText(), contains('Once'));
        expect(bodyText(), isNot(contains('upon')));
        expect(bodyText(), isNot(contains('midnight')));
        expect(bodyText(), isNot(contains('dreary')));
        expect(lineRecognizers().length, 3);

        // Tap line 0 to reveal the rest of the current line only.
        lineRecognizers()[0].onTap!();
        await tester.pumpAndSettle();
        expect(bodyText(), contains('upon'));
        expect(bodyText(), isNot(contains('midnight')));
        expect(bodyText(), isNot(contains('dreary')));

        // Tap line 2 directly while line 1 remains masked.
        lineRecognizers()[2].onTap!();
        await tester.pumpAndSettle();
        expect(bodyText(), contains('dreary'));
        expect(bodyText(), isNot(contains('midnight')));

        // Tap line 2 again to hide it back.
        lineRecognizers()[2].onTap!();
        await tester.pumpAndSettle();
        expect(bodyText(), isNot(contains('dreary')));

        // Tap line 1 to reveal it independently.
        lineRecognizers()[1].onTap!();
        await tester.pumpAndSettle();
        expect(bodyText(), contains('midnight'));
        expect(bodyText(), isNot(contains('dreary')));

        // Reciting the remaining words reveals full text and clears taps.
        await driver.onTranscript('Once upon a midnight dreary night');
        await tester.pumpAndSettle();
        expect(bodyText(), contains('dreary night'));
        expect(lineRecognizers(), isEmpty);
      },
    );

    testWidgets(
      'masks upcoming lines in free mode, resets peek on next poem, and '
      'reveals full text on stop',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        await db.customStatement(
          "UPDATE poems SET body = 'It was many\nand many a year ago' "
          'WHERE id = 2',
        );
        await db.customStatement(
          'INSERT INTO poem_passages '
          '(poem_id, start_token, end_token, search_text) '
          "VALUES (2, 0, 7, 'it was many and many a year ago')",
        );
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );
        final multiPoetry = PoetryRepository(db);
        final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);

        await tester.pumpWidget(
          RepositoryProvider<PoetryRepository>.value(
            value: multiPoetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(driver: driver),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await driver.onTranscript('It was many');
        await tester.pumpAndSettle();

        String bodyText() => tester
            .widget<Text>(find.byKey(const ValueKey('recitation-poem-body')))
            .textSpan!
            .toPlainText();
        List<TapGestureRecognizer> lineRecognizers() {
          final root =
              tester
                      .widget<Text>(
                        find.byKey(const ValueKey('recitation-poem-body')),
                      )
                      .textSpan!
                  as TextSpan;
          final result = <TapGestureRecognizer>[];
          for (final span in root.children!.whereType<TextSpan>()) {
            final rec = span.recognizer;
            if (rec is TapGestureRecognizer && !result.contains(rec)) {
              result.add(rec);
            }
          }
          return result;
        }

        expect(bodyText(), contains('It was many'));
        expect(bodyText(), isNot(contains('year ago')));
        expect(
          find.byKey(const ValueKey('recitation-peek-line')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('recitation-read-aloud-toggle')),
          findsNothing,
        );
        expect(lineRecognizers().length, 1);

        // Tap line 1 to reveal it while still listening.
        lineRecognizers().single.onTap!();
        await tester.pumpAndSettle();
        expect(bodyText(), contains('year ago'));

        // Next poem resets peek so the newly located poem starts masked again.
        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.pumpAndSettle();
        await driver.onTranscript('It was many It was many');
        await tester.pumpAndSettle();
        expect(bodyText(), isNot(contains('year ago')));

        // Stopping reveals the full poem text and clears line recognizers.
        await tester.tap(find.byIcon(Icons.stop));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        expect(bodyText(), contains('year ago'));
        expect(lineRecognizers(), isEmpty);
      },
    );

    testWidgets(
      'unmounting while driver.start() is pending does not throw',
      (tester) async {
        final gate = Completer<Stream<Uint8List>>();
        audio.startHook = () => gate.future;
        final driver = openDriver();
        addTearDown(driver.dispose);

        await pumpPage(tester, driver);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsOneWidget,
        );

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();

        final controller = StreamController<Uint8List>.broadcast();
        addTearDown(controller.close);
        gate.complete(controller.stream);
        await tester.pump();
        expect(tester.takeException(), null);
      },
    );

    testWidgets(
      'unmounting while player.clear() is pending does not throw',
      (tester) async {
        final clearGate = Completer<void>();
        final player = _FakeRecordingPlayer(clearGate: clearGate);
        final driver = openDriver();
        addTearDown(driver.dispose);

        await tester.pumpWidget(
          RepositoryProvider.value(
            value: poetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(driver: driver, player: player),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        clearGate.complete();
        await tester.pump();
        expect(tester.takeException(), null);
        expect(driver.isListening, isFalse);
      },
    );

    testWidgets(
      'switching language while auto-starting restarts on the new driver',
      (tester) async {
        final resources = _MockResourceRepository();
        final modelFile = File('/tmp/nonexistent-model');
        when(() => resources.modelFile(any())).thenReturn(modelFile);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        final clearGate = Completer<void>();
        final player = _FakeRecordingPlayer(clearGate: clearGate);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(null, const {
                  'ru': russianSpeechModelId,
                  'en': defaultSpeechModelId,
                }),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                availableLanguages: const ['ru', 'en'],
                player: player,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
        clearGate.complete();
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('recitation-lang-en')),
          findsOneWidget,
        );
        expect(tester.takeException(), null);
      },
    );

    testWidgets(
      'downloads missing speech model on demand before starting',
      (tester) async {
        registerFallbackValue(lockedSpeechModels.first);
        final resources = _MockResourceRepository();
        final modelFile = File('/tmp/nonexistent-model');
        final statesController = StreamController<ResourceState>.broadcast();
        addTearDown(statesController.close);
        final installGate = Completer<void>();

        when(() => resources.modelFile(any())).thenReturn(modelFile);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => statesController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer((inv) async {
          final res = inv.positionalArguments.first as LockedResource;
          statesController.add(
            ResourceState(
              id: res.id,
              phase: ResourcePhase.downloading,
              receivedBytes: 1024,
              totalBytes: res.sizeBytes,
            ),
          );
          await installGate.future;
          return modelFile;
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(language: 'ru'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump();
        installGate.complete();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();

        verify(
          () => resources.installSpeechModel(speechModelForLanguage('ru')),
        ).called(1);
        verifyNever(() => resources.installSpeechModel(sileroVadModel));
      },
    );

    testWidgets(
      'cancels download subscription when on-demand model download fails',
      (tester) async {
        registerFallbackValue(lockedSpeechModels.first);
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });
        final resources = _MockResourceRepository();
        final modelFile = File('/tmp/nonexistent-model');
        final statesController = StreamController<ResourceState>.broadcast();
        addTearDown(statesController.close);

        when(() => resources.modelFile(any())).thenReturn(modelFile);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => statesController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer((_) async {
          throw Exception('download failed');
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                autoStart: false,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(statesController.hasListener, isFalse);
        expect(
          find.byKey(const ValueKey('recitation-retry-download')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RecitationPage forwards cellular auto-download callback',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Cellular Recite',
            'author_names': 'Test Poet',
            'body': '',
            'year': '1900',
            'poemKey': 'en:cell',
            'language': 'en',
            'contentHash': '8' * 64,
            'shard_id': 'rs1',
            'body_downloaded': 0,
          },
        ]);
        await db.batchInsertPassages([
          {
            'poem_id': 1,
            'start_token': 0,
            'end_token': 10,
            'search_text': 'silent twilight stars drift over calm waters',
          },
        ]);
        await db.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
          ['silent twilight stars drift over calm waters'],
        );
        final cellPoetry = PoetryRepository(
          db,
          language: 'en',
          shardLoader: _NoopShardLoader(),
        );
        final prefs = AppPreferencesCubit(
          isWeb: false,
          targetPlatform: TargetPlatform.android,
        );
        addTearDown(prefs.close);
        await prefs.load();
        final guard = AutoDownloadGuard(
          preferences: prefs,
          checkNetwork: () async => NetworkConnectionType.cellular,
          isWeb: false,
          targetPlatform: TargetPlatform.android,
        );
        final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: cellPoetry),
              RepositoryProvider<AutoDownloadGuard>.value(value: guard),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefs,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: RecitationPage(
                  driver: driver,
                  player: _FakeRecordingPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript(
          'silent twilight stars drift over calm waters',
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(
          find.text('Auto-download is available on Wi-Fi only'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping author link while listening stops mic and exits listening UI',
      (tester) async {
        String? tappedAuthor;
        final driver = openDriver();
        addTearDown(driver.dispose);
        await tester.pumpWidget(
          RepositoryProvider<PoetryRepository>.value(
            value: poetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                driver: driver,
                player: _FakeRecordingPlayer(),
                onAuthorTap: (author) => tappedAuthor = author,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        when(
          () => bindings.streamText(any()),
        ).thenReturn('Once upon a midnight');
        audio.pushChunk(pcm16(1600));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.stop), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('recitation-located-author-link')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();

        expect(tappedAuthor, isA<String>());
        expect(driver.isListening, isFalse);
        expect(find.byIcon(Icons.mic), findsOneWidget);
        expect(find.byIcon(Icons.stop), findsNothing);
      },
    );

    testWidgets(
      'canceling download and retrying ignores stale canceled start',
      (tester) async {
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });
        final firstInstall = Completer<File>();
        final secondInstall = Completer<File>();
        var callCount = 0;
        final resources = _MockResourceRepository();
        final statesController = StreamController<ResourceState>.broadcast();
        addTearDown(statesController.close);
        when(() => resources.states).thenAnswer((_) => statesController.stream);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.modelFile(any())).thenReturn(File('/tmp/m.gguf'));
        when(() => resources.cancel(any())).thenAnswer((_) {
          if (!firstInstall.isCompleted) {
            firstInstall.completeError(
              const InstallCanceledException('canceled'),
            );
          }
        });
        final ruModel = speechModelById(russianSpeechModelId)!;
        when(() => resources.installSpeechModel(ruModel)).thenAnswer((_) {
          callCount++;
          return callCount == 1 ? firstInstall.future : secondInstall.future;
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                autoStart: false,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First start triggers download confirmation dialog.
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Cancel download while firstInstall is still pending.
        await tester.tap(
          find.byKey(const ValueKey('recitation-download-cancel')),
        );
        await tester.pumpAndSettle();

        // Immediately retry; second start enters downloading state.
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsOneWidget,
        );

        // Now let the first canceled future finish; it must NOT clear the
        // second start's progress bar.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'switching language chip updates cubit language filter',
      (tester) async {
        final mockRepo = _MockPoetryRepo();
        final seen = <String?>[];
        when(
          () => mockRepo.findCandidatePassages(
            any(),
            language: any(named: 'language'),
          ),
        ).thenAnswer((inv) async {
          seen.add(inv.namedArguments[#language] as String?);
          return const [];
        });
        when(
          () => mockRepo.onPoemsDownloaded,
        ).thenAnswer((_) => const Stream<Set<String>>.empty());

        final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: mockRepo),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: SelectedSpeechModel(null, const {
                  'ru': russianSpeechModelId,
                  'en': defaultSpeechModelId,
                }),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                availableLanguages: const ['ru', 'en'],
                driver: driver,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('recitation-lang-en')));
        await tester.pumpAndSettle();
        await driver.onTranscript('once upon a midnight');
        await tester.pump();
        expect(seen, contains('en'));
      },
    );

    testWidgets(
      'external InstallCanceledException clears prepare progress and stops '
      'listening',
      (tester) async {
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });
        final resources = _MockResourceRepository();
        final statesController = StreamController<ResourceState>.broadcast();
        addTearDown(statesController.close);
        when(() => resources.states).thenAnswer((_) => statesController.stream);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.modelFile(any())).thenReturn(File('/tmp/m.gguf'));
        final ruModel = speechModelById(russianSpeechModelId)!;
        when(() => resources.installSpeechModel(ruModel)).thenAnswer(
          (_) async => throw const InstallCanceledException('external'),
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'ru',
                autoStart: false,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.mic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('voice-download-confirm')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('recitation-prepare-progress')),
          findsNothing,
        );
        expect(find.byIcon(Icons.mic), findsOneWidget);
      },
    );

    testWidgets(
      'unifies FAB colors, hides switcher for shared-model languages, shows '
      'switcher for distinct-model languages, and cancel discards the take',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poetry = PoetryRepository(db, language: 'en');
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final audio = FakeAudioInput();
        final player = _FakeRecordingPlayer();
        final driver = _RecordingVocabDriver(onVocab: (_) {}, audio: audio);

        // Shared-model languages (ru + en on GigaAM-v4) hide the switcher.
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'en',
                availableLanguages: const ['ru', 'en'],
                driver: driver,
                player: player,
                autoStart: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('recitation-lang-ru')), findsNothing);
        expect(find.byKey(const ValueKey('recitation-lang-en')), findsNothing);

        final micFinder = find.byKey(const ValueKey('recitation-voice-button'));
        final micButtonFinder = find.descendant(
          of: micFinder,
          matching: find.byType(IconButton),
        );
        final scheme = Theme.of(tester.element(micFinder)).colorScheme;
        final idleButton = tester.widget<IconButton>(micButtonFinder);
        expect(
          idleButton.style?.backgroundColor?.resolve({}),
          scheme.primaryContainer,
        );
        expect(
          idleButton.style?.foregroundColor?.resolve({}),
          scheme.onPrimaryContainer,
        );

        // Start listening -> primary Stop button, waveform, cancel X.
        await tester.tap(micButtonFinder);
        await tester.pumpAndSettle();
        final stopButton = tester.widget<IconButton>(micButtonFinder);
        expect(
          stopButton.style?.backgroundColor?.resolve({}),
          scheme.primary,
        );
        expect(
          stopButton.style?.foregroundColor?.resolve({}),
          scheme.onPrimary,
        );
        expect(
          find.byKey(const ValueKey('recitation-audio-level')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('recitation-cancel')), findsOneWidget);

        await driver.onTranscript(
          'once upon a midnight dreary while I pondered weak and weary',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('recitation-cancel')));
        await tester.pumpAndSettle();

        expect(driver.isListening, isFalse);
        expect(player.loaded, isEmpty);
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsNothing,
        );
        expect(find.byIcon(Icons.mic), findsOneWidget);

        // Distinct-model languages (ru + fr) show the switcher.
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                key: const ValueKey('distinct-models'),
                language: 'ru',
                availableLanguages: const ['ru', 'fr'],
                driver: driver,
                player: _FakeRecordingPlayer(),
                autoStart: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-lang-ru')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('recitation-lang-fr')),
          findsOneWidget,
        );
      },
    );
  });
}

class _MockPoetryRepo extends Mock implements PoetryRepository {}

class _NoopShardLoader implements CorpusShardLoader {
  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => null;
}

class _FakeRecordingPlayer implements RecordingPlayer {
  _FakeRecordingPlayer({this.clearGate});

  final Completer<void>? clearGate;
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());
  final List<RecordedAudio> loaded = [];
  final List<Duration> seeks = [];
  int plays = 0;
  int pauses = 0;
  int clears = 0;
  bool disposed = false;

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
    seeks.add(position);
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> clear() async {
    clears++;
    if (clearGate != null) {
      await clearGate!.future;
    }
    _state.value = const RecordingPlaybackState();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _state.dispose();
  }
}

class _RecordingVocabDriver extends RecitationDriver {
  _RecordingVocabDriver({
    required this.onVocab,
    required super.audio,
  }) : super(
         modelPath: 'model.gguf',
         wakeLock: const _NoopWakeLock(),
         backgroundService: const _NoopBackgroundRecitationService(),
       );

  final void Function(List<String> vocab) onVocab;
  var _active = false;

  @override
  bool get isListening => _active;

  @override
  void setVocabulary(List<String> vocabulary) {
    onVocab(vocabulary);
    super.setVocabulary(vocabulary);
  }

  @override
  Future<void> start() async {
    _active = true;
  }

  @override
  Future<void> stop() async {
    _active = false;
  }
}
