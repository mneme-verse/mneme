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

/// Two-phase handle returned by [ProgressiveShardLoader.openShardForPoem].
///
/// Callers can render [priorityBody] immediately, then invoke [readRemaining]
/// to extract the rest of the shard for background DB merging, followed by
/// [cleanupRawCache] once the merge commits.
class FastShardHandle {
  const FastShardHandle({
    required this.priorityBody,
    required this.readRemaining,
    required this.cleanupRawCache,
    required this.dispose,
  });

  /// Body of the requested priority poem, or `null` if absent in the shard.
  final String? priorityBody;

  /// Reads all poem bodies (and passages when requested) and releases any
  /// open reader handle.
  final Future<ShardPayload> Function() readRemaining;

  /// Deletes the raw compressed shard file/entry after DB merge succeeds.
  final Future<void> Function() cleanupRawCache;

  /// Idempotently releases any open reader handle without reading remaining
  /// rows.
  final Future<void> Function() dispose;
}

/// Extended [CorpusShardLoader] supporting fast single-poem extraction and
/// post-merge raw shard cache cleanup.
abstract class ProgressiveShardLoader implements CorpusShardLoader {
  /// Opens the shard containing [priorityPoemKey], extracts its body first,
  /// and returns a [FastShardHandle] for deferred full-shard reading.
  Future<FastShardHandle?> openShardForPoem({
    required String language,
    required String shardId,
    required String priorityPoemKey,
    bool includePassages = true,
  });

  /// Removes the raw compressed shard cache entry once merged into the DB.
  Future<void> cleanupShardCache({
    required String language,
    required String shardId,
  });
}
