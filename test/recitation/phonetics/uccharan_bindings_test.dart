import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/phonetics/uccharan_bindings.dart';
import 'package:mneme/recitation/phonetics/uccharan_phonemizer.dart';

void main() {
  group('UccharanBindings and UccharanPhonemizer over stub library', () {
    late UccharanBindings bindings;
    late Directory workDir;
    late String stubPath;

    setUpAll(() async {
      workDir = Directory.systemTemp.createTempSync('stub-uccharan-');
      addTearDown(() => workDir.deleteSync(recursive: true));
      stubPath = '${workDir.path}/libstub_uccharan.so';
      final compile = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-O1',
        '-o',
        stubPath,
        'test/recitation/phonetics/stub_uccharan.c',
      ]);
      if (compile.exitCode != 0) {
        markTestSkipped('no C toolchain: ${compile.stderr}');
      }
      bindings = UccharanBindings.fromLibrary(
        ffi.DynamicLibrary.open(stubPath),
      );
    });

    test('reports version, lastError, and candidate library paths', () {
      expect(bindings.version(), '1.2.2-stub');
      expect(bindings.lastError(), 'stub error');
      final candidates = UccharanBindings.libraryCandidates();
      expect(candidates.first, 'libuccharan.so');
      expect(candidates.toSet(), hasLength(candidates.length));
      if (Platform.isLinux) {
        expect(candidates, hasLength(2));
        expect(candidates[1], endsWith('lib/libuccharan.so'));
      }
    });

    test('openLibrary throws ArgumentError when candidates are missing', () {
      expect(
        () => UccharanBindings.openLibrary(
          candidates: const ['libuccharan_nonexistent_test.so'],
        ),
        throwsArgumentError,
      );
    });

    test('tryCreate returns null when native library cannot be opened', () {
      expect(
        UccharanPhonemizer.tryCreate(
          open: () => UccharanBindings.fromLibrary(
            UccharanBindings.openLibrary(
              candidates: const ['libuccharan_nonexistent_test.so'],
            ),
          ),
        ),
        isNull,
      );
    });

    test('exercises loadPack, phonemize, null guards, and dispose', () async {
      final handle = bindings.create();
      expect(handle, isNot(ffi.nullptr));
      expect(
        bindings.loadPack(ffi.nullptr, Uint8List.fromList([0x55])),
        isFalse,
      );
      expect(bindings.loadPack(handle, Uint8List(0)), isFalse);
      expect(bindings.loadPack(handle, Uint8List.fromList([0x55])), isTrue);
      expect(bindings.loadPack(handle, Uint8List.fromList([0x00])), isFalse);

      expect(bindings.phonemize(ffi.nullptr, 'monsieur', 'fr'), isNull);
      expect(bindings.phonemize(handle, '', 'fr'), isNull);
      expect(bindings.phonemize(handle, 'monsieur', ''), isNull);
      expect(bindings.phonemize(handle, 'fail', 'fr'), isNull);
      expect(bindings.phonemize(handle, 'blank', 'fr'), isNull);
      expect(bindings.phonemize(handle, 'monsieur', 'fr'), 'məsjˈø');
      bindings
        ..free(handle)
        ..free(ffi.nullptr);

      final phonemizer = UccharanPhonemizer.tryCreate(open: () => bindings)!;
      expect(phonemizer.isAvailable, isTrue);
      await phonemizer.prepare();
      expect(phonemizer.loadPack(Uint8List.fromList([0x55])), isTrue);
      expect(phonemizer.phonemize('monsieur', 'fr'), 'məsjˈø');
      expect(phonemizer.phonemize('', 'fr'), isNull);
      expect(phonemizer.phonemize('monsieur', ''), isNull);
      phonemizer
        ..dispose()
        ..dispose();
      expect(phonemizer.isAvailable, isFalse);
      expect(phonemizer.loadPack(Uint8List.fromList([0x55])), isFalse);
      expect(phonemizer.phonemize('monsieur', 'fr'), isNull);
    });

    test(
      'alignRecitation matches Monsieur l’Abbé via stub UccharanPhonemizer',
      () {
        final phonemizer = UccharanPhonemizer(open: () => bindings);
        addTearDown(phonemizer.dispose);

        for (final heard in [
          const ['месье', 'лабе', 'француз', 'убогой'],
          const ['мсье', 'лаббе', 'француз', 'убогой'],
        ]) {
          final result = alignRecitation(
            expectedKeys: const ['monsieur', "l'abbé", 'француз', 'убогой'],
            hypothesisKeys: heard,
            phonemizer: phonemizer,
          );
          expect(result.extraWords, 0);
          expect(result.matchedWords, 4);
          expect(
            result.words.map((w) => w.verdict),
            everyElement(WordVerdict.correct),
          );
        }
      },
    );
  });

  group('Real libuccharan.so integration', () {
    test('phonemizes Monsieur (fr) and matches месье when built', () {
      const candidate = '/tmp/uccharan-target/release/libuccharan.so';
      if (!File(candidate).existsSync()) {
        markTestSkipped('real libuccharan.so not built at $candidate');
        return;
      }
      final phonemizer = UccharanPhonemizer(
        open: () => UccharanBindings.fromLibrary(
          ffi.DynamicLibrary.open(candidate),
        ),
      );
      addTearDown(phonemizer.dispose);

      expect(phonemizer.phonemize('Monsieur', 'fr'), 'məsjˈø');
      expect(phonemizer.phonemize('месье', 'ru'), 'mʲˈesʲjə');
      final result = alignRecitation(
        expectedKeys: const ['monsieur', "l'abbé", 'француз', 'убогой'],
        hypothesisKeys: const ['месье', 'лабе', 'француз', 'убогой'],
        phonemizer: phonemizer,
      );
      expect(result.extraWords, 0);
      expect(result.matchedWords, 4);
      expect(
        result.words.map((w) => w.verdict),
        everyElement(WordVerdict.correct),
      );
    });
  });
}
