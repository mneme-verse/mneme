import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:mneme/db/corpus_body_carry_over.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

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
    final dbFolder = documentsDir ?? await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, '$name.db'));
    final corporaDir = p.join(supportDir.path, 'corpora');
    File? activePack;
    for (final candidate in corpusPackCandidates(name)) {
      final candidateFile = File(p.join(corporaDir, candidate));
      if (candidateFile.existsSync()) {
        activePack = candidateFile;
        break;
      }
    }

    // Files below minMigratableCorpusSchemaVersion cannot be migrated in
    // place: drop them so provisioning reinstalls the current schema.
    await invalidateStaleCorpusSchema(file);

    if (activePack != null) {
      if (!_packInstalled(file, activePack)) {
        final sha = await _decompressAtomicallyAndHash(
          activePack,
          file,
          carryOverFromPrevious: true,
        );
        await _markPackInstalled(file, activePack);
        await _writePackShaMarker(activePack, sha);
        debugPrint(
          'Decompressed installed corpus pack '
          '"${p.basename(activePack.path)}" for "$name".',
        );
      } else {
        final sha = await _sha256File(activePack);
        await _writePackShaMarker(activePack, sha);
      }
      await _deletePackArchive(activePack);
    } else if (!file.existsSync()) {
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
}) async {
  final corporaDir = p.join(supportDir.path, 'corpora');
  final candidates = [
    for (final id in ftsPackCandidates(name)) File(p.join(corporaDir, id)),
  ];
  File? pack;
  for (final candidate in candidates) {
    if (candidate.existsSync()) {
      pack = candidate;
      break;
    }
  }
  final dbFolder = documentsDir ?? await getApplicationDocumentsDirectory();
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
    final sha = await _decompressAtomicallyAndHash(pack, file);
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

Future<String> _decompressAtomicallyAndHash(
  File pack,
  File destination, {
  bool carryOverFromPrevious = false,
}) async {
  // Decompress to a temporary file and rename atomically, so an interruption
  // can never leave a truncated live database behind. Compute the SHA-256 of
  // the compressed archive in the same isolate read before removing it.
  final packPath = pack.path;
  final decodeZstd = packPath.endsWith('.zst');
  final result = await Isolate.run(() {
    final raw = File(packPath).readAsBytesSync();
    final hash = sha256.convert(raw).toString();
    final decompressed = decodeZstd
        ? decodeZstdBytes(raw)
        : GZipCodec().decode(raw);
    return (hash: hash, bytes: decompressed);
  });
  final staging = File('${destination.path}.tmp');
  await staging.writeAsBytes(result.bytes, flush: true);
  if (carryOverFromPrevious && destination.existsSync()) {
    // Reuse poem bodies already downloaded into the database being replaced
    // when their content is unchanged, instead of re-downloading shards.
    final stagedPath = staging.path;
    final previousPath = destination.path;
    final carried = await Isolate.run(
      () => carryOverDownloadedBodies(
        stagedPath: stagedPath,
        previousPath: previousPath,
      ),
    );
    if (carried > 0) {
      debugPrint('Carried over $carried downloaded poem bodies.');
    }
  }
  await staging.rename(destination.path);
  return result.hash;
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
