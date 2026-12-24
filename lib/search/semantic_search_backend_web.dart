// coverage:ignore-file
import 'dart:convert';
import 'dart:js_interop';

import 'package:mneme/search/semantic_search_backend_types.dart';
import 'package:mneme/search/vector_index.dart';

export 'package:mneme/search/semantic_search_backend_types.dart';

@JS('MnemeSemanticSearch.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeSemanticSearch.warmUp')
external JSPromise<JSAny?> _jsWarmUp(JSString modelId, JSString languagesJson);

@JS('MnemeSemanticSearch.search')
external JSPromise<JSString> _jsSearch(
  JSString modelId,
  JSString query,
  JSString languagesJson,
  JSNumber limit,
  JSNumber oversample,
  JSString? allowedPoemKeysJson,
  JSBoolean supersede,
);

@JS('MnemeSemanticSearch.invalidate')
external void _jsInvalidate(JSString? language);

@JS('MnemeSemanticSearch.dispose')
external void _jsDispose();

/// Creates a Web Worker-backed [SemanticSearchBackend] when `Worker` is
/// available in the browser environment.
SemanticSearchBackend? createPlatformSemanticSearchBackend({
  required String embeddingModelId,
}) {
  try {
    return _jsIsAvailable().toDart
        ? _WebWorkerSemanticSearchBackend(embeddingModelId: embeddingModelId)
        : null;
  } on Object {
    return null;
  }
}

class _WebWorkerSemanticSearchBackend implements SemanticSearchBackend {
  _WebWorkerSemanticSearchBackend({required this.embeddingModelId});

  final String embeddingModelId;
  var _disposed = false;

  @override
  Future<void> warmUp(List<String> languages) async {
    if (_disposed || languages.isEmpty) return;
    try {
      await _jsWarmUp(embeddingModelId.toJS, jsonEncode(languages).toJS).toDart;
    } on Object {
      // Best-effort warm-up; subsequent searches will retry loading.
    }
  }

  @override
  Future<List<VectorSearchHit>> search(
    String query,
    List<String> languages, {
    required int limit,
    required int oversample,
    Set<String>? allowedPoemKeys,
  }) async {
    if (_disposed || languages.isEmpty || limit <= 0) {
      return const <VectorSearchHit>[];
    }
    try {
      final rawJson = (await _jsSearch(
        embeddingModelId.toJS,
        query.toJS,
        jsonEncode(languages).toJS,
        limit.toJS,
        oversample.toJS,
        allowedPoemKeys == null
            ? null
            : jsonEncode(allowedPoemKeys.toList(growable: false)).toJS,
        true.toJS,
      ).toDart).toDart;
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const <VectorSearchHit>[];
      final hits = <VectorSearchHit>[];
      for (final entry in decoded) {
        if (entry is Map<String, dynamic>) {
          final key = entry['poemKey'];
          final score = entry['score'];
          if (key is String && score is num) {
            hits.add(VectorSearchHit(poemKey: key, score: score.toDouble()));
          }
        }
      }
      return hits;
    } on Object {
      return const <VectorSearchHit>[];
    }
  }

  @override
  void invalidate({String? language}) {
    if (_disposed) return;
    _jsInvalidate(language?.toJS);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _jsDispose();
  }
}
