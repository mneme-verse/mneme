import 'dart:async';

import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_types.dart';

/// Returns `true` when [error] looks like a network, DNS, TLS, or HTTP client
/// connectivity failure rather than an integrity or unknown error.
bool isNetworkDownloadError(Object? error) {
  final raw = (error?.toString() ?? '').toLowerCase();
  return raw.contains('socketexception') ||
      raw.contains('failed host lookup') ||
      raw.contains('no address associated with hostname') ||
      raw.contains('network') ||
      raw.contains('connection') ||
      raw.contains('offline') ||
      raw.contains('clientexception') ||
      raw.contains('tlsexception') ||
      raw.contains('handshakeexception') ||
      raw.contains('dns') ||
      raw.contains('broken pipe') ||
      raw.contains('failed to fetch') ||
      RegExp(r'\bload failed\b').hasMatch(raw);
}

/// Formats a download or resource installation [error] into a concise localized
/// message instead of exposing raw exception strings, URLs, or stack details.
String formatDownloadError(AppLocalizations l10n, Object? error) {
  if (error is InstallCanceledException) return l10n.onboardingErrorCanceled;
  if (error is TimeoutException) return l10n.onboardingErrorTimeout;
  final raw = (error?.toString() ?? '').toLowerCase();
  if (raw.contains('cancel')) return l10n.onboardingErrorCanceled;
  if (raw.contains('timeout') || raw.contains('timed out')) {
    return l10n.onboardingErrorTimeout;
  }
  if (raw.contains('sha') ||
      raw.contains('checksum') ||
      raw.contains('integrity') ||
      raw.contains('mismatch') ||
      raw.contains('digest')) {
    return l10n.onboardingErrorChecksum;
  }
  if (isNetworkDownloadError(error)) {
    return l10n.onboardingErrorOffline;
  }
  return l10n.onboardingErrorGeneric;
}
