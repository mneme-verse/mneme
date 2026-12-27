import 'dart:math' as math;

import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/search/search_confidence.dart';
import 'package:mneme/search/vector_index.dart';

/// Minimum normalized character length required before running semantic search.
const int semanticMinQueryChars = 3;

/// Minimum cosine similarity score required for a semantic hit to be kept.
const double semanticMinCosineScore = 0.58;

/// Maximum score drop below the top semantic hit before tail results are cut.
const double semanticMaxScoreDropFromTop = 0.12;

/// Maximum number of semantic-only tail results appended after lexical hits.
const int semanticTailMaxResults = 10;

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

  /// Contiguous word-boundary phrase match inside the poem body (including
  /// FTS5 body-phrase matches for undownloaded texts).
  bodyPhrase,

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
/// punctuation stripped). When a poem's body is not loaded locally, pass its
/// key in [bodyPhraseMatchKeys] (from an FTS5 body-phrase lookup) to include
/// it in [ExactMatchTier.bodyPhrase].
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

  final titleJoined = normalizedSearchWords(poem.title).join(' ');
  final altRaw = poem.altTitles;
  final altParts = <String>[];
  if (altRaw != null && altRaw.trim().isNotEmpty) {
    final fullAlt = normalizedSearchWords(altRaw).join(' ');
    if (fullAlt.isNotEmpty) altParts.add(fullAlt);
    for (final segment in altRaw.split(_altTitleSplitPattern)) {
      final joined = normalizedSearchWords(segment).join(' ');
      if (joined.isNotEmpty) altParts.add(joined);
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
  final firstLineJoined = firstLine == null
      ? ''
      : normalizedSearchWords(firstLine).join(' ');
  if (firstLineJoined.isNotEmpty) {
    if (firstLineJoined == queryJoined) return ExactMatchTier.firstLine;
    if (queryWords.length >= 2 && firstLineJoined.startsWith(prefixProbe)) {
      return ExactMatchTier.firstLine;
    }
  }

  // 1d. Contiguous word-boundary phrase match in body, title, altTitles, or
  // first line (so undownloaded catalog poems with first-line/title matches
  // are never ranked below downloaded mid-body matches).
  if (bodyPhraseMatchKeys.contains(poem.poemKey)) {
    return ExactMatchTier.bodyPhrase;
  }
  final phraseProbe = ' $queryJoined ';
  if (titleJoined.isNotEmpty && ' $titleJoined '.contains(phraseProbe)) {
    return ExactMatchTier.bodyPhrase;
  }
  for (final alt in altParts) {
    if (' $alt '.contains(phraseProbe)) return ExactMatchTier.bodyPhrase;
  }
  if (firstLineJoined.isNotEmpty &&
      ' $firstLineJoined '.contains(phraseProbe)) {
    return ExactMatchTier.bodyPhrase;
  }
  if (poem.body.trim().isNotEmpty) {
    final bodyJoined = normalizedSearchWords(poem.body).join(' ');
    if (bodyJoined.isNotEmpty && ' $bodyJoined '.contains(phraseProbe)) {
      return ExactMatchTier.bodyPhrase;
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

class _ScoredLexicalEntry {
  const _ScoredLexicalEntry({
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

/// Ranks lexical and semantic hits into three strict tiers:
///
/// 1. Exact textual matches (`exactTitle` → `titlePrefix` → `firstLine` →
///    `bodyPhrase`), tie-broken by user poem, then `poem.popularity`, then
///    RRF relevance (BM25 rank + threshold-filtered semantic boost).
/// 2. Remaining lexical (FTS5) matches, ordered by RRF relevance (with
///    threshold-filtered semantic boost), then user poem, then lexical rank.
/// 3. Threshold-filtered semantic-only tail, capped at [maxSemanticTail].
List<RankedSearchKey> rankHybridResults({
  required String query,
  required List<LexicalSearchHit> lexicalHits,
  List<VectorSearchHit> semanticHits = const <VectorSearchHit>[],
  Set<String> bodyPhraseMatchKeys = const <String>{},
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
  final seenLexical = <String>{};
  final level1 = <_ScoredLexicalEntry>[];
  final level2 = <_ScoredLexicalEntry>[];

  var lexicalRank = 0;
  for (final hit in lexicalHits) {
    final key = hit.poem.poemKey;
    if (!seenLexical.add(key)) continue;
    lexicalRank++;

    final lexScore = lexicalWeight / (k + lexicalRank);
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
    final entry = _ScoredLexicalEntry(
      poemKey: key,
      tier: tier,
      isUser: isUserPoemKey(key),
      popularity: hit.poem.popularity ?? 0,
      relevance: relevance,
      lexicalRank: lexicalRank,
      source: source,
    );
    if (tier != ExactMatchTier.none) {
      level1.add(entry);
    } else {
      level2.add(entry);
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
    final byRel = b.relevance.compareTo(a.relevance);
    if (byRel != 0) return byRel;
    final byUser = (b.isUser ? 1 : 0).compareTo(a.isUser ? 1 : 0);
    if (byUser != 0) return byUser;
    return a.lexicalRank.compareTo(b.lexicalRank);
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
        score: entry.relevance,
        source: entry.source,
      ),
  ];

  if (maxSemanticTail > 0 && results.length < limit) {
    var tailCount = 0;
    for (final hit in filteredSemantic) {
      if (tailCount >= maxSemanticTail || results.length >= limit) break;
      if (seenLexical.contains(hit.poemKey)) continue;
      results.add(
        RankedSearchKey(
          poemKey: hit.poemKey,
          score: hit.score,
          source: SearchMatchSource.semantic,
        ),
      );
      tailCount++;
    }
  }

  return results.length > limit ? results.sublist(0, limit) : results;
}
