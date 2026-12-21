import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/tinyasr_bindings.dart';
import 'package:mneme/recitation/engine/tinyasr_engine.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockTinyAsrBindings extends Mock implements TinyAsrBindings {}

void main() {
  late MockTinyAsrBindings bindings;
  late Directory tempDir;
  late File modelFile;
  late File vadFile;

  setUpAll(() {
    registerFallbackValue(ffi.Pointer<ffi.Void>.fromAddress(0));
    registerFallbackValue(Uint8List(0));
    registerFallbackValue(Float32List(0));
  });

  setUp(() {
    bindings = MockTinyAsrBindings();
    tempDir = Directory.systemTemp.createTempSync('tinyasr_engine_test_');
    modelFile = File(p.join(tempDir.path, 'tinyasr-en-ru-uk'))
      ..writeAsBytesSync(gzip.encode([1, 2, 3, 4]));
    vadFile = File(p.join(tempDir.path, 'tinyasr-silero-vad'))
      ..writeAsBytesSync(gzip.encode([5, 6, 7, 8]));

    when(() => bindings.version()).thenReturn(9);
    when(
      () => bindings.loadModels(any(), any()),
    ).thenReturn(ffi.Pointer<ffi.Void>.fromAddress(10));
    when(
      () => bindings.sessionNew(
        any(),
        langs: any(named: 'langs'),
        startLang: any(named: 'startLang'),
        beam: any(named: 'beam'),
        lowCpu: any(named: 'lowCpu'),
      ),
    ).thenReturn(ffi.Pointer<ffi.Void>.fromAddress(20));
    when(() => bindings.sessionPush(any(), any())).thenReturn('[]');
    when(() => bindings.sessionFinish(any())).thenReturn('[]');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('TinyAsrEngine', () {
    test('missing library throws TranscribeEngineUnavailable', () {
      expect(
        () => TinyAsrEngine(
          modelFile.path,
          vadModelPath: vadFile.path,
          open: () => throw ArgumentError('libtinyasr.so: not found'),
        ),
        throwsA(isA<TranscribeEngineUnavailable>()),
      );
    });

    test(
      'prepare gunzips models, loads once, and configures threads',
      () async {
        final engine = TinyAsrEngine(
          modelFile.path,
          vadModelPath: vadFile.path,
          language: 'ru',
          open: () => bindings,
        );
        expect(engine.version, 'tinyasr-v9');

        await engine.prepare();
        await engine.prepare();

        final captured = verify(
          () => bindings.loadModels(captureAny(), captureAny()),
        ).captured;
        expect(captured[0], Uint8List.fromList([1, 2, 3, 4]));
        expect(captured[1], Uint8List.fromList([5, 6, 7, 8]));
        verify(() => bindings.setThreads(any(), any())).called(1);

        engine.dispose();
      },
    );

    test(
      'begin, feed, text, and finalize parse commit, partial, and join',
      () async {
        final engine = TinyAsrEngine(
          modelFile.path,
          vadModelPath: vadFile.path,
          language: 'ru',
          open: () => bindings,
        );
        await engine.prepare();
        engine.begin();

        expect(engine.text(), isEmpty);

        when(() => bindings.sessionPush(any(), any())).thenReturn(
          '[{"type":"partial","open":[{"text":"Мой","start":0.1,"end":0.3}],'
          '"tail":[{"text":"дядя","start":0.3,"end":0.6}]}]',
        );
        engine.feed(Float32List(160));
        expect(engine.text(), 'Мой дядя');

        when(() => bindings.sessionPush(any(), any())).thenReturn(
          '[{"type":"commit","words":[{"text":"Мой","start":0.1,"end":0.3},'
          '{"text":",","start":0.3,"end":0.3,"join":true}]},'
          '{"type":"partial","open":[{"text":"дядя","start":0.4,"end":0.6}],'
          '"tail":[]}]',
        );
        engine.feed(Float32List(160));
        expect(engine.text(), 'Мой, дядя');

        // Empty PCM is ignored.
        engine.feed(Float32List(0));
        verify(() => bindings.sessionPush(any(), any())).called(2);

        when(() => bindings.sessionFinish(any())).thenReturn(
          '[{"type":"commit","words":[{"text":"дядя","start":0.4,"end":0.6}]}]',
        );
        final finalText = await engine.finalize();
        expect(finalText, 'Мой, дядя');
        expect(engine.text(), isEmpty);

        verify(() => bindings.sessionFree(any())).called(1);
        engine.dispose();
        verify(() => bindings.freeModels(any())).called(1);
        // Idempotent dispose.
        engine.dispose();
      },
    );

    test('TranscribeEngine delegates tinyasr model paths', () async {
      expect(isTinyAsrModelPath(modelFile.path), isTrue);
      expect(isTinyAsrModelPath('/tmp/model.tzf.gz'), isTrue);
      expect(isTinyAsrModelPath('/tmp/model.gguf'), isFalse);

      expect(
        () => TranscribeEngine(modelFile.path, openTinyAsr: () => bindings),
        throwsA(isA<TranscribeEngineException>()),
      );

      final engine = TranscribeEngine(
        modelFile.path,
        vadModelPath: vadFile.path,
        language: 'en',
        openTinyAsr: () => bindings,
      );
      expect(engine.version, 'tinyasr-v9');
      await engine.prepare();
      engine.begin();
      when(() => bindings.sessionFinish(any())).thenReturn(
        '[{"type":"commit","words":[{"text":"Hello","start":0.0,"end":0.4}]}]',
      );
      expect(await engine.finalize(), 'Hello');
      engine.dispose();
    });

    test(
      'applies initial and dynamic context biasing and vocabulary fallback',
      () async {
        final engine = TinyAsrEngine(
          modelFile.path,
          vadModelPath: vadFile.path,
          language: 'ru',
          contextTitle: ' Бородино ',
          contextText: ' Скажи-ка, дядя ',
          vocabulary: const ['Москва', 'пожаром'],
          open: () => bindings,
        );
        await engine.prepare();
        engine.begin();

        verify(
          () => bindings.sessionSetContext(
            any(),
            title: 'Бородино',
            description: 'Скажи-ка, дядя',
          ),
        ).called(1);

        // Explicit context overrides vocabulary fallback while set.
        engine.setVocabulary(const ['недаром']);
        verifyNever(
          () => bindings.sessionSetContext(
            any(),
            description: 'недаром',
            score: any(named: 'score'),
          ),
        );

        // Clearing explicit context falls back to vocabulary.
        engine.setContext(title: '', text: '', score: 1.5);
        verify(
          () => bindings.sessionSetContext(
            any(),
            description: 'недаром',
            score: 1.5,
          ),
        ).called(1);

        // Clearing vocabulary too clears native context biasing.
        engine.setVocabulary(const []);
        verify(() => bindings.sessionSetContext(any())).called(1);

        // Dynamic context update via setContext applies immediately.
        engine.setContext(
          title: 'Онегин',
          text: 'Мой дядя самых честных правил',
        );
        verify(
          () => bindings.sessionSetContext(
            any(),
            title: 'Онегин',
            description: 'Мой дядя самых честных правил',
            score: 1.5,
          ),
        ).called(1);

        engine.dispose();
      },
    );

    test(
      'handles vocabulary fallback on begin when no explicit context',
      () async {
        final engine = TinyAsrEngine(
          modelFile.path,
          vadModelPath: vadFile.path,
          language: 'ru',
          vocabulary: const ['чудное', 'мгновенье'],
          open: () => bindings,
        );
        await engine.prepare();
        engine.begin();

        verify(
          () => bindings.sessionSetContext(
            any(),
            description: 'чудное мгновенье',
          ),
        ).called(1);

        // Replace events overwrite committed words cleanly.
        when(() => bindings.sessionPush(any(), any())).thenReturn(
          '[{"type":"commit","words":[{"text":"old","start":0.0,"end":0.1}]},'
          '{"type":"replace","words":[{"text":"new","start":0.0,"end":0.2}]}]',
        );
        engine.feed(Float32List(160));
        expect(engine.text(), 'new');

        engine.dispose();
      },
    );

    test('wraps missing model files and enforces lifecycle guards', () async {
      final missingEngine = TinyAsrEngine(
        p.join(tempDir.path, 'does-not-exist.tzf.gz'),
        vadModelPath: vadFile.path,
        open: () => bindings,
      );
      await expectLater(
        missingEngine.prepare(),
        throwsA(isA<TranscribeEngineException>()),
      );
      expect(missingEngine.begin, throwsA(isA<TranscribeEngineException>()));
      missingEngine.dispose();
      expect(missingEngine.begin, throwsA(isA<TranscribeEngineException>()));

      // Uncompressed file bytes pass through readPossiblyGzippedFile unchanged.
      final rawFile = File(p.join(tempDir.path, 'raw.tzf'))
        ..writeAsBytesSync([9, 8, 7]);
      expect(
        readPossiblyGzippedFile(rawFile.path),
        Uint8List.fromList([9, 8, 7]),
      );

      // TranscribeEngine forwards initial and dynamic setContext and
      // finalize-when-inactive.
      final wrapped = TranscribeEngine(
        modelFile.path,
        vadModelPath: vadFile.path,
        language: 'ru',
        contextTitle: 'Title',
        contextText: 'Line one',
        openTinyAsr: () => bindings,
      );
      final progressEvents = <TranscribePrepareProgress>[];
      await wrapped.prepare(onProgress: progressEvents.add);
      expect(
        progressEvents.single.stage,
        TranscribePrepareStage.loading,
      );
      expect(await wrapped.finalize(), '');
      wrapped.begin();
      verify(
        () => bindings.sessionSetContext(
          any(),
          title: 'Title',
          description: 'Line one',
        ),
      ).called(1);
      wrapped
        ..setVocabulary(const ['word'])
        ..setContext(title: 'Title 2', text: 'Line two')
        ..feed(Float32List(160));
      expect(wrapped.text(), isEmpty);
      verify(
        () => bindings.sessionSetContext(
          any(),
          title: 'Title 2',
          description: 'Line two',
        ),
      ).called(1);
      wrapped.dispose();
    });
  });
}
