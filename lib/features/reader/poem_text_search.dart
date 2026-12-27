import 'package:flutter/foundation.dart';

/// A half-open UTF-16 character range `[start, end)` inside a poem's body.
@immutable
class PoemTextMatch {
  const PoemTextMatch({required this.start, required this.end});

  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PoemTextMatch && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

final _wordCharPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _nonWordRunPattern = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _whitespacePattern = RegExp(r'\s+');

({String text, List<int> sourceIndices}) _normalizeWithMap(String input) {
  final buffer = StringBuffer();
  final sourceIndices = <int>[];
  var pendingSpace = false;
  var wroteAny = false;

  for (var i = 0; i < input.length; i++) {
    final unit = input.codeUnitAt(i);
    // Handle UTF-16 surrogate pairs cleanly so astral Unicode letters keep
    // accurate code-unit offsets into the original string.
    final isHighSurrogate = unit >= 0xD800 && unit <= 0xDBFF;
    final hasLowSurrogate =
        isHighSurrogate &&
        i + 1 < input.length &&
        input.codeUnitAt(i + 1) >= 0xDC00 &&
        input.codeUnitAt(i + 1) <= 0xDFFF;
    final charEnd = hasLowSurrogate ? i + 2 : i + 1;
    final ch = input.substring(i, charEnd);
    if (_wordCharPattern.hasMatch(ch)) {
      if (pendingSpace && wroteAny) {
        buffer.write(' ');
        sourceIndices.add(i);
      }
      pendingSpace = false;
      final lower = ch.toLowerCase().replaceAll('ё', 'е');
      for (var k = 0; k < lower.length; k++) {
        buffer.writeCharCode(lower.codeUnitAt(k));
        sourceIndices.add(i);
      }
      wroteAny = true;
    } else if (wroteAny) {
      pendingSpace = true;
    }
    i = charEnd - 1;
  }

  return (text: buffer.toString(), sourceIndices: sourceIndices);
}

String _normalizePlain(String input) =>
    input.toLowerCase().replaceAll('ё', 'е').replaceAll(_nonWordRunPattern, '');

/// Finds all non-overlapping smart matches of [query] inside [body].
///
/// Matching is case-insensitive, folds Russian `ё` to `е`, and treats any run
/// of punctuation, hyphens, apostrophes, spaces, or line breaks between words
/// as a single separator. Returned offsets index directly into [body].
List<PoemTextMatch> findPoemTextMatches(String body, String query) {
  if (body.isEmpty || query.isEmpty) return const [];
  final normQuery = _normalizeWithMap(query).text;
  if (normQuery.isEmpty) return const [];
  final normBody = _normalizeWithMap(body);
  if (normBody.text.isEmpty) return const [];

  final matches = <PoemTextMatch>[];
  var searchFrom = 0;
  while (searchFrom <= normBody.text.length - normQuery.length) {
    final idx = normBody.text.indexOf(normQuery, searchFrom);
    if (idx == -1) break;
    final endNorm = idx + normQuery.length;
    final origStart = normBody.sourceIndices[idx];
    var origEnd = normBody.sourceIndices[endNorm - 1] + 1;
    if (origEnd < body.length &&
        body.codeUnitAt(origEnd - 1) >= 0xD800 &&
        body.codeUnitAt(origEnd - 1) <= 0xDBFF &&
        body.codeUnitAt(origEnd) >= 0xDC00 &&
        body.codeUnitAt(origEnd) <= 0xDFFF) {
      origEnd++;
    }
    matches.add(PoemTextMatch(start: origStart, end: origEnd));
    searchFrom = endNorm;
  }
  return matches;
}

/// Removes words matching [authorName] (exact token or prefix of length >= 3)
/// from [query] when navigating from Home search to an author's page.
String stripAuthorFromQuery(String query, String authorName) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return '';
  final authorTokens = authorName
      .split(_nonWordRunPattern)
      .map(_normalizePlain)
      .where((t) => t.isNotEmpty)
      .toSet();
  if (authorTokens.isEmpty) return trimmed;

  final remaining = <String>[];
  for (final rawToken in trimmed.split(_whitespacePattern)) {
    final norm = _normalizePlain(rawToken);
    if (norm.isEmpty) continue;
    final isAuthorToken =
        authorTokens.contains(norm) ||
        (norm.length >= 3 && authorTokens.any((a) => a.startsWith(norm)));
    if (!isAuthorToken) {
      remaining.add(rawToken);
    }
  }
  return remaining.join(' ').trim();
}
