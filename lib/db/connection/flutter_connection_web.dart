// coverage:ignore-file
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_installer_web.dart';

/// Opens the corpus database for [name] in browser storage (OPFS / IndexedDB).
///
/// When [demoMode] is false, initializes the database from the gunzipped
/// Cloudflare R2 corpus pack stored in browser Cache Storage. When [demoMode]
/// is true (no R2 URL configured), opens a lightweight demo database populated
/// by [seedDatabase] plus its recitation passage index before the first query.
QueryExecutor openCorpusConnection({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) {
  final versionSlug = (corpusVersion ?? corpusDataVersion).replaceAll(
    RegExp('[^A-Za-z0-9]'),
    '_',
  );
  final activeSha = demoMode
      ? null
      : readCachedCorpusShaSync('$name.db.gz') ??
            readCachedCorpusShaSync('$name.catalog.db.gz');
  final shaTag = activeSha != null && activeSha.length >= 8
      ? '_${activeSha.substring(0, 8)}'
      : '';
  final dbName = demoMode
      ? 'corpus_demo_$name'
      : 'corpus_${name}_v$versionSlug$shaTag';

  return LazyDatabase(() async {
    final result = await WasmDatabase.open(
      databaseName: dbName,
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      initializeDatabase: demoMode
          ? null
          : () async =>
                await readCachedCorpusBytes('$name.db.gz') ??
                await readCachedCorpusBytes('$name.catalog.db.gz'),
    );

    if (result.missingFeatures.isNotEmpty) {
      debugPrint(
        'Corpus DB "$dbName" using ${result.chosenImplementation}; '
        'missing features: ${result.missingFeatures}',
      );
    }

    final executor = result.resolvedExecutor;
    if (demoMode) {
      // Seed synchronously before returning the executor so the first UI
      // query sees all demo authors, poems, and recitation passages.
      final seeder = AppDatabase(executor);
      await _seedDemoIfEmpty(seeder, name);
    }
    return executor;
  });
}

/// Opens the optional L2 full-text index database for [name] in browser
/// storage when `<name>.fts.db.gz` is cached.
///
/// Returns `null` when unavailable (e.g. demo mode or module not installed).
Future<FtsDatabase?> openFtsConnection({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) async {
  if (demoMode) return null;
  final bytes = await readCachedCorpusBytes('$name.fts.db.gz');
  if (bytes == null) return null;

  final versionSlug = (corpusVersion ?? corpusDataVersion).replaceAll(
    RegExp('[^A-Za-z0-9]'),
    '_',
  );
  final ftsSha = readCachedCorpusShaSync('$name.fts.db.gz');
  final shaTag = ftsSha != null && ftsSha.length >= 8
      ? '_${ftsSha.substring(0, 8)}'
      : '';
  final result = await WasmDatabase.open(
    databaseName: 'fts_${name}_v$versionSlug$shaTag',
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
    initializeDatabase: () async => bytes,
  );
  return ExecutorFtsDatabase(result.resolvedExecutor);
}

Future<void> _seedDemoIfEmpty(AppDatabase db, String language) async {
  final existing = await (db.select(db.poems)..limit(1)).get();
  if (existing.isNotEmpty) return;
  await seedDatabase(db, language: language);
  final poems = await db.select(db.poems).get();
  for (final poem in poems) {
    final normalized = normalizeRecitationText(poem.body);
    if (normalized.tokens.isEmpty) continue;
    await db
        .into(db.poemPassages)
        .insert(
          PoemPassagesCompanion.insert(
            poemId: poem.id,
            startToken: 0,
            endToken: normalized.tokens.length,
            searchText: normalized.anchorText,
          ),
        );
  }
  await db.customStatement(
    'INSERT INTO passages_fts (rowid, search_text) '
    'SELECT id, search_text FROM poem_passages',
  );
}
