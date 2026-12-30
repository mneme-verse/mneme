import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';

/// Exercises the FFI bindings against a tiny compiled stub of the C API.
///
/// The stub validates signatures and struct layout through real foreign
/// calls. It needs a C toolchain; the group skips where none exists
/// (bare Dart SDK containers), while CI builders always qualify.
void main() {
  group('TranscribeBindings over a stub library', () {
    late TranscribeBindings bindings;
    late Directory workDir;
    late String stubPath;

    setUpAll(() async {
      workDir = Directory.systemTemp.createTempSync('stub-transcribe-');
      addTearDown(() => workDir.deleteSync(recursive: true));
      stubPath = '${workDir.path}/libstub_transcribe.so';
      final compile = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-O1',
        '-o',
        stubPath,
        'test/recitation/engine/stub_transcribe.c',
      ]);
      if (compile.exitCode != 0) {
        markTestSkipped('no C toolchain: ${compile.stderr}');
      }
      bindings = TranscribeBindings.fromLibrary(
        ffi.DynamicLibrary.open(stubPath),
      );
    });

    test('reports the stub version and status strings', () {
      expect(bindings.version(), 'test-stub');
      expect(bindings.statusString(0), 'ok');
      expect(bindings.statusString(8), 'error');
    });

    test('missing model fails with file-not-found', () {
      final (status, session) = bindings.openSession('missing.gguf');
      expect(status, 3);
      expect(session, ffi.nullptr);
      bindings.freeSession(session);
    });

    test('a streaming round trip returns the stub transcript', () {
      final (status, session) = bindings.openSession('model.gguf');
      expect(status, TranscribeBindings.statusOk);
      expect(session, isNot(ffi.nullptr));
      addTearDown(() => bindings.freeSession(session));

      expect(bindings.streamBegin(session), TranscribeBindings.statusOk);
      final revision = bindings.streamRevision(session);
      expect(revision, greaterThan(0));

      final fed = bindings.streamFeed(session, Float32List(160));
      expect(fed, TranscribeBindings.statusOk);
      expect(bindings.streamRevision(session), greaterThan(revision));
      expect(bindings.streamText(session), 'stub transcript');

      expect(bindings.streamFinalize(session), TranscribeBindings.statusOk);
      expect(bindings.streamText(session), 'stub transcript');

      bindings.streamReset(session);
      expect(bindings.streamText(session), 'stub transcript');

      final lastStreamSummary = ffi.DynamicLibrary.open(stubPath)
          .lookupFunction<
            ffi.Pointer<Utf8> Function(),
            ffi.Pointer<Utf8> Function()
          >('transcribe_last_stream_summary');
      expect(
        bindings.streamBegin(
          session,
          vocabulary: const ['чудное', 'мгновенье'],
          language: 'ru',
        ),
        TranscribeBindings.statusOk,
      );
      expect(
        lastStreamSummary().toDartString(),
        'lang:ru:vocab:2:чудное',
      );
      expect(
        bindings.streamSetVocabulary(
          session,
          vocabulary: const ['буря', 'мглою'],
          language: 'ru',
        ),
        TranscribeBindings.statusOk,
      );
      expect(
        lastStreamSummary().toDartString(),
        'lang:ru:vocab:2:буря',
      );
      expect(
        bindings.streamSetVocabulary(session),
        TranscribeBindings.statusOk,
      );
      expect(lastStreamSummary().toDartString(), isEmpty);
      final (offSt, offSession) = bindings.openSession('offline.gguf');
      expect(offSt, TranscribeBindings.statusOk);
      addTearDown(() => bindings.freeSession(offSession));
      expect(
        bindings.streamSetVocabulary(
          offSession,
          vocabulary: const ['тест'],
        ),
        TranscribeBindings.statusNotImplemented,
      );
    });

    test('candidates probe the platform path first', () {
      final candidates = TranscribeBindings.libraryCandidates();
      expect(candidates.first, 'libtranscribe.so');
      expect(candidates.toSet(), hasLength(candidates.length));
      if (Platform.isLinux) {
        expect(candidates, hasLength(2));
        expect(candidates[1], endsWith('lib/libtranscribe.so'));
      } else {
        expect(candidates, ['libtranscribe.so']);
      }
    });

    test('default constructor surfaces a missing library', () {
      expect(TranscribeBindings.new, throwsArgumentError);
    });

    test('null session text is empty', () {
      expect(bindings.streamText(ffi.nullptr), isEmpty);
    });

    test('offline round trip returns the stub offline transcript', () {
      final (status, session) = bindings.openSession(
        'offline.gguf',
        nThreads: 4,
      );
      expect(status, TranscribeBindings.statusOk);
      expect(session, isNot(ffi.nullptr));
      addTearDown(() => bindings.freeSession(session));

      final lastThreads =
          ffi.DynamicLibrary.open(
            stubPath,
          ).lookupFunction<ffi.Int32 Function(), int Function()>(
            'transcribe_last_n_threads',
          );
      expect(lastThreads(), 4);

      expect(
        bindings.streamBegin(session),
        TranscribeBindings.statusNotImplemented,
      );
      expect(
        bindings.run(session, Float32List(160)),
        TranscribeBindings.statusOk,
      );
      expect(bindings.fullText(session), 'stub offline transcript');
      expect(bindings.fullText(ffi.nullptr), isEmpty);

      expect(
        bindings.run(
          session,
          Float32List(160),
          vocabulary: const ['чудное', 'мгновенье'],
        ),
        TranscribeBindings.statusOk,
      );
      expect(bindings.fullText(session), 'vocab:2:чудное');

      expect(
        bindings.run(
          session,
          Float32List(160),
          language: 'ru',
        ),
        TranscribeBindings.statusOk,
      );
      expect(bindings.fullText(session), 'lang:ru');

      expect(
        bindings.run(
          session,
          Float32List(160),
          vocabulary: const ['чудное', 'мгновенье'],
          language: 'ru',
        ),
        TranscribeBindings.statusOk,
      );
      expect(bindings.fullText(session), 'lang:ru:vocab:2:чудное');
    });

    test(
      'runOfflineInIsolate and OfflineTranscribeWorker run off-thread',
      () async {
        final (status, session) = bindings.openSession('offline.gguf');
        expect(status, TranscribeBindings.statusOk);
        addTearDown(() => bindings.freeSession(session));

        final text = await runOfflineInIsolate(
          session,
          Float32List(160),
          libraryPath: stubPath,
        );
        expect(text, 'stub offline transcript');

        final boostedText = await runOfflineInIsolate(
          session,
          Float32List(160),
          libraryPath: stubPath,
          vocabulary: const ['мгновенье', 'чудное'],
          language: 'ru',
        );
        expect(boostedText, 'lang:ru:vocab:2:мгновенье');

        final worker = await OfflineTranscribeWorker.spawn(
          libraryPath: stubPath,
        );
        addTearDown(worker.close);
        expect(
          await worker.run(session, Float32List(160)),
          'stub offline transcript',
        );
        expect(
          await worker.run(
            session,
            Float32List(160),
            vocabulary: const ['верую', 'провидца'],
            language: 'ru',
          ),
          'lang:ru:vocab:2:верую',
        );
        await expectLater(
          worker.run(ffi.nullptr, Float32List(160)),
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('error'),
            ),
          ),
        );
        final pending = worker.run(session, Float32List(160));
        worker
          ..close()
          ..close();
        await expectLater(
          pending,
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('closed'),
            ),
          ),
        );
        await expectLater(
          worker.run(session, Float32List(160)),
          throwsA(isA<TranscribeEngineException>()),
        );

        final missingWorker = await OfflineTranscribeWorker.spawn();
        addTearDown(missingWorker.close);
        await expectLater(
          missingWorker.run(ffi.nullptr, Float32List(160)),
          throwsA(isA<TranscribeEngineException>()),
        );

        await expectLater(
          runOfflineInIsolate(
            ffi.nullptr,
            Float32List(160),
            libraryPath: stubPath,
          ),
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('error'),
            ),
          ),
        );

        await expectLater(
          runOfflineInIsolate(ffi.nullptr, Float32List(4)),
          throwsArgumentError,
        );
      },
    );

    test('streamText surfaces non-OK accessor status instead of empty', () {
      final (status, session) = bindings.openSession('bad-text.gguf');
      expect(status, TranscribeBindings.statusOk);
      addTearDown(() => bindings.freeSession(session));

      expect(
        () => bindings.streamText(session),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('transcribe_stream_get_text failed'),
          ),
        ),
      );
    });

    test('streaming VAD round trip returns frame probabilities', () {
      final (status, model, session) = bindings.openVadSession('silero.gguf');
      expect(status, TranscribeBindings.statusOk);
      expect(model, isNot(ffi.nullptr));
      expect(session, isNot(ffi.nullptr));
      addTearDown(() => bindings.freeVadSession(model, session));

      final speech = Float32List(512)..fillRange(0, 512, 0.5);
      final (s1, p1) = bindings.vadStreamFeed(session, speech);
      expect(s1, TranscribeBindings.statusOk);
      expect(p1, hasLength(1));
      expect(p1.first, closeTo(0.9, 1e-5));

      final (s2, p2) = bindings.vadStreamFeed(session, Float32List(512));
      expect(s2, TranscribeBindings.statusOk);
      expect(p2.first, closeTo(0.05, 1e-5));

      final (s3, p3) = bindings.vadStreamFeed(session, Float32List(0));
      expect(s3, TranscribeBindings.statusOk);
      expect(p3, isEmpty);

      final (sf, pf) = bindings.vadStreamFlush(session);
      expect(sf, TranscribeBindings.statusOk);
      expect(pf.first, closeTo(0.2, 1e-5));

      bindings.vadStreamReset(session);
    });

    test('VAD open, feed, flush, and result error paths return status', () {
      final (sMiss, mMiss, vMiss) = bindings.openVadSession('missing.gguf');
      expect(sMiss, 3);
      expect(mMiss, ffi.nullptr);
      expect(vMiss, ffi.nullptr);

      final (sInit, mInit, vInit) = bindings.openVadSession(
        'bad-vad-init.gguf',
      );
      expect(sInit, 4);
      expect(mInit, ffi.nullptr);
      expect(vInit, ffi.nullptr);

      final (sFeedErr, pFeedErr) = bindings.vadStreamFeed(
        ffi.nullptr,
        Float32List(4),
      );
      expect(sFeedErr, 1);
      expect(pFeedErr, isEmpty);

      final (sFlushErr, pFlushErr) = bindings.vadStreamFlush(ffi.nullptr);
      expect(sFlushErr, 1);
      expect(pFlushErr, isEmpty);

      final (sResOpen, mRes, vRes) = bindings.openVadSession(
        'bad-vad-res.gguf',
      );
      expect(sResOpen, TranscribeBindings.statusOk);
      addTearDown(() => bindings.freeVadSession(mRes, vRes));

      final (sResErr, pResErr) = bindings.vadStreamFeed(vRes, Float32List(4));
      expect(sResErr, 8);
      expect(pResErr, isEmpty);
    });
  });
}
