// CLI search evaluation harness comparing FTS5 BM25, Semantic, and Hybrid RRF.
// ignore_for_file: avoid_print
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:drift/native.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/search/hybrid_ranker.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/vector_index.dart';

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption('db', mandatory: true, help: 'Path to SQLite corpus .db file')
    ..addOption('model', help: 'Path to MNE1 model (.bin or .bin.gz)')
    ..addOption('vectors', help: 'Path to MNV1 vector index (.bin or .bin.gz)')
    ..addOption('lang', defaultsTo: 'ru', help: 'Corpus language code')
    ..addOption('limit', defaultsTo: '10', help: 'Top K results to print')
    ..addFlag('help', abbr: 'h', negatable: false);

  final parsed = parser.parse(args);
  if (parsed['help'] as bool) {
    print(
      'Usage: dart run tool/search_eval.dart --db <path> '
      '[--model <path>] [--vectors <path>] [--lang ru] [--limit 10] '
      '[query ...]',
    );
    print(parser.usage);
    return;
  }

  final dbFile = File(parsed['db'] as String);
  if (!dbFile.existsSync()) {
    stderr.writeln('Database file not found: ${dbFile.path}');
    exit(1);
  }

  final lang = parsed['lang'] as String;
  final limit = int.tryParse(parsed['limit'] as String) ?? 10;
  final modelPath = parsed['model'] as String?;
  final vecPath = parsed['vectors'] as String?;

  final db = AppDatabase(NativeDatabase(dbFile));
  final repo = PoetryRepository(db, language: lang);

  StaticEmbedder? embedder;
  VectorIndex? index;
  if (modelPath != null && vecPath != null) {
    embedder = StaticEmbedder.fromBytes(_readPossiblyGzipped(File(modelPath)));
    index = VectorIndex.fromBytes(_readPossiblyGzipped(File(vecPath)));
    print(
      'Loaded MNE1 (${embedder.vocabSize} tokens, ${embedder.dims}d) '
      'and MNV1 (${index.count} vectors, ${index.uniquePoemCount} poems)',
    );
  }

  final queries = parsed.rest.isNotEmpty ? parsed.rest : _readStdinQueries();

  final titleCache = <String, String>{};
  Future<String> describe(String key) async {
    final cached = titleCache[key];
    if (cached != null) return cached;
    final poem = await repo.getPoemByKey(key, language: lang);
    final label = poem == null ? key : '${poem.authorNames} — ${poem.title}';
    titleCache[key] = label;
    return label;
  }

  for (final query in queries) {
    print('\n=== Query: "$query" ===');
    final ftsWatch = Stopwatch()..start();
    final ftsPoems = await repo.searchPoems(query, [lang], limit: limit);
    ftsWatch.stop();
    final ftsKeys = [for (final p in ftsPoems) p.poemKey];

    print('\n[FTS5 BM25] (${ftsWatch.elapsedMilliseconds} ms)');
    for (var i = 0; i < ftsPoems.length; i++) {
      final p = ftsPoems[i];
      print('  ${i + 1}. ${p.authorNames} — ${p.title}');
    }

    if (embedder != null && index != null) {
      final vecWatch = Stopwatch()..start();
      final qVec = embedder.embed(query);
      final vecHits = qVec == null
          ? const <VectorSearchHit>[]
          : index.search(qVec, limit: limit);
      vecWatch.stop();
      final semKeys = [for (final h in vecHits) h.poemKey];

      print('\n[Semantic MNV1] (${vecWatch.elapsedMilliseconds} ms)');
      for (var i = 0; i < vecHits.length; i++) {
        final h = vecHits[i];
        final label = await describe(h.poemKey);
        print('  ${i + 1}. (${h.score.toStringAsFixed(3)}) $label');
      }

      final fused = fuseRrf(
        lexicalKeys: ftsKeys,
        semanticKeys: semKeys,
        limit: limit,
      );
      print('\n[Hybrid RRF]');
      for (var i = 0; i < fused.length; i++) {
        final item = fused[i];
        final label = await describe(item.poemKey);
        print(
          '  ${i + 1}. [${item.source.name}] '
          '(${item.score.toStringAsFixed(4)}) $label',
        );
      }
    }
  }

  await db.close();
}

Uint8List _readPossiblyGzipped(File file) {
  final raw = file.readAsBytesSync();
  if (file.path.endsWith('.gz')) {
    return Uint8List.fromList(GZipCodec().decode(raw));
  }
  return raw;
}

List<String> _readStdinQueries() {
  final out = <String>[];
  while (true) {
    final line = stdin.readLineSync();
    if (line == null) break;
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) out.add(trimmed);
  }
  return out;
}
