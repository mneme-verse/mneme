// coverage:ignore-file
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';

/// Opens the private study database in browser storage (OPFS / IndexedDB).
QueryExecutor openStudyConnection({
  Object? documentsDir,
}) {
  return driftDatabase(
    name: 'study',
    web: DriftWebOptions(
      sqlite3Wasm: Uri.parse('sqlite3.wasm'),
      driftWorker: Uri.parse('drift_worker.js'),
      onResult: (result) {
        if (result.missingFeatures.isNotEmpty) {
          debugPrint(
            'Study DB using ${result.chosenImplementation}; '
            'missing features: ${result.missingFeatures}',
          );
        }
      },
    ),
  );
}
