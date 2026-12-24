import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/static_embedder.dart';

void main() {
  group('StaticEmbedder', () {
    test('round-trips MNE1 bytes and produces L2-normalized vectors', () {
      final scales = Float32List.fromList([1.0, 0.5, 2.0]);
      final weights = Int8List.fromList([
        10, 0, 0, 0, // "love"
        0, 20, 0, 0, // "sea"
        5, 5, 0, 0, // "люб"
      ]);
      final bytes = StaticEmbedder.encodeBytes(
        vocab: ['love', 'sea', 'люб'],
        dims: 4,
        scales: scales,
        weights: weights,
        stripAccents: true,
      );

      final embedder = StaticEmbedder.fromBytes(bytes);
      expect(embedder.vocabSize, 3);
      expect(embedder.dims, 4);
      expect(embedder.lowercase, isTrue);
      expect(embedder.stripAccents, isTrue);

      final vec = embedder.embed('Love sea')!;
      final norm = math.sqrt(vec.fold<double>(0, (s, v) => s + v * v));
      expect(norm, closeTo(1.0, 1e-5));
      expect(vec[0], closeTo(math.sqrt(0.5), 1e-5));
      expect(vec[1], closeTo(math.sqrt(0.5), 1e-5));
      expect(vec[2], 0.0);
    });

    test('returns null for unknown text or zero vectors', () {
      final bytes = StaticEmbedder.encodeBytes(
        vocab: ['zero'],
        dims: 4,
        scales: Float32List.fromList([1.0]),
        weights: Int8List.fromList([0, 0, 0, 0]),
      );
      final embedder = StaticEmbedder.fromBytes(bytes);
      expect(embedder.embed('missing'), isNull);
      expect(embedder.embed('zero'), isNull);
    });

    test('rejects corrupt MNE1 headers', () {
      expect(
        () => StaticEmbedder.fromBytes(Uint8List(4)),
        throwsFormatException,
      );
      final badMagic = Uint8List(24);
      expect(
        () => StaticEmbedder.fromBytes(badMagic),
        throwsFormatException,
      );
    });
  });
}
