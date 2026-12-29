import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:mneme/features/import/text_file_picker_types.dart';

const MethodChannel _importChannel = MethodChannel(
  'io.github.mneme_verse.mneme/import',
);

/// Maximum size accepted for imported text files (5 MB).
const int maxImportedFileBytes = 5 * 1024 * 1024;

/// Opens a native text file picker on Android (SAF) or Linux (zenity/kdialog).
///
/// Returns `null` when the user cancels the dialog.
// coverage:ignore-start
Future<PickedTextFile?> pickTextFile() => pickTextFileImpl();
// coverage:ignore-end

@visibleForTesting
Future<PickedTextFile?> pickTextFileImpl({
  bool? isAndroid,
  bool? isLinux,
  MethodChannel channel = _importChannel,
  Future<ProcessResult> Function(String, List<String>) runProcess = Process.run,
}) async {
  if (isAndroid ?? Platform.isAndroid) {
    final raw = await channel.invokeMapMethod<Object?, Object?>(
      'pickTextFile',
    );
    if (raw == null) return null;
    final name = raw['name'] as String?;
    final bytes = raw['bytes'] as Uint8List?;
    if (name == null || bytes == null) return null;
    return PickedTextFile(fileName: name, bytes: bytes);
  }
  if (isLinux ?? Platform.isLinux) {
    final path = await _pickLinuxPath(runProcess);
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    final length = await file.length();
    if (length > maxImportedFileBytes) {
      throw const FormatException('File is too large (max 5 MB).');
    }
    final bytes = await file.readAsBytes();
    final name = path.split('/').last;
    return PickedTextFile(fileName: name, bytes: bytes);
  }
  throw UnsupportedError('File picker is not supported on this platform.');
}

Future<String?> _pickLinuxPath(
  Future<ProcessResult> Function(String, List<String>) runProcess,
) async {
  try {
    final result = await runProcess('zenity', const [
      '--file-selection',
      '--title=Import text',
      '--file-filter=Text files (*.txt, *.md) | *.txt *.md',
      '--file-filter=All files | *',
    ]);
    if (result.exitCode == 0) {
      return (result.stdout as String).trim();
    }
    if (result.exitCode == 1) return null;
  } on ProcessException {
    // Fall back to kdialog when zenity is unavailable.
  }
  try {
    final result = await runProcess('kdialog', const [
      '--getopenfilename',
      '.',
      '*.txt *.md|Text files',
    ]);
    if (result.exitCode == 0) {
      return (result.stdout as String).trim();
    }
    return null;
  } on ProcessException {
    throw const FileSystemException(
      'Install zenity or kdialog to pick files on Linux.',
    );
  }
}
