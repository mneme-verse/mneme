// coverage:ignore-file
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart';
import 'package:mneme/db/corpus_body_carry_over_drift.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_installer_web.dart';

String _corpusDbName({
  required String name,
  required bool demoMode,
  String? corpusVersion,
}) {
  final versionSlug = (corpusVersion ?? corpusDataVersion).replaceAll(
    RegExp('[^A-Za-z0-9]'),
    '_',
  );
  final activeSha = demoMode ? null : _readFirstCorpusShaSync(name);
  final shaTag = activeSha != null && activeSha.length >= 8
      ? '_${activeSha.substring(0, 8)}'
      : '';
  return demoMode ? 'corpus_demo_$name' : 'corpus_${name}_v$versionSlug$shaTag';
}

/// Returns the filename of a cached corpus archive for [name] that still needs
/// to be unpacked into browser storage, or `null` when none is pending.
Future<String?> findPendingCorpusPackId({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) async {
  if (demoMode) return null;
  String? candidateId;
  for (final candidate in corpusPackCandidates(name)) {
    if (readCachedCorpusShaSync(candidate) != null) {
      candidateId = candidate;
      break;
    }
  }
  if (candidateId == null) return null;
  final dbName = _corpusDbName(
    name: name,
    demoMode: false,
    corpusVersion: corpusVersion,
  );
  try {
    final probe = await WasmDatabase.probe(
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      databaseName: dbName,
    );
    if (probe.existingDatabases.any((e) => e.$2 == dbName)) return null;
  } on Object catch (_) {}
  return candidateId;
}

/// Returns the filename of a cached L2 FTS archive for [name] that still needs
/// to be unpacked into browser storage, or `null` when none is pending.
Future<String?> findPendingFtsPackId({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) async {
  if (demoMode) return null;
  String? ftsId;
  for (final candidate in ftsPackCandidates(name)) {
    if (readCachedCorpusShaSync(candidate) != null) {
      ftsId = candidate;
      break;
    }
  }
  if (ftsId == null) return null;
  final versionSlug = (corpusVersion ?? corpusDataVersion).replaceAll(
    RegExp('[^A-Za-z0-9]'),
    '_',
  );
  final ftsSha = readCachedCorpusShaSync(ftsId);
  final shaTag = ftsSha != null && ftsSha.length >= 8
      ? '_${ftsSha.substring(0, 8)}'
      : '';
  final ftsDbName = 'fts_${name}_v$versionSlug$shaTag';
  try {
    final probe = await WasmDatabase.probe(
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      databaseName: ftsDbName,
    );
    if (probe.existingDatabases.any((e) => e.$2 == ftsDbName)) return null;
  } on Object catch (_) {}
  return ftsId;
}

/// Decompresses the cached corpus pack for [name] and initializes the browser
/// database in OPFS/IndexedDB, reporting extraction and preparation progress.
Future<void> prepareCorpusDatabase({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
  InstallCancelToken? cancelToken,
  void Function(ExtractionProgress progress)? onProgress,
}) async {
  if (demoMode) return;
  final dbName = _corpusDbName(
    name: name,
    demoMode: false,
    corpusVersion: corpusVersion,
  );
  WasmProbeResult? probe;
  final staleEntries = <ExistingDatabase>[];
  try {
    probe = await WasmDatabase.probe(
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      databaseName: dbName,
    );
    final recordedPrev = readActiveCorpusDbSync(name);
    final prefix = 'corpus_${name}_v';
    for (final entry in probe.existingDatabases) {
      if (entry.$2 == dbName) continue;
      if (entry.$2 == recordedPrev) {
        staleEntries.insert(0, entry);
      } else if (entry.$2.startsWith(prefix)) {
        staleEntries.add(entry);
      }
    }
    if (probe.existingDatabases.any((e) => e.$2 == dbName)) {
      for (final stale in staleEntries) {
        try {
          await probe.deleteDatabase(stale);
        } on Object catch (e) {
          debugPrint('Failed to delete stale corpus DB "${stale.$2}": $e');
        }
      }
      writeActiveCorpusDbSync(name, dbName);
      return;
    }
  } on Object catch (e) {
    debugPrint('Corpus DB probe skipped for "$name": $e');
  }

  String? activeCandidate;
  Uint8List? bytes;
  for (final candidate in corpusPackCandidates(name)) {
    if (readCachedCorpusShaSync(candidate) == null) continue;
    activeCandidate = candidate;
    try {
      bytes = await readCachedCorpusBytes(
        candidate,
        cancelToken: cancelToken,
        onProgress: (processed, total) {
          onProgress?.call(
            ExtractionProgress(
              stage: ExtractionStage.extracting,
              processedBytes: processed,
              totalBytes: total,
            ),
          );
        },
      );
    } on InstallCanceledException {
      unmarkReadyCachedResource('corpora', candidate);
      rethrow;
    }
    break;
  }
  if (bytes == null || activeCandidate == null) return;
  if (cancelToken?.isCanceled ?? false) {
    unmarkReadyCachedResource('corpora', activeCandidate);
    throw InstallCanceledException(activeCandidate);
  }

  onProgress?.call(const ExtractionProgress(stage: ExtractionStage.preparing));
  final result = await WasmDatabase.open(
    databaseName: dbName,
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
    initializeDatabase: () async => bytes,
  );
  final db = AppDatabase(result.resolvedExecutor);
  try {
    await db.customSelect('SELECT 1').get();
    if (probe != null && staleEntries.isNotEmpty) {
      await _carryOverStaleWebCorpus(
        name: name,
        probe: probe,
        targetDb: db,
        staleEntries: staleEntries,
      );
    }
    if (probe != null) {
      for (final stale in staleEntries) {
        try {
          await probe.deleteDatabase(stale);
        } on Object catch (e) {
          debugPrint('Failed to delete stale corpus DB "${stale.$2}": $e');
        }
      }
    }
    writeActiveCorpusDbSync(name, dbName);
  } finally {
    await db.close();
  }
}

/// Opens the corpus database for [name] in browser storage (OPFS / IndexedDB).
///
/// When [demoMode] is false, initializes the database from the cached
/// Cloudflare R2 corpus pack stored in browser Cache Storage, carrying over
/// unchanged downloaded poem bodies from any previous corpus database before
/// deleting stale entries. When [demoMode] is true (no R2 URL configured),
/// opens a lightweight demo database populated by [seedDatabase] plus its
/// recitation passage index before the first query.
QueryExecutor openCorpusConnection({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) {
  return LazyDatabase(() async {
    final dbName = _corpusDbName(
      name: name,
      demoMode: demoMode,
      corpusVersion: corpusVersion,
    );
    WasmProbeResult? probe;
    var alreadyExists = false;
    final staleEntries = <ExistingDatabase>[];
    if (!demoMode) {
      try {
        probe = await WasmDatabase.probe(
          sqlite3Uri: Uri.parse('sqlite3.wasm'),
          driftWorkerUri: Uri.parse('drift_worker.js'),
          databaseName: dbName,
        );
        alreadyExists = probe.existingDatabases.any((e) => e.$2 == dbName);
        final recordedPrev = readActiveCorpusDbSync(name);
        final prefix = 'corpus_${name}_v';
        for (final entry in probe.existingDatabases) {
          if (entry.$2 == dbName) continue;
          if (entry.$2 == recordedPrev) {
            staleEntries.insert(0, entry);
          } else if (entry.$2.startsWith(prefix)) {
            staleEntries.add(entry);
          }
        }
      } on Object catch (e) {
        debugPrint('Corpus DB probe skipped for "$name": $e');
      }
    }

    if (!demoMode && alreadyExists && probe != null) {
      final existingEntry = probe.existingDatabases
          .where((e) => e.$2 == dbName)
          .firstOrNull;
      final existingImpl = existingEntry == null
          ? null
          : probe.availableStorages
                .where((impl) => impl.storageApi == existingEntry.$1)
                .firstOrNull;
      if (existingEntry != null && existingImpl != null) {
        var corrupt = false;
        QueryExecutor? probeExecutor;
        try {
          probeExecutor = await probe.open(
            existingImpl,
            existingEntry.$2,
            enableMigrations: false,
          );
          await probeExecutor.ensureOpen(_NoopQueryExecutorUser());
          await probeExecutor.runSelect('PRAGMA user_version;', []);
        } on Object catch (e) {
          debugPrint('Recovering corrupt web corpus DB "$dbName": $e');
          corrupt = true;
        } finally {
          try {
            await probeExecutor?.close();
          } on Object catch (_) {}
        }
        if (corrupt) {
          try {
            await probe.deleteDatabase(existingEntry);
          } on Object catch (_) {}
          alreadyExists = false;
        }
      }
    }

    final result = await WasmDatabase.open(
      databaseName: dbName,
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      initializeDatabase: demoMode ? null : () => _readFirstCorpusBytes(name),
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
      return executor;
    }

    if (probe != null && !alreadyExists && staleEntries.isNotEmpty) {
      // Do not close targetDb: caller owns executor.
      await _carryOverStaleWebCorpus(
        name: name,
        probe: probe,
        targetDb: AppDatabase(executor),
        staleEntries: staleEntries,
      );
    }

    if (probe != null) {
      for (final stale in staleEntries) {
        try {
          await probe.deleteDatabase(stale);
        } on Object catch (e) {
          debugPrint('Failed to delete stale corpus DB "${stale.$2}": $e');
        }
      }
    }
    writeActiveCorpusDbSync(name, dbName);
    return executor;
  });
}

Future<void> _carryOverStaleWebCorpus({
  required String name,
  required WasmProbeResult probe,
  required AppDatabase targetDb,
  required List<ExistingDatabase> staleEntries,
}) async {
  final previousEntry = staleEntries.first;
  final prevImpl = probe.availableStorages
      .where((impl) => impl.storageApi == previousEntry.$1)
      .firstOrNull;
  if (prevImpl == null) return;
  AppDatabase? prevDb;
  try {
    final prevExecutor = await probe.open(
      prevImpl,
      previousEntry.$2,
      enableMigrations: false,
    );
    prevDb = AppDatabase(prevExecutor);
    final carried = await carryOverDownloadedBodiesBetweenDatabases(
      target: targetDb,
      previous: prevDb,
    );
    if (carried > 0) {
      debugPrint(
        'Carried over $carried downloaded poem bodies for "$name".',
      );
    }
  } on Object catch (e) {
    debugPrint('Corpus body carry-over skipped for "$name": $e');
  } finally {
    await prevDb?.close();
  }
}

/// Opens the optional L2 full-text index database for [name] in browser
/// storage when `<name>.fts.db.{zst,gz}` is cached.
///
/// Returns `null` when unavailable (e.g. demo mode or module not installed).
Future<FtsDatabase?> openFtsConnection({
  required String name,
  Object? supportDir,
  Object? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
  InstallCancelToken? cancelToken,
  void Function(ExtractionProgress progress)? onProgress,
}) async {
  if (demoMode) return null;
  String? ftsId;
  for (final candidate in ftsPackCandidates(name)) {
    if (readCachedCorpusShaSync(candidate) == null) continue;
    ftsId = candidate;
    break;
  }
  if (ftsId == null) return null;

  final versionSlug = (corpusVersion ?? corpusDataVersion).replaceAll(
    RegExp('[^A-Za-z0-9]'),
    '_',
  );
  final ftsSha = readCachedCorpusShaSync(ftsId);
  final shaTag = ftsSha != null && ftsSha.length >= 8
      ? '_${ftsSha.substring(0, 8)}'
      : '';
  final ftsDbName = 'fts_${name}_v$versionSlug$shaTag';

  WasmProbeResult? probe;
  var alreadyExists = false;
  ExistingDatabase? existingEntry;
  try {
    probe = await WasmDatabase.probe(
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      databaseName: ftsDbName,
    );
    existingEntry = probe.existingDatabases
        .where((e) => e.$2 == ftsDbName)
        .firstOrNull;
    alreadyExists = existingEntry != null;
  } on Object catch (e) {
    debugPrint('FTS DB probe skipped for "$name": $e');
  }

  Future<void> deleteStaleFtsDatabases() async {
    final activeProbe = probe;
    if (activeProbe == null) return;
    final prefix = 'fts_${name}_v';
    for (final stale in activeProbe.existingDatabases) {
      if (stale.$2 == ftsDbName || !stale.$2.startsWith(prefix)) continue;
      try {
        await activeProbe.deleteDatabase(stale);
      } on Object catch (e) {
        debugPrint('Failed to delete stale FTS DB "${stale.$2}": $e');
      }
    }
  }

  if (alreadyExists) {
    final existingResult = await WasmDatabase.open(
      databaseName: ftsDbName,
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
    );
    var corrupt = false;
    try {
      await existingResult.resolvedExecutor.ensureOpen(
        _NoopQueryExecutorUser(),
      );
      await existingResult.resolvedExecutor.runSelect(
        'PRAGMA user_version;',
        [],
      );
    } on Object catch (e) {
      debugPrint('Recovering corrupt web FTS DB "$ftsDbName": $e');
      corrupt = true;
    }
    if (!corrupt) {
      await deleteStaleFtsDatabases();
      return ExecutorFtsDatabase(existingResult.resolvedExecutor);
    }
    try {
      await existingResult.resolvedExecutor.close();
    } on Object catch (_) {}
    if (probe != null && existingEntry != null) {
      try {
        await probe.deleteDatabase(existingEntry);
      } on Object catch (_) {}
    }
  }

  Uint8List? bytes;
  try {
    bytes = await readCachedCorpusBytes(
      ftsId,
      cancelToken: cancelToken,
      onProgress: (processed, total) {
        onProgress?.call(
          ExtractionProgress(
            stage: ExtractionStage.extracting,
            processedBytes: processed,
            totalBytes: total,
          ),
        );
      },
    );
  } on InstallCanceledException {
    unmarkReadyCachedResource('corpora', ftsId);
    rethrow;
  }
  if (bytes == null) return null;
  if (cancelToken?.isCanceled ?? false) {
    unmarkReadyCachedResource('corpora', ftsId);
    throw InstallCanceledException(ftsId);
  }

  onProgress?.call(const ExtractionProgress(stage: ExtractionStage.preparing));
  final result = await WasmDatabase.open(
    databaseName: ftsDbName,
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
    initializeDatabase: () async => bytes,
  );
  await deleteStaleFtsDatabases();
  return ExecutorFtsDatabase(result.resolvedExecutor);
}

class _NoopQueryExecutorUser extends QueryExecutorUser {
  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}

String? _readFirstCorpusShaSync(String name) {
  for (final candidate in corpusPackCandidates(name)) {
    final sha = readCachedCorpusShaSync(candidate);
    if (sha != null) return sha;
  }
  return null;
}

Future<Uint8List?> _readFirstCorpusBytes(String name) async {
  for (final candidate in corpusPackCandidates(name)) {
    final bytes = await readCachedCorpusBytes(candidate);
    if (bytes != null) return bytes;
  }
  return null;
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
