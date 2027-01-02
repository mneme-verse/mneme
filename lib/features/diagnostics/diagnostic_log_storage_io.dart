import 'dart:io';

import 'package:mneme/features/diagnostics/diagnostic_log_storage_types.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// File-backed [DiagnosticLogStorage] stored under the application support
/// directory.
class PlatformDiagnosticLogStorage implements DiagnosticLogStorage {
  /// Creates file-backed storage.
  ///
  /// Inject [directoryProvider] in tests to use a temporary directory.
  PlatformDiagnosticLogStorage({
    Future<Directory> Function()? directoryProvider,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  /// File name inside the application support directory.
  static const String fileName = 'diagnostics_log.json';

  final Future<Directory> Function() _directoryProvider;

  Future<File> _resolveFile() async {
    final supportDir = await _directoryProvider();
    return File(p.join(supportDir.path, fileName));
  }

  @override
  Future<String?> read() async {
    try {
      final file = await _resolveFile();
      if (!file.existsSync()) return null;
      return await file.readAsString();
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> write(String contents) async {
    final file = await _resolveFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(contents, flush: true);
  }

  @override
  Future<void> clear() async {
    final file = await _resolveFile();
    if (file.existsSync()) {
      await file.delete();
    }
  }
}

/// Creates the default platform [DiagnosticLogStorage] implementation.
DiagnosticLogStorage createDiagnosticLogStorage() =>
    PlatformDiagnosticLogStorage();
