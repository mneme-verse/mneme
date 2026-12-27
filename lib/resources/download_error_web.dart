// coverage:ignore-file
import 'package:mneme/resources/download_error_types.dart';

/// Web has no `dart:io` exceptions; callers fall back to message inspection.
DownloadErrorKind? classifyPlatformDownloadError(Object error) => null;
