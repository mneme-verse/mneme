import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/tinyasr_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';

/// Exercises `TinyAsrBindings` against a compiled C stub of `include/tinyasr.h`.
void main() {
  group('TinyAsrBindings over a stub library', () {
    late TinyAsrBindings bindings;
    late Directory workDir;
    late String stubPath;

    setUpAll(() async {
      workDir = Directory.systemTemp.createTempSync('stub-tinyasr-');
      addTearDown(() => workDir.deleteSync(recursive: true));
      stubPath = '${workDir.path}/libstub_tinyasr.so';
      final compile = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-O1',
        '-o',
        stubPath,
        'test/recitation/engine/stub_tinyasr.c',
      ]);
      if (compile.exitCode != 0) {
        markTestSkipped('no C toolchain: ${compile.stderr}');
      }
      bindings = TinyAsrBindings.fromLibrary(
        ffi.DynamicLibrary.open(stubPath),
      );
    });

    test('reports version and candidate library locations', () {
      expect(bindings.version(), 9);
      final candidates = TinyAsrBindings.libraryCandidates();
      expect(candidates.first, 'libtinyasr.so');
      expect(candidates.toSet(), hasLength(candidates.length));
      if (Platform.isLinux) {
        expect(candidates, hasLength(2));
        expect(candidates[1], endsWith('lib/libtinyasr.so'));
      }
    });

    test('default constructor surfaces a missing library', () {
      expect(TinyAsrBindings.new, throwsArgumentError);
    });

    test('loadModels failure surfaces native error message', () {
      expect(
        () => bindings.loadModels(Uint8List(0), Uint8List(0)),
        throwsA(
          isA<TranscribeEngineException>().having(
            (e) => e.message,
            'message',
            contains('empty model bytes'),
          ),
        ),
      );
    });

    test('round trip exercises session, context biasing, and teardown', () {
      final models = bindings.loadModels(
        Uint8List.fromList([1, 2, 3]),
        Uint8List.fromList([4, 5, 6]),
      );
      expect(models, isNot(ffi.nullptr));
      bindings.setThreads(models, 2);

      // sessionNew failure on null models pointer.
      expect(
        () => bindings.sessionNew(ffi.nullptr),
        throwsA(isA<TranscribeEngineException>()),
      );

      final session = bindings.sessionNew(
        models,
        langs: 'ru',
        startLang: 'ru',
        beam: 4,
        lowCpu: true,
      );
      expect(session, isNot(ffi.nullptr));

      bindings
        ..sessionSetContext(ffi.nullptr, title: 'ignored')
        ..sessionSetContext(
          session,
          title: 'Бородино',
          description: 'Скажи-ка, дядя, ведь недаром Москва...',
          caption: 'Лермонтов',
          score: 1.5,
        );
      expect(
        bindings.sessionPush(session, Float32List(160)),
        contains('t=Бородино|d=Скажи-ка, дядя, ведь недаром Москва...'),
      );
      expect(
        bindings.sessionFinish(session),
        contains('c=Лермонтов|s=1.5'),
      );

      // Clearing context passes null pointers cleanly.
      bindings.sessionSetContext(session);
      expect(
        bindings.sessionFinish(session),
        contains('t=|d=|c=|s=0.0'),
      );

      // Null session handles return empty JSON arrays safely.
      expect(bindings.sessionPush(ffi.nullptr, Float32List(4)), '[]');
      expect(bindings.sessionFinish(ffi.nullptr), '[]');

      bindings
        ..sessionFree(session)
        ..sessionFree(ffi.nullptr)
        ..freeModels(models)
        ..freeModels(ffi.nullptr);
    });
  });
}
