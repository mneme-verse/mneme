import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';
import 'package:mocktail/mocktail.dart';

class MockBindings extends Mock implements TranscribeBindings {}

void main() {
  late MockBindings bindings;

  setUp(() {
    bindings = MockBindings();
    registerFallbackValue(ffi.Pointer<ffi.Void>.fromAddress(0));
    registerFallbackValue(Float32List(0));
    registerFallbackValue((0, ffi.Pointer<ffi.Void>.fromAddress(0)));
    when(
      () => bindings.openSession(any()),
    ).thenReturn((0, ffi.Pointer<ffi.Void>.fromAddress(1)));
    when(() => bindings.streamBegin(any())).thenReturn(0);
    when(
      () => bindings.streamFeed(any(), any()),
    ).thenReturn(0);
    when(() => bindings.streamFinalize(any())).thenReturn(0);
    when(() => bindings.streamText(any())).thenReturn('hello world');
    when(() => bindings.tokens(any())).thenReturn(const []);
    when(
      () => bindings.streamSetVocabulary(
        any(),
        vocabulary: any(named: 'vocabulary'),
        language: any(named: 'language'),
      ),
    ).thenReturn(0);
  });

  TranscribeEngine openEngine({
    Future<String> Function(ffi.Pointer<ffi.Void> session, Float32List pcm)?
    runOffline,
    VoiceActivityDetector? vad,
  }) => TranscribeEngine(
    'model.gguf',
    open: () => bindings,
    runOffline: runOffline,
    vad: vad,
  );

  group('TranscribeEngine', () {
    test('missing library becomes unavailability, not a crash', () {
      expect(
        () => TranscribeEngine('model.gguf'),
        throwsA(isA<TranscribeEngineUnavailable>()),
      );
      expect(
        () => TranscribeEngine(
          'model.gguf',
          open: () => throw ArgumentError('libtranscribe.so: not found'),
        ),
        throwsA(isA<TranscribeEngineUnavailable>()),
      );
    });

    test('failed open throws with the model path', () {
      when(
        () => bindings.openSession(any()),
      ).thenReturn((3, ffi.nullptr));
      when(() => bindings.statusString(any())).thenReturn('not found');
      expect(
        openEngine,
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('model.gguf'),
          ),
        ),
      );
    });

    test('begin, feed and text drive a stream', () {
      final engine = openEngine()
        ..begin()
        ..feed(Float32List(160));
      expect(engine.text(), 'hello world');
      verify(() => bindings.streamBegin(any())).called(1);
      verify(() => bindings.streamFeed(any(), any())).called(1);
      engine.dispose();
    });

    test('empty feed never reaches native code', () {
      final engine = openEngine()
        ..begin()
        ..feed(Float32List(0));
      verifyNever(() => bindings.streamFeed(any(), any()));
      engine.dispose();
    });

    test('text is empty before begin', () {
      final engine = openEngine();
      expect(engine.text(), isEmpty);
      verifyNever(() => bindings.streamText(any()));
      engine.dispose();
    });

    test('finalize flushes and ends the stream', () async {
      final engine = openEngine()..begin();
      expect(await engine.finalize(), 'hello world');
      verify(() => bindings.streamFinalize(any())).called(1);
      expect(engine.text(), isEmpty);
      engine.dispose();
    });

    test('failed begin throws with status text', () {
      when(() => bindings.streamBegin(any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenReturn('backend');
      final engine = openEngine();
      expect(
        engine.begin,
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('backend'),
          ),
        ),
      );
      engine.dispose();
    });

    test('use after dispose throws', () {
      final engine = openEngine()..dispose();
      expect(engine.begin, throwsA(isA<TranscribeEngineException>()));
      expect(engine.text, throwsA(isA<TranscribeEngineException>()));
    });

    test('failures carry status text and types render', () {
      expect(
        const TranscribeEngineException('x').toString(),
        'TranscribeEngineException(x)',
      );
      expect(
        const TranscribeEngineUnavailable('y').toString(),
        'TranscribeEngineException(y)',
      );
      when(() => bindings.version()).thenReturn('test-1');
      final engine = openEngine();
      expect(engine.version, 'test-1');
      verify(() => bindings.version()).called(1);
      engine.dispose();
    });

    test('feed failure throws with status text', () {
      when(() => bindings.streamFeed(any(), any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenReturn('backend');
      final engine = openEngine()..begin();
      expect(
        () => engine.feed(Float32List(4)),
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('backend'),
          ),
        ),
      );
      engine.dispose();
    });

    test('finalize failure throws with status text', () async {
      when(() => bindings.streamFinalize(any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenReturn('backend');
      final engine = openEngine()..begin();
      await expectLater(
        engine.finalize(),
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('backend'),
          ),
        ),
      );
      engine.dispose();
    });

    test('unreadable status falls back to the code', () {
      when(() => bindings.streamBegin(any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenThrow(Exception('gone'));
      final engine = openEngine();
      expect(
        engine.begin,
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('status 8'),
          ),
        ),
      );
      engine.dispose();
    });

    test('dispose is idempotent', () {
      final engine = openEngine()..dispose();
      expect(engine.dispose, returnsNormally);
      verify(() => bindings.freeSession(any())).called(1);
    });

    test(
      'non-streaming model buffers PCM and runs offline inference on finalize',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        when(() => bindings.run(any(), any())).thenReturn(0);
        when(() => bindings.fullText(any())).thenReturn('привет мир');

        final engine = openEngine()..begin();
        final first = Float32List.fromList([0.25, -0.25]);
        final second = Float32List.fromList([0.5]);
        engine.feed(first);
        // Mutating the caller buffer after feed must not alter buffered audio.
        first[0] = 0;
        engine.feed(second);

        expect(engine.text(), isEmpty);
        verifyNever(() => bindings.streamFeed(any(), any()));
        verifyNever(() => bindings.streamText(any()));

        expect(await engine.finalize(), 'привет мир');
        verifyNever(() => bindings.streamFinalize(any()));
        final captured = verify(
          () => bindings.run(any(), captureAny()),
        ).captured;
        expect(captured.single, Float32List.fromList([0.25, -0.25, 0.5]));
        verify(() => bindings.fullText(any())).called(1);
        expect(engine.text(), isEmpty);
        engine.dispose();
      },
    );

    test('non-streaming finalize with no audio skips native run', () async {
      when(
        () => bindings.streamBegin(any()),
      ).thenReturn(TranscribeBindings.statusNotImplemented);

      final engine = openEngine()..begin();
      expect(await engine.finalize(), isEmpty);
      verifyNever(() => bindings.run(any(), any()));
      engine.dispose();
    });

    test('non-streaming run failure throws with status text', () async {
      when(
        () => bindings.streamBegin(any()),
      ).thenReturn(TranscribeBindings.statusNotImplemented);
      when(() => bindings.run(any(), any())).thenReturn(8);
      when(() => bindings.statusString(any())).thenReturn('backend');

      final engine = openEngine()
        ..begin()
        ..feed(Float32List.fromList([0.1, 0.2]));
      await expectLater(
        engine.finalize(),
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('backend'),
          ),
        ),
      );
      engine.dispose();
    });

    test('dispose during async offline finalize defers freeSession', () async {
      when(
        () => bindings.streamBegin(any()),
      ).thenReturn(TranscribeBindings.statusNotImplemented);
      final gate = Completer<String>();
      final engine =
          openEngine(
              runOffline: (session, pcm) => gate.future,
            )
            ..begin()
            ..feed(Float32List.fromList([0.1, 0.2]));

      final pending = engine.finalize();
      engine.dispose();
      verifyNever(() => bindings.freeSession(any()));

      gate.complete('deferred result');
      expect(await pending, 'deferred result');
      verify(() => bindings.freeSession(any())).called(1);
    });

    test(
      'non-streaming model with VAD streams segments live and serializes runs',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);

        Float32List speech(int n) {
          final out = Float32List(n);
          for (var i = 0; i < n; i++) {
            out[i] = i.isEven ? 0.25 : -0.25;
          }
          return out;
        }

        final silence = Float32List(16 * 4);
        var activeRuns = 0;
        var maxConcurrent = 0;
        var callCount = 0;
        final firstGate = Completer<String>();
        final secondGate = Completer<String>();
        final thirdGate = Completer<String>();

        final engine =
            openEngine(
                vad: VoiceActivityDetector(
                  frameSize: 16,
                  minSpeechFrames: 2,
                  minSilenceFrames: 2,
                  preRollFrames: 0,
                ),
                runOffline: (session, pcm) {
                  callCount++;
                  activeRuns++;
                  if (activeRuns > maxConcurrent) maxConcurrent = activeRuns;
                  final future = switch (callCount) {
                    1 => firstGate.future,
                    2 => secondGate.future,
                    _ => thirdGate.future,
                  };
                  return future.whenComplete(() => activeRuns--);
                },
              )
              ..begin()
              // Leading silence does not trigger inference.
              ..feed(silence);
        expect(callCount, 0);
        expect(engine.text(), isEmpty);

        // Segment 1 (speech + pause) starts immediately in background.
        engine
          ..feed(speech(16 * 3))
          ..feed(silence);
        expect(callCount, 1);

        // Segment 2 arrives while Segment 1 is still running -> queued,
        // never overlapping on the single-threaded session.
        engine
          ..feed(speech(16 * 3))
          ..feed(silence);
        expect(callCount, 1);

        firstGate.complete('мороз и солнце');
        await Future<void>.delayed(Duration.zero);
        expect(engine.text(), 'мороз и солнце');
        expect(callCount, 2);

        secondGate.complete('день чудесный');
        await Future<void>.delayed(Duration.zero);
        expect(engine.text(), 'мороз и солнце день чудесный');

        // Segment 3 (in-progress speech) flushed on finalize.
        engine.feed(speech(16 * 3));
        final finalFuture = engine.finalize();
        thirdGate.complete('ещё ты дремлешь');
        expect(
          await finalFuture,
          'мороз и солнце день чудесный ещё ты дремлешь',
        );
        expect(maxConcurrent, 1);
        engine.dispose();
      },
    );

    test(
      'non-streaming mid-take background error surfaces on next feed',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);

        Float32List speech(int n) => Float32List(n)..fillRange(0, n, 0.25);
        final engine =
            openEngine(
                vad: VoiceActivityDetector(
                  frameSize: 16,
                  minSpeechFrames: 2,
                  minSilenceFrames: 2,
                  preRollFrames: 0,
                ),
                runOffline: (session, pcm) async {
                  throw const TranscribeEngineException('worker failed');
                },
              )
              ..begin()
              ..feed(speech(16 * 3))
              ..feed(Float32List(16 * 3));
        await Future<void>.delayed(Duration.zero);

        expect(
          () => engine.feed(Float32List(16)),
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('worker failed'),
            ),
          ),
        );
        engine.dispose();
      },
    );

    test(
      'dispose mid-take skips queued VAD segments and defers freeSession',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);

        Float32List speech(int n) => Float32List(n)..fillRange(0, n, 0.25);
        final silence = Float32List(16 * 3);
        final firstGate = Completer<String>();
        var calls = 0;

        final engine =
            openEngine(
                vad: VoiceActivityDetector(
                  frameSize: 16,
                  minSpeechFrames: 2,
                  minSilenceFrames: 2,
                  preRollFrames: 0,
                ),
                runOffline: (session, pcm) {
                  calls++;
                  return firstGate.future;
                },
              )
              ..begin()
              // Queue two segments back-to-back while the first is running.
              ..feed(speech(16 * 3))
              ..feed(silence)
              ..feed(speech(16 * 3))
              ..feed(silence);
        expect(calls, 1);

        engine.dispose();
        verifyNever(() => bindings.freeSession(any()));

        firstGate.complete('ignored');
        await Future<void>.delayed(Duration.zero);
        // Queued second segment was skipped after dispose, and session freed.
        expect(calls, 1);
        verify(() => bindings.freeSession(any())).called(1);
      },
    );

    test(
      'native Silero VAD scores frames, resets on begin, and frees on dispose',
      () async {
        final vadModel = ffi.Pointer<ffi.Void>.fromAddress(0x10);
        final vadSession = ffi.Pointer<ffi.Void>.fromAddress(0x20);
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        when(
          () => bindings.openVadSession('silero.gguf'),
        ).thenReturn((TranscribeBindings.statusOk, vadModel, vadSession));
        when(() => bindings.vadStreamReset(vadSession)).thenReturn(null);
        when(
          () => bindings.freeVadSession(vadModel, vadSession),
        ).thenReturn(null);

        // 8 voiced frames (0.9) + 24 silent frames (0.05) + 1 error frame
        var frameIdx = 0;
        when(() => bindings.vadStreamFeed(vadSession, any())).thenAnswer((_) {
          final i = frameIdx++;
          if (i < 8) {
            return (TranscribeBindings.statusOk, Float32List.fromList([0.9]));
          }
          if (i == 8) {
            return (1, Float32List(0));
          }
          return (TranscribeBindings.statusOk, Float32List.fromList([0.05]));
        });

        final decoded = <int>[];
        final engine =
            TranscribeEngine(
                'model.gguf',
                vadModelPath: 'silero.gguf',
                open: () => bindings,
                runOffline: (session, pcm) async {
                  decoded.add(pcm.length);
                  return 'привет';
                },
              )
              ..begin()
              ..feed(Float32List(512 * 33));
        await Future<void>.delayed(Duration.zero);

        expect(decoded, hasLength(1));
        expect(engine.text(), 'привет');
        expect(await engine.finalize(), 'привет');

        engine.dispose();
        verify(
          () => bindings.vadStreamReset(vadSession),
        ).called(greaterThan(0));
        verify(() => bindings.freeVadSession(vadModel, vadSession)).called(1);
      },
    );

    test(
      're-decodes capped initial unboosted segments once vocabulary arrives',
      () async {
        when(
          () => bindings.streamBegin(
            any(),
            vocabulary: any(named: 'vocabulary'),
            language: any(named: 'language'),
          ),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        when(
          () => bindings.run(
            any(),
            any(),
            vocabulary: any(named: 'vocabulary'),
            language: any(named: 'language'),
          ),
        ).thenReturn(0);

        Float32List speech(int n) => Float32List(n)..fillRange(0, n, 0.25);
        final silence = Float32List(16 * 3);
        var call = 0;
        final engine =
            TranscribeEngine(
                'model.gguf',
                language: 'ru',
                open: () => bindings,
                vad: VoiceActivityDetector(
                  frameSize: 16,
                  minSpeechFrames: 2,
                  minSilenceFrames: 2,
                  preRollFrames: 0,
                ),
                runOffline: (session, pcm) async {
                  call++;
                  return switch (call) {
                    1 => 'веру',
                    2 => 'правиться',
                    3 => 'третий',
                    4 => 'четвертый',
                    5 => 'верую',
                    6 => 'провидца',
                    7 => 'третий-буст',
                    _ => 'пятый-буст',
                  };
                },
              )
              ..begin()
              // Feed 4 unboosted segments -> only first 3 are retained
              // (O(1) memory cap).
              ..feed(speech(16 * 3))
              ..feed(silence)
              ..feed(speech(16 * 3))
              ..feed(silence)
              ..feed(speech(16 * 3))
              ..feed(silence)
              ..feed(speech(16 * 3))
              ..feed(silence);
        await Future<void>.delayed(Duration.zero);
        expect(engine.text(), 'веру правиться третий четвертый');

        // First non-empty vocabulary triggers one-shot re-decode of slots 0..2.
        engine.setVocabulary(const ['верую', 'провидца']);
        await Future<void>.delayed(Duration.zero);
        expect(engine.text(), 'верую провидца третий-буст четвертый');

        // Second vocabulary update does NOT re-decode already-cleared segments.
        engine.setVocabulary(const ['верую', 'провидца', 'пятый']);
        await Future<void>.delayed(Duration.zero);
        expect(call, 7);

        // Next segment decodes normally with the latest vocabulary.
        engine
          ..feed(speech(16 * 3))
          ..feed(silence);
        await Future<void>.delayed(Duration.zero);
        const expectedText = 'верую провидца третий-буст четвертый пятый-буст';
        expect(engine.text(), expectedText);
        expect(await engine.finalize(), expectedText);
        engine.dispose();
      },
    );

    test(
      'falls back to energy VAD when native Silero VAD fails to open',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        when(() => bindings.openVadSession('missing.gguf')).thenReturn((
          3,
          ffi.nullptr,
          ffi.nullptr,
        ));
        when(() => bindings.run(any(), any())).thenReturn(0);
        when(() => bindings.fullText(any())).thenReturn('fallback text');

        final engine =
            TranscribeEngine(
                'model.gguf',
                vadModelPath: 'missing.gguf',
                open: () => bindings,
              )
              ..begin()
              ..feed(Float32List.fromList([0.25, -0.25]));

        expect(await engine.finalize(), 'fallback text');
        engine.dispose();
        verifyNever(() => bindings.freeVadSession(any(), any()));
      },
    );

    test(
      'pushes onText on background decode/re-decode and onError when active',
      () async {
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);

        Float32List speech(int n) => Float32List(n)..fillRange(0, n, 0.25);
        final silence = Float32List(16 * 3);
        final pushed = <String>[];
        final errors = <Object>[];
        var shouldFail = false;
        var call = 0;

        final engine =
            TranscribeEngine(
                'model.gguf',
                open: () => bindings,
                vad: VoiceActivityDetector(
                  frameSize: 16,
                  minSpeechFrames: 2,
                  minSilenceFrames: 2,
                  preRollFrames: 0,
                ),
                runOffline: (session, pcm) async {
                  if (shouldFail) {
                    throw const TranscribeEngineException('async boom');
                  }
                  call++;
                  return call == 1 ? 'draft' : 'refined';
                },
              )
              ..onText = pushed.add
              ..onError = errors.add
              ..begin()
              ..feed(speech(16 * 3))
              ..feed(silence);
        await Future<void>.delayed(Duration.zero);
        expect(pushed, ['draft']);

        engine.setVocabulary(const ['refined']);
        await Future<void>.delayed(Duration.zero);
        expect(pushed, ['draft', 'refined']);

        shouldFail = true;
        engine
          ..feed(speech(16 * 3))
          ..feed(silence);
        await Future<void>.delayed(Duration.zero);
        expect(errors, hasLength(1));
        expect(errors.single.toString(), contains('async boom'));

        // Calling finalize surfaces the recorded error and clears callbacks.
        await expectLater(
          engine.finalize(),
          throwsA(isA<TranscribeEngineException>()),
        );
        engine.dispose();
        expect(engine.onText, isNull);
        expect(engine.onError, isNull);
      },
    );

    test(
      'setVocabulary forwards live updates to active native streams only',
      () {
        final engine = TranscribeEngine(
          'model.gguf',
          language: 'ru',
          open: () => bindings,
        );
        when(
          () => bindings.streamBegin(
            any(),
            vocabulary: any(named: 'vocabulary'),
            language: any(named: 'language'),
          ),
        ).thenReturn(0);

        engine.setVocabulary(const ['до']);
        verifyNever(
          () => bindings.streamSetVocabulary(
            any(),
            vocabulary: any(named: 'vocabulary'),
            language: any(named: 'language'),
          ),
        );

        engine
          ..begin()
          ..setVocabulary(const ['чудное', 'мгновенье']);
        verify(
          () => bindings.streamSetVocabulary(
            any(),
            vocabulary: const ['чудное', 'мгновенье'],
            language: 'ru',
          ),
        ).called(1);

        engine.setVocabulary(const []);
        verify(
          () => bindings.streamSetVocabulary(
            any(),
            language: 'ru',
          ),
        ).called(1);

        engine.dispose();
      },
    );

    test(
      'lastTokens updates on stream text, offline run, and clears on '
      'begin/dispose',
      () async {
        const sampleTokens = [
          TimedToken(text: 'hello ', t0Ms: 0, t1Ms: 120),
          TimedToken(text: 'world', t0Ms: 120, t1Ms: 320),
        ];
        when(() => bindings.tokens(any())).thenReturn(sampleTokens);

        final engine = openEngine();
        expect(engine.lastTokens, isEmpty);

        engine
          ..begin()
          ..feed(Float32List(160));
        expect(engine.text(), 'hello world');
        expect(engine.lastTokens, sampleTokens);

        expect(await engine.finalize(), 'hello world');
        expect(engine.lastTokens, sampleTokens);

        engine.begin();
        expect(engine.lastTokens, isEmpty);

        engine.dispose();
        expect(engine.lastTokens, isEmpty);
      },
    );

    test(
      'rescoreSpan validates inputs, supports direct bindings, and returns '
      'null when disposed or unsupported',
      () async {
        when(() => bindings.supportsRescore).thenReturn(true);
        const expected = AcousticRescoreResult(
          expectedScore: -1,
          heardScore: -2,
          deltaScore: 1,
          expectedMinTokenLogp: -0.4,
          heardMinTokenLogp: -1.2,
          expectedTokenCount: 1,
          heardTokenCount: 1,
          frameCount: 10,
        );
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
        ).thenReturn(expected);

        final engine = openEngine()..begin();
        expect(
          await engine.rescoreSpan(
            t0Ms: 0,
            t1Ms: 400,
            leftContext: '',
            expectedSpan: '   ',
            heardSpan: 'heard',
            rightContext: '',
          ),
          isNull,
        );
        expect(
          await engine.rescoreSpan(
            t0Ms: 400,
            t1Ms: 400,
            leftContext: '',
            expectedSpan: 'expected',
            heardSpan: 'heard',
            rightContext: '',
          ),
          isNull,
        );
        final res = await engine.rescoreSpan(
          t0Ms: 100,
          t1Ms: 500,
          expectedSpan: 'чудное',
          heardSpan: 'чудно',
          leftContext: 'помню',
          rightContext: 'мгновенье',
        );
        expect(res, expected);
        verify(
          () => bindings.gigaamRescoreSpan(
            any(),
            t0Ms: 100,
            t1Ms: 500,
            expectedSpan: 'чудное',
            heardSpan: 'чудно',
            leftContext: 'помню',
            rightContext: 'мгновенье',
          ),
        ).called(1);

        when(() => bindings.supportsRescore).thenReturn(false);
        expect(
          await engine.rescoreSpan(
            t0Ms: 100,
            t1Ms: 500,
            leftContext: '',
            expectedSpan: 'чудное',
            heardSpan: 'чудно',
            rightContext: '',
          ),
          isNull,
        );

        when(() => bindings.supportsRescore).thenReturn(true);
        engine.dispose();
        expect(
          await engine.rescoreSpan(
            t0Ms: 100,
            t1Ms: 500,
            leftContext: '',
            expectedSpan: 'чудное',
            heardSpan: 'чудно',
            rightContext: '',
          ),
          isNull,
        );
      },
    );

    test(
      'redecodeSpan validates inputs, supports direct bindings, and returns '
      'null when disposed or unsupported',
      () async {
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
        ).thenReturn('плен драгой залог');

        final engine = openEngine()..begin();
        expect(
          await engine.redecodeSpan(
            t0Ms: 0,
            t1Ms: 400,
            leftContext: '',
            expectedSpan: '   ',
            rightContext: '',
          ),
          isNull,
        );
        expect(
          await engine.redecodeSpan(
            t0Ms: 400,
            t1Ms: 400,
            leftContext: '',
            expectedSpan: 'драгой',
            rightContext: '',
          ),
          isNull,
        );
        expect(
          await engine.redecodeSpan(
            t0Ms: 100,
            t1Ms: 500,
            leftContext: 'плен',
            expectedSpan: 'драгой',
            rightContext: 'залог',
          ),
          'плен драгой залог',
        );
        verify(
          () => bindings.gigaamRedecodeSpan(
            any(),
            t0Ms: 100,
            t1Ms: 500,
            leftContext: 'плен',
            expectedSpan: 'драгой',
            rightContext: 'залог',
          ),
        ).called(1);

        when(() => bindings.supportsRedecode).thenReturn(false);
        expect(
          await engine.redecodeSpan(
            t0Ms: 100,
            t1Ms: 500,
            leftContext: '',
            expectedSpan: 'драгой',
            rightContext: '',
          ),
          isNull,
        );

        when(() => bindings.supportsRedecode).thenReturn(true);
        engine.dispose();
        expect(
          await engine.redecodeSpan(
            t0Ms: 100,
            t1Ms: 500,
            leftContext: '',
            expectedSpan: 'драгой',
            rightContext: '',
          ),
          isNull,
        );
      },
    );

    test(
      'non-streaming offline finalize captures lastTokens from bindings',
      () async {
        const offlineTokens = [
          TimedToken(text: 'привет ', t0Ms: 40, t1Ms: 200),
          TimedToken(text: 'мир', t0Ms: 200, t1Ms: 400),
        ];
        when(
          () => bindings.streamBegin(any()),
        ).thenReturn(TranscribeBindings.statusNotImplemented);
        when(() => bindings.run(any(), any())).thenReturn(0);
        when(() => bindings.fullText(any())).thenReturn('привет мир');
        when(() => bindings.tokens(any())).thenReturn(offlineTokens);

        final engine = openEngine()
          ..begin()
          ..feed(Float32List.fromList([0.25, -0.25]));
        expect(await engine.finalize(), 'привет мир');
        expect(engine.lastTokens, offlineTokens);
        engine.dispose();
        expect(engine.lastTokens, isEmpty);
      },
    );
  });
}
