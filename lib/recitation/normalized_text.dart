import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// A word's immutable coordinates in the original UTF-16 source.
typedef RecitationToken = ({
  int start,
  int end,
  int lineIndex,
  String surface,
  String key,
});

/// Comparison text with a source-token mapping for every UTF-16 anchor unit.
class NormalizedText {
  const NormalizedText({
    required this.original,
    required this.tokens,
    required this.anchorText,
    required this.anchorTokenIndices,
  });

  final String original;
  final List<RecitationToken> tokens;
  final String anchorText;

  /// Separators belong to the preceding token; surrogate halves share a token.
  final List<int> anchorTokenIndices;
}

final _words = RegExp(
  r"[\p{L}\p{M}\p{N}]+(?:['’‘ʼ][\p{L}\p{M}\p{N}]+)*",
  unicode: true,
);
final _mark = RegExp(r'^\p{M}$', unicode: true);
final _cyrillic = RegExp(r'^\p{Script=Cyrillic}$', unicode: true);

/// Normalize keys separately, never the source used for display coordinates.
NormalizedText normalizeRecitationText(String text) {
  final tokens = <RecitationToken>[];
  final anchor = StringBuffer();
  final mapping = <int>[];
  var scanned = 0;
  var line = 0;
  for (final match in _words.allMatches(text)) {
    while (scanned < match.start) {
      final unit = text.codeUnitAt(scanned);
      if (unit == 10 ||
          (unit == 13 &&
              (scanned + 1 == text.length ||
                  text.codeUnitAt(scanned + 1) != 10))) {
        line++;
      }
      scanned++;
    }
    final surface = match.group(0)!;
    final key = _comparisonKey(surface);
    if (tokens.isNotEmpty) {
      anchor.write(' ');
      mapping.add(tokens.length - 1);
    }
    anchor.write(key);
    mapping.addAll(List<int>.filled(key.length, tokens.length));
    tokens.add((
      start: match.start,
      end: match.end,
      lineIndex: line,
      surface: surface,
      key: key,
    ));
  }
  return NormalizedText(
    original: text,
    tokens: List.unmodifiable(tokens),
    anchorText: anchor.toString(),
    anchorTokenIndices: List.unmodifiable(mapping),
  );
}

String _comparisonKey(String surface) {
  final decomposed = unorm.nfd(surface.toLowerCase());
  final result = StringBuffer();
  var cyrillicBase = false;
  for (final rune in decomposed.runes) {
    final character = String.fromCharCode(rune);
    final isMark = _mark.hasMatch(character);
    if (!isMark) cyrillicBase = _cyrillic.hasMatch(character);
    if (cyrillicBase && (rune == 0x300 || rune == 0x301)) continue;
    result.write(character);
  }
  return unorm
      .nfc(result.toString())
      .replaceAll('ё', 'е')
      .replaceAll(
        RegExp('[’‘ʼ]'),
        "'",
      );
}

/// Extracts unique vocabulary terms from [text] within optional token bounds
/// `[startToken, endToken)` for ASR phrase boosting.
///
/// Preserves order of appearance, keeps native orthography (such as `ё`),
/// and emits terms in priority tiers capped at [maxTerms]:
/// 1. Words of length ≥ 2 in the near window `[nearStartToken, nearEndToken)`
///    (defaults to `[startToken, endToken)`).
/// 2. Same-line adjacent word bigrams in the near window (including 1-character
///    preposition pairs like `у вери` and content pairs like `драгой залог`).
///    When the second word starts with an uppercase letter (e.g. `Вери`,
///    `Регул`), an additional variant preserving its original casing is emitted
///    (`у Вери`).
/// 3. Same-line trigrams anchored on 1-character words in the near window
///    (e.g. `сам в себе`, `утром у Вери`).
/// 4. Remaining words of length ≥ 2 in the wider `[startToken, endToken)`
///    window.
/// 5. Remaining same-line 1-character preposition bigrams in the wider window.
List<String> extractRecitationVocabulary(
  String text, {
  int? startToken,
  int? endToken,
  int? nearStartToken,
  int? nearEndToken,
  int maxTerms = 384,
}) {
  return extractVocabularyFromNormalized(
    normalizeRecitationText(text),
    startToken: startToken,
    endToken: endToken,
    nearStartToken: nearStartToken,
    nearEndToken: nearEndToken,
    maxTerms: maxTerms,
  );
}

/// Computes a sliding token window `[start, end)` around [frontierToken]
/// clamped within `[rangeStart, rangeEnd)` (or the full poem when omitted).
({int start, int end}) recitationVocabularyWindow(
  NormalizedText normalized, {
  required int frontierToken,
  int? rangeStart,
  int? rangeEnd,
  int lookbehind = 16,
  int lookahead = 96,
}) {
  final total = normalized.tokens.length;
  final lo = (rangeStart ?? 0).clamp(0, total);
  final hi = (rangeEnd ?? total).clamp(lo, total);
  final frontier = frontierToken.clamp(lo, hi);
  final start = (frontier - lookbehind).clamp(lo, hi);
  final end = (frontier + lookahead).clamp(start, hi);
  return (start: start, end: end);
}

/// Extracts unique vocabulary terms from an already-[normalized] poem within
/// optional token bounds `[startToken, endToken)` and an optional higher-
/// priority near window `[nearStartToken, nearEndToken)`.
List<String> extractVocabularyFromNormalized(
  NormalizedText normalized, {
  int? startToken,
  int? endToken,
  int? nearStartToken,
  int? nearEndToken,
  int maxTerms = 384,
}) {
  final tokens = normalized.tokens;
  if (tokens.isEmpty || maxTerms <= 0) return const [];
  final start = (startToken ?? 0).clamp(0, tokens.length);
  final end = (endToken ?? tokens.length).clamp(start, tokens.length);
  final nearStart = (nearStartToken ?? start).clamp(start, end);
  final nearEnd = (nearEndToken ?? end).clamp(nearStart, end);
  final seen = <String>{};
  final terms = <String>[];

  void addTerm(String term) {
    if (terms.length < maxTerms && seen.add(term)) {
      terms.add(term);
    }
  }

  void addBigram(RecitationToken first, RecitationToken second) {
    final firstLower = first.surface.toLowerCase();
    final secondLower = second.surface.toLowerCase();
    addTerm('$firstLower $secondLower');
    if (second.surface != secondLower) {
      addTerm('$firstLower ${second.surface}');
    }
  }

  void addTrigram(
    RecitationToken first,
    RecitationToken middle,
    RecitationToken last,
  ) {
    final firstLower = first.surface.toLowerCase();
    final middleLower = middle.surface.toLowerCase();
    final lastLower = last.surface.toLowerCase();
    addTerm('$firstLower $middleLower $lastLower');
    if (last.surface != lastLower) {
      addTerm('$firstLower $middleLower ${last.surface}');
    }
  }

  // Pass 1: near single words of length >= 2 (highest priority).
  for (var i = nearStart; i < nearEnd && terms.length < maxTerms; i++) {
    final surface = tokens[i].surface.toLowerCase();
    if (surface.length < 2) continue;
    addTerm(surface);
  }

  // Pass 2: near same-line adjacent word bigrams (all pairs, incl. 1-char
  // prepositions and content pairs, preserving capitalized second word).
  for (var i = nearStart; i < nearEnd - 1 && terms.length < maxTerms; i++) {
    final cur = tokens[i];
    final next = tokens[i + 1];
    if (next.lineIndex != cur.lineIndex) continue;
    addBigram(cur, next);
  }

  // Pass 3: near same-line trigrams around 1-character words (e.g. "сам в
  // себе", "утром у Вери").
  for (var i = nearStart; i < nearEnd && terms.length < maxTerms; i++) {
    final cur = tokens[i];
    if (cur.surface.length != 1) continue;
    if (i - 1 >= nearStart &&
        i + 1 < nearEnd &&
        tokens[i - 1].lineIndex == cur.lineIndex &&
        tokens[i + 1].lineIndex == cur.lineIndex) {
      addTrigram(tokens[i - 1], cur, tokens[i + 1]);
    }
  }

  // Pass 4: far single words of length >= 2 in the wider window.
  for (var i = start; i < end && terms.length < maxTerms; i++) {
    if (i >= nearStart && i < nearEnd) continue;
    final surface = tokens[i].surface.toLowerCase();
    if (surface.length < 2) continue;
    addTerm(surface);
  }

  // Pass 5: far same-line bigrams anchored on 1-character words.
  for (var i = start; i < end - 1 && terms.length < maxTerms; i++) {
    if (i >= nearStart && i < nearEnd) continue;
    final cur = tokens[i];
    if (cur.surface.length != 1) continue;
    final next = tokens[i + 1];
    if (next.lineIndex == cur.lineIndex) {
      addBigram(cur, next);
    }
  }

  return List.unmodifiable(terms);
}

/// Extracts raw expected text from [text] within optional token bounds
/// `[startToken, endToken)` for `tinyasr` context biasing.
///
/// Preserves original capitalization, punctuation, and sentence boundaries so
/// `tinyasr` can apply orthographic proper-noun boosting cues.
String extractRecitationContextText(
  String text, {
  int? startToken,
  int? endToken,
}) {
  if (startToken == null && endToken == null) return text.trim();
  return extractContextTextFromNormalized(
    normalizeRecitationText(text),
    startToken: startToken,
    endToken: endToken,
  );
}

/// Extracts raw expected text from an already-[normalized] poem within
/// optional token bounds `[startToken, endToken)`.
String extractContextTextFromNormalized(
  NormalizedText normalized, {
  int? startToken,
  int? endToken,
}) {
  final tokens = normalized.tokens;
  if (tokens.isEmpty) return '';
  final start = (startToken ?? 0).clamp(0, tokens.length);
  final end = (endToken ?? tokens.length).clamp(start, tokens.length);
  if (start >= end) return '';
  return normalized.original
      .substring(tokens[start].start, tokens[end - 1].end)
      .trim();
}
