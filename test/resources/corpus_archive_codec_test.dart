import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';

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
}
