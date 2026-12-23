/// Which retrieval signal produced a ranked poem result.
enum SearchMatchSource {
  /// Matched only by full-text lexical search (FTS5).
  lexical,

  /// Matched only by semantic vector search.
  semantic,

  /// Matched by both lexical and semantic search.
  hybrid,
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
