import 'dart:typed_data';

import 'package:mneme/search/semantic_search_backend_types.dart';
import 'package:mneme/search/text_embedder.dart';
import 'package:mneme/search/vector_index.dart';

/// Filename of the shared bilingual `rubert-mini-frida` (312d BERT padded to
/// 320d, int8 quantized) model stored in the resource repository.
const String defaultEmbeddingModelId = 'emb-rubert-mini-frida-312d-int8.bin.gz';

/// Returns the vector index module filename for [language].
String vectorIndexFileFor(String language) => '$language.vec.bin.gz';

/// Lazily loads the shared [TextEmbedder] and per-language [VectorIndex]
/// modules to execute offline (including cross-lingual) semantic search.
class SemanticSearchService {
  SemanticSearchService({
    required this._isModulePresent,
    required this._readModuleBytes,
    this.embeddingModelId = defaultEmbeddingModelId,
    this._backend,
  });

  final bool Function(String id) _isModulePresent;
  final Future<Uint8List?> Function(String id) _readModuleBytes;
  final String embeddingModelId;
  final SemanticSearchBackend? _backend;

  TextEmbedder? _embedder;
  Future<TextEmbedder?>? _embedderLoad;
  final Map<String, VectorIndex> _indexes = <String, VectorIndex>{};
  final Map<String, Future<VectorIndex?>> _indexLoads =
      <String, Future<VectorIndex?>>{};

  /// True when the shared embedding model file is installed locally.
  bool isModelReady() => _isModulePresent(embeddingModelId);

  /// True when the vector index module for [language] is installed locally.
  bool isVectorIndexReady(String language) =>
      _isModulePresent(vectorIndexFileFor(language));

  /// True when the embedding model and at least one language vector index in
  /// [languages] are installed locally.
  bool isReadyForAny(List<String> languages) {
    if (!isModelReady()) return false;
    return languages.any(isVectorIndexReady);
  }

  /// Preloads the embedding model and vector indexes for ready [languages]
  /// when an off-thread [SemanticSearchBackend] is attached.
  Future<void> warmUp(List<String> languages) async {
    final backend = _backend;
    if (backend == null || !isModelReady()) return;
    final readyLanguages = [
      for (final lang in languages)
        if (isVectorIndexReady(lang)) lang,
    ];
    if (readyLanguages.isEmpty) return;
    await backend.warmUp(readyLanguages);
  }

  /// Searches all ready language vector indexes in [languages] using the shared
  /// multilingual embedding model.
  ///
  /// When [allowedPoemKeys] is provided, only poems in that set are scored and
  /// oversampling expands to avoid truncating candidates within the subset.
  Future<List<VectorSearchHit>> search(
    String query,
    List<String> languages, {
    int limit = 30,
    Set<String>? allowedPoemKeys,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || limit <= 0) return const <VectorSearchHit>[];
    if (allowedPoemKeys != null && allowedPoemKeys.isEmpty) {
      return const <VectorSearchHit>[];
    }

    final readyLanguages = [
      for (final lang in languages)
        if (isVectorIndexReady(lang)) lang,
    ];
    if (readyLanguages.isEmpty || !isModelReady()) {
      return const <VectorSearchHit>[];
    }

    final oversample = allowedPoemKeys == null
        ? 500
        : (allowedPoemKeys.length * 2).clamp(500, 2000);
    final embedQuery =
        trimmed.length >= 4 &&
            trimmed == trimmed.toUpperCase() &&
            trimmed != trimmed.toLowerCase()
        ? trimmed.toLowerCase()
        : trimmed;

    final backend = _backend;
    if (backend != null) {
      return backend.search(
        embedQuery,
        readyLanguages,
        limit: limit,
        oversample: oversample,
        allowedPoemKeys: allowedPoemKeys,
      );
    }

    final embedder = await _getEmbedder();
    if (embedder == null) return const <VectorSearchHit>[];

    final queryVec = embedder.embed(embedQuery);
    if (queryVec == null) return const <VectorSearchHit>[];

    final loadedIndexes = await Future.wait([
      for (final lang in readyLanguages) _getIndex(lang),
    ]);

    final bestByKey = <String, double>{};
    for (final index in loadedIndexes) {
      if (index == null || index.dims != queryVec.length) continue;
      final hits = index.search(
        queryVec,
        limit: limit,
        oversample: oversample,
        allowedPoemKeys: allowedPoemKeys,
      );
      for (final hit in hits) {
        final prev = bestByKey[hit.poemKey];
        if (prev == null || hit.score > prev) {
          bestByKey[hit.poemKey] = hit.score;
        }
      }
    }

    final merged = [
      for (final entry in bestByKey.entries)
        VectorSearchHit(poemKey: entry.key, score: entry.value),
    ]..sort((a, b) => b.score.compareTo(a.score));

    return merged.length > limit ? merged.sublist(0, limit) : merged;
  }

  /// Drops cached model and/or vector index instances after an install or
  /// uninstall so subsequent searches pick up the updated files.
  void invalidate({String? language}) {
    _backend?.invalidate(language: language);
    if (language == null) {
      _embedder = null;
      _embedderLoad = null;
      _indexes.clear();
      _indexLoads.clear();
      return;
    }
    _indexes.remove(language);
    _indexLoads.remove(language)?.ignore();
  }

  /// Clears cached models/indexes and releases any attached backend resources.
  void dispose() {
    invalidate();
    _backend?.dispose();
  }

  Future<TextEmbedder?> _getEmbedder() {
    final cached = _embedder;
    if (cached != null) return Future<TextEmbedder?>.value(cached);
    return _embedderLoad ??= _loadEmbedder();
  }

  Future<TextEmbedder?> _loadEmbedder() async {
    try {
      final bytes = await _readModuleBytes(embeddingModelId);
      if (bytes == null) return null;
      final embedder = decodeEmbedderBytes(bytes);
      _embedder = embedder;
      return embedder;
    } on Object {
      _embedderLoad = null;
      return null;
    }
  }

  Future<VectorIndex?> _getIndex(String language) {
    final cached = _indexes[language];
    if (cached != null) return Future<VectorIndex?>.value(cached);
    return _indexLoads.putIfAbsent(language, () => _loadIndex(language));
  }

  Future<VectorIndex?> _loadIndex(String language) async {
    try {
      final bytes = await _readModuleBytes(vectorIndexFileFor(language));
      if (bytes == null) {
        _indexLoads.remove(language)?.ignore();
        return null;
      }
      final index = VectorIndex.fromBytes(bytes);
      _indexes[language] = index;
      return index;
    } on Object {
      _indexLoads.remove(language)?.ignore();
      return null;
    }
  }
}
