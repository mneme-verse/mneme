import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:mneme/db/corpus_body_carry_over.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_types.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Returns the filename of a downloaded corpus archive for [name] that still
/// needs to be unpacked into `<documentsDir>/<name>.db`, or `null` when none
/// is pending.
Future<String?> findPendingCorpusPackId({
  required String name,
  required Directory supportDir,
  Directory? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) async {
  if (demoMode) return null;
  final dbFolder = await _resolveDocumentsDir(documentsDir);
  final file = File(p.join(dbFolder.path, '$name.db'));
  final pack = _findFirstExistingPack(supportDir, corpusPackCandidates(name));
  if (pack == null || _packInstalled(file, pack)) return null;
  return p.basename(pack.path);
}

/// Returns the filename of a downloaded L2 FTS archive for [name] that still
/// needs to be unpacked into `<documentsDir>/<name>.fts.db`, or `null` when
/// none is pending.
Future<String?> findPendingFtsPackId({
  required String name,
  required Directory supportDir,
  Directory? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
}) async {
  if (demoMode) return null;
  final dbFolder = await _resolveDocumentsDir(documentsDir);
  final file = File(p.join(dbFolder.path, '$name.fts.db'));
  final pack = _findFirstExistingPack(supportDir, ftsPackCandidates(name));
  if (pack == null || _packInstalled(file, pack)) return null;
  return p.basename(pack.path);
}

/// Unpacks any downloaded corpus archive for [name] into
/// `<documentsDir>/<name>.db`, reporting streaming extraction progress and
/// honoring cooperative cancellation.
///
/// On cancellation, deletes the temporary `.tmp` file and stashes the verified
/// archive at `<archive>.part` so retrying skips HTTP download.
Future<void> prepareCorpusDatabase({
  required String name,
  required Directory supportDir,
  Directory? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
  InstallCancelToken? cancelToken,
  void Function(ExtractionProgress progress)? onProgress,
}) async {
  if (demoMode) return;
  final dbFolder = await _resolveDocumentsDir(documentsDir);
  final file = File(p.join(dbFolder.path, '$name.db'));
  final activePack = _findFirstExistingPack(
    supportDir,
    corpusPackCandidates(name),
  );

  // Files below minMigratableCorpusSchemaVersion cannot be migrated in
  // place: drop them so provisioning reinstalls the current schema.
  await invalidateStaleCorpusSchema(file);

  if (activePack == null) return;
  if (!_packInstalled(file, activePack)) {
    final packId = p.basename(activePack.path);
    final String sha;
    try {
      sha = await _decompressAtomicallyAndHash(
        activePack,
        file,
        resourceId: packId,
        carryOverFromPrevious: true,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on InstallCanceledException {
      _stashArchiveForRetry(activePack);
      rethrow;
    }
    await _markPackInstalled(file, activePack);
    await _writePackShaMarker(activePack, sha);
    debugPrint(
      'Decompressed installed corpus pack "$packId" for "$name".',
    );
  } else {
    final sha = await _sha256File(activePack);
    await _writePackShaMarker(activePack, sha);
  }
  await _deletePackArchive(activePack);
}

/// Opens the corpus database for [name] (`ru`, `en`, ...).
///
/// An installed full corpus pack at `<supportDir>/corpora/<name>.db.{zst,gz}`
/// takes precedence over a catalog pack `<name>.catalog.db.{zst,gz}`, which
/// in turn takes precedence over a bundled asset `assets/database/<name>.db`.
/// The prepared `<name>.db` file itself is opened; drift never substitutes
/// its default `<name>.sqlite` path.
QueryExecutor openCorpusConnection({
  required String name,
  required Directory supportDir,
  // Overridable for tests; production uses the application documents dir.
  Directory? documentsDir,
}) {
  return LazyDatabase(() async {
    final dbFolder = await _resolveDocumentsDir(documentsDir);
    final file = File(p.join(dbFolder.path, '$name.db'));
    await prepareCorpusDatabase(
      name: name,
      supportDir: supportDir,
      documentsDir: dbFolder,
    );

    if (!file.existsSync()) {
      try {
        // We expect the asset to be at 'assets/database/$name.db'
        final blob = await rootBundle.load('assets/database/$name.db');
        await file.writeAsBytes(blob.buffer.asUint8List(), flush: true);
        debugPrint('Successfully copied pre-populated database from assets.');
      } on Object catch (e) {
        debugPrint('Error copying database asset: $e');
      }
    }

    return driftDatabase(
      name: name,
      native: DriftNativeOptions(
        databasePath: () async => file.path,
        // Explicit so opening never touches path_provider method channels
        // (and avoids /tmp on sandboxed platforms). drift_flutter calls
        // this once per process, so coverage cannot deterministically hit
        // it under randomized suite order.
        // coverage:ignore-start
        tempDirectoryPath: () async => supportDir.path,
        // coverage:ignore-end
      ),
    );
  });
}

/// Opens the optional L2 full-text index database for [name] if
/// `<supportDir>/corpora/<name>.fts.db.{zst,gz}` (or its unpacked `.sha256`
/// marker and `.fts.db`) is installed.
///
/// Deletes orphaned `<name>.fts.db` files and returns `null` when the L2 FTS
/// module is not present locally.
Future<FtsDatabase?> openFtsConnection({
  required String name,
  required Directory supportDir,
  Directory? documentsDir,
  bool demoMode = false,
  String? corpusVersion,
  InstallCancelToken? cancelToken,
  void Function(ExtractionProgress progress)? onProgress,
}) async {
  if (demoMode) return null;
  final corporaDir = p.join(supportDir.path, 'corpora');
  final candidates = [
    for (final id in ftsPackCandidates(name)) File(p.join(corporaDir, id)),
  ];
  final pack = _findFirstExistingPack(supportDir, ftsPackCandidates(name));
  final dbFolder = await _resolveDocumentsDir(documentsDir);
  final file = File(p.join(dbFolder.path, '$name.fts.db'));

  if (pack == null) {
    final hasShaMarker = candidates.any(
      (candidate) => File('${candidate.path}.sha256').existsSync(),
    );
    if (hasShaMarker && file.existsSync()) {
      return SqliteFtsDatabase(
        sqlite3.open(file.path, mode: OpenMode.readOnly),
      );
    }
    await deleteFtsDatabaseFiles(file);
    return null;
  }

  if (!_packInstalled(file, pack)) {
    final String sha;
    try {
      sha = await _decompressAtomicallyAndHash(
        pack,
        file,
        resourceId: p.basename(pack.path),
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on InstallCanceledException {
      _stashArchiveForRetry(pack);
      rethrow;
    }
    await _markPackInstalled(file, pack);
    await _writePackShaMarker(pack, sha);
    debugPrint('Decompressed installed FTS index pack for "$name".');
  } else {
    final sha = await _sha256File(pack);
    await _writePackShaMarker(pack, sha);
  }
  await _deletePackArchive(pack);
  return SqliteFtsDatabase(sqlite3.open(file.path, mode: OpenMode.readOnly));
}

/// Removes an unpacked FTS database and its sidecar files if present.
Future<void> deleteFtsDatabaseFiles(File file) async {
  for (final candidate in [
    file,
    File('${file.path}.pack'),
    File('${file.path}-wal'),
    File('${file.path}-shm'),
  ]) {
    if (candidate.existsSync()) {
      await candidate.delete();
    }
  }
}

File? _findFirstExistingPack(Directory supportDir, List<String> candidates) {
  final corporaDir = p.join(supportDir.path, 'corpora');
  for (final candidate in candidates) {
    final file = File(p.join(corporaDir, candidate));
    if (file.existsSync()) return file;
  }
  return null;
}

void _stashArchiveForRetry(File pack) {
  if (!pack.existsSync()) return;
  final partial = File('${pack.path}.part');
  if (partial.existsSync()) {
    partial.deleteSync();
  }
  pack.renameSync(partial.path);
}

Future<Directory> _resolveDocumentsDir(Directory? documentsDir) async =>
    documentsDir ?? await getApplicationDocumentsDirectory();

Future<int> _carryOverDownloadedBodiesInIsolate(
  String stagedPath,
  String previousPath,
) {
  return Isolate.run(
    () => carryOverDownloadedBodies(
      stagedPath: stagedPath,
      previousPath: previousPath,
    ),
  );
}

Future<String> _decompressAtomicallyAndHash(
  File pack,
  File destination, {
  required String resourceId,
  bool carryOverFromPrevious = false,
  InstallCancelToken? cancelToken,
  void Function(ExtractionProgress progress)? onProgress,
}) async {
  if (cancelToken?.isCanceled ?? false) {
    throw InstallCanceledException(resourceId);
  }
  final staging = File('${destination.path}.tmp');
  final receivePort = ReceivePort();
  SendPort? cancelPort;
  void onCancel() {
    cancelPort?.send('cancel');
  }

  cancelToken?.addListener(onCancel);
  final completer = Completer<String>();
  late final StreamSubscription<Object?> sub;
  sub = receivePort.listen((message) {
    if (message is SendPort) {
      cancelPort = message;
      // Defensive: only reached if cancel() races with Isolate.spawn startup.
      // coverage:ignore-start
      if (cancelToken?.isCanceled ?? false) {
        message.send('cancel');
      }
      // coverage:ignore-end
      return;
    }
    final parts = message! as List<Object?>;
    switch (parts[0]) {
      case 'progress':
        onProgress?.call(
          ExtractionProgress(
            stage: ExtractionStage.extracting,
            processedBytes: parts[1]! as int,
            totalBytes: parts[2]! as int,
          ),
        );
      case 'done':
        if (!completer.isCompleted) {
          completer.complete(parts[1]! as String);
        }
      case 'canceled':
        if (!completer.isCompleted) {
          completer.completeError(InstallCanceledException(resourceId));
        }
      case 'error':
        if (!completer.isCompleted) {
          completer.completeError(
            parts[1]!,
            StackTrace.fromString(parts[2]! as String),
          );
        }
    }
  });

  try {
    await Isolate.spawn(
      _decompressWorker,
      _DecompressRequest(
        packPath: pack.path,
        stagingPath: staging.path,
        decodeZstd: pack.path.endsWith('.zst'),
        sendPort: receivePort.sendPort,
      ),
    );
    final hash = await completer.future;
    // Defensive: only reached if cancel() loses the race with worker 'done';
    // cancellation during preparing is deterministically covered below.
    // coverage:ignore-start
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(resourceId);
    }
    // coverage:ignore-end
    onProgress?.call(
      const ExtractionProgress(stage: ExtractionStage.preparing),
    );
    if (carryOverFromPrevious && destination.existsSync()) {
      // Reuse poem bodies already downloaded into the database being replaced
      // when their content is unchanged, instead of re-downloading shards.
      final carried = await _carryOverDownloadedBodiesInIsolate(
        staging.path,
        destination.path,
      );
      if (carried > 0) {
        debugPrint('Carried over $carried downloaded poem bodies.');
      }
    }
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(resourceId);
    }
    await staging.rename(destination.path);
    return hash;
  } catch (_) {
    if (staging.existsSync()) {
      staging.deleteSync();
    }
    rethrow;
  } finally {
    cancelToken?.removeListener(onCancel);
    await sub.cancel();
    receivePort.close();
  }
}

class _DecompressRequest {
  const _DecompressRequest({
    required this.packPath,
    required this.stagingPath,
    required this.decodeZstd,
    required this.sendPort,
  });

  final String packPath;
  final String stagingPath;
  final bool decodeZstd;
  final SendPort sendPort;
}

class _DigestCollector implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest data) {
    digest = data;
  }

  @override
  void close() {}
}

Future<void> _decompressWorker(_DecompressRequest request) async {
  final controlPort = ReceivePort();
  var canceled = false;
  final controlSub = controlPort.listen((_) => canceled = true);
  request.sendPort.send(controlPort.sendPort);

  final staging = File(request.stagingPath);
  RandomAccessFile? raf;
  try {
    final packFile = File(request.packPath);
    final total = packFile.lengthSync();
    raf = staging.openSync(mode: FileMode.write);
    final outFile = raf;

    final digestSink = _DigestCollector();
    final hasher = sha256.startChunkedConversion(digestSink);
    final writeSink = ByteConversionSink.withCallback((bytes) {
      if (bytes.isNotEmpty) outFile.writeFromSync(bytes);
    });
    final decoderSink = request.decodeZstd
        ? zstdCodec.decoder.startChunkedConversion(writeSink)
        : gzip.decoder.startChunkedConversion(writeSink);

    var processed = 0;
    var lastPercent = -1;
    request.sendPort.send(['progress', 0, total]);

    await for (final chunk in packFile.openRead()) {
      if (canceled) break;
      hasher.add(chunk);
      decoderSink.add(chunk);
      processed += chunk.length;
      final percent = total > 0 ? (processed * 100) ~/ total : 100;
      if (percent > lastPercent) {
        lastPercent = percent;
        request.sendPort.send(['progress', processed, total]);
      }
    }

    if (canceled) {
      raf.closeSync();
      raf = null;
      if (staging.existsSync()) staging.deleteSync();
      request.sendPort.send(['canceled']);
      return;
    }

    decoderSink.close();
    hasher.close();
    raf
      ..flushSync()
      ..closeSync();
    raf = null;
    request.sendPort.send(['done', digestSink.digest.toString()]);
  } on Object catch (error, stackTrace) {
    raf?.closeSync();
    raf = null;
    if (staging.existsSync()) staging.deleteSync();
    request.sendPort.send(['error', error, stackTrace.toString()]);
  } finally {
    await controlSub.cancel();
    controlPort.close();
  }
}

Future<String> _sha256File(File pack) {
  final path = pack.path;
  return Isolate.run(
    () => sha256.convert(File(path).readAsBytesSync()).toString(),
  );
}

Future<void> _writePackShaMarker(File pack, String hexSha256) async {
  await File('${pack.path}.sha256').writeAsString(
    hexSha256.toLowerCase(),
    flush: true,
  );
}

Future<void> _deletePackArchive(File pack) async {
  if (pack.existsSync()) {
    await pack.delete();
  }
}

Future<void> invalidateStaleCorpusSchema(File file) async {
  if (!file.existsSync()) return;
  final probe = sqlite3.open(file.path);
  final int version;
  try {
    version = probe.select('PRAGMA user_version').single['user_version'] as int;
  } finally {
    probe.close();
  }
  // Only schemas below minMigratableCorpusSchemaVersion are dropped.
  // v2 migrates in place to v3 without losing merged shards; newer files
  // are left alone so drift can report them as unsupported.
  if (version < minMigratableCorpusSchemaVersion) {
    await file.delete();
    debugPrint(
      'Removed stale corpus database below schema '
      'v$minMigratableCorpusSchemaVersion.',
    );
  }
}

/// True when [file] was decompressed from this exact [pack] (compared by
/// filename, modification time, and size, without hashing hundreds of
/// megabytes on every launch).
bool _packInstalled(File file, File pack) {
  final marker = File('${file.path}.pack');
  if (!file.existsSync() || !marker.existsSync()) return false;
  final packStat = pack.statSync();
  final expected =
      '${p.basename(pack.path)}:'
      '${packStat.modified.millisecondsSinceEpoch}:${packStat.size}';
  return marker.readAsStringSync() == expected;
}

/// Records that [file] was decompressed from [pack].
Future<void> _markPackInstalled(File file, File pack) async {
  final packStat = pack.statSync();
  await File('${file.path}.pack').writeAsString(
    '${p.basename(pack.path)}:'
    '${packStat.modified.millisecondsSinceEpoch}:${packStat.size}',
    flush: true,
  );
}
