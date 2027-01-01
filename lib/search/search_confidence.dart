import 'package:mneme/db/database.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Minimum cosine similarity score required for a semantic hit to be kept.
const double semanticMinCosineScore = 0.42;

/// Minimum BM25 score ratio (`|bm25_1| / |bm25_2|`) for Criterion 1c.
const double highConfidenceBm25Ratio = 1.6;

/// Minimum absolute BM25 score margin (`|bm25_1| - |bm25_2|`) for Criterion 1c.
const double highConfidenceBm25MinMargin = 2;

/// Minimum cosine similarity for a vector-only high-confidence match.
const double highConfidenceVectorMinScore = 0.56;

/// Minimum score gap between rank #1 and rank #2 for a vector-only match.
const double highConfidenceVectorMinGap = 0.06;

/// Minimum cosine similarity when FTS rank #1 and vector rank #1 agree.
const double highConfidenceHybridMinVectorScore = 0.50;

/// Minimum normalized character length for single-word exact title matches.
const int highConfidenceMinSingleWordChars = 3;

/// Minimum normalized character length for multi-word FTS dominance matches.
const int highConfidenceMinMultiWordChars = 8;

/// Minimum query word count for a vector-only high-confidence match.
const int highConfidenceVectorMinWords = 3;

final RegExp _searchWordPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);
final RegExp _altTitleSplitPattern = RegExp(r'[;\n|]+');

const Set<String> _vowelSurnameEndings = <String>{
  'а',
  'у',
  'е',
  'ы',
  'и',
  'я',
  'ю',
  'ой',
  'ей',
  'ою',
  'ею',
};

const Set<String> _adjSurnameEndings = <String>{
  'ого',
  'его',
  'ому',
  'ему',
  'им',
  'ым',
  'ом',
  'ем',
};

const Set<String> _consonantSurnameEndings = <String>{
  'а',
  'у',
  'е',
  'ом',
  'ем',
  'ым',
  'им',
};

bool _isCombiningMark(int r) =>
    (r >= 0x0300 && r <= 0x036F) ||
    (r >= 0x1AB0 && r <= 0x1AFF) ||
    (r >= 0x1DC0 && r <= 0x1DFF) ||
    (r >= 0x20D0 && r <= 0x20FF) ||
    (r >= 0xFE20 && r <= 0xFE2F);

/// Lowercases [text], folds Russian `ё` to `е`, and strips combining diacritic
/// marks on non-Cyrillic characters (so `Brontë` → `bronte` and `café` → `cafe`
/// while preserving Russian `й`).
String foldSearchText(String text) {
  final lower = text.toLowerCase().replaceAll('ё', 'е');
  var needsDecompose = false;
  for (var i = 0; i < lower.length; i++) {
    final cu = lower.codeUnitAt(i);
    if (cu >= 0x80 && (cu < 0x0400 || cu > 0x04FF)) {
      needsDecompose = true;
      break;
    }
  }
  if (!needsDecompose) return lower;

  final decomposed = unorm.nfd(lower);
  final buffer = StringBuffer();
  var lastBaseIsCyrillic = false;
  for (final rune in decomposed.runes) {
    if (_isCombiningMark(rune)) {
      if (lastBaseIsCyrillic) {
        buffer.writeCharCode(rune);
      }
    } else {
      lastBaseIsCyrillic = rune >= 0x0400 && rune <= 0x04FF;
      buffer.writeCharCode(rune);
    }
  }
  return unorm.nfc(buffer.toString());
}

/// Lowercases [text], folds Russian `ё` to `е` and non-Cyrillic diacritics,
/// and extracts alphanumeric words.
List<String> normalizedSearchWords(String text) {
  final normalized = foldSearchText(text);
  return [
    for (final match in _searchWordPattern.allMatches(normalized))
      match.group(0)!,
  ];
}

/// Returns whether a normalized query [token] matches a normalized author name
/// part [surname], supporting English possessives and Russian surname
/// inflections.
bool matchesAuthorToken(String token, String surname) {
  if (token == surname) return true;
  if (token.replaceAll('’', "'") == "$surname's") return true;
  if (surname.length < 4) return false;

  if (surname.endsWith('а') || surname.endsWith('я')) {
    final stem = surname.substring(0, surname.length - 1);
    if (!token.startsWith(stem)) return false;
    return _vowelSurnameEndings.contains(token.substring(stem.length));
  }
  if (surname.endsWith('ий') ||
      surname.endsWith('ый') ||
      surname.endsWith('ой')) {
    final stem = surname.substring(0, surname.length - 2);
    if (!token.startsWith(stem)) return false;
    return _adjSurnameEndings.contains(token.substring(stem.length));
  }
  if (!token.startsWith(surname)) return false;
  return _consonantSurnameEndings.contains(token.substring(surname.length));
}

/// A lexical (FTS5) poem match paired with its raw SQLite `bm25()` score.
///
/// In SQLite FTS5, `bm25()` returns negative numbers where more negative
/// values indicate stronger matches.
class LexicalSearchHit {
  const LexicalSearchHit({
    required this.poem,
    this.bm25,
    this.isRelaxed = false,
  });

  final Poem poem;
  final double? bm25;
  final bool isRelaxed;
}

/// Combined lexical and semantic signals used to decide whether a search
/// uniquely identifies one poem with very high confidence.
class SearchConfidenceSignal {
  const SearchConfidenceSignal({
    required this.query,
    this.lexicalHits = const <LexicalSearchHit>[],
    this.semanticHits = const <VectorSearchHit>[],
    this.poemsByKey = const <String, Poem>{},
  });

  final String query;
  final List<LexicalSearchHit> lexicalHits;
  final List<VectorSearchHit> semanticHits;
  final Map<String, Poem> poemsByKey;
}

/// Search result list paired with an optional high-confidence top poem.
class SearchPoemsResult {
  const SearchPoemsResult({
    required this.poems,
    this.highConfidencePoem,
  });

  final List<Poem> poems;
  final Poem? highConfidencePoem;
}

/// Selects a single poem when [signal] indicates very high confidence, or
/// returns `null` when the query is ambiguous or too weak.
///
/// Criteria (evaluated in priority order):
/// 1. **FTS**:
///    - 1a. Unique exact `title` / `altTitles` match (`len >= 3`, allows
///      single-word queries like `"Парус"`).
///    - 1b. Unique exact `firstLine` match (`>= 2` words; or prefix match when
///      `>= 4` words and `>= 16` chars).
///    - 1c. Unique strict FTS hit (unless contradicted by a semantic hit above
///      [semanticMinCosineScore]) or dominant BM25 leader (`>= 2` words,
///      `>= 8` chars).
/// 2. **Hybrid agreement**: `>= 2` words, top strict FTS (or first lexical)
///    equals vector #1, and `cosine_1 >= 0.50`.
/// 3. **Vector-only**: `>= 3` words, `cosine_1 >= 0.56`, and margin over #2
///    `>= 0.06`.
Poem? selectHighConfidencePoem(SearchConfidenceSignal signal) {
  final queryWords = normalizedSearchWords(signal.query);
  if (queryWords.isEmpty) return null;
  final queryJoined = queryWords.join(' ');
  final strictLexical = [
    for (final hit in signal.lexicalHits)
      if (!hit.isRelaxed) hit,
  ];

  // Criterion 1 (FTS).
  if (signal.lexicalHits.isNotEmpty) {
    // 1a. Unique exact title / altTitles match.
    if (queryJoined.length >= highConfidenceMinSingleWordChars) {
      final exactTitleMatches = <String, Poem>{};
      for (final hit in signal.lexicalHits) {
        if (_matchesTitleExactly(hit.poem, queryJoined)) {
          exactTitleMatches.putIfAbsent(hit.poem.poemKey, () => hit.poem);
        }
      }
      if (exactTitleMatches.length == 1) {
        return exactTitleMatches.values.first;
      }
    }

    // 1b. Unique exact first-line match (>= 2 words).
    if (queryWords.length >= 2) {
      final firstLineMatches = <String, Poem>{};
      for (final hit in signal.lexicalHits) {
        if (_matchesFirstLine(hit.poem, queryWords, queryJoined)) {
          firstLineMatches.putIfAbsent(hit.poem.poemKey, () => hit.poem);
        }
      }
      if (firstLineMatches.length == 1) {
        return firstLineMatches.values.first;
      }
    }

    // 1c. Unique strict FTS hit or dominant BM25 leader (>= 2 words, >= 8
    // chars).
    if (queryWords.length >= 2 &&
        queryJoined.length >= highConfidenceMinMultiWordChars &&
        strictLexical.isNotEmpty) {
      if (strictLexical.length == 1) {
        final topSem = signal.semanticHits.firstOrNull;
        final conflictsWithSemantic =
            topSem != null &&
            topSem.score >= semanticMinCosineScore &&
            topSem.poemKey != strictLexical.first.poem.poemKey;
        if (!conflictsWithSemantic) {
          return strictLexical.first.poem;
        }
      } else {
        final b1 = strictLexical[0].bm25;
        final b2 = strictLexical[1].bm25;
        if (b1 != null && b2 != null) {
          final s1 = -b1;
          final s2 = -b2;
          if (s1 >= highConfidenceBm25MinMargin &&
              (s2 <= 0 ||
                  (s1 >= s2 * highConfidenceBm25Ratio &&
                      (s1 - s2) >= highConfidenceBm25MinMargin))) {
            return strictLexical.first.poem;
          }
        }
      }
    }
  }

  // Criterion 2 (Hybrid agreement).
  if (queryWords.length >= 2 &&
      signal.lexicalHits.isNotEmpty &&
      signal.semanticHits.isNotEmpty) {
    final topLex =
        (strictLexical.isNotEmpty
                ? strictLexical.first
                : signal.lexicalHits.first)
            .poem;
    final topSem = signal.semanticHits.first;
    if (topLex.poemKey == topSem.poemKey &&
        topSem.score >= highConfidenceHybridMinVectorScore) {
      return topLex;
    }
  }

  // Criterion 3 (Vector-only).
  if (queryWords.length >= highConfidenceVectorMinWords &&
      signal.semanticHits.isNotEmpty) {
    final top = signal.semanticHits.first;
    final second = signal.semanticHits.length >= 2
        ? signal.semanticHits[1].score
        : 0.0;
    if (top.score >= highConfidenceVectorMinScore &&
        (top.score - second) >= highConfidenceVectorMinGap) {
      return signal.poemsByKey[top.poemKey];
    }
  }

  return null;
}

bool _matchesTitleExactly(Poem poem, String queryJoined) {
  if (normalizedSearchWords(poem.title).join(' ') == queryJoined) {
    return true;
  }
  final alt = poem.altTitles;
  if (alt == null || alt.trim().isEmpty) return false;
  if (normalizedSearchWords(alt).join(' ') == queryJoined) {
    return true;
  }
  for (final part in alt.split(_altTitleSplitPattern)) {
    final words = normalizedSearchWords(part);
    if (words.isNotEmpty && words.join(' ') == queryJoined) {
      return true;
    }
  }
  return false;
}

bool _matchesFirstLine(Poem poem, List<String> queryWords, String queryJoined) {
  final firstLine = poem.firstLine;
  if (firstLine == null || firstLine.trim().isEmpty) return false;
  final firstLineWords = normalizedSearchWords(firstLine);
  if (firstLineWords.isEmpty) return false;
  final firstLineJoined = firstLineWords.join(' ');
  if (firstLineJoined == queryJoined) return true;
  if (queryWords.length >= 4 &&
      queryJoined.length >= 16 &&
      firstLineJoined.startsWith('$queryJoined ')) {
    return true;
  }
  return false;
}
