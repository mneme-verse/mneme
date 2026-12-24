import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/user_poem_utils.dart';

/// Base error for URL import failures.
class UrlImportException implements Exception {
  const UrlImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised on Web when the browser blocks a cross-origin request (CORS).
class UrlImportCorsException extends UrlImportException {
  const UrlImportCorsException([
    super.message =
        'The browser blocked this website due to CORS restrictions. '
        'Copy the text from the page and paste it here instead.',
  ]);
}

/// Returns true when [text] is a single-line `http://` or `https://` URL with
/// a non-empty host.
bool looksLikeHttpUrl(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.contains('\n') || trimmed.contains(' ')) {
    return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
}

const Map<String, String> _namedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
  'hellip': '\u2026',
  'copy': '\u00A9',
  'rsquo': '\u2019',
  'lsquo': '\u2018',
  'rdquo': '\u201D',
  'ldquo': '\u201C',
};

final RegExp _entityPattern = RegExp(
  '&(?:#([0-9]+)|#x([0-9a-fA-F]+)|([a-zA-Z]+));',
);
final RegExp _commentPattern = RegExp('<!--.*?-->', dotAll: true);
final RegExp _noiseBlockPattern = RegExp(
  r'<(script|style|noscript|svg|iframe|nav|header|footer|aside|form)\b[^>]*>'
  r'.*?</\1\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _articlePattern = RegExp(
  r'<article\b[^>]*>(.*?)</article\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _mainPattern = RegExp(
  r'<main\b[^>]*>(.*?)</main\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _bodyPattern = RegExp(
  r'<body\b[^>]*>(.*?)</body\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _titleTagPattern = RegExp(
  r'<title\b[^>]*>(.*?)</title\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _h1Pattern = RegExp(
  r'<h1\b[^>]*>(.*?)</h1\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _brPattern = RegExp(r'<br\s*/?>\s*', caseSensitive: false);
final RegExp _blockClosePattern = RegExp(
  r'</(?:p|div|blockquote|li|h[1-6]|tr)\s*>|<hr\s*/?>',
  caseSensitive: false,
);
final RegExp _anyTagPattern = RegExp('<[^>]+>');
final RegExp _inlineWhitespacePattern = RegExp(r'[ \t\f\v]+');
final RegExp _multiNewlinePattern = RegExp(r'\n{3,}');
final RegExp _metaTagPattern = RegExp(r'<meta\b[^>]*>', caseSensitive: false);
final RegExp _metaAttrPattern = RegExp(
  r'''(name|property|content)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''',
  caseSensitive: false,
);
final RegExp _charsetHeaderPattern = RegExp(
  r'charset\s*=\s*["\x27]?([a-zA-Z0-9_-]+)',
  caseSensitive: false,
);
final RegExp _metaCharsetPattern = RegExp(
  r'<meta[^>]+charset\s*=\s*["\x27]?([a-zA-Z0-9_-]+)',
  caseSensitive: false,
);

String _decodeHtmlEntities(String input) {
  return input.replaceAllMapped(_entityPattern, (match) {
    final dec = match.group(1);
    if (dec != null) {
      final code = int.tryParse(dec);
      if (code != null && code > 0 && code <= 0x10FFFF) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    }
    final hex = match.group(2);
    if (hex != null) {
      final code = int.tryParse(hex, radix: 16);
      if (code != null && code > 0 && code <= 0x10FFFF) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    }
    final name = match.group(3)!.toLowerCase();
    return _namedEntities[name] ?? match.group(0)!;
  });
}

String? _findMetaContent(String html, List<String> keys) {
  final lowered = keys.map((k) => k.toLowerCase()).toSet();
  for (final match in _metaTagPattern.allMatches(html)) {
    final tag = match.group(0)!;
    String? key;
    String? content;
    for (final attr in _metaAttrPattern.allMatches(tag)) {
      final name = attr.group(1)!.toLowerCase();
      final value = attr.group(2) ?? attr.group(3) ?? attr.group(4) ?? '';
      if (name == 'name' || name == 'property') {
        key = value.trim().toLowerCase();
      } else if (name == 'content') {
        content = value;
      }
    }
    if (key != null &&
        lowered.contains(key) &&
        content != null &&
        content.trim().isNotEmpty) {
      return _decodeHtmlEntities(content).trim();
    }
  }
  return null;
}

String _htmlFragmentToText(String fragment) {
  var text = fragment.replaceAll(_commentPattern, '');
  text = text.replaceAll(_noiseBlockPattern, '');
  text = text.replaceAll(_brPattern, '\n');
  text = text.replaceAll(_blockClosePattern, '\n\n');
  text = text.replaceAll(_anyTagPattern, '');
  text = _decodeHtmlEntities(text);
  final normalizedLines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((line) => line.replaceAll(_inlineWhitespacePattern, ' ').trim());
  final collapsed = normalizedLines
      .join('\n')
      .replaceAll(_multiNewlinePattern, '\n\n');
  return normalizeImportedBody(collapsed);
}

String _cleanTitle(String rawTitle, String h1Title) {
  if (rawTitle.isEmpty) return h1Title;
  if (h1Title.isNotEmpty) {
    final lowerRaw = rawTitle.toLowerCase();
    final lowerH1 = h1Title.toLowerCase();
    if (lowerRaw.startsWith(lowerH1)) return h1Title;
  }
  for (final sep in const [' | ', ' \u2014 ', ' - ', ' \u2013 ']) {
    final idx = rawTitle.indexOf(sep);
    if (idx > 0) {
      final prefix = rawTitle.substring(0, idx).trim();
      if (prefix.isNotEmpty) return prefix;
    }
  }
  return rawTitle;
}

/// Extracts title, author, and line-break-preserving body text from [html].
ImportedWorkDraft extractWorkFromHtml(String html, {required Uri sourceUri}) {
  final ogTitle = _findMetaContent(html, const ['og:title']) ?? '';
  final rawTitleTag = _titleTagPattern.firstMatch(html)?.group(1) ?? '';
  final pageTitle = rawTitleTag.isEmpty
      ? ''
      : _htmlFragmentToText(rawTitleTag).replaceAll('\n', ' ').trim();
  final rawH1 = _h1Pattern.firstMatch(html)?.group(1) ?? '';
  final h1Title = rawH1.isEmpty
      ? ''
      : _htmlFragmentToText(rawH1).replaceAll('\n', ' ').trim();

  final author =
      _findMetaContent(html, const ['author', 'article:author']) ?? '';

  final cleanedHtml = html
      .replaceAll(_commentPattern, '')
      .replaceAll(_noiseBlockPattern, '');

  String? pickedBody;
  for (final pattern in [_articlePattern, _mainPattern]) {
    final match = pattern.firstMatch(cleanedHtml);
    if (match != null) {
      final candidate = _htmlFragmentToText(match.group(1)!);
      if (candidate.length >= 40) {
        pickedBody = candidate;
        break;
      }
    }
  }
  pickedBody ??= _htmlFragmentToText(
    _bodyPattern.firstMatch(cleanedHtml)?.group(1) ?? cleanedHtml,
  );

  var title = ogTitle.isNotEmpty ? ogTitle : _cleanTitle(pageTitle, h1Title);
  if (title.isEmpty) {
    title =
        sourceUri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .lastOrNull ??
        sourceUri.host;
  }

  return ImportedWorkDraft(
    title: title,
    author: author,
    body: pickedBody,
    language: detectPoemLanguage('$title\n$pickedBody'),
    sourceUrl: sourceUri.toString(),
  );
}

String? _detectCharset(String? contentTypeHeader, Uint8List bytes) {
  if (contentTypeHeader != null) {
    final headerMatch = _charsetHeaderPattern.firstMatch(contentTypeHeader);
    if (headerMatch != null) return headerMatch.group(1);
  }
  final previewLen = bytes.length < 4096 ? bytes.length : 4096;
  final preview = latin1.decode(Uint8List.sublistView(bytes, 0, previewLen));
  return _metaCharsetPattern.firstMatch(preview)?.group(1);
}

/// Fetches [rawUrl] and extracts an [ImportedWorkDraft] on-device.
///
/// Throws [UrlImportCorsException] on Web when blocked by browser CORS policy.
Future<ImportedWorkDraft> fetchWorkFromUrl(
  String rawUrl, {
  http.Client? client,
  bool isWeb = kIsWeb,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final trimmed = rawUrl.trim();
  if (!looksLikeHttpUrl(trimmed)) {
    throw const UrlImportException('Invalid URL. Use http:// or https://.');
  }
  final uri = Uri.parse(trimmed);
  final effectiveClient = client ?? http.Client();
  final ownsClient = client == null;
  try {
    final headers = isWeb
        ? const <String, String>{}
        : const <String, String>{
            'User-Agent': 'Mneme/1.0 (https://github.com/mneme-verse/mneme)',
            'Accept': 'text/html,text/plain,text/markdown;q=0.9,*/*;q=0.8',
          };
    final response = await effectiveClient
        .get(uri, headers: headers)
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw UrlImportException(
        'Server returned HTTP ${response.statusCode}.',
      );
    }
    final contentType = response.headers['content-type'];
    final loweredType = contentType?.toLowerCase() ?? '';
    final charsetHint = _detectCharset(contentType, response.bodyBytes);

    if (loweredType.contains('text/plain') ||
        loweredType.contains('text/markdown') ||
        uri.path.toLowerCase().endsWith('.txt') ||
        uri.path.toLowerCase().endsWith('.md')) {
      final fileName =
          uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ??
          'imported.txt';
      return parseImportedTextFile(
        fileName: fileName,
        bytes: response.bodyBytes,
        charsetHint: charsetHint,
      ).copyWith(sourceUrl: uri.toString());
    }

    final html = decodeTextBytes(
      response.bodyBytes,
      charsetHint: charsetHint,
    );
    return extractWorkFromHtml(html, sourceUri: uri);
  } on UrlImportException {
    rethrow;
  } on TimeoutException {
    throw const UrlImportException('Request timed out.');
  } on http.ClientException catch (error) {
    if (isWeb) {
      throw const UrlImportCorsException();
    }
    throw UrlImportException(error.message);
  } on Object catch (error) {
    if (isWeb) {
      throw const UrlImportCorsException();
    }
    throw UrlImportException('$error');
  } finally {
    if (ownsClient) effectiveClient.close();
  }
}
