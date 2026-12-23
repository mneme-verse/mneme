import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Opens the corpus database for [name] (`ru`, `en`, ...).
///
/// An installed full corpus pack at `<supportDir>/corpora/<name>.db.gz` takes
/// precedence over a catalog pack `<name>.catalog.db.gz`, which in turn takes
/// precedence over a bundled asset `assets/database/<name>.db`.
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
    final fullPack = File(p.join(corporaDir, '$name.db.gz'));
    final catalogPack = File(p.join(corporaDir, '$name.catalog.db.gz'));
    final activePack = fullPack.existsSync()
        ? fullPack
        : catalogPack.existsSync()
        ? catalogPack
        : null;

    // Files below minMigratableCorpusSchemaVersion cannot be migrated in
    // place: drop them so provisioning reinstalls the current schema.
    await invalidateStaleCorpusSchema(file);

    if (activePack != null && !_packInstalled(file, activePack)) {
      await _decompressAtomically(activePack, file);
      await _markPackInstalled(file, activePack);
      debugPrint(
        'Decompressed installed corpus pack '
        '"${p.basename(activePack.path)}" for "$name".',
      );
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
/// `<supportDir>/corpora/<name>.fts.db.gz` is installed.
///
/// Returns `null` when the L2 FTS module is not present locally.
Future<FtsDatabase?> openFtsConnection({
  required String name,
  required Directory supportDir,
  Directory? documentsDir,
}) async {
  final pack = File(p.join(supportDir.path, 'corpora', '$name.fts.db.gz'));
  if (!pack.existsSync()) return null;

  final dbFolder = documentsDir ?? await getApplicationDocumentsDirectory();
  final file = File(p.join(dbFolder.path, '$name.fts.db'));

  if (!_packInstalled(file, pack)) {
    await _decompressAtomically(pack, file);
    await _markPackInstalled(file, pack);
    debugPrint('Decompressed installed FTS index pack for "$name".');
  }
  return SqliteFtsDatabase(sqlite3.open(file.path, mode: OpenMode.readOnly));
}

Future<void> _decompressAtomically(File pack, File destination) async {
  // Decompress to a temporary file and rename atomically, so an interruption
  // can never leave a truncated live database behind.
  final compressed = await Isolate.run(() {
    return GZipCodec().decode(File(pack.path).readAsBytesSync());
  });
  final staging = File('${destination.path}.tmp');
  await staging.writeAsBytes(compressed, flush: true);
  await staging.rename(destination.path);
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
