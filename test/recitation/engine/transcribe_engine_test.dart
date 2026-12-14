import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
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
  });

  TranscribeEngine openEngine({
    Future<String> Function(ffi.Pointer<ffi.Void> session, Float32List pcm)?
    runOffline,
  }) => TranscribeEngine(
    'model.gguf',
    open: () => bindings,
    runOffline: runOffline,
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
  });
}
