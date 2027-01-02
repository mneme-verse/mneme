import 'dart:math' as math;

import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/search/search_confidence.dart';
import 'package:mneme/search/vector_index.dart';

export 'package:mneme/search/search_confidence.dart'
    show semanticMinCosineScore;

/// Minimum normalized character length required before running semantic search.
const int semanticMinQueryChars = 3;

/// Maximum score drop below the top semantic hit before tail results are cut.
const double semanticMaxScoreDropFromTop = 0.10;

/// Maximum number of semantic-only tail results appended after lexical hits.
const int semanticTailMaxResults = 10;

/// Minimum cosine similarity for strong semantic hits to compete in level 2
/// for descriptive (`>= 3` word) or cross-lingual queries.
const double _strongSemanticBoostMinScore = 0.50;

final RegExp _altTitleSplitPattern = RegExp(r'[;\n|]+');

/// Returns whether [query] is long enough (after normalization) to run semantic
/// vector search.
bool isSemanticQueryEligible(String query) {
  return normalizedSearchWords(query).join(' ').length >= semanticMinQueryChars;
}

/// Which retrieval signal produced a ranked poem result.
enum SearchMatchSource {
  /// Matched only by full-text lexical search (FTS5).
  lexical,

  /// Matched only by semantic vector search.
  semantic,

  /// Matched by both lexical and semantic search.
  hybrid,
}

/// Exact textual match priority bucket ordered from strongest to weakest.
enum ExactMatchTier {
  /// Full normalized match on `title` or an `altTitles` entry.
  exactTitle,

  /// Word-boundary prefix match at the start of `title` or an `altTitles`
  /// entry.
  titlePrefix,

  /// Full normalized first-line match, or word-boundary prefix match of at
  /// least two words at the start of the first line.
  firstLine,

  /// Multi-word query combining an author name token match with title,
  /// `altTitles`, or `firstLine` word matches.
  authorAndTitle,

  /// Word-boundary phrase match inside `title`, `altTitles`, or `firstLine`.
  titleContains,

  /// Multi-word contiguous word-boundary phrase match inside the poem body
  /// (including FTS5 body-phrase matches for undownloaded texts).
  bodyPhrase,

  /// All query words match tokens (or last-word prefix / surname inflection)
  /// of `authorNames`.
  authorMatch,

  /// No exact textual match tier matched.
  none,
}

/// Fused search ranking entry produced by [fuseRrf].
class RankedSearchKey {
  const RankedSearchKey({
    required this.poemKey,
    required this.score,
    required this.source,
  });

  final String poemKey;
  final double score;
  final SearchMatchSource source;
}

/// Fuses ranked lexical and semantic poem key lists using Reciprocal Rank
/// Fusion (RRF): `sum(weight / (k + rank))` with 1-based ranks.
///
/// Duplicates within an input list keep their first (best) rank. Ties break
/// deterministically by higher lexical rank, then original discovery order.
List<RankedSearchKey> fuseRrf({
  required List<String> lexicalKeys,
  required List<String> semanticKeys,
  int k = 60,
  double lexicalWeight = 1.0,
  double semanticWeight = 1.0,
  int limit = 20,
}) {
  if (limit <= 0) return const <RankedSearchKey>[];

  final scores = <String, double>{};
  final sources = <String, SearchMatchSource>{};
  final lexicalRanks = <String, int>{};
  final firstSeenOrder = <String, int>{};
  var order = 0;

  for (var i = 0; i < lexicalKeys.length; i++) {
    final key = lexicalKeys[i];
    if (lexicalRanks.containsKey(key)) continue;
    final rank = i + 1;
    lexicalRanks[key] = rank;
    firstSeenOrder[key] = order++;
    scores[key] = lexicalWeight / (k + rank);
    sources[key] = SearchMatchSource.lexical;
  }

  final seenSemantic = <String>{};
  for (var i = 0; i < semanticKeys.length; i++) {
    final key = semanticKeys[i];
    if (!seenSemantic.add(key)) continue;
    final rank = i + 1;
    final contribution = semanticWeight / (k + rank);
    final prev = scores[key];
    if (prev == null) {
      firstSeenOrder[key] = order++;
      scores[key] = contribution;
      sources[key] = SearchMatchSource.semantic;
    } else {
      scores[key] = prev + contribution;
      sources[key] = SearchMatchSource.hybrid;
    }
  }

  final ranked =
      [
        for (final entry in scores.entries)
          RankedSearchKey(
            poemKey: entry.key,
            score: entry.value,
            source: sources[entry.key]!,
          ),
      ]..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        final aLex = lexicalRanks[a.poemKey];
        final bLex = lexicalRanks[b.poemKey];
        if (aLex != null && bLex != null) {
          return aLex.compareTo(bLex);
        }
        if (aLex != null) return -1;
        if (bLex != null) return 1;
        return firstSeenOrder[a.poemKey]!.compareTo(firstSeenOrder[b.poemKey]!);
      });

  return ranked.length > limit ? ranked.sublist(0, limit) : ranked;
}

/// Filters and deduplicates [hits] by absolute similarity threshold and
/// relative drop below the highest finite score.
///
/// Duplicates keep their highest finite score. Returns an empty list if no hit
/// reaches [minScore]. Results are ordered by descending score, breaking ties
/// by original discovery order.
List<VectorSearchHit> filterSemanticHits(
  List<VectorSearchHit> hits, {
  double minScore = semanticMinCosineScore,
  double maxDropFromTop = semanticMaxScoreDropFromTop,
}) {
  if (hits.isEmpty) return const <VectorSearchHit>[];

  final bestScoreByKey = <String, double>{};
  final firstSeenOrder = <String, int>{};
  var order = 0;

  for (final hit in hits) {
    if (!hit.score.isFinite) continue;
    final prev = bestScoreByKey[hit.poemKey];
    if (prev == null) {
      firstSeenOrder[hit.poemKey] = order++;
      bestScoreByKey[hit.poemKey] = hit.score;
    } else if (hit.score > prev) {
      bestScoreByKey[hit.poemKey] = hit.score;
    }
  }

  if (bestScoreByKey.isEmpty) return const <VectorSearchHit>[];

  var topScore = double.negativeInfinity;
  for (final score in bestScoreByKey.values) {
    if (score > topScore) topScore = score;
  }
  if (topScore < minScore) return const <VectorSearchHit>[];

  final effectiveMin = math.max(minScore, topScore - maxDropFromTop);
  final kept =
      [
        for (final entry in bestScoreByKey.entries)
          if (entry.value >= effectiveMin)
            VectorSearchHit(poemKey: entry.key, score: entry.value),
      ]..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        return firstSeenOrder[a.poemKey]!.compareTo(firstSeenOrder[b.poemKey]!);
      });

  return kept;
}

/// Classifies how strongly [poem] matches [query] as an exact textual match.
///
/// Normalization uses [normalizedSearchWords] (lowercased, `ё` → `е`,
/// non-Cyrillic diacritics folded, punctuation stripped). When a poem's body is
/// not loaded locally, pass its key in [bodyPhraseMatchKeys] (from an FTS5
/// body-phrase lookup) to include it in [ExactMatchTier.bodyPhrase].
ExactMatchTier classifyExactMatch(
  String query,
  Poem poem, {
  Set<String> bodyPhraseMatchKeys = const <String>{},
}) {
  final queryWords = normalizedSearchWords(query);
  if (queryWords.isEmpty) return ExactMatchTier.none;
  return _classifyExactMatchNormalized(
    queryWords,
    queryWords.join(' '),
    poem,
    bodyPhraseMatchKeys: bodyPhraseMatchKeys,
  );
}

ExactMatchTier _classifyExactMatchNormalized(
  List<String> queryWords,
  String queryJoined,
  Poem poem, {
  Set<String> bodyPhraseMatchKeys = const <String>{},
}) {
  if (queryWords.isEmpty) return ExactMatchTier.none;

  final titleWords = normalizedSearchWords(poem.title);
  final titleJoined = titleWords.join(' ');
  final altRaw = poem.altTitles;
  final altWordLists = <List<String>>[];
  final altParts = <String>[];
  if (altRaw != null && altRaw.trim().isNotEmpty) {
    final fullAltWords = normalizedSearchWords(altRaw);
    if (fullAltWords.isNotEmpty) {
      altWordLists.add(fullAltWords);
      altParts.add(fullAltWords.join(' '));
    }
    for (final segment in altRaw.split(_altTitleSplitPattern)) {
      final segWords = normalizedSearchWords(segment);
      if (segWords.isNotEmpty) {
        altWordLists.add(segWords);
        altParts.add(segWords.join(' '));
      }
    }
  }

  // 1a. Full normalized match on title or any altTitles entry.
  if (titleJoined == queryJoined) return ExactMatchTier.exactTitle;
  for (final alt in altParts) {
    if (alt == queryJoined) return ExactMatchTier.exactTitle;
  }

  // 1b. Word-boundary prefix match at the start of title or altTitles entry.
  final prefixProbe = '$queryJoined ';
  if (titleJoined.startsWith(prefixProbe)) return ExactMatchTier.titlePrefix;
  for (final alt in altParts) {
    if (alt.startsWith(prefixProbe)) return ExactMatchTier.titlePrefix;
  }

  // 1c. First-line exact match (or >= 2 word prefix match).
  final firstLine = _effectiveFirstLine(poem);
  final firstLineWords = firstLine == null
      ? const <String>[]
      : normalizedSearchWords(firstLine);
  final firstLineJoined = firstLineWords.join(' ');
  if (firstLineJoined.isNotEmpty) {
    if (firstLineJoined == queryJoined) return ExactMatchTier.firstLine;
    if (queryWords.length >= 2 && firstLineJoined.startsWith(prefixProbe)) {
      return ExactMatchTier.firstLine;
    }
  }

  final authorWords = normalizedSearchWords(poem.authorNames);
  if (queryWords.length >= 2 && authorWords.isNotEmpty) {
    final matchedAuthorFlags = List<bool>.generate(
      queryWords.length,
      (i) => authorWords.any((aw) => matchesAuthorToken(queryWords[i], aw)),
    );
    final hasAuthorToken = matchedAuthorFlags.any((m) => m);
    if (hasAuthorToken) {
      final remaining = <String>[
        for (var i = 0; i < queryWords.length; i++)
          if (!matchedAuthorFlags[i]) queryWords[i],
      ];
      if (remaining.isNotEmpty) {
        final metaWordSet = <String>{
          ...titleWords,
          for (final list in altWordLists) ...list,
          ...firstLineWords,
        };
        if (remaining.every(metaWordSet.contains)) {
          return ExactMatchTier.authorAndTitle;
        }
      }
    }
  }

  // 1e. Contiguous word-boundary phrase match in title, altTitles, or first
  // line.
  final phraseProbe = ' $queryJoined ';
  if (titleJoined.isNotEmpty && ' $titleJoined '.contains(phraseProbe)) {
    return ExactMatchTier.titleContains;
  }
  for (final alt in altParts) {
    if (' $alt '.contains(phraseProbe)) return ExactMatchTier.titleContains;
  }
  if (firstLineJoined.isNotEmpty &&
      ' $firstLineJoined '.contains(phraseProbe)) {
    return ExactMatchTier.titleContains;
  }

  // 1f. Multi-word contiguous word-boundary phrase match in body (including
  // undownloaded FTS5 body-phrase hits). Single-word body-only hits stay in
  // level 2.
  if (queryWords.length >= 2) {
    if (bodyPhraseMatchKeys.contains(poem.poemKey)) {
      return ExactMatchTier.bodyPhrase;
    }
    if (poem.body.trim().isNotEmpty) {
      final bodyJoined = normalizedSearchWords(poem.body).join(' ');
      if (bodyJoined.isNotEmpty && ' $bodyJoined '.contains(phraseProbe)) {
        return ExactMatchTier.bodyPhrase;
      }
    }
  }

  // 1g. Author-only match where every query word matches an author name token
  // (or token prefix >= 3 chars for the final word, or surname inflection).
  if (authorWords.isNotEmpty && queryJoined.length >= 3) {
    var allMatch = true;
    for (var i = 0; i < queryWords.length; i++) {
      final qw = queryWords[i];
      final isLast = i == queryWords.length - 1;
      final matched = authorWords.any(
        (aw) =>
            matchesAuthorToken(qw, aw) ||
            (isLast && qw.length >= 3 && aw.startsWith(qw)),
      );
      if (!matched) {
        allMatch = false;
        break;
      }
    }
    if (allMatch) {
      return ExactMatchTier.authorMatch;
    }
  }

  return ExactMatchTier.none;
}

String? _effectiveFirstLine(Poem poem) {
  final firstLine = poem.firstLine;
  if (firstLine != null && firstLine.trim().isNotEmpty) return firstLine;
  if (poem.body.trim().isEmpty) return null;
  for (final line in poem.body.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

String? _inferLanguageFromKey(String poemKey) {
  final parts = poemKey.split(':');
  if (parts.length >= 3 &&
      (parts[0] == 'poetree' || parts[0] == 'wikisource')) {
    return parts[1];
  }
  if (parts.length >= 2 && parts[0].length == 2) {
    return parts[0];
  }
  return null;
}

class _ScoredLevel1Entry {
  const _ScoredLevel1Entry({
    required this.poemKey,
    required this.tier,
    required this.isUser,
    required this.popularity,
    required this.relevance,
    required this.lexicalRank,
    required this.source,
  });

  final String poemKey;
  final ExactMatchTier tier;
  final bool isUser;
  final int popularity;
  final double relevance;
  final int lexicalRank;
  final SearchMatchSource source;
}

class _ScoredLevel2Entry {
  const _ScoredLevel2Entry({
    required this.poemKey,
    required this.score,
    required this.sortScore,
    required this.isUser,
    required this.lexicalRank,
    required this.discoveryOrder,
    required this.source,
  });

  final String poemKey;
  final double score;
  final double sortScore;
  final bool isUser;
  final int? lexicalRank;
  final int discoveryOrder;
  final SearchMatchSource source;
}

/// Ranks lexical and semantic hits into three tiers:
///
/// 1. Exact textual matches (`exactTitle` → `titlePrefix` → `firstLine` →
///    `authorAndTitle` → `titleContains` → `bodyPhrase` → `authorMatch`),
///    tie-broken by user poem, then `poem.popularity`, then RRF relevance.
/// 2. Remaining lexical (FTS5) matches (with relaxed fallback penalized and
///    small bounded log-popularity tie-break when weights are non-zero). For
///    descriptive (`>= 3` word) queries and strong cross-lingual hits, filtered
///    semantic-only hits compete directly in level 2 (capped at
///    [maxSemanticTail]).
/// 3. Remaining threshold-filtered semantic-only tail, capped at
///    [maxSemanticTail] total semantic-only results.
List<RankedSearchKey> rankHybridResults({
  required String query,
  required List<LexicalSearchHit> lexicalHits,
  List<VectorSearchHit> semanticHits = const <VectorSearchHit>[],
  Set<String> bodyPhraseMatchKeys = const <String>{},
  Map<String, String> languageByKey = const <String, String>{},
  double minSemanticScore = semanticMinCosineScore,
  double maxSemanticDropFromTop = semanticMaxScoreDropFromTop,
  int maxSemanticTail = semanticTailMaxResults,
  int k = 60,
  double lexicalWeight = 1.0,
  double semanticWeight = 1.0,
  int limit = 20,
}) {
  if (limit <= 0) return const <RankedSearchKey>[];

  final filteredSemantic = filterSemanticHits(
    semanticHits,
    minScore: minSemanticScore,
    maxDropFromTop: maxSemanticDropFromTop,
  );
  final semanticRankByKey = <String, int>{
    for (var i = 0; i < filteredSemantic.length; i++)
      filteredSemantic[i].poemKey: i + 1,
  };

  final queryWords = normalizedSearchWords(query);
  final queryJoined = queryWords.join(' ');
  final hasPositiveWeight = lexicalWeight > 0 || semanticWeight > 0;
  final seenLexical = <String>{};
  final lexicalLanguages = <String>{};
  final level1 = <_ScoredLevel1Entry>[];
  final level2 = <_ScoredLevel2Entry>[];

  var lexicalRank = 0;
  for (final hit in lexicalHits) {
    final key = hit.poem.poemKey;
    if (!seenLexical.add(key)) continue;
    lexicalRank++;
    lexicalLanguages.add(hit.poem.language);

    final lexFactor = hit.isRelaxed ? 0.65 : 1.0;
    final lexScore = lexicalWeight * lexFactor / (k + lexicalRank);
    final semRank = semanticRankByKey[key];
    final relevance = semRank == null
        ? lexScore
        : lexScore + semanticWeight / (k + semRank);
    final source = semRank == null
        ? SearchMatchSource.lexical
        : SearchMatchSource.hybrid;
    final tier = _classifyExactMatchNormalized(
      queryWords,
      queryJoined,
      hit.poem,
      bodyPhraseMatchKeys: bodyPhraseMatchKeys,
    );
    final popularity = hit.poem.popularity ?? 0;
    final isUser = isUserPoemKey(key);
    if (tier != ExactMatchTier.none) {
      level1.add(
        _ScoredLevel1Entry(
          poemKey: key,
          tier: tier,
          isUser: isUser,
          popularity: popularity,
          relevance: relevance,
          lexicalRank: lexicalRank,
          source: source,
        ),
      );
    } else {
      final popTieBreak = hasPositiveWeight
          ? 0.0015 * math.log(1 + math.max(0, popularity)) / 12.0
          : 0.0;
      level2.add(
        _ScoredLevel2Entry(
          poemKey: key,
          score: relevance,
          sortScore: relevance + popTieBreak,
          isUser: isUser,
          lexicalRank: lexicalRank,
          discoveryOrder: lexicalRank,
          source: source,
        ),
      );
    }
  }

  final promotedSemanticKeys = <String>{};
  var semanticOnlyUsed = 0;
  if (maxSemanticTail > 0 && filteredSemantic.isNotEmpty) {
    final isDescriptive = queryWords.length >= 3;
    var crossLingualAdded = 0;
    for (var i = 0; i < filteredSemantic.length; i++) {
      if (semanticOnlyUsed >= maxSemanticTail) break;
      final hit = filteredSemantic[i];
      if (seenLexical.contains(hit.poemKey)) continue;

      final hitLang =
          languageByKey[hit.poemKey] ?? _inferLanguageFromKey(hit.poemKey);
      final isCrossLingual =
          hit.score >= _strongSemanticBoostMinScore &&
          lexicalLanguages.isNotEmpty &&
          hitLang != null &&
          !lexicalLanguages.contains(hitLang) &&
          crossLingualAdded < math.min(maxSemanticTail, 5);

      if (isDescriptive || isCrossLingual) {
        final semRank = i + 1;
        final qualityBonus =
            semanticWeight > 0 && hit.score >= _strongSemanticBoostMinScore
            ? (hit.score - minSemanticScore) * 0.02
            : 0.0;
        final rrfScore = semanticWeight / (k + semRank) + qualityBonus;
        level2.add(
          _ScoredLevel2Entry(
            poemKey: hit.poemKey,
            score: hit.score,
            sortScore: rrfScore,
            isUser: isUserPoemKey(hit.poemKey),
            lexicalRank: null,
            discoveryOrder: lexicalRank + i + 1,
            source: SearchMatchSource.semantic,
          ),
        );
        promotedSemanticKeys.add(hit.poemKey);
        semanticOnlyUsed++;
        if (isCrossLingual) crossLingualAdded++;
      }
    }
  }

  level1.sort((a, b) {
    final byTier = a.tier.index.compareTo(b.tier.index);
    if (byTier != 0) return byTier;
    final byUser = (b.isUser ? 1 : 0).compareTo(a.isUser ? 1 : 0);
    if (byUser != 0) return byUser;
    final byPop = b.popularity.compareTo(a.popularity);
    if (byPop != 0) return byPop;
    final byRel = b.relevance.compareTo(a.relevance);
    if (byRel != 0) return byRel;
    return a.lexicalRank.compareTo(b.lexicalRank);
  });

  level2.sort((a, b) {
    final byScore = b.sortScore.compareTo(a.sortScore);
    if (byScore != 0) return byScore;
    final byUser = (b.isUser ? 1 : 0).compareTo(a.isUser ? 1 : 0);
    if (byUser != 0) return byUser;
    final aLex = a.lexicalRank;
    final bLex = b.lexicalRank;
    if (aLex != null && bLex != null) return aLex.compareTo(bLex);
    if (aLex != null) return -1;
    if (bLex != null) return 1;
    return a.discoveryOrder.compareTo(b.discoveryOrder);
  });

  final results = <RankedSearchKey>[
    for (final entry in level1)
      RankedSearchKey(
        poemKey: entry.poemKey,
        score: entry.relevance,
        source: entry.source,
      ),
    for (final entry in level2)
      RankedSearchKey(
        poemKey: entry.poemKey,
        score: entry.score,
        source: entry.source,
      ),
  ];

  if (maxSemanticTail > 0 &&
      semanticOnlyUsed < maxSemanticTail &&
      results.length < limit) {
    for (final hit in filteredSemantic) {
      if (semanticOnlyUsed >= maxSemanticTail || results.length >= limit) break;
      if (seenLexical.contains(hit.poemKey) ||
          promotedSemanticKeys.contains(hit.poemKey)) {
        continue;
      }
      results.add(
        RankedSearchKey(
          poemKey: hit.poemKey,
          score: hit.score,
          source: SearchMatchSource.semantic,
        ),
      );
      semanticOnlyUsed++;
    }
  }

  return results.length > limit ? results.sublist(0, limit) : results;
}
