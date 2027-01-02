import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mocktail/mocktail.dart';

class MockBindings extends Mock implements TranscribeBindings {}

/// Scripted microphone: the test pushes PCM chunks by hand.
class FakeAudioInput implements AudioInput {
  /// Chunk stream under test control.
  final StreamController<Uint8List> controller = StreamController<Uint8List>();

  /// Permission answer.
  bool permission = true;

  /// Overrides stop, null for the default counting behavior.
  Future<void> Function()? stopHook;

  /// Stop call count.
  int stops = 0;

  /// Whether dispose ran.
  bool disposed = false;

  /// Pushes one PCM16 chunk into the take.
  void pushChunk(Uint8List chunk) => controller.add(chunk);

  @override
  Future<bool> ensurePermission() async => permission;

  @override
  Future<Stream<Uint8List>> startPcm16() async => controller.stream;

  @override
  Future<void> stop() async {
    stops++;
    await stopHook?.call();
  }

  @override
  void dispose() {
    disposed = true;
    unawaited(controller.close());
  }
}

void main() {
  late MockBindings bindings;
  late FakeAudioInput audio;
  late List<String> transcripts;

  setUp(() {
    bindings = MockBindings();
    audio = FakeAudioInput();
    transcripts = [];
    registerFallbackValue(ffi.Pointer<ffi.Void>.fromAddress(0));
    registerFallbackValue(Float32List(0));
    registerFallbackValue((0, ffi.Pointer<ffi.Void>.fromAddress(0)));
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
    when(() => bindings.streamText(any())).thenReturn('heard words');
    when(() => bindings.tokens(any())).thenReturn(const []);
  });

  RecitationDriver openDriver() => RecitationDriver(
    modelPath: 'model.gguf',
    onTranscript: transcripts.add,
    audio: audio,
    openEngine: (path) => TranscribeEngine(path, open: () => bindings),
  );

  /// Little-endian PCM16 bytes for [samples].
  Uint8List pcm16(List<int> samples) {
    final bytes = Uint8List(samples.length * 2);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < samples.length; i++) {
      data.setInt16(i * 2, samples[i], Endian.little);
    }
    return bytes;
  }

  group('RecitationDriver', () {
    test('chunks flow from microphone to transcript', () async {
      final driver = openDriver();
      await driver.start();
      expect(driver.isListening, isTrue);
      audio.pushChunk(pcm16([0, 32767, -32768, 1000]));
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, ['heard words']);
      verify(() => bindings.streamFeed(any(), any())).called(1);
      await driver.stop();
      expect(driver.isListening, isFalse);
      expect(transcripts.last, 'heard words');
      verify(() => bindings.streamFinalize(any())).called(1);
      await driver.dispose();
      expect(audio.disposed, isTrue);
    });

    test('unchanged interim transcripts are delivered once', () async {
      final driver = openDriver();
      addTearDown(driver.dispose);
      await driver.start();
      audio
        ..pushChunk(pcm16([1, 2, 3, 4]))
        ..pushChunk(pcm16([5, 6, 7, 8]))
        ..pushChunk(pcm16([9, 10, 11, 12]));
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, ['heard words']);

      when(() => bindings.streamText(any())).thenReturn('heard words more');
      audio.pushChunk(pcm16([13, 14, 15, 16]));
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, ['heard words', 'heard words more']);
    });

    test('stop awaits async final transcript delivery', () async {
      final delivered = Completer<void>();
      var settled = false;
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        onTranscript: (text) async {
          transcripts.add(text);
          await delivered.future;
          settled = true;
        },
        audio: audio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
      );
      addTearDown(driver.dispose);

      await driver.start();
      final stopping = driver.stop();
      await Future<void>.delayed(Duration.zero);
      // Native session stays alive while stop waits for the async listener so
      // final acoustic span rescoring can inspect encoder history before free.
      verifyNever(() => bindings.freeSession(any()));
      expect(settled, isFalse);

      delivered.complete();
      await stopping;
      verify(() => bindings.freeSession(any())).called(1);
      expect(settled, isTrue);
      expect(transcripts, ['heard words']);
    });

    test(
      'lastTokens, isFinalTranscript, and rescoreSpan stay live during final '
      'onTranscript and clear afterward',
      () async {
        const finalTokens = [
          TimedToken(text: 'heard ', t0Ms: 0, t1Ms: 200),
          TimedToken(text: 'words', t0Ms: 200, t1Ms: 440),
        ];
        const score = AcousticRescoreResult(
          expectedScore: -1,
          heardScore: -2,
          deltaScore: 1,
          expectedMinTokenLogp: -0.3,
          heardMinTokenLogp: -1.1,
          expectedTokenCount: 1,
          heardTokenCount: 1,
          frameCount: 11,
        );
        when(() => bindings.tokens(any())).thenReturn(finalTokens);
        when(() => bindings.supportsRescore).thenReturn(true);
        when(() => bindings.supportsRedecode).thenReturn(true);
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
        ).thenReturn(score);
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
        ).thenReturn('words');

        bool? sawFinal;
        List<TimedToken>? sawTokens;
        AcousticRescoreResult? sawScore;
        String? sawRedecode;
        late RecitationDriver driver;
        driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: (text) async {
            sawFinal = driver.isFinalTranscript;
            sawTokens = driver.lastTokens;
            if (driver.isFinalTranscript) {
              sawScore = await driver.rescoreSpan(
                t0Ms: 0,
                t1Ms: 440,
                leftContext: '',
                expectedSpan: 'words',
                heardSpan: 'heard',
                rightContext: '',
              );
              sawRedecode = await driver.redecodeSpan(
                t0Ms: 0,
                t1Ms: 440,
                leftContext: '',
                expectedSpan: 'words',
                rightContext: '',
              );
            }
          },
          audio: audio,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        await driver.stop();

        expect(sawFinal, isTrue);
        expect(sawTokens, finalTokens);
        expect(sawScore, score);
        expect(sawRedecode, 'words');
        expect(driver.isFinalTranscript, isFalse);
        expect(driver.lastTokens, isEmpty);
        expect(
          await driver.rescoreSpan(
            t0Ms: 0,
            t1Ms: 440,
            leftContext: '',
            expectedSpan: 'words',
            heardSpan: 'heard',
            rightContext: '',
          ),
          isNull,
        );
        expect(
          await driver.redecodeSpan(
            t0Ms: 0,
            t1Ms: 440,
            leftContext: '',
            expectedSpan: 'words',
            rightContext: '',
          ),
          isNull,
        );
      },
    );

    test(
      'concurrent stop calls share completion until final delivery',
      () async {
        final delivered = Completer<void>();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: (text) async {
            transcripts.add(text);
            await delivered.future;
          },
          audio: audio,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        var firstDone = false;
        var secondDone = false;
        final first = driver.stop().then((_) => firstDone = true);
        final second = driver.stop().then((_) => secondDone = true);
        await Future<void>.delayed(Duration.zero);

        expect(firstDone, isFalse);
        expect(secondDone, isFalse);

        delivered.complete();
        await Future.wait([first, second]);
        expect(firstDone, isTrue);
        expect(secondDone, isTrue);
        expect(transcripts, ['heard words']);
        verify(() => bindings.streamFinalize(any())).called(1);
      },
    );

    test('denied permission aborts before opening the engine', () async {
      audio.permission = false;
      final driver = openDriver();
      await expectLater(
        driver.start(),
        throwsA(isA<RecitationPermissionDenied>()),
      );
      expect(driver.isListening, isFalse);
      verifyNever(() => bindings.streamBegin(any()));
      await driver.dispose();
    });

    test('denial renders as a typed exception', () {
      expect(
        const RecitationPermissionDenied().toString(),
        'RecitationPermissionDenied()',
      );
    });

    test('default callback drops transcripts silently', () async {
      final quiet = RecitationDriver(
        modelPath: 'model.gguf',
        audio: audio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
      );
      addTearDown(quiet.dispose);
      await quiet.start();
      audio.pushChunk(pcm16([1, 2, 3, 4]));
      await Future<void>.delayed(Duration.zero);
      await quiet.stop();
    });

    test('stream errors end the chunk flow without transcripts', () async {
      final driver = openDriver();
      await driver.start();
      audio.controller.addError(Exception('mic lost'));
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, isEmpty);
      await driver.stop();
    });

    test('feed failure tears the take down and reports once', () async {
      final errors = <Object>[];
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        onTranscript: transcripts.add,
        onError: errors.add,
        audio: audio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
      );
      addTearDown(driver.dispose);
      when(
        () => bindings.streamFeed(any(), any()),
      ).thenThrow(const TranscribeEngineException('overrun fault'));
      await driver.start();
      audio
        ..pushChunk(pcm16([1, 2, 3, 4]))
        ..pushChunk(pcm16([5, 6, 7, 8]));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // The take is over: one report, no transcripts, session released,
      // recorder stopped, and no finalize on the broken engine.
      expect(driver.isListening, isFalse);
      expect(errors.single, isA<TranscribeEngineException>());
      expect(transcripts, isEmpty);
      expect(audio.stops, 1);
      verifyNever(() => bindings.streamFinalize(any()));
      verify(() => bindings.freeSession(any())).called(1);
    });

    test('microphone failure tears the take down and reports', () async {
      final errors = <Object>[];
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        onTranscript: transcripts.add,
        onError: errors.add,
        audio: audio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
      );
      addTearDown(driver.dispose);
      await driver.start();
      audio.controller.addError(Exception('mic lost'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(driver.isListening, isFalse);
      expect(errors.single, isA<Exception>());
      expect(transcripts, isEmpty);
      expect(audio.stops, 1);
      verifyNever(() => bindings.streamFinalize(any()));
      verify(() => bindings.freeSession(any())).called(1);
    });

    test(
      'unexpected microphone stream close tears the take down and reports',
      () async {
        final errors = <Object>[];
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          onError: errors.add,
          audio: audio,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);
        await driver.start();
        await audio.controller.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(driver.isListening, isFalse);
        expect(errors.single, isA<StateError>());
        expect(transcripts, isEmpty);
        expect(audio.stops, 1);
        verifyNever(() => bindings.streamFinalize(any()));
        verify(() => bindings.freeSession(any())).called(1);
      },
    );

    test('failing recorder stop still releases the session', () async {
      audio.stopHook = () => throw StateError('stop stuck');
      final driver = openDriver();
      addTearDown(driver.dispose);
      await driver.start();
      await expectLater(driver.stop(), throwsStateError);
      expect(driver.isListening, isFalse);
      // The final transcript still delivers before the session frees.
      expect(transcripts, ['heard words']);
      verify(() => bindings.streamFinalize(any())).called(1);
      verify(() => bindings.freeSession(any())).called(1);
    });

    test('stop while idle is a no-op', () async {
      final driver = openDriver();
      await driver.stop();
      verifyNever(() => bindings.streamFinalize(any()));
      await driver.dispose();
    });

    test('failed begin releases the engine', () async {
      when(() => bindings.streamBegin(any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenReturn('backend');
      final driver = openDriver();
      await expectLater(
        driver.start(),
        throwsA(isA<TranscribeEngineException>()),
      );
      verify(() => bindings.freeSession(any())).called(1);
      await driver.dispose();
    });

    test('offline-only model delivers final transcript on stop', () async {
      when(
        () => bindings.streamBegin(any()),
      ).thenReturn(TranscribeBindings.statusNotImplemented);
      when(() => bindings.run(any(), any())).thenReturn(0);
      when(() => bindings.fullText(any())).thenReturn('мороз и солнце');

      final driver = openDriver();
      addTearDown(driver.dispose);
      await driver.start();
      audio
        ..pushChunk(pcm16([0, 16384]))
        ..pushChunk(pcm16([-16384, 0]));
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, ['']);
      verifyNever(() => bindings.streamFeed(any(), any()));

      await driver.stop();
      expect(transcripts, ['', 'мороз и солнце']);
      verify(() => bindings.run(any(), any())).called(1);
      verify(() => bindings.fullText(any())).called(1);
      verify(() => bindings.freeSession(any())).called(1);
    });

    test(
      'dispose during delayed finalization suppresses final transcript',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        final finalizeGate = Completer<String>();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          audio: audio,
          openEngine: (path) => TranscribeEngine(
            path,
            open: () => bindings,
            runOffline: (session, pcm) => finalizeGate.future,
          ),
        );

        await driver.start();
        audio.pushChunk(pcm16([0, 16384]));
        await Future<void>.delayed(Duration.zero);
        expect(transcripts, ['']);

        final stopping = driver.stop();
        await Future<void>.delayed(Duration.zero);
        await driver.dispose();

        finalizeGate.complete('late transcript');
        await stopping;
        expect(transcripts, ['']);
        verify(() => bindings.freeSession(any())).called(1);
      },
    );

    test('supports a second take after stopping the first', () async {
      final firstAudio = FakeAudioInput();
      final secondAudio = FakeAudioInput();
      var startCalls = 0;
      final multiAudio = _MultiTakeAudioInput([firstAudio, secondAudio]);
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        onTranscript: transcripts.add,
        audio: multiAudio,
        openEngine: (path) {
          startCalls++;
          return TranscribeEngine(path, open: () => bindings);
        },
      );
      addTearDown(driver.dispose);

      await driver.start();
      firstAudio.pushChunk(pcm16([100, 200]));
      await Future<void>.delayed(Duration.zero);
      await driver.stop();
      expect(driver.isListening, isFalse);

      when(() => bindings.streamText(any())).thenReturn('second take');
      await driver.start();
      expect(driver.isListening, isTrue);
      secondAudio.pushChunk(pcm16([300, 400]));
      await Future<void>.delayed(Duration.zero);
      await driver.stop();

      expect(startCalls, 2);
      expect(transcripts, contains('heard words'));
      expect(transcripts.last, 'second take');
    });

    test(
      'start waits for an in-flight stop instead of dropping the second take',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        final firstAudio = FakeAudioInput();
        final secondAudio = FakeAudioInput();
        final multiAudio = _MultiTakeAudioInput([firstAudio, secondAudio]);
        final finalizeGate = Completer<String>();
        var take = 0;
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          audio: multiAudio,
          openEngine: (path) {
            take++;
            final isFirst = take == 1;
            return TranscribeEngine(
              path,
              open: () => bindings,
              runOffline: (session, pcm) =>
                  isFirst ? finalizeGate.future : Future.value('second final'),
            );
          },
        );
        addTearDown(driver.dispose);

        await driver.start();
        firstAudio.pushChunk(pcm16([100, 200]));
        await Future<void>.delayed(Duration.zero);

        final stopping = driver.stop();
        await Future<void>.delayed(Duration.zero);
        final secondStart = driver.start();
        final duplicateStart = driver.start();

        finalizeGate.complete('first final');
        await Future.wait([stopping, secondStart, duplicateStart]);

        expect(driver.isListening, isTrue);
        secondAudio.pushChunk(pcm16([300, 400]));
        await Future<void>.delayed(Duration.zero);
        await driver.stop();

        expect(take, 2);
        expect(
          transcripts,
          containsAllInOrder(['first final', 'second final']),
        );
      },
    );

    test(
      'start exits cleanly when disposed while waiting for pending stop',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        final finalizeGate = Completer<String>();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          audio: audio,
          openEngine: (path) => TranscribeEngine(
            path,
            open: () => bindings,
            runOffline: (session, pcm) => finalizeGate.future,
          ),
        );

        await driver.start();
        audio.pushChunk(pcm16([100, 200]));
        await Future<void>.delayed(Duration.zero);

        final stopping = driver.stop();
        await Future<void>.delayed(Duration.zero);
        final secondStart = driver.start();
        await driver.dispose();
        finalizeGate.completeError(StateError('stop failed'));
        await expectLater(stopping, throwsStateError);
        await secondStart;
        expect(driver.isListening, isFalse);
      },
    );

    test(
      'default engine factory forwards vadModelPath and surfaces missing lib',
      () async {
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          vadModelPath: 'silero.gguf',
          audio: audio,
        );
        addTearDown(driver.dispose);

        await expectLater(
          driver.start(),
          throwsA(isA<TranscribeEngineUnavailable>()),
        );
      },
    );

    test(
      'acquires wake lock and background service on start and releases after '
      'stop finalization',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        final finalizeGate = Completer<String>();
        final wakeLock = _FakeWakeLock();
        final backgroundService = _FakeBackgroundRecitationService();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(
            path,
            open: () => bindings,
            runOffline: (session, pcm) => finalizeGate.future,
          ),
        );
        addTearDown(driver.dispose);

        await driver.start();
        expect(wakeLock.held, isTrue);
        expect(wakeLock.acquires, 1);
        expect(backgroundService.running, isTrue);
        expect(backgroundService.starts, 1);

        audio.pushChunk(pcm16([100, 200]));
        await Future<void>.delayed(Duration.zero);

        final stopping = driver.stop();
        await Future<void>.delayed(Duration.zero);
        // Keep-awake guards stay active while offline finalization is running.
        expect(wakeLock.held, isTrue);
        expect(backgroundService.running, isTrue);

        finalizeGate.complete('final text');
        await stopping;
        expect(wakeLock.held, isFalse);
        expect(wakeLock.releases, 1);
        expect(backgroundService.running, isFalse);
        expect(backgroundService.stops, 1);
      },
    );

    test(
      'does not acquire wake lock or background service when permission denied',
      () async {
        audio.permission = false;
        final wakeLock = _FakeWakeLock();
        final backgroundService = _FakeBackgroundRecitationService();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );

        await expectLater(
          driver.start(),
          throwsA(isA<RecitationPermissionDenied>()),
        );
        expect(wakeLock.acquires, 0);
        expect(backgroundService.starts, 0);

        await driver.dispose();
        expect(wakeLock.releases, 0);
        expect(backgroundService.stops, 0);
      },
    );

    test(
      'releases wake lock and background service when start fails',
      () async {
        when(() => bindings.streamBegin(any())).thenReturn(1);
        when(() => bindings.statusString(1)).thenReturn('begin failed');
        final wakeLock = _FakeWakeLock();
        final backgroundService = _FakeBackgroundRecitationService();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await expectLater(
          driver.start(),
          throwsA(isA<TranscribeEngineException>()),
        );
        expect(wakeLock.held, isFalse);
        expect(wakeLock.releases, 1);
        expect(backgroundService.running, isFalse);
        expect(backgroundService.stops, 1);
      },
    );

    test(
      'releases wake lock and background service on mid-take error',
      () async {
        final errors = <Object>[];
        final wakeLock = _FakeWakeLock();
        final backgroundService = _FakeBackgroundRecitationService();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onError: errors.add,
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        expect(wakeLock.held, isTrue);
        expect(backgroundService.running, isTrue);

        audio.controller.addError(StateError('mic disconnected'));
        await Future<void>.delayed(Duration.zero);

        expect(errors, hasLength(1));
        expect(wakeLock.held, isFalse);
        expect(wakeLock.releases, 1);
        expect(backgroundService.running, isFalse);
        expect(backgroundService.stops, 1);
      },
    );

    test(
      'releases wake lock and background service when disposed mid-take',
      () async {
        final wakeLock = _FakeWakeLock();
        final backgroundService = _FakeBackgroundRecitationService();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );

        await driver.start();
        expect(wakeLock.held, isTrue);
        expect(backgroundService.running, isTrue);

        await driver.dispose();
        expect(wakeLock.held, isFalse);
        expect(wakeLock.releases, 1);
        expect(backgroundService.running, isFalse);
        expect(backgroundService.stops, 1);
      },
    );

    test(
      'ignores wake lock and background service failures best-effort',
      () async {
        final wakeLock = _FakeWakeLock(throwOnCall: true);
        final backgroundService = _FakeBackgroundRecitationService(
          throwOnCall: true,
        );
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          onTranscript: transcripts.add,
          audio: audio,
          wakeLock: wakeLock,
          backgroundService: backgroundService,
          openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        expect(driver.isListening, isTrue);
        audio.pushChunk(pcm16([1, 2, 3, 4]));
        await Future<void>.delayed(Duration.zero);
        expect(transcripts, ['heard words']);

        await driver.stop();
        expect(driver.isListening, isFalse);
        expect(wakeLock.acquires, 1);
        expect(wakeLock.releases, 1);
        expect(backgroundService.starts, 1);
        expect(backgroundService.stops, 1);
      },
    );

    test('reports prepare progress and RMS audio levels', () async {
      final progressEvents = <TranscribePrepareProgress?>[];
      final levels = <double>[];
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: audio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        onPrepareProgress: progressEvents.add,
        onAudioLevel: levels.add,
        wakeLock: _FakeWakeLock(),
        backgroundService: _FakeBackgroundRecitationService(),
      );
      addTearDown(driver.dispose);

      final startFuture = driver.start();
      expect(driver.isPreparing, isTrue);
      await startFuture;
      expect(driver.isPreparing, isFalse);
      expect(progressEvents.first?.stage, TranscribePrepareStage.loading);
      expect(progressEvents.last, isNull);

      audio
        ..pushChunk(Uint8List(0))
        ..pushChunk(pcm16([16384, -16384, 16384, -16384]));
      await Future<void>.delayed(Duration.zero);
      expect(levels.first, 0);
      expect(levels.last, greaterThan(0.5));

      await driver.stop();
      expect(levels.last, 0);
    });

    test('forwards engine.prepare onProgress callback', () async {
      final events = <TranscribePrepareProgress?>[];
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: audio,
        openEngine: _ProgressForwardingEngine.new,
        onPrepareProgress: events.add,
        wakeLock: _FakeWakeLock(),
        backgroundService: _FakeBackgroundRecitationService(),
      );
      addTearDown(driver.dispose);

      await driver.start();
      expect(
        events.any(
          (e) =>
              e?.stage == TranscribePrepareStage.downloading &&
              e?.receivedBytes == 512 &&
              e?.totalBytes == 1024,
        ),
        isTrue,
      );
      expect(events.last, isNull);
    });

    test('captures PCM16 chunks across stop, trims odd byte, and clears on '
        'restart and dispose', () async {
      final firstAudio = FakeAudioInput();
      final secondAudio = FakeAudioInput();
      final multiAudio = _MultiTakeAudioInput([firstAudio, secondAudio]);
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: multiAudio,
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
        wakeLock: _FakeWakeLock(),
        backgroundService: _FakeBackgroundRecitationService(),
      );

      expect(driver.lastRecording, isNull);
      await driver.start();
      firstAudio
        ..pushChunk(Uint8List.fromList([1, 2, 3]))
        ..pushChunk(Uint8List(0))
        ..pushChunk(Uint8List.fromList([4, 5]));
      await Future<void>.delayed(Duration.zero);
      await driver.stop();

      expect(driver.lastRecording, isNotNull);
      expect(
        driver.lastRecording!.pcm16Bytes,
        Uint8List.fromList([1, 2, 3, 4]),
      );

      // Starting a new take clears previous recording; empty take leaves null.
      await driver.start();
      expect(driver.lastRecording, isNull);
      await driver.stop();
      expect(driver.lastRecording, isNull);

      await driver.dispose();
      expect(driver.lastRecording, isNull);
    });

    test('preserves lastRecording when recorder stop throws and drops on '
        'mid-take error', () async {
      audio.stopHook = () => throw StateError('stop boom');
      final driver = openDriver();
      addTearDown(driver.dispose);

      await driver.start();
      audio.pushChunk(Uint8List.fromList([10, 20, 30, 40]));
      await Future<void>.delayed(Duration.zero);
      await expectLater(driver.stop(), throwsStateError);
      expect(
        driver.lastRecording?.pcm16Bytes,
        Uint8List.fromList([10, 20, 30, 40]),
      );

      // Mid-take error discards partial buffer.
      final errors = <Object>[];
      final errorReported = Completer<Object>();
      final failingAudio = FakeAudioInput();
      final failingDriver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: failingAudio,
        wakeLock: _FakeWakeLock(),
        backgroundService: _FakeBackgroundRecitationService(),
        onError: (e) {
          errors.add(e);
          if (!errorReported.isCompleted) errorReported.complete(e);
        },
        openEngine: (path) => TranscribeEngine(path, open: () => bindings),
      );
      addTearDown(failingDriver.dispose);

      await failingDriver.start();
      failingAudio.pushChunk(Uint8List.fromList([1, 2, 3, 4]));
      await Future<void>.delayed(Duration.zero);
      failingAudio.controller.addError(StateError('mic dropped'));
      await errorReported.future;
      expect(errors, hasLength(1));
      expect(failingDriver.lastRecording, isNull);
    });

    test(
      'delivers async engine onText pushes without waiting for next chunk and '
      'deduplicates polling',
      () async {
        late TranscribeEngine created;
        final delivered = <String>[];
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          wakeLock: _FakeWakeLock(),
          backgroundService: _FakeBackgroundRecitationService(),
          onTranscript: delivered.add,
          openEngine: (path) =>
              created = TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        created.onText?.call('heard words');
        expect(delivered, ['heard words']);

        // Subsequent chunk polling the same snapshot does not duplicate.
        audio.pushChunk(pcm16([1, 2, 3, 4]));
        await Future<void>.delayed(Duration.zero);
        expect(delivered, ['heard words']);

        await driver.stop();
        expect(created.onText, isNull);
        expect(created.onError, isNull);
      },
    );

    test(
      'tears down take when engine emits async onError callback',
      () async {
        late TranscribeEngine created;
        final errors = <Object>[];
        final errorReported = Completer<Object>();
        final driver = RecitationDriver(
          modelPath: 'model.gguf',
          audio: audio,
          wakeLock: _FakeWakeLock(),
          backgroundService: _FakeBackgroundRecitationService(),
          onTranscript: transcripts.add,
          onError: (e) {
            errors.add(e);
            if (!errorReported.isCompleted) errorReported.complete(e);
          },
          openEngine: (path) =>
              created = TranscribeEngine(path, open: () => bindings),
        );
        addTearDown(driver.dispose);

        await driver.start();
        created.onError?.call(const TranscribeEngineException('worker crash'));
        await errorReported.future;
        expect(driver.isListening, isFalse);
        expect(errors, hasLength(1));
        expect(errors.single.toString(), contains('worker crash'));
        expect(created.onText, isNull);
        expect(created.onError, isNull);
      },
    );
    test('dispose during ensurePermission aborts start cleanly', () async {
      final gate = Completer<bool>();
      final delayedAudio = _DelayedAudioInput(permissionGate: gate);
      final wakeLock = _FakeWakeLock();
      final bg = _FakeBackgroundRecitationService();
      var engineOpened = false;
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: delayedAudio,
        wakeLock: wakeLock,
        backgroundService: bg,
        openEngine: (path) {
          engineOpened = true;
          return _ProgressForwardingEngine(path);
        },
      );

      final startFuture = driver.start();
      await delayedAudio.permissionCalled.future;
      await driver.dispose();
      gate.complete(true);
      await startFuture;

      expect(driver.isListening, isFalse);
      expect(engineOpened, isFalse);
      expect(wakeLock.acquires, 0);
      expect(delayedAudio.disposed, isTrue);
    });

    test('dispose during engine.prepare disposes engine and releases '
        'keep-alive', () async {
      final gate = Completer<void>();
      final delayedAudio = _DelayedAudioInput();
      final wakeLock = _FakeWakeLock();
      final bg = _FakeBackgroundRecitationService();
      final engineCreated = Completer<_DelayedPrepareEngine>();
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: delayedAudio,
        wakeLock: wakeLock,
        backgroundService: bg,
        openEngine: (path) {
          final engine = _DelayedPrepareEngine(gate);
          engineCreated.complete(engine);
          return engine;
        },
      );

      final startFuture = driver.start();
      final createdEngine = await engineCreated.future;
      await createdEngine.prepareCalled.future;
      await driver.dispose();
      gate.complete();
      await startFuture;

      expect(driver.isListening, isFalse);
      expect(createdEngine.disposed, isTrue);
      expect(wakeLock.releases, 1);
      expect(bg.stops, 1);
    });

    test('dispose during startPcm16 stops audio, disposes engine, and releases '
        'keep-alive', () async {
      final gate = Completer<Stream<Uint8List>>();
      final delayedAudio = _DelayedAudioInput(startGate: gate);
      final wakeLock = _FakeWakeLock();
      final bg = _FakeBackgroundRecitationService();
      late _DelayedPrepareEngine createdEngine;
      final driver = RecitationDriver(
        modelPath: 'model.gguf',
        audio: delayedAudio,
        wakeLock: wakeLock,
        backgroundService: bg,
        openEngine: (path) => createdEngine = _DelayedPrepareEngine(
          Completer<void>()..complete(),
        ),
      );

      final startFuture = driver.start();
      await delayedAudio.startCalled.future;
      await driver.dispose();
      final controller = StreamController<Uint8List>.broadcast();
      addTearDown(controller.close);
      gate.complete(controller.stream);
      await startFuture;

      expect(driver.isListening, isFalse);
      expect(delayedAudio.stops, 1);
      expect(createdEngine.disposed, isTrue);
      expect(createdEngine.onText, isNull);
      expect(createdEngine.onError, isNull);
      expect(wakeLock.releases, 1);
      expect(bg.stops, 1);
    });
  });
}

class _DelayedAudioInput implements AudioInput {
  _DelayedAudioInput({this.permissionGate, this.startGate});

  final Completer<bool>? permissionGate;
  final Completer<Stream<Uint8List>>? startGate;
  final Completer<void> permissionCalled = Completer<void>();
  final Completer<void> startCalled = Completer<void>();
  final StreamController<Uint8List> _controller =
      StreamController<Uint8List>.broadcast();
  int stops = 0;
  bool disposed = false;

  @override
  Future<bool> ensurePermission() async {
    if (!permissionCalled.isCompleted) permissionCalled.complete();
    return permissionGate != null ? permissionGate!.future : true;
  }

  @override
  Future<Stream<Uint8List>> startPcm16() async {
    if (!startCalled.isCompleted) startCalled.complete();
    return startGate != null ? startGate!.future : _controller.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  void dispose() {
    disposed = true;
    unawaited(_controller.close());
  }
}

class _DelayedPrepareEngine extends Fake implements TranscribeEngine {
  _DelayedPrepareEngine(this._prepareGate);

  final Completer<void> _prepareGate;
  final Completer<void> prepareCalled = Completer<void>();
  bool disposed = false;

  @override
  void Function(String text)? onText;

  @override
  void Function(Object error)? onError;

  @override
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) {
    if (!prepareCalled.isCompleted) prepareCalled.complete();
    return _prepareGate.future;
  }

  @override
  void begin() {}

  @override
  void dispose() {
    disposed = true;
  }
}

class _ProgressForwardingEngine extends Fake implements TranscribeEngine {
  _ProgressForwardingEngine(this._path);
  final String _path;

  @override
  void Function(String text)? onText;

  @override
  void Function(Object error)? onError;

  @override
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {
    expect(_path, 'model.gguf');
    onProgress?.call(
      const TranscribePrepareProgress(
        stage: TranscribePrepareStage.downloading,
        receivedBytes: 512,
        totalBytes: 1024,
      ),
    );
  }

  @override
  void begin() {}

  @override
  void dispose() {}
}

class _FakeWakeLock implements DeviceWakeLock {
  _FakeWakeLock({this.throwOnCall = false});

  final bool throwOnCall;
  int acquires = 0;
  int releases = 0;
  bool held = false;

  @override
  Future<void> acquire() async {
    acquires++;
    if (throwOnCall) throw StateError('wake lock unavailable');
    held = true;
  }

  @override
  Future<void> release() async {
    releases++;
    if (throwOnCall) throw StateError('wake lock release failed');
    held = false;
  }
}

class _FakeBackgroundRecitationService implements BackgroundRecitationService {
  _FakeBackgroundRecitationService({this.throwOnCall = false});

  final bool throwOnCall;
  int starts = 0;
  int stops = 0;
  bool running = false;

  @override
  Future<void> start({required String title, required String text}) async {
    starts++;
    if (throwOnCall) throw StateError('foreground service unavailable');
    running = true;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (throwOnCall) throw StateError('foreground service stop failed');
    running = false;
  }
}

class _MultiTakeAudioInput implements AudioInput {
  _MultiTakeAudioInput(this._takes);

  final List<FakeAudioInput> _takes;
  var _index = 0;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<Stream<Uint8List>> startPcm16() => _takes[_index++].startPcm16();

  @override
  Future<void> stop() => _takes[_index - 1].stop();

  @override
  void dispose() {
    for (final take in _takes) {
      take.dispose();
    }
  }
}
