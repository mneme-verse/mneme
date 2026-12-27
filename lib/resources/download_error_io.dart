import 'dart:io';

import 'package:mneme/resources/download_error_types.dart';

/// Classifies `dart:io` exceptions into user-facing [DownloadErrorKind] values.
DownloadErrorKind? classifyPlatformDownloadError(Object error) {
  if (error is SocketException || error is TlsException) {
    return DownloadErrorKind.network;
  }
  if (error is HttpException) {
    return DownloadErrorKind.server;
  }
  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    final lowerMessage = '${error.message} ${error.osError?.message ?? ''}'
        .toLowerCase();
    if (code == 28 ||
        code == 112 ||
        lowerMessage.contains('no space left') ||
        lowerMessage.contains('enospc') ||
        lowerMessage.contains('disk full')) {
      return DownloadErrorKind.storage;
    }
  }
  return null;
}
