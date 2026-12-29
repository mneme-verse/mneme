import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Ordered archive filename candidates for a full corpus database pack
/// (Zstandard preferred, legacy gzip fallback).
List<String> fullPackCandidates(String language) => [
  '$language.db.zst',
  '$language.db.gz',
];

/// Ordered archive filename candidates for an L0 catalog database pack
/// (Zstandard preferred, legacy gzip fallback).
List<String> catalogPackCandidates(String language) => [
  '$language.catalog.db.zst',
  '$language.catalog.db.gz',
];

/// Ordered archive filename candidates for any primary corpus database pack
/// (full packs before catalogs, Zstandard before gzip).
List<String> corpusPackCandidates(String language) => [
  ...fullPackCandidates(language),
  ...catalogPackCandidates(language),
];

/// Ordered archive filename candidates for an L2 standalone FTS index pack
/// (Zstandard preferred, legacy gzip fallback).
List<String> ftsPackCandidates(String language) => [
  '$language.fts.db.zst',
  '$language.fts.db.gz',
];

/// Ordered archive filename candidates for an L1 corpus shard pack
/// (Zstandard preferred, legacy gzip fallback).
List<String> shardPackCandidates(String language, String shardId) => [
  '$language.shard.$shardId.db.zst',
  '$language.shard.$shardId.db.gz',
];

/// True when [id] names a full or catalog corpus pack for [language].
bool isCorpusPackIdForLanguage(String id, String language) =>
    corpusPackCandidates(language).contains(id);

/// True when [id] names an L2 FTS index pack for [language].
bool isFtsPackIdForLanguage(String id, String language) =>
    ftsPackCandidates(language).contains(id);

/// True when [bytes] begins with the RFC 8878 Zstandard frame magic number.
bool isZstdBytes(Uint8List bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x28 &&
    bytes[1] == 0xB5 &&
    bytes[2] == 0x2F &&
    bytes[3] == 0xFD;

/// True when [bytes] begins with the RFC 1952 gzip header magic bytes.
bool isGzipBytes(Uint8List bytes) =>
    bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;

/// Decompresses a Zstandard frame using the pure-Dart RFC 8878 decoder.
Uint8List decodeZstdBytes(Uint8List raw) =>
    Uint8List.fromList(ZstdDecoder().decodeBytes(raw));

/// Decompresses [raw] according to [filename] extension or magic header.
Uint8List decodeCorpusArchiveBytes(Uint8List raw, {String filename = ''}) {
  if (filename.endsWith('.zst') || isZstdBytes(raw)) {
    return decodeZstdBytes(raw);
  }
  if (filename.endsWith('.gz') || isGzipBytes(raw)) {
    return Uint8List.fromList(const GZipDecoder().decodeBytes(raw));
  }
  return raw;
}
