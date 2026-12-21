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
/// Preserves order of appearance, lowercases display surfaces (keeping native
/// orthography such as `ё`), drops 1-character words (which cannot form
/// multi-piece phrase-boost matches), and caps the list at [maxTerms].
List<String> extractRecitationVocabulary(
  String text, {
  int? startToken,
  int? endToken,
  int maxTerms = 256,
}) {
  return extractVocabularyFromNormalized(
    normalizeRecitationText(text),
    startToken: startToken,
    endToken: endToken,
    maxTerms: maxTerms,
  );
}

/// Extracts unique vocabulary terms from an already-[normalized] poem within
/// optional token bounds `[startToken, endToken)`.
List<String> extractVocabularyFromNormalized(
  NormalizedText normalized, {
  int? startToken,
  int? endToken,
  int maxTerms = 256,
}) {
  final tokens = normalized.tokens;
  if (tokens.isEmpty || maxTerms <= 0) return const [];
  final start = (startToken ?? 0).clamp(0, tokens.length);
  final end = (endToken ?? tokens.length).clamp(start, tokens.length);
  final seen = <String>{};
  final terms = <String>[];
  for (var i = start; i < end && terms.length < maxTerms; i++) {
    final surface = tokens[i].surface.toLowerCase();
    if (surface.length < 2) continue;
    if (seen.add(surface)) terms.add(surface);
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
