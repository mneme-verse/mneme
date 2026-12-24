import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/bert_embedder.dart';
import 'package:mneme/search/text_embedder.dart';

BertLinearWeights _makeLinear(
  int outDim,
  int inDim, {
  int fill = 10,
  double scale = 0.01,
  double biasFill = 0.0,
}) {
  final scales = Float32List(outDim);
  final weights = Int8List(outDim * inDim);
  final bias = Float32List(outDim);
  for (var o = 0; o < outDim; o++) {
    scales[o] = scale;
    bias[o] = biasFill;
    for (var i = 0; i < inDim; i++) {
      weights[o * inDim + i] = ((o + i) % 3 == 0) ? fill : -fill;
    }
  }
  return BertLinearWeights(scales: scales, weights: weights, bias: bias);
}

BertLayerWeights _makeLayer(int h, int ffn) {
  final ones = Float32List(h)..fillRange(0, h, 1);
  final zeros = Float32List(h);
  return BertLayerWeights(
    q: _makeLinear(h, h),
    k: _makeLinear(h, h, fill: 7),
    v: _makeLinear(h, h, fill: 5),
    o: _makeLinear(h, h, fill: 6),
    attnLnWeight: ones,
    attnLnBias: zeros,
    ffnUp: _makeLinear(ffn, h, fill: 8),
    ffnDown: _makeLinear(h, ffn, fill: 9),
    ffnLnWeight: ones,
    ffnLnBias: zeros,
  );
}

Uint8List _buildTinyBert({
  int hiddenSize = 12, // odd multiple of 4 (vecLen = 3) to cover SIMD tail
  int outputDims = 32,
  int intermediateSize = 16,
  int numHeads = 3,
  int maxPositions = 8,
  String queryPrefix = 'search_query: ',
  bool lowercase = false,
  bool stripAccents = false,
  bool clsPooling = false,
  double lnWeightFill = 1.0,
}) {
  final vocab = ['[PAD]', '[UNK]', '[CLS]', '[SEP]', 'search_query', ':', 'a'];
  final v = vocab.length;
  final wordScales = Float32List(v)..fillRange(0, v, 0.05);
  final wordWeights = Int8List(v * hiddenSize);
  for (var r = 0; r < v; r++) {
    for (var c = 0; c < hiddenSize; c++) {
      wordWeights[r * hiddenSize + c] = ((r * 3 + c) % 11) - 5;
    }
  }
  final pos = Float32List(maxPositions * hiddenSize);
  for (var i = 0; i < pos.length; i++) {
    pos[i] = 0.01 * ((i % 5) - 2);
  }
  final lnW = Float32List(hiddenSize)..fillRange(0, hiddenSize, lnWeightFill);
  final lnB = Float32List(hiddenSize);
  return BertEmbedder.encodeBytes(
    vocab: vocab,
    hiddenSize: hiddenSize,
    outputDims: outputDims,
    intermediateSize: intermediateSize,
    numHeads: numHeads,
    maxPositions: maxPositions,
    clsTokenId: 2,
    sepTokenId: 3,
    unkTokenId: 1,
    wordScales: wordScales,
    wordWeights: wordWeights,
    posEmbeddings: pos,
    embLnWeight: lnW,
    embLnBias: lnB,
    layers: [_makeLayer(hiddenSize, intermediateSize)],
    queryPrefix: queryPrefix,
    lowercase: lowercase,
    stripAccents: stripAccents,
    clsPooling: clsPooling,
  );
}

void main() {
  group('BertEmbedder and decodeEmbedderBytes', () {
    test('round-trips MNB1 with mean pooling and zero-padding', () {
      final bytes = _buildTinyBert(
        lowercase: true,
        stripAccents: true,
      );
      final embedder = decodeEmbedderBytes(bytes);
      expect(embedder, isA<BertEmbedder>());
      final bert = embedder as BertEmbedder;
      expect(bert.dims, 32);
      expect(bert.hiddenSize, 12);
      expect(bert.numLayers, 1);
      expect(bert.clsPooling, isFalse);
      expect(bert.lowercase, isTrue);
      expect(bert.stripAccents, isTrue);
      expect(bert.queryPrefix, 'search_query: ');

      expect(bert.embed('   '), isNull);

      final vec = bert.embed('a a unknown a a a a a a a');
      expect(vec, isNotNull);
      expect(vec!.length, 32);
      // Trailing padded dimensions must be zero.
      for (var d = 12; d < 32; d++) {
        expect(vec[d], 0.0);
      }
      var normSq = 0.0;
      for (var d = 0; d < 12; d++) {
        normSq += vec[d] * vec[d];
      }
      expect(normSq, closeTo(1.0, 1e-5));

      final scalarBert = BertEmbedder.fromBytes(bytes, useSimd: false);
      final scalarVec = scalarBert.embed('a a unknown a a a a a a a');
      expect(scalarVec, isNotNull);
      for (var d = 0; d < 32; d++) {
        expect(scalarVec![d], closeTo(vec[d], 1e-5));
      }
    });

    test('supports CLS pooling, empty prefix, and zero-norm return', () {
      final bytes = _buildTinyBert(
        queryPrefix: '',
        clsPooling: true,
      );
      final bert = BertEmbedder.fromBytes(bytes);
      expect(bert.clsPooling, isTrue);
      final vec = bert.embed('a');
      expect(vec, isNotNull);
      expect(vec!.length, 32);

      // Zero LayerNorm weights produce an all-zero vector -> embed is null.
      final zeroBytes = _buildTinyBert(
        queryPrefix: '',
        clsPooling: true,
        lnWeightFill: 0,
      );
      final zeroBert = BertEmbedder.fromBytes(zeroBytes);
      // First layer lnWeight is still 1.0; override all layer lnWeights to 0.
      final zeroLayer = BertLayerWeights(
        q: _makeLinear(12, 12, fill: 0),
        k: _makeLinear(12, 12, fill: 0),
        v: _makeLinear(12, 12, fill: 0),
        o: _makeLinear(12, 12, fill: 0),
        attnLnWeight: Float32List(12),
        attnLnBias: Float32List(12),
        ffnUp: _makeLinear(16, 12, fill: 0),
        ffnDown: _makeLinear(12, 16, fill: 0),
        ffnLnWeight: Float32List(12),
        ffnLnBias: Float32List(12),
      );
      final allZero = BertEmbedder.fromBytes(
        BertEmbedder.encodeBytes(
          vocab: const ['[PAD]', '[UNK]', '[CLS]', '[SEP]', 'a'],
          hiddenSize: 12,
          outputDims: 32,
          intermediateSize: 16,
          numHeads: 3,
          maxPositions: 8,
          clsTokenId: 2,
          sepTokenId: 3,
          unkTokenId: 1,
          wordScales: Float32List(5),
          wordWeights: Int8List(5 * 12),
          posEmbeddings: Float32List(8 * 12),
          embLnWeight: Float32List(12),
          embLnBias: Float32List(12),
          layers: [zeroLayer],
        ),
      );
      expect(zeroBert.dims, 32);
      expect(allZero.embed('a'), isNull);
    });

    test('validates MNB1 header, sections, bounds, and dispatcher magic', () {
      expect(() => decodeEmbedderBytes(Uint8List(2)), throwsFormatException);
      expect(
        () => decodeEmbedderBytes(Uint8List.fromList([0, 0, 0, 0])),
        throwsFormatException,
      );
      expect(
        () => BertEmbedder.fromBytes(Uint8List(16)),
        throwsFormatException,
      );

      final valid = _buildTinyBert();

      final badMagic = Uint8List.fromList(valid)..[0] = 0x58;
      expect(() => BertEmbedder.fromBytes(badMagic), throwsFormatException);

      final badVersion = Uint8List.fromList(valid);
      ByteData.sublistView(badVersion).setUint32(4, 99, Endian.little);
      expect(() => BertEmbedder.fromBytes(badVersion), throwsFormatException);

      final badDims = Uint8List.fromList(valid);
      ByteData.sublistView(badDims).setUint32(12, 6, Endian.little);
      expect(() => BertEmbedder.fromBytes(badDims), throwsFormatException);

      final badSections = Uint8List.fromList(valid);
      ByteData.sublistView(badSections).setUint32(52, 999999, Endian.little);
      expect(() => BertEmbedder.fromBytes(badSections), throwsFormatException);

      final badEntry = Uint8List.fromList(valid);
      ByteData.sublistView(badEntry).setUint32(52, 1, Endian.little);
      expect(() => BertEmbedder.fromBytes(badEntry), throwsFormatException);

      final badToken = Uint8List.fromList(valid);
      ByteData.sublistView(badToken)
        ..setUint32(52, 3, Endian.little)
        ..setUint16(64, 50, Endian.little);
      expect(() => BertEmbedder.fromBytes(badToken), throwsFormatException);

      final truncated = Uint8List.sublistView(valid, 0, valid.length - 4);
      expect(() => BertEmbedder.fromBytes(truncated), throwsFormatException);

      expect(
        () => BertEmbedder.encodeBytes(
          vocab: const [],
          hiddenSize: 12,
          outputDims: 32,
          intermediateSize: 16,
          numHeads: 3,
          maxPositions: 8,
          clsTokenId: 0,
          sepTokenId: 0,
          unkTokenId: 0,
          wordScales: Float32List(0),
          wordWeights: Int8List(0),
          posEmbeddings: Float32List(0),
          embLnWeight: Float32List(12),
          embLnBias: Float32List(12),
          layers: const [],
        ),
        throwsArgumentError,
      );
    });
  });
}
