import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_error_io.dart'
    if (dart.library.js_interop) 'package:mneme/resources/download_error_web.dart';
import 'package:mneme/resources/download_error_types.dart';
import 'package:mneme/resources/resource_types.dart';

export 'package:mneme/resources/download_error_types.dart';

final RegExp _httpErrorStatusPattern = RegExp(
  r'\b(?:http|unexpected status)\s+[45]\d{2}\b',
);

final RegExp _loadFailedPattern = RegExp(r'\bload failed\b');

const List<String> _networkMessageMarkers = <String>[
  'socketexception',
  'failed host lookup',
  'no address associated with hostname',
  'network',
  'connection',
  'offline',
  'clientexception',
  'tlsexception',
  'handshakeexception',
  'dns',
  'broken pipe',
  'failed to fetch',
  'xmlhttprequest error',
  'err_internet_disconnected',
  'err_network_changed',
  'err_name_not_resolved',
];

/// Classifies an arbitrary download or resource installation [error] into a
/// user-facing [DownloadErrorKind].
DownloadErrorKind classifyDownloadError(Object? error) {
  if (error == null) return DownloadErrorKind.unknown;
  if (error is InstallCanceledException) return DownloadErrorKind.canceled;
  if (error is HashMismatchException) return DownloadErrorKind.integrity;
  if (error is TimeoutException) return DownloadErrorKind.timeout;

  final platformKind = classifyPlatformDownloadError(error);
  if (platformKind != null) return platformKind;

  if (error is http.ClientException) {
    if (error.message.toLowerCase().contains('timed out')) {
      return DownloadErrorKind.timeout;
    }
    return DownloadErrorKind.network;
  }
  if (error is CorpusManifestException) {
    final kind = _classifyByMessage(error.message);
    return kind == DownloadErrorKind.unknown ? DownloadErrorKind.server : kind;
  }
  return _classifyByMessage('$error');
}

DownloadErrorKind _classifyByMessage(String raw) {
  final lower = raw.toLowerCase();
  if (lower.contains('cancel')) return DownloadErrorKind.canceled;
  if (lower.contains('timeout') || lower.contains('timed out')) {
    return DownloadErrorKind.timeout;
  }
  if (lower.contains('sha') ||
      lower.contains('checksum') ||
      lower.contains('integrity') ||
      lower.contains('mismatch') ||
      lower.contains('digest') ||
      lower.contains('mneme_hash_mismatch')) {
    return DownloadErrorKind.integrity;
  }
  if (lower.contains('no space left') ||
      lower.contains('enospc') ||
      lower.contains('disk full') ||
      lower.contains('quotaexceedederror') ||
      lower.contains('quota exceeded')) {
    return DownloadErrorKind.storage;
  }
  // Check HTTP error statuses before network markers because web worker errors
  // format as "Failed to fetch <url> (HTTP 502)".
  if (_httpErrorStatusPattern.hasMatch(lower) ||
      lower.contains('httpexception') ||
      lower.contains('server refused')) {
    return DownloadErrorKind.server;
  }
  if (_loadFailedPattern.hasMatch(lower)) return DownloadErrorKind.network;
  for (final marker in _networkMessageMarkers) {
    if (lower.contains(marker)) return DownloadErrorKind.network;
  }
  return DownloadErrorKind.unknown;
}

/// Returns `true` when [error] looks like a network, DNS, TLS, or HTTP client
/// connectivity failure rather than an integrity, server, or unknown error.
bool isNetworkDownloadError(Object? error) =>
    classifyDownloadError(error) == DownloadErrorKind.network;

/// Formats a download or resource installation [error] into a concise localized
/// message instead of exposing raw exception strings, URLs, or stack details.
String formatDownloadError(AppLocalizations l10n, Object? error) {
  return switch (classifyDownloadError(error)) {
    DownloadErrorKind.canceled => l10n.onboardingErrorCanceled,
    DownloadErrorKind.timeout => l10n.onboardingErrorTimeout,
    DownloadErrorKind.integrity => l10n.onboardingErrorChecksum,
    DownloadErrorKind.storage => l10n.downloadErrorStorage,
    DownloadErrorKind.server => l10n.downloadErrorServer,
    DownloadErrorKind.network => l10n.onboardingErrorOffline,
    DownloadErrorKind.unknown => l10n.onboardingErrorGeneric,
  };
}

/// Returns a friendly, localized message for recognized download errors, or
/// `null` when [error] is unrecognized so callers can keep their own message.
String? formatKnownDownloadError(AppLocalizations l10n, Object? error) {
  if (classifyDownloadError(error) == DownloadErrorKind.unknown) return null;
  return formatDownloadError(l10n, error);
}

/// Returns a contextual icon for the classified [DownloadErrorKind].
IconData downloadErrorIcon(Object? error) {
  return switch (classifyDownloadError(error)) {
    DownloadErrorKind.network => Icons.wifi_off_outlined,
    DownloadErrorKind.timeout => Icons.timer_off_outlined,
    DownloadErrorKind.server => Icons.cloud_off_outlined,
    DownloadErrorKind.storage => Icons.sd_storage_outlined,
    DownloadErrorKind.canceled ||
    DownloadErrorKind.integrity ||
    DownloadErrorKind.unknown => Icons.error_outline,
  };
}
