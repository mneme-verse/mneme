import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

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
      final (status, session) = bindings.openSession('offline.gguf');
      expect(status, TranscribeBindings.statusOk);
      expect(session, isNot(ffi.nullptr));
      addTearDown(() => bindings.freeSession(session));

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
    });

    test(
      'runOfflineInIsolate executes offline transcription off-thread',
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
  });
}
