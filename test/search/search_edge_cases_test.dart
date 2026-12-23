import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/hybrid_ranker.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/vector_index.dart';

void main() {
  group('VectorIndex validation and edge cases', () {
    test('rejects unsupported version', () {
      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'k1', vector: Float32List(32)..[0] = 1),
        ],
        dims: 32,
      );
      ByteData.sublistView(bytes).setUint32(4, 99, Endian.little);
      expect(() => VectorIndex.fromBytes(bytes), throwsFormatException);
    });

    test('rejects non-positive or unaligned dims on decode', () {
      final bytes = VectorIndex.encode(
        entries: const [],
        dims: 32,
      );
      final data = ByteData.sublistView(bytes)..setUint32(12, 0, Endian.little);
      expect(() => VectorIndex.fromBytes(bytes), throwsFormatException);
      data.setUint32(12, 30, Endian.little);
      expect(() => VectorIndex.fromBytes(bytes), throwsFormatException);
    });

    test('rejects truncated key entry and truncated key bytes', () {
      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'abc', vector: Float32List(32)..[0] = 1),
        ],
        dims: 32,
      );
      final data = ByteData.sublistView(bytes)
        // keysSectionBytes = 1 (cannot hold uint16 length).
        ..setUint32(24, 1, Endian.little);
      expect(() => VectorIndex.fromBytes(bytes), throwsFormatException);

      // keysSectionBytes = 3 (length says 3, only 1 byte left in section).
      data.setUint32(24, 3, Endian.little);
      expect(() => VectorIndex.fromBytes(bytes), throwsFormatException);
    });

    test('rejects truncated payload and out-of-bounds key index', () {
      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'k1', vector: Float32List(32)..[0] = 1),
        ],
        dims: 32,
      );
      final truncated = Uint8List.sublistView(bytes, 0, bytes.length - 4);
      expect(() => VectorIndex.fromBytes(truncated), throwsFormatException);

      final badIndex = Uint8List.fromList(bytes);
      final data = ByteData.sublistView(badIndex);
      final keysSectionBytes = data.getUint32(24, Endian.little);
      final indicesOffset = (32 + keysSectionBytes + 3) & ~3;
      data.setUint32(indicesOffset, 5, Endian.little);
      expect(() => VectorIndex.fromBytes(badIndex), throwsFormatException);
    });

    test('rejects mismatched vector length and overly long key on encode', () {
      expect(
        () => VectorIndex.encode(
          entries: [(poemKey: 'k1', vector: Float32List(16))],
          dims: 32,
        ),
        throwsArgumentError,
      );
      expect(
        () => VectorIndex.encode(
          entries: [(poemKey: 'x' * 70000, vector: Float32List(32))],
          dims: 32,
        ),
        throwsArgumentError,
      );
    });

    test('rejects query vector length mismatch on search', () {
      final bytes = VectorIndex.encode(
        entries: [(poemKey: 'k1', vector: Float32List(32)..[0] = 1)],
        dims: 32,
      );
      final index = VectorIndex.fromBytes(bytes);
      expect(
        () => index.search(Float32List(16)),
        throwsArgumentError,
      );
    });

    test('replaces worst candidate when oversample cap is reached', () {
      // Put orthogonal/opposite vectors first, then a closer match last so
      // candidateCap fills and the worst-replacement loop runs.
      final far1 = Float32List(32)..fillRange(0, 32, -1);
      final far2 = Float32List(32)..fillRange(0, 32, -1);
      far2[0] = 1;
      final exact = Float32List(32)..fillRange(0, 32, 1);

      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'far1', vector: far1),
          (poemKey: 'far2', vector: far2),
          (poemKey: 'exact', vector: exact),
        ],
        dims: 32,
      );
      final index = VectorIndex.fromBytes(bytes);
      final hits = index.search(exact, limit: 1, oversample: 1);
      expect(hits, hasLength(1));
      expect(hits.first.poemKey, 'exact');
    });
  });

  group('StaticEmbedder validation and edge cases', () {
    test('rejects unsupported version and truncated sections', () {
      final bytes = StaticEmbedder.encodeBytes(
        vocab: const ['hi'],
        dims: 4,
        scales: Float32List.fromList([1]),
        weights: Int8List.fromList([1, 2, 3, 4]),
      );
      final badVersion = Uint8List.fromList(bytes);
      ByteData.sublistView(badVersion).setUint32(4, 2, Endian.little);
      expect(() => StaticEmbedder.fromBytes(badVersion), throwsFormatException);

      final badEntry = Uint8List.fromList(bytes);
      ByteData.sublistView(badEntry).setUint32(20, 1, Endian.little);
      expect(() => StaticEmbedder.fromBytes(badEntry), throwsFormatException);

      final badToken = Uint8List.fromList(bytes);
      ByteData.sublistView(badToken).setUint32(20, 3, Endian.little);
      expect(() => StaticEmbedder.fromBytes(badToken), throwsFormatException);

      final truncatedPayload = Uint8List.sublistView(
        bytes,
        0,
        bytes.length - 1,
      );
      expect(
        () => StaticEmbedder.fromBytes(truncatedPayload),
        throwsFormatException,
      );
    });

    test('validates encodeBytes arguments', () {
      expect(
        () => StaticEmbedder.encodeBytes(
          vocab: const ['hi'],
          dims: 0,
          scales: Float32List(1),
          weights: Int8List(0),
        ),
        throwsArgumentError,
      );
      expect(
        () => StaticEmbedder.encodeBytes(
          vocab: const ['hi'],
          dims: 4,
          scales: Float32List(2),
          weights: Int8List(4),
        ),
        throwsArgumentError,
      );
      expect(
        () => StaticEmbedder.encodeBytes(
          vocab: const ['hi'],
          dims: 4,
          scales: Float32List(1),
          weights: Int8List(3),
        ),
        throwsArgumentError,
      );
      expect(
        () => StaticEmbedder.encodeBytes(
          vocab: ['a' * 70000],
          dims: 4,
          scales: Float32List(1),
          weights: Int8List(4),
        ),
        throwsArgumentError,
      );
    });
  });

  group('SemanticSearchService and hybrid ranker edge cases', () {
    test(
      'keeps higher score across languages and resets on load failure',
      () async {
        final modelBytes = StaticEmbedder.encodeBytes(
          vocab: const ['sea'],
          dims: 32,
          scales: Float32List.fromList([1]),
          weights: Int8List.fromList(List<int>.filled(32, 10)),
        );
        final vecLow = Float32List(32)..fillRange(0, 32, 1);
        vecLow[0] = -1;
        vecLow[1] = -1;
        final vecHigh = Float32List(32)..fillRange(0, 32, 1);
        final ruIdx = VectorIndex.encode(
          entries: [(poemKey: 'shared:1', vector: vecLow)],
          dims: 32,
        );
        final enIdx = VectorIndex.encode(
          entries: [(poemKey: 'shared:1', vector: vecHigh)],
          dims: 32,
        );

        final service = SemanticSearchService(
          isModulePresent: (_) => true,
          readModuleBytes: (id) async {
            if (id == defaultEmbeddingModelId) return modelBytes;
            if (id == vectorIndexFileFor('ru')) return ruIdx;
            if (id == vectorIndexFileFor('en')) return enIdx;
            return null;
          },
        );
        final hits = await service.search('sea', const ['ru', 'en'], limit: 5);
        expect(hits, hasLength(1));
        expect(hits.first.score, greaterThan(0.9));

        // Failing embedder load resets cached future.
        var failModel = true;
        final badModelService = SemanticSearchService(
          isModulePresent: (_) => true,
          readModuleBytes: (id) async {
            if (id == defaultEmbeddingModelId) {
              if (failModel) throw StateError('corrupt model');
              return modelBytes;
            }
            return ruIdx;
          },
        );
        expect(await badModelService.search('sea', const ['ru']), isEmpty);
        failModel = false;
        expect(await badModelService.search('sea', const ['ru']), hasLength(1));

        // Null and failing vector index loads clear _indexLoads.
        var mode = 0;
        final badIdxService = SemanticSearchService(
          isModulePresent: (_) => true,
          readModuleBytes: (id) async {
            if (id == defaultEmbeddingModelId) return modelBytes;
            if (mode == 0) return null;
            if (mode == 1) throw StateError('bad index');
            return ruIdx;
          },
        );
        expect(await badIdxService.search('sea', const ['ru']), isEmpty);
        mode = 1;
        expect(await badIdxService.search('sea', const ['ru']), isEmpty);
        mode = 2;
        expect(await badIdxService.search('sea', const ['ru']), hasLength(1));
      },
    );

    test('tie-breaks lexical and semantic-only entries deterministically', () {
      final fused = fuseRrf(
        lexicalKeys: const ['a', 'b'],
        semanticKeys: const ['s1', 's2'],
        lexicalWeight: 0,
        semanticWeight: 0,
        limit: 10,
      );
      expect(fused.map((e) => e.poemKey).toList(), ['a', 'b', 's1', 's2']);
    });
  });
}
