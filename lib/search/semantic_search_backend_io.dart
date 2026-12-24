import 'package:mneme/search/semantic_search_backend_types.dart';

export 'package:mneme/search/semantic_search_backend_types.dart';

/// Native IO targets run pure-Dart semantic search directly on the VM/AOT
/// runtime where SIMD instructions are native.
SemanticSearchBackend? createPlatformSemanticSearchBackend({
  required String embeddingModelId,
}) => null;
