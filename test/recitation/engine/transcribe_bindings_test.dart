import 'dart:async';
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

    test(
      'OfflineTranscribeWorker runs native streaming ops off-thread',
      () async {
        final (status, session) = bindings.openSession('model.gguf');
        expect(status, TranscribeBindings.statusOk);
        addTearDown(() => bindings.freeSession(session));
        expect(bindings.streamBegin(session), TranscribeBindings.statusOk);

        final lastStreamSummary = ffi.DynamicLibrary.open(stubPath)
            .lookupFunction<
              ffi.Pointer<Utf8> Function(),
              ffi.Pointer<Utf8> Function()
            >('transcribe_last_stream_summary');

        final worker = await OfflineTranscribeWorker.spawn(
          libraryPath: stubPath,
        );
        addTearDown(worker.close);

        expect(
          await worker.streamFeed(session, Float32List(160)),
          'stub transcript',
        );
        await worker.streamSetVocabulary(
          session,
          vocabulary: const ['мороз', 'солнце'],
          language: 'ru',
        );
        expect(lastStreamSummary().toDartString(), 'lang:ru:vocab:2:мороз');
        expect(await worker.streamFinalize(session), 'stub transcript');

        await expectLater(
          worker.streamFeed(ffi.nullptr, Float32List(160)),
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('cannot feed stream'),
            ),
          ),
        );
        await expectLater(
          worker.streamFinalize(ffi.nullptr),
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('cannot finalize stream'),
            ),
          ),
        );

        worker.close();
        await expectLater(
          worker.streamFeed(session, Float32List(16)),
          throwsA(isA<TranscribeEngineException>()),
        );
        await expectLater(
          worker.streamSetVocabulary(session, vocabulary: const ['a']),
          throwsA(isA<TranscribeEngineException>()),
        );
        await expectLater(
          worker.streamFinalize(session),
          throwsA(isA<TranscribeEngineException>()),
        );
      },
    );

    test(
      'TranscribeEngine offloads native streaming and offline to worker',
      () async {
        final lastStreamSummary = ffi.DynamicLibrary.open(stubPath)
            .lookupFunction<
              ffi.Pointer<Utf8> Function(),
              ffi.Pointer<Utf8> Function()
            >('transcribe_last_stream_summary');
        final pushed = <String>[];
        final engine = TranscribeEngine(
          'model.gguf',
          language: 'ru',
          open: () => bindings,
          spawnWorker: () =>
              OfflineTranscribeWorker.spawn(libraryPath: stubPath),
        )..onText = pushed.add;

        await engine.prepare();
        engine.begin();
        expect(engine.text(), isEmpty);

        // Rapid back-to-back feeds coalesce onto the serialized worker queue.
        engine
          ..feed(Float32List(80))
          ..feed(Float32List(80))
          ..feed(Float32List(80))
          ..setVocabulary(const ['буря', 'мглою'])
          ..setVocabulary(const ['буря', 'мглою']) // deduped no-op
          ..setVocabulary(const [
            'вихри',
            'снежные',
          ]); // supersedes stale queued
        // Wait for queued feed and superseded vocabulary jobs while active so
        // finalize() does not mark _active=false before streamSetVocabulary.
        for (
          var i = 0;
          i < 50 &&
              (pushed.isEmpty ||
                  lastStreamSummary().toDartString() !=
                      'lang:ru:vocab:2:вихри');
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(pushed, ['stub transcript']);
        expect(engine.text(), 'stub transcript');
        expect(await engine.finalize(), 'stub transcript');
        expect(lastStreamSummary().toDartString(), 'lang:ru:vocab:2:вихри');
        engine.dispose();

        // Offline mode with worker isolate exercises _runInOfflineWorker.
        final offlineEngine =
            TranscribeEngine(
                'offline.gguf',
                language: 'ru',
                open: () => bindings,
                spawnWorker: () =>
                    OfflineTranscribeWorker.spawn(libraryPath: stubPath),
              )
              ..begin()
              ..feed(Float32List.fromList([0.25, -0.25]));
        expect(await offlineEngine.finalize(), 'lang:ru');
        offlineEngine.dispose();
      },
    );

    test(
      'TranscribeEngine surfaces worker streaming errors and handles dispose',
      () async {
        final errors = <Object>[];
        final failingEngine =
            TranscribeEngine(
                'bad-text.gguf',
                open: () => bindings,
                spawnWorker: () =>
                    OfflineTranscribeWorker.spawn(libraryPath: stubPath),
              )
              ..onError = errors.add
              ..begin()
              ..feed(Float32List(16));
        // Allow background worker call to fail and populate _offlineError.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(errors, hasLength(1));
        expect(
          () => failingEngine.feed(Float32List(16)),
          throwsA(isA<TranscribeEngineException>()),
        );
        failingEngine
          ..feed(Float32List(16))
          ..begin() // clear error via fresh take
          ..feed(Float32List(16));
        await expectLater(
          failingEngine.finalize(),
          throwsA(isA<TranscribeEngineException>()),
        );
        failingEngine.dispose();

        // Disposing while spawnWorker is still pending closes the late worker
        // instead of leaking the isolate.
        final pendingWorker = Completer<OfflineTranscribeWorker>();
        final disposingEngine = TranscribeEngine(
          'model.gguf',
          open: () => bindings,
          spawnWorker: () => pendingWorker.future,
        );
        final prepareFuture = disposingEngine.prepare();
        disposingEngine.dispose();
        final lateWorker = await OfflineTranscribeWorker.spawn(
          libraryPath: stubPath,
        );
        pendingWorker.complete(lateWorker);
        await expectLater(
          prepareFuture,
          throwsA(
            isA<TranscribeEngineException>().having(
              (e) => e.message,
              'message',
              contains('disposed'),
            ),
          ),
        );
        await expectLater(
          lateWorker.streamFinalize(ffi.nullptr),
          throwsA(isA<TranscribeEngineException>()),
        );
      },
    );

    test(
      'reads token timestamps and rescores spans directly and on worker',
      () async {
        final (status, session) = bindings.openSession('model.gguf');
        expect(status, TranscribeBindings.statusOk);
        addTearDown(() => bindings.freeSession(session));

        expect(bindings.tokens(ffi.nullptr), isEmpty);
        final toks = bindings.tokens(session);
        expect(toks, hasLength(2));
        expect(toks[0].text, 'stub ');
        expect(toks[0].t0Ms, 0);
        expect(toks[0].t1Ms, 80);
        expect(toks[1].text, 'transcript');
        expect(toks[1].t0Ms, 80);
        expect(toks[1].t1Ms, 240);

        expect(bindings.supportsRescore, isTrue);
        final pos = bindings.gigaamRescoreSpan(
          session,
          t0Ms: 80,
          t1Ms: 320,
          leftContext: 'left',
          expectedSpan: 'ok:word',
          heardSpan: 'other',
          rightContext: 'right',
        );
        expect(pos, isNotNull);
        expect(pos!.deltaScore, greaterThan(0));
        expect(pos.expectedMinTokenLogp, greaterThan(-1));
        expect(pos.frameCount, 6);

        final del = bindings.gigaamRescoreSpan(
          session,
          t0Ms: 80,
          t1Ms: 320,
          leftContext: 'left',
          expectedSpan: 'ok:word',
          rightContext: 'right',
        );
        expect(del, isNotNull);
        expect(del!.heardTokenCount, 0);

        final neg = bindings.gigaamRescoreSpan(
          session,
          t0Ms: 80,
          t1Ms: 320,
          leftContext: 'left',
          expectedSpan: 'bad:word',
          heardSpan: 'other',
          rightContext: 'right',
        );
        expect(neg!.deltaScore, lessThan(0));

        expect(
          bindings.gigaamRescoreSpan(
            session,
            t0Ms: 320,
            t1Ms: 80,
            leftContext: '',
            expectedSpan: 'ok:word',
            rightContext: '',
          ),
          isNull,
        );
        expect(
          bindings.gigaamRescoreSpan(
            session,
            t0Ms: 0,
            t1Ms: 80,
            leftContext: '',
            expectedSpan: '',
            rightContext: '',
          ),
          isNull,
        );

        final worker = await OfflineTranscribeWorker.spawn(
          libraryPath: stubPath,
        );
        addTearDown(worker.close);
        final runRes = await worker.runTimed(session, Float32List(160));
        expect(runRes.text, 'stub offline transcript');
        expect(runRes.tokens, hasLength(2));
        await expectLater(
          worker.runTimed(ffi.nullptr, Float32List(160)),
          throwsA(isA<TranscribeEngineException>()),
        );

        final feedRes = await worker.streamFeedTimed(session, Float32List(160));
        expect(feedRes.text, 'stub transcript');
        expect(feedRes.tokens, hasLength(2));
        await expectLater(
          worker.streamFeedTimed(ffi.nullptr, Float32List(160)),
          throwsA(isA<TranscribeEngineException>()),
        );

        final finRes = await worker.streamFinalizeTimed(session);
        expect(finRes.text, 'stub transcript');
        expect(finRes.tokens, hasLength(2));
        await expectLater(
          worker.streamFinalizeTimed(ffi.nullptr),
          throwsA(isA<TranscribeEngineException>()),
        );

        final workerRescore = await worker.rescoreSpan(
          session,
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          heardSpan: 'c',
          rightContext: 'd',
        );
        expect(workerRescore, isNotNull);
        expect(workerRescore!.deltaScore, greaterThan(0));
        final workerRescoreNull = await worker.rescoreSpan(
          ffi.nullptr,
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          rightContext: 'd',
        );
        expect(workerRescoreNull, isNull);

        expect(bindings.supportsRedecode, isTrue);
        expect(
          bindings.gigaamRedecodeSpan(
            session,
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: 'ok:b',
            rightContext: 'd',
          ),
          'a b d',
        );
        expect(
          bindings.gigaamRedecodeSpan(
            session,
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: '',
            rightContext: 'd',
          ),
          isNull,
        );
        expect(
          bindings.gigaamRedecodeSpan(
            session,
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: 'ok:b',
            rightContext: 'd',
            bufferBytes: 2,
          ),
          isNull,
        );
        final workerRedec = await worker.redecodeSpan(
          session,
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          rightContext: 'd',
        );
        expect(workerRedec, 'a b d');
        final workerRedecNull = await worker.redecodeSpan(
          ffi.nullptr,
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          rightContext: 'd',
        );
        expect(workerRedecNull, isNull);

        // Compile stub without rescore/redecode symbols to cover optional
        // lookup fallback.
        final noRescorePath = '${workDir.path}/libstub_no_rescore.so';
        final noRescoreCompile = await Process.run('cc', [
          '-shared',
          '-fPIC',
          '-O1',
          '-DSTUB_NO_RESCORE',
          '-o',
          noRescorePath,
          'test/recitation/engine/stub_transcribe.c',
        ]);
        expect(noRescoreCompile.exitCode, 0);
        final noRescore = TranscribeBindings.fromLibrary(
          ffi.DynamicLibrary.open(noRescorePath),
        );
        expect(noRescore.supportsRescore, isFalse);
        expect(noRescore.supportsRedecode, isFalse);

        // Worker-backed TranscribeEngine rescore/redecode happy paths.
        final engine = TranscribeEngine(
          'model.gguf',
          open: () => bindings,
          spawnWorker: () =>
              OfflineTranscribeWorker.spawn(libraryPath: stubPath),
        );
        await engine.prepare();
        engine.begin();
        final engRescore = await engine.rescoreSpan(
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          heardSpan: 'c',
          rightContext: 'd',
        );
        expect(engRescore, isNotNull);
        expect(engRescore!.deltaScore, greaterThan(0));
        expect(
          await engine.redecodeSpan(
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: 'ok:b',
            rightContext: 'd',
          ),
          'a b d',
        );

        // Disposing while rescore/redecode jobs are queued resolves to null.
        engine.feed(Float32List(80));
        final queuedPending = engine.rescoreSpan(
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          rightContext: 'd',
        );
        final queuedRedec = engine.redecodeSpan(
          t0Ms: 0,
          t1Ms: 240,
          leftContext: 'a',
          expectedSpan: 'ok:b',
          rightContext: 'd',
        );
        engine.dispose();
        expect(await queuedPending, isNull);
        expect(await queuedRedec, isNull);

        // Worker spawn error inside rescoreSpan/redecodeSpan resolves to null.
        final brokenEngine = TranscribeEngine(
          'model.gguf',
          open: () => bindings,
          spawnWorker: () => Future.error(StateError('spawn boom')),
        )..begin();
        expect(
          await brokenEngine.rescoreSpan(
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: 'ok:b',
            rightContext: 'd',
          ),
          isNull,
        );
        expect(
          await brokenEngine.redecodeSpan(
            t0Ms: 0,
            t1Ms: 240,
            leftContext: 'a',
            expectedSpan: 'ok:b',
            rightContext: 'd',
          ),
          isNull,
        );
        brokenEngine.dispose();
      },
    );
  });
}
