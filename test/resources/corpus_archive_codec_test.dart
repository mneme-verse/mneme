import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/resource_types.dart';

void main() {
  test('candidate filename helpers prefer .zst before .gz', () {
    expect(fullPackCandidates('ru'), ['ru.db.zst', 'ru.db.gz']);
    expect(
      catalogPackCandidates('en'),
      ['en.catalog.db.zst', 'en.catalog.db.gz'],
    );
    expect(corpusPackCandidates('ru'), [
      'ru.db.zst',
      'ru.db.gz',
      'ru.catalog.db.zst',
      'ru.catalog.db.gz',
    ]);
    expect(ftsPackCandidates('ru'), ['ru.fts.db.zst', 'ru.fts.db.gz']);
    expect(
      shardPackCandidates('en', 'a11'),
      ['en.shard.a11.db.zst', 'en.shard.a11.db.gz'],
    );
    expect(isCorpusPackIdForLanguage('ru.db.zst', 'ru'), isTrue);
    expect(isCorpusPackIdForLanguage('ru.catalog.db.gz', 'ru'), isTrue);
    expect(isCorpusPackIdForLanguage('ru.fts.db.zst', 'ru'), isFalse);
    expect(isFtsPackIdForLanguage('ru.fts.db.zst', 'ru'), isTrue);
    expect(isFtsPackIdForLanguage('ru.fts.db.gz', 'ru'), isTrue);
    expect(isFtsPackIdForLanguage('en.fts.db.zst', 'ru'), isFalse);
  });

  test(
    'magic detection and decompression handle zstd, gzip, and raw bytes',
    () {
      final plain = Uint8List.fromList('Привет, мир! Hello, poetry.'.codeUnits);
      final zst = ZstdEncoder().encodeBytes(plain);
      final gz = Uint8List.fromList(GZipCodec().encode(plain));

      expect(isZstdBytes(zst), isTrue);
      expect(isZstdBytes(gz), isFalse);
      expect(isZstdBytes(Uint8List.fromList([0x28, 0xB5])), isFalse);

      expect(isGzipBytes(gz), isTrue);
      expect(isGzipBytes(zst), isFalse);
      expect(isGzipBytes(Uint8List.fromList([0x1F])), isFalse);

      expect(decodeZstdBytes(zst), plain);
      expect(
        decodeCorpusArchiveBytes(zst, filename: 'ru.catalog.db.zst'),
        plain,
      );
      expect(decodeCorpusArchiveBytes(zst), plain);
      expect(decodeCorpusArchiveBytes(gz, filename: 'ru.catalog.db.gz'), plain);
      expect(decodeCorpusArchiveBytes(gz), plain);
      expect(decodeCorpusArchiveBytes(plain, filename: 'raw.bin'), plain);
    },
  );

  group('decodeZstdBytesAsync', () {
    test(
      'decodes in chunks, reports progress, and yields on slow input',
      () async {
        // Compress pseudo-random bytes so the archive spans >16ms.
        final plain = Uint8List(512 * 1024);
        var seed = 0x12345678;
        for (var i = 0; i < plain.length; i++) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          plain[i] = (seed >> 16) & 0xff;
        }
        final zst = Uint8List.fromList(
          ZstdEncoder(level: 1).encodeBytes(plain),
        );
        final progress = <(int, int)>[];
        var stalled = false;

        final decoded = await decodeZstdBytesAsync(
          zst,
          chunkSize: 1024,
          onProgress: (processed, total) {
            progress.add((processed, total));
            if (!stalled && processed > 0 && processed < total) {
              stalled = true;
              final sw = Stopwatch()..start();
              while (sw.elapsedMilliseconds < 20) {}
            }
          },
        );

        expect(decoded, plain);
        expect(progress.first, (0, zst.length));
        expect(progress.last, (zst.length, zst.length));
        expect(progress.length, greaterThan(2));
      },
    );

    test('honors cancellation before, during, and after chunk loop', () async {
      final plain = Uint8List.fromList(List.generate(4096, (i) => i % 251));
      final zst = Uint8List.fromList(ZstdEncoder().encodeBytes(plain));

      await expectLater(
        () => decodeZstdBytesAsync(
          zst,
          isCanceled: () => true,
          resourceId: 'before.zst',
        ),
        throwsA(
          isA<InstallCanceledException>().having(
            (e) => e.resourceId,
            'resourceId',
            'before.zst',
          ),
        ),
      );

      var cancelMid = false;
      await expectLater(
        () => decodeZstdBytesAsync(
          zst,
          chunkSize: 16,
          onProgress: (processed, total) {
            if (processed > 0) cancelMid = true;
          },
          isCanceled: () => cancelMid,
          resourceId: 'mid.zst',
        ),
        throwsA(
          isA<InstallCanceledException>().having(
            (e) => e.resourceId,
            'resourceId',
            'mid.zst',
          ),
        ),
      );

      var cancelAfterLast = false;
      var checks = 0;
      await expectLater(
        () => decodeZstdBytesAsync(
          zst,
          chunkSize: zst.length,
          onProgress: (processed, total) {
            if (processed == total) cancelAfterLast = true;
          },
          isCanceled: () {
            checks++;
            // Return true only on the final check after decoderSink.close().
            return cancelAfterLast && checks >= 3;
          },
          resourceId: 'after.zst',
        ),
        throwsA(
          isA<InstallCanceledException>().having(
            (e) => e.resourceId,
            'resourceId',
            'after.zst',
          ),
        ),
      );
    });
  });

  test('InstallCancelToken notifies listeners once and handles late add', () {
    final token = InstallCancelToken();
    var calls = 0;
    var removedCalls = 0;
    void removedListener() => removedCalls++;
    token
      ..addListener(() => calls++)
      ..addListener(removedListener)
      ..removeListener(removedListener)
      ..cancel()
      ..cancel();
    expect(calls, 1);
    expect(removedCalls, 0);

    var lateCalls = 0;
    token.addListener(() => lateCalls++);
    expect(lateCalls, 1);
  });
}
