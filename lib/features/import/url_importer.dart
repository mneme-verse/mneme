import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/user_poem_utils.dart';

/// Maximum allowed HTTP response size for URL import (2 MB).
const int maxImportResponseBytes = 2 * 1024 * 1024;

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

final RegExp _inlineWhitespacePattern = RegExp(r'[ \t\f\v]+');
final RegExp _multiNewlinePattern = RegExp(r'\n{3,}');
final RegExp _yearTokenPattern = RegExp(r'\b(1[0-9]{3}|20[0-9]{2})\b');
final RegExp _charsetHeaderPattern = RegExp(
  r'charset\s*=\s*["\x27]?([a-zA-Z0-9_-]+)',
  caseSensitive: false,
);
final RegExp _metaCharsetPattern = RegExp(
  r'<meta[^>]+charset\s*=\s*["\x27]?([a-zA-Z0-9_-]+)',
  caseSensitive: false,
);
final RegExp _hiddenStylePattern = RegExp(
  r'display\s*:\s*none|visibility\s*:\s*hidden',
  caseSensitive: false,
);
final RegExp _sentenceEndPattern = RegExp('[.!?]');
final RegExp _wordSplitPattern = RegExp(r'\s+');
final RegExp _negativeHintPattern = RegExp(
  r'\b(breadcrumb|share|social|comment|related|recommend|sidebar|widget|'
  'advert|promo|popup|modal|cookie|newsletter|subscribe|pagination|pager|'
  r'toc|tags|rating|vote|copyright|license|author-bio|author-info)\b',
  caseSensitive: false,
);
final RegExp _positiveHintPattern = RegExp(
  r'\b(poem|verse|stanza|lyrics|article|content|entry|main|body|text)\b',
  caseSensitive: false,
);
final RegExp _chromeLinePattern = RegExp(
  r'\b(share|print|comments?|views?|rating|source|previous|next|read more|'
  'поделиться|комментари[йяиев]+|рейтинг|источник|просмотр(?:ы|ов)?|'
  r'все стихи|читать далее|назад|далее)\b',
  caseSensitive: false,
);

const Set<String> _noiseTags = <String>{
  'script',
  'style',
  'noscript',
  'svg',
  'iframe',
  'nav',
  'header',
  'footer',
  'aside',
  'form',
  'button',
  'select',
  'input',
  'textarea',
  'dialog',
  'template',
};

const Set<String> _noiseRoles = <String>{
  'navigation',
  'banner',
  'contentinfo',
  'complementary',
  'search',
  'menu',
  'menubar',
  'toolbar',
  'dialog',
  'alert',
};

const Set<String> _blockTags = <String>{
  'p',
  'div',
  'blockquote',
  'section',
  'article',
  'main',
  'li',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'tr',
  'pre',
  'hr',
};

const Set<String> _paragraphBlockTags = <String>{
  'p',
  'blockquote',
  'section',
  'li',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'tr',
  'pre',
  'hr',
};

class _StructuredMeta {
  String title = '';
  String author = '';
  String year = '';
  String body = '';
}

class _ExtractedBlock {
  const _ExtractedBlock({required this.text, required this.linkDensity});

  final String text;
  final double linkDensity;
}

class _ElementStats {
  const _ElementStats({
    required this.blocks,
    required this.nonLinkChars,
    required this.totalChars,
    required this.brCount,
    required this.score,
  });

  final List<_ExtractedBlock> blocks;
  final int nonLinkChars;
  final int totalChars;
  final int brCount;
  final double score;
}

String _normalizeInline(String raw) {
  return raw
      .replaceAll('\u00A0', ' ')
      .replaceAll(_inlineWhitespacePattern, ' ')
      .trim();
}

String _extractYear(String raw) =>
    _yearTokenPattern.firstMatch(raw)?.group(1) ?? '';

String _extractAuthorFromJson(Object? value) {
  if (value is String) return value.trim();
  if (value is Map) {
    final name = value['name'];
    if (name is String) return name.trim();
  }
  if (value is List) {
    final names = <String>[
      for (final item in value)
        if (_extractAuthorFromJson(item).isNotEmpty)
          _extractAuthorFromJson(item),
    ];
    return names.join(', ');
  }
  return '';
}

void _visitJsonLdNode(Object? node, _StructuredMeta meta) {
  if (node is List) {
    for (final item in node) {
      _visitJsonLdNode(item, meta);
    }
    return;
  }
  if (node is! Map) return;
  final graph = node['@graph'];
  if (graph != null) _visitJsonLdNode(graph, meta);

  if (meta.title.isEmpty) {
    final headline = node['headline'] ?? node['name'];
    if (headline is String && headline.trim().isNotEmpty) {
      meta.title = headline.trim();
    }
  }
  if (meta.author.isEmpty && node['author'] != null) {
    final extracted = _extractAuthorFromJson(node['author']);
    if (extracted.isNotEmpty) meta.author = extracted;
  }
  if (meta.year.isEmpty) {
    final rawDate = node['datePublished'] ?? node['dateCreated'];
    if (rawDate is String) {
      final year = _extractYear(rawDate);
      if (year.isNotEmpty) meta.year = year;
    }
  }
  if (meta.body.isEmpty) {
    final rawBody = node['text'] ?? node['articleBody'];
    if (rawBody is String) {
      final normalized = normalizeImportedBody(rawBody);
      if (normalized.isNotEmpty) meta.body = normalized;
    }
  }
}

_StructuredMeta _extractJsonLdMeta(dom.Document document) {
  final meta = _StructuredMeta();
  for (final script in document.querySelectorAll(
    'script[type="application/ld+json"]',
  )) {
    final raw = script.text.trim();
    if (raw.isEmpty) continue;
    try {
      final decoded = jsonDecode(raw);
      _visitJsonLdNode(decoded, meta);
    } on FormatException {
      // Ignore malformed JSON-LD blocks silently.
    }
  }
  return meta;
}

String _firstNonEmptyItemprop(
  dom.Document document,
  List<String> props, {
  bool asBody = false,
}) {
  for (final prop in props) {
    final el = document.querySelector('[itemprop="$prop"]');
    if (el == null) continue;
    final contentAttr = el.attributes['content']?.trim();
    if (contentAttr != null && contentAttr.isNotEmpty) return contentAttr;
    final text = asBody
        ? _blocksToText(_extractElementBlocks(el))
        : _normalizeInline(el.text);
    if (text.isNotEmpty) return text;
  }
  return '';
}

_StructuredMeta _extractMicrodataMeta(dom.Document document) {
  final meta = _StructuredMeta()
    ..title = _firstNonEmptyItemprop(document, const ['headline', 'name'])
    ..author = _firstNonEmptyItemprop(document, const ['author'])
    ..year = _extractYear(
      _firstNonEmptyItemprop(document, const ['datePublished']),
    )
    ..body = _firstNonEmptyItemprop(
      document,
      const ['text', 'articleBody'],
      asBody: true,
    );
  return meta;
}

String? _findMetaContent(dom.Document document, List<String> keys) {
  final lowered = keys.map((k) => k.toLowerCase()).toSet();
  for (final el in document.querySelectorAll('meta')) {
    final name = (el.attributes['property'] ?? el.attributes['name'])
        ?.trim()
        .toLowerCase();
    final content = el.attributes['content']?.trim();
    if (name != null &&
        lowered.contains(name) &&
        content != null &&
        content.isNotEmpty) {
      return content;
    }
  }
  return null;
}

bool _hasNoArchiveRobots(dom.Document document) {
  for (final el in document.querySelectorAll('meta[name]')) {
    if (el.attributes['name']!.trim().toLowerCase() != 'robots') continue;
    final content = el.attributes['content']?.toLowerCase() ?? '';
    final directives = content
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty);
    if (directives.contains('noarchive')) return true;
  }
  return false;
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

void _stripNoiseElements(dom.Element root) {
  final toRemove = <dom.Element>[];
  void walk(dom.Element el) {
    final tag = el.localName?.toLowerCase() ?? '';
    final role = el.attributes['role']?.trim().toLowerCase() ?? '';
    final style = el.attributes['style'] ?? '';
    final isHidden =
        el.attributes.containsKey('hidden') ||
        el.attributes['aria-hidden']?.toLowerCase() == 'true' ||
        _hiddenStylePattern.hasMatch(style);

    if (_noiseTags.contains(tag) || _noiseRoles.contains(role) || isHidden) {
      toRemove.add(el);
      return;
    }

    final hints = '${el.id} ${el.className}';
    if (hints.trim().isNotEmpty &&
        _negativeHintPattern.hasMatch(hints) &&
        !_positiveHintPattern.hasMatch(hints) &&
        el.querySelector('article, main') == null) {
      toRemove.add(el);
      return;
    }

    el.children.forEach(walk);
  }

  root.children.forEach(walk);
  for (final el in toRemove) {
    el.remove();
  }
}

bool _hasBlockDescendant(dom.Element el) {
  for (final child in el.children) {
    final tag = child.localName?.toLowerCase() ?? '';
    if (_blockTags.contains(tag)) return true;
  }
  return false;
}

final RegExp _sourceWhitespacePattern = RegExp(r'[\s\u00A0]+');

List<_ExtractedBlock> _extractElementBlocks(dom.Element root) {
  final blocks = <_ExtractedBlock>[];
  final textBuf = StringBuffer();
  var totalChars = 0;
  var linkChars = 0;

  void flush() {
    final cleaned = textBuf
        .toString()
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map(_normalizeInline)
        .join('\n')
        .replaceAll(_multiNewlinePattern, '\n\n');
    final normalized = normalizeImportedBody(cleaned);
    if (normalized.isNotEmpty) {
      final density = totalChars == 0 ? 0.0 : linkChars / totalChars;
      blocks.add(_ExtractedBlock(text: normalized, linkDensity: density));
    }
    textBuf.clear();
    totalChars = 0;
    linkChars = 0;
  }

  void walk(dom.Node node, {required bool inLink}) {
    if (node is dom.Text) {
      final content = node.text.replaceAll(_sourceWhitespacePattern, ' ');
      textBuf.write(content);
      final len = content.trim().length;
      totalChars += len;
      if (inLink) linkChars += len;
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName?.toLowerCase() ?? '';
    if (_noiseTags.contains(tag)) return;
    if (tag == 'br') {
      textBuf.write('\n');
      return;
    }
    final nextInLink = inLink || tag == 'a';
    if (tag == 'div' && !_hasBlockDescendant(node)) {
      final current = textBuf.toString().replaceFirst(RegExp(r' +$'), '');
      if (current.isNotEmpty && !current.endsWith('\n')) {
        textBuf.write('\n');
      }
      for (final child in node.nodes) {
        walk(child, inLink: nextInLink);
      }
      textBuf.write('\n');
      return;
    }
    if (_paragraphBlockTags.contains(tag) || tag == 'div') {
      flush();
      for (final child in node.nodes) {
        walk(child, inLink: nextInLink);
      }
      flush();
      return;
    }
    for (final child in node.nodes) {
      walk(child, inLink: nextInLink);
    }
  }

  for (final child in root.nodes) {
    walk(child, inLink: false);
  }
  flush();
  return blocks;
}

String _blocksToText(List<_ExtractedBlock> blocks) =>
    blocks.map((block) => block.text).join('\n\n');

_ElementStats _scoreElement(dom.Element el) {
  final blocks = _extractElementBlocks(el);
  final fullText = _blocksToText(blocks);
  if (fullText.isEmpty) {
    return const _ElementStats(
      blocks: <_ExtractedBlock>[],
      nonLinkChars: 0,
      totalChars: 0,
      brCount: 0,
      score: -1,
    );
  }

  var totalChars = 0;
  var weightedLink = 0.0;
  var verseLines = 0;
  var totalLines = 0;
  for (final block in blocks) {
    final len = block.text.length;
    totalChars += len;
    weightedLink += len * block.linkDensity;
    for (final line in block.text.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      totalLines++;
      if (t.length >= 8 && t.length <= 90) verseLines++;
    }
  }
  final linkDensity = totalChars == 0 ? 0.0 : weightedLink / totalChars;
  final nonLinkChars = (totalChars * (1 - linkDensity)).round();
  final brCount = el.querySelectorAll('br').length;
  final tag = el.localName?.toLowerCase() ?? '';
  final hints = '${el.id} ${el.className}';
  final itemprop = el.attributes['itemprop']?.toLowerCase() ?? '';

  var score = nonLinkChars.toDouble().clamp(0, 600) * 0.25;
  score += verseLines * 6.0;
  score += brCount * 2.5;
  if (blocks.length >= 2) score += blocks.length * 4.0;
  if (totalLines >= 4 && verseLines / totalLines >= 0.6) score += 25.0;

  if (tag == 'article' || tag == 'main' || el.attributes['role'] == 'main') {
    score += 30.0;
  }
  if (itemprop == 'text' || itemprop == 'articlebody') score += 45.0;
  if (_positiveHintPattern.hasMatch(hints)) score += 25.0;
  if (linkDensity > 0.35) {
    score -= 120.0 * linkDensity;
  }

  return _ElementStats(
    blocks: blocks,
    nonLinkChars: nonLinkChars,
    totalChars: totalChars,
    brCount: brCount,
    score: score,
  );
}

bool _isLowConfidenceEdgeBlock(
  _ExtractedBlock block, {
  required bool trailing,
  required bool hasPoeticBody,
}) {
  if (block.linkDensity > 0.5) return true;
  final words = block.text
      .split(_wordSplitPattern)
      .where((w) => w.isNotEmpty)
      .length;
  if (words <= 4 && _chromeLinePattern.hasMatch(block.text)) return true;
  if (trailing &&
      hasPoeticBody &&
      !block.text.contains('\n') &&
      block.text.length >= 260 &&
      _sentenceEndPattern.allMatches(block.text).length >= 3) {
    return true;
  }
  return false;
}

bool _looksPoetic(List<_ExtractedBlock> blocks) {
  var shortLineBlocks = 0;
  for (final block in blocks) {
    final lines = block.text.split('\n').where((l) => l.trim().isNotEmpty);
    if (lines.length >= 2 && lines.every((l) => l.trim().length <= 90)) {
      shortLineBlocks++;
    }
  }
  return shortLineBlocks >= 2;
}

({List<_ExtractedBlock> kept, List<HiddenImportBlock> hidden})
_filterEdgeBlocks(List<_ExtractedBlock> blocks) {
  if (blocks.length < 2) {
    return (kept: blocks, hidden: const <HiddenImportBlock>[]);
  }
  final hasPoeticBody = _looksPoetic(blocks);
  var start = 0;
  final topHidden = <HiddenImportBlock>[];
  while (start < blocks.length &&
      _isLowConfidenceEdgeBlock(
        blocks[start],
        trailing: false,
        hasPoeticBody: hasPoeticBody,
      )) {
    topHidden.add(
      HiddenImportBlock(
        text: blocks[start].text,
        placement: HiddenBlockPlacement.top,
      ),
    );
    start++;
  }

  var end = blocks.length;
  final bottomHidden = <HiddenImportBlock>[];
  while (end > start &&
      _isLowConfidenceEdgeBlock(
        blocks[end - 1],
        trailing: true,
        hasPoeticBody: hasPoeticBody,
      )) {
    bottomHidden.add(
      HiddenImportBlock(
        text: blocks[end - 1].text,
        placement: HiddenBlockPlacement.bottom,
      ),
    );
    end--;
  }

  if (start >= end) {
    return (kept: blocks, hidden: const <HiddenImportBlock>[]);
  }
  return (
    kept: blocks.sublist(start, end),
    hidden: [...topHidden, ...bottomHidden.reversed],
  );
}

bool _isDescendantOf(dom.Element node, dom.Element ancestor) {
  var current = node.parent;
  while (current != null) {
    if (identical(current, ancestor)) return true;
    current = current.parent;
  }
  return false;
}

({List<_ExtractedBlock> blocks, int nonLinkChars}) _pickBestDomContainer(
  dom.Element body,
) {
  final candidates = <dom.Element>[
    body,
    ...body.querySelectorAll('article, main, section, div, blockquote, pre'),
  ];
  var bestEl = body;
  var bestStats = _scoreElement(body);

  for (final el in candidates.skip(1)) {
    final stats = _scoreElement(el);
    if (stats.blocks.isEmpty) continue;
    final retainsParent =
        bestStats.nonLinkChars > 0 &&
        stats.nonLinkChars >= bestStats.nonLinkChars * 0.85 &&
        _isDescendantOf(el, bestEl);
    if (stats.score > bestStats.score ||
        (retainsParent && stats.score >= bestStats.score - 5)) {
      bestEl = el;
      bestStats = stats;
    }
  }
  return (blocks: bestStats.blocks, nonLinkChars: bestStats.nonLinkChars);
}

/// Extracts title, author, year, body, and recoverable hidden edge blocks from
/// [html] using open web standards and generic Readability/poetic heuristics.
ImportedWorkDraft extractWorkFromHtml(String html, {required Uri sourceUri}) {
  final document = html_parser.parse(html);
  if (_hasNoArchiveRobots(document)) {
    throw const UrlImportException(
      'This page does not allow archiving. Copy and paste the text manually '
      'if permitted.',
    );
  }

  final jsonLd = _extractJsonLdMeta(document);
  final microdata = _extractMicrodataMeta(document);
  final ogTitle = _findMetaContent(document, const [
    'og:title',
    'citation_title',
  ]);
  final pageTitle = _normalizeInline(
    document.querySelector('title')?.text ?? '',
  );
  final h1Title = _normalizeInline(document.querySelector('h1')?.text ?? '');
  final metaAuthor = _findMetaContent(document, const [
    'author',
    'article:author',
    'citation_author',
  ]);
  final metaYear = _extractYear(
    _findMetaContent(document, const ['citation_publication_date']) ?? '',
  );

  final bodyEl = document.body;
  var keptBlocks = const <_ExtractedBlock>[];
  var hiddenBlocks = const <HiddenImportBlock>[];
  if (bodyEl != null) {
    _stripNoiseElements(bodyEl);
    final picked = _pickBestDomContainer(bodyEl);
    final filtered = _filterEdgeBlocks(picked.blocks);
    keptBlocks = filtered.kept;
    hiddenBlocks = filtered.hidden;
  }

  final domBody = _blocksToText(keptBlocks);
  final structuredBody = jsonLd.body.isNotEmpty ? jsonLd.body : microdata.body;
  final useStructuredBody =
      structuredBody.length >= 20 &&
      (domBody.isEmpty || structuredBody.length >= domBody.length * 0.7);
  final chosenBody = useStructuredBody ? structuredBody : domBody;
  final chosenHidden = useStructuredBody
      ? const <HiddenImportBlock>[]
      : hiddenBlocks;

  var title = [
    jsonLd.title,
    microdata.title,
    ogTitle ?? '',
    _cleanTitle(pageTitle, h1Title),
  ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
  if (title.isEmpty) {
    title =
        sourceUri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .lastOrNull ??
        sourceUri.host;
  }

  final author = [
    jsonLd.author,
    microdata.author,
    metaAuthor ?? '',
  ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
  final year = [
    jsonLd.year,
    microdata.year,
    metaYear,
  ].firstWhere((s) => s.isNotEmpty, orElse: () => '');

  final cleaned = cleanImportedMetadata(
    ImportedWorkDraft(
      title: title,
      author: author,
      year: year,
      body: chosenBody,
      sourceUrl: sourceUri.toString(),
      hiddenBlocks: chosenHidden,
    ),
  );
  return cleaned.copyWith(
    language: detectPoemLanguage('${cleaned.title}\n${cleaned.body}'),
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
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw UrlImportException(
        'Server returned HTTP ${response.statusCode}. '
        'Copy the text from the page and paste it here instead.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw UrlImportException(
        'Server returned HTTP ${response.statusCode}.',
      );
    }
    if (response.bodyBytes.length > maxImportResponseBytes) {
      throw const UrlImportException('Page is too large to import.');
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
