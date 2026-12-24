import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/vector_index.dart';

Float32List _basisVec(int dims, int index, {double sign = 1.0}) {
  final v = Float32List(dims);
  v[index] = sign;
  return v;
}

void main() {
  group('VectorIndex', () {
    test('encodes, decodes, searches with int8 rescore, and deduplicates', () {
      const dims = 32;
      final a = Float32List(dims);
      final b = Float32List(dims);
      final c = Float32List(dims);
      for (var i = 0; i < 16; i++) {
        a[i] = 1.0;
        b[i] = i < 14 ? 1.0 : -1.0;
        c[i] = -1.0;
      }
      final entries = [
        (poemKey: 'p1', vector: a),
        (poemKey: 'p1', vector: b), // duplicate chunk for p1
        (poemKey: 'p2', vector: b),
        (poemKey: 'p3', vector: c),
      ];

      final bytes = VectorIndex.encode(entries: entries, dims: dims);
      final index = VectorIndex.fromBytes(bytes);

      expect(index.count, 4);
      expect(index.uniquePoemCount, 3);
      expect(index.dims, dims);
      expect(index.hasInt8Rescore, isTrue);

      final hits = index.search(a, limit: 3);
      expect(hits.map((h) => h.poemKey).toList(), ['p1', 'p2', 'p3']);
      expect(hits.first.score, closeTo(1.0, 0.02));
      expect(hits.last.score, closeTo(-1.0, 0.02));
    });

    test('supports binary-only MNV1 without int8 rescore', () {
      const dims = 32;
      final q = _basisVec(dims, 0);
      final opp = _basisVec(dims, 0, sign: -1);
      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'match', vector: q),
          (poemKey: 'opposite', vector: opp),
        ],
        dims: dims,
        includeInt8Rescore: false,
      );

      final index = VectorIndex.fromBytes(bytes);
      expect(index.hasInt8Rescore, isFalse);

      final hits = index.search(q, limit: 2);
      expect(hits.first.poemKey, 'match');
      expect(hits.first.score, greaterThan(hits.last.score));
    });

    test('filters candidates by allowedPoemKeys', () {
      const dims = 32;
      final a = _basisVec(dims, 0);
      final b = _basisVec(dims, 1);
      final c = Float32List(dims)
        ..[0] = 0.8
        ..[1] = 0.6;
      final bytes = VectorIndex.encode(
        entries: [
          (poemKey: 'p1', vector: a),
          (poemKey: 'p2', vector: c),
          (poemKey: 'p3', vector: b),
        ],
        dims: dims,
      );
      final index = VectorIndex.fromBytes(bytes);

      expect(index.search(a, allowedPoemKeys: const <String>{}), isEmpty);
      expect(index.search(a, allowedPoemKeys: const {'missing'}), isEmpty);
      final filtered = index.search(a, limit: 3, allowedPoemKeys: {'p2', 'p3'});
      expect(filtered.map((h) => h.poemKey).toList(), ['p2', 'p3']);
    });

    test('rejects invalid dims and truncated payloads', () {
      expect(
        () => VectorIndex.encode(entries: const [], dims: 24),
        throwsArgumentError,
      );
      expect(
        () => VectorIndex.fromBytes(Uint8List(10)),
        throwsFormatException,
      );
    });
  });
}
