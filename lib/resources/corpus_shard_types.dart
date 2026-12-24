/// Parsed contents of an L1 corpus shard (`<lang>.shard.<shardId>.db.gz`).
class ShardPayload {
  const ShardPayload({
    required this.poemBodies,
    required this.passages,
  });

  final List<({String poemKey, String body})> poemBodies;
  final List<
    ({String poemKey, int startToken, int endToken, String searchText})
  >
  passages;

  bool get isEmpty => poemBodies.isEmpty && passages.isEmpty;
}

/// Loads L1 shard payloads for a language/shard pair.
// ignore: one_member_abstracts
abstract class CorpusShardLoader {
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  });
}
