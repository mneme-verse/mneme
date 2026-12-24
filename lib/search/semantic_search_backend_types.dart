import 'package:mneme/search/vector_index.dart';

/// Platform-specific execution backend for `SemanticSearchService` (for
/// example, a dedicated Web Worker on browsers).
abstract interface class SemanticSearchBackend {
  /// Preloads the embedding model and vector indexes for [languages].
  Future<void> warmUp(List<String> languages);

  /// Searches [languages] for [query] off the main UI thread when supported.
  Future<List<VectorSearchHit>> search(
    String query,
    List<String> languages, {
    required int limit,
    required int oversample,
    Set<String>? allowedPoemKeys,
  });

  /// Drops cached vector index for [language], or all cached state when `null`.
  void invalidate({String? language});

  /// Releases underlying backend resources (such as terminating a Web Worker).
  void dispose();
}
