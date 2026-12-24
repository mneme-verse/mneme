import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/vector_index.dart';

void main() {
  group('SemanticSearchService', () {
    Uint8List buildModelBytes() {
      final weights = Int8List(2 * 32);
      weights[0] = 100; // "love" -> dim 0
      weights[32 + 1] = 100; // "любовь" -> dim 1
      return StaticEmbedder.encodeBytes(
        vocab: ['love', 'любовь'],
        dims: 32,
        scales: Float32List.fromList([0.01, 0.01]),
        weights: weights,
      );
    }

    Uint8List buildIndexBytes(String key, int activeDim) {
      final vec = Float32List(32);
      vec[activeDim] = 1.0;
      return VectorIndex.encode(
        entries: [(poemKey: key, vector: vec)],
        dims: 32,
      );
    }

    test(
      'loads lazily, merges across languages, and invalidates cache',
      () async {
        final files = <String, Uint8List>{
          defaultEmbeddingModelId: buildModelBytes(),
          vectorIndexFileFor('en'): buildIndexBytes('en-love', 0),
          vectorIndexFileFor('ru'): buildIndexBytes('ru-love', 0),
        };
        var reads = 0;

        final service = SemanticSearchService(
          isModulePresent: files.containsKey,
          readModuleBytes: (id) async {
            reads++;
            return files[id];
          },
        );

        expect(service.isReadyForAny(['en', 'ru']), isTrue);
        expect(service.isReadyForAny(['de']), isFalse);

        final hits1 = await service.search('love', ['en', 'ru'], limit: 2);
        expect(hits1.map((h) => h.poemKey).toSet(), {'en-love', 'ru-love'});
        expect(reads, 3);

        // Cached on second search.
        await service.search('love', ['en', 'ru'], limit: 2);
        expect(reads, 3);

        // Invalidate single language reloads only that index.
        service.invalidate(language: 'en');
        await service.search('love', ['en', 'ru'], limit: 2);
        expect(reads, 4);

        // Uninstall model -> gracefully returns empty.
        files.remove(defaultEmbeddingModelId);
        service.invalidate();
        expect(service.isReadyForAny(['en', 'ru']), isFalse);
        expect(await service.search('love', ['en', 'ru']), isEmpty);
      },
    );

    test(
      'forwards allowedPoemKeys and returns early on empty allowed set',
      () async {
        final files = <String, Uint8List>{
          defaultEmbeddingModelId: buildModelBytes(),
          vectorIndexFileFor('en'): VectorIndex.encode(
            entries: [
              (poemKey: 'en-1', vector: Float32List(32)..[0] = 1.0),
              (poemKey: 'en-2', vector: Float32List(32)..[0] = 0.9),
            ],
            dims: 32,
          ),
        };
        var reads = 0;
        final service = SemanticSearchService(
          isModulePresent: files.containsKey,
          readModuleBytes: (id) async {
            reads++;
            return files[id];
          },
        );

        expect(
          await service.search('love', ['en'], allowedPoemKeys: const {}),
          isEmpty,
        );
        expect(reads, 0);

        final hits = await service.search(
          'love',
          ['en'],
          allowedPoemKeys: const {'en-2'},
        );
        expect(hits.map((h) => h.poemKey).toList(), ['en-2']);
      },
    );

    test('skips vector indexes whose dims differ from embedder', () async {
      final files = <String, Uint8List>{
        defaultEmbeddingModelId: buildModelBytes(), // 32d
        vectorIndexFileFor('en'): VectorIndex.encode(
          entries: [(poemKey: 'en-64', vector: Float32List(64)..[0] = 1.0)],
          dims: 64,
        ),
      };
      final service = SemanticSearchService(
        isModulePresent: files.containsKey,
        readModuleBytes: (id) async => files[id],
      );
      expect(await service.search('love', ['en']), isEmpty);
    });
  });
}
