import 'package:mneme/resources/external_url_launcher_io.dart'
    if (dart.library.js_interop) 'package:mneme/resources/external_url_launcher_web.dart'
    as impl;

/// Validates [rawUrl] and returns a normalized `http`/`https` string, or
/// `null` if the URL is invalid or uses another scheme.
String? validateExternalHttpUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  return uri.toString();
}

/// Opens [rawUrl] in the platform browser if it is a valid `http`/`https` URL.
///
/// Returns `true` when the platform accepted the request, or `false` when
/// unsupported, rejected, or invalid.
Future<bool> openExternalUrl(String rawUrl) {
  final validated = validateExternalHttpUrl(rawUrl);
  if (validated == null) return Future<bool>.value(false);
  return impl.openExternalUrlImpl(validated);
}
