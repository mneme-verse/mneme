import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mneme/search/text_embedder.dart';
import 'package:mneme/search/wordpiece_tokenizer.dart';

/// Quantized linear layer weights stored in row-major `[outDim, inDim]`.
class BertLinearWeights {
  const BertLinearWeights({
    required this.scales,
    required this.weights,
    required this.bias,
  });

  final Float32List scales;
  final Int8List weights;
  final Float32List bias;
}

/// All parameter tensors for one BERT encoder layer.
class BertLayerWeights {
  const BertLayerWeights({
    required this.q,
    required this.k,
    required this.v,
    required this.o,
    required this.attnLnWeight,
    required this.attnLnBias,
    required this.ffnUp,
    required this.ffnDown,
    required this.ffnLnWeight,
    required this.ffnLnBias,
  });

  final BertLinearWeights q;
  final BertLinearWeights k;
  final BertLinearWeights v;
  final BertLinearWeights o;
  final Float32List attnLnWeight;
  final Float32List attnLnBias;
  final BertLinearWeights ffnUp;
  final BertLinearWeights ffnDown;
  final Float32List ffnLnWeight;
  final Float32List ffnLnBias;
}

class _Linear {
  _Linear({
    required this.weights,
    required this.bias,
    required this.outDim,
    required this.inDim,
    required bool useSimd,
  }) : inVecLen = inDim >> 2,
       weights4 = useSimd ? Float32x4List.view(weights.buffer) : null;

  final Float32List weights;
  final Float32x4List? weights4;
  final Float32List bias;
  final int outDim;
  final int inDim;
  final int inVecLen;
}

class _Layer {
  const _Layer({
    required this.q,
    required this.k,
    required this.v,
    required this.o,
    required this.attnLnWeight,
    required this.attnLnBias,
    required this.ffnUp,
    required this.ffnDown,
    required this.ffnLnWeight,
    required this.ffnLnBias,
  });

  final _Linear q;
  final _Linear k;
  final _Linear v;
  final _Linear o;
  final Float32List attnLnWeight;
  final Float32List attnLnBias;
  final _Linear ffnUp;
  final _Linear ffnDown;
  final Float32List ffnLnWeight;
  final Float32List ffnLnBias;
}

/// Pure-Dart quantized BERT text encoder backed by the binary `MNB1` format.
///
/// Format layout (little-endian):
/// - Header (64 bytes, 16 x `uint32`):
///   `magic("MNB1")`, `version=1`, `vocabSize`, `hiddenSize`, `outputDims`,
///   `intermediateSize`, `numLayers`, `numHeads`, `maxPositions`, `flags`,
///   `clsTokenId`, `sepTokenId`, `unkTokenId`, `vocabSectionBytes`,
///   `queryPrefixBytes`, `reserved=0`.
/// - Vocab section: `vocabSize` entries of `uint16 len` + UTF-8 token.
/// - Query prefix: `queryPrefixBytes` UTF-8 bytes.
/// - Zero padding to 4-byte alignment.
/// - Word embeddings (`int8` per-row): `wordScales[V]`, `wordWeights[V * H]`.
/// - Position embeddings (`float32`): `posEmbeddings[maxPos * H]` (with
///   `token_type_embeddings[0]` pre-baked at export time).
/// - Embedding LayerNorm (`float32`): `embLnWeight[H]`, `embLnBias[H]`.
/// - Layers (`0..numLayers-1`): `q`, `k`, `v`, `o`, `attnLnW/B`, `ffnUp`,
///   `ffnDown`, `ffnLnW/B`, where each linear is (`scales[out]`,
///   `weights[out*in]` int8, `bias[out]`).
class BertEmbedder implements TextEmbedder {
  BertEmbedder._({
    required this.tokenizer,
    required this.vocabSize,
    required this.hiddenSize,
    required this.dims,
    required this.intermediateSize,
    required this.numLayers,
    required this.numHeads,
    required this.maxPositions,
    required this.lowercase,
    required this.stripAccents,
    required this.clsPooling,
    required this.clsTokenId,
    required this.sepTokenId,
    required this.unkTokenId,
    required this.queryPrefix,
    required this._wordScales,
    required this._wordWeights,
    required this._posEmbeddings,
    required this._embLnWeight,
    required this._embLnBias,
    required this._layers,
    required this._useSimd,
  }) : _headDim = hiddenSize ~/ numHeads,
       _attnScale = 1.0 / math.sqrt(hiddenSize ~/ numHeads);

  /// Parses an `MNB1` binary payload into a ready-to-use [BertEmbedder].
  ///
  /// When [useSimd] is omitted, `Float32x4` SIMD is enabled on native VM/AOT
  /// targets and disabled on JS runtimes where `Float32x4` values are boxed.
  ///
  /// Throws [FormatException] when the header, dimensions, or payload bounds
  /// are invalid.
  factory BertEmbedder.fromBytes(Uint8List bytes, {bool? useSimd}) {
    final enableSimd = useSimd ?? !identical(0, 0.0);
    if (bytes.lengthInBytes < _headerBytes) {
      throw FormatException(
        'MNB1 payload too short: ${bytes.lengthInBytes} bytes',
      );
    }
    final data = ByteData.sublistView(bytes);
    if (bytes[0] != 0x4D ||
        bytes[1] != 0x4E ||
        bytes[2] != 0x42 ||
        bytes[3] != 0x31) {
      throw const FormatException('Invalid MNB1 magic header');
    }
    final version = data.getUint32(4, Endian.little);
    if (version != formatVersion) {
      throw FormatException('Unsupported MNB1 version: $version');
    }
    final vocabSize = data.getUint32(8, Endian.little);
    final hiddenSize = data.getUint32(12, Endian.little);
    final outputDims = data.getUint32(16, Endian.little);
    final intermediateSize = data.getUint32(20, Endian.little);
    final numLayers = data.getUint32(24, Endian.little);
    final numHeads = data.getUint32(28, Endian.little);
    final maxPositions = data.getUint32(32, Endian.little);
    final flags = data.getUint32(36, Endian.little);
    final clsTokenId = data.getUint32(40, Endian.little);
    final sepTokenId = data.getUint32(44, Endian.little);
    final unkTokenId = data.getUint32(48, Endian.little);
    final vocabSectionBytes = data.getUint32(52, Endian.little);
    final queryPrefixBytes = data.getUint32(56, Endian.little);

    if (vocabSize == 0 ||
        hiddenSize == 0 ||
        hiddenSize % 4 != 0 ||
        outputDims < hiddenSize ||
        intermediateSize == 0 ||
        intermediateSize % 4 != 0 ||
        numLayers == 0 ||
        numHeads == 0 ||
        hiddenSize % numHeads != 0 ||
        maxPositions < 4 ||
        clsTokenId >= vocabSize ||
        sepTokenId >= vocabSize ||
        unkTokenId >= vocabSize) {
      throw const FormatException('Invalid MNB1 model dimensions or token IDs');
    }

    final lowercase = (flags & _flagLowercase) != 0;
    final stripAccents = (flags & _flagStripAccents) != 0;
    final clsPooling = (flags & _flagClsPooling) != 0;

    final vocabEnd = _headerBytes + vocabSectionBytes;
    final prefixEnd = vocabEnd + queryPrefixBytes;
    if (prefixEnd > bytes.lengthInBytes) {
      throw const FormatException('MNB1 header sections exceed payload length');
    }

    final vocab = <String, int>{};
    var offset = _headerBytes;
    for (var i = 0; i < vocabSize; i++) {
      if (offset + 2 > vocabEnd) {
        throw FormatException('MNB1 truncated vocab entry at index $i');
      }
      final len = data.getUint16(offset, Endian.little);
      offset += 2;
      if (offset + len > vocabEnd) {
        throw FormatException('MNB1 truncated vocab token at index $i');
      }
      final token = utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + len),
      );
      offset += len;
      vocab.putIfAbsent(token, () => i);
    }

    final queryPrefix = utf8.decode(
      Uint8List.sublistView(bytes, vocabEnd, prefixEnd),
    );
    final weightsStart = _align4(prefixEnd);
    final perLinearHH =
        hiddenSize * 4 + hiddenSize * hiddenSize + hiddenSize * 4;
    final perLinearHF =
        intermediateSize * 4 +
        intermediateSize * hiddenSize +
        intermediateSize * 4;
    final perLinearFH =
        hiddenSize * 4 + hiddenSize * intermediateSize + hiddenSize * 4;
    final perLayerBytes =
        4 * perLinearHH + perLinearHF + perLinearFH + 4 * hiddenSize * 4;
    final expectedEnd =
        weightsStart +
        vocabSize * 4 +
        vocabSize * hiddenSize +
        maxPositions * hiddenSize * 4 +
        2 * hiddenSize * 4 +
        numLayers * perLayerBytes;

    if (expectedEnd > bytes.lengthInBytes) {
      throw FormatException(
        'MNB1 payload truncated: need $expectedEnd bytes, '
        'got ${bytes.lengthInBytes}',
      );
    }

    var cursor = weightsStart;
    Float32List readF32(int count) {
      final out = Float32List(count);
      for (var i = 0; i < count; i++) {
        out[i] = data.getFloat32(cursor + i * 4, Endian.little);
      }
      cursor += count * 4;
      return out;
    }

    _Linear readLinear(int outDim, int inDim) {
      final scales = readF32(outDim);
      final qBytes = Int8List.sublistView(
        bytes,
        cursor,
        cursor + outDim * inDim,
      );
      cursor += outDim * inDim;
      final bias = readF32(outDim);
      final dequant = Float32List(outDim * inDim);
      for (var o = 0; o < outDim; o++) {
        final s = scales[o];
        final base = o * inDim;
        for (var i = 0; i < inDim; i++) {
          dequant[base + i] = qBytes[base + i] * s;
        }
      }
      return _Linear(
        weights: dequant,
        bias: bias,
        outDim: outDim,
        inDim: inDim,
        useSimd: enableSimd,
      );
    }

    final wordScales = readF32(vocabSize);
    final wordWeights = Int8List.fromList(
      Int8List.sublistView(bytes, cursor, cursor + vocabSize * hiddenSize),
    );
    cursor += vocabSize * hiddenSize;

    final posEmbeddings = readF32(maxPositions * hiddenSize);
    final embLnWeight = readF32(hiddenSize);
    final embLnBias = readF32(hiddenSize);

    final layers = <_Layer>[];
    for (var l = 0; l < numLayers; l++) {
      final q = readLinear(hiddenSize, hiddenSize);
      final k = readLinear(hiddenSize, hiddenSize);
      final v = readLinear(hiddenSize, hiddenSize);
      final o = readLinear(hiddenSize, hiddenSize);
      final attnLnWeight = readF32(hiddenSize);
      final attnLnBias = readF32(hiddenSize);
      final ffnUp = readLinear(intermediateSize, hiddenSize);
      final ffnDown = readLinear(hiddenSize, intermediateSize);
      final ffnLnWeight = readF32(hiddenSize);
      final ffnLnBias = readF32(hiddenSize);
      layers.add(
        _Layer(
          q: q,
          k: k,
          v: v,
          o: o,
          attnLnWeight: attnLnWeight,
          attnLnBias: attnLnBias,
          ffnUp: ffnUp,
          ffnDown: ffnDown,
          ffnLnWeight: ffnLnWeight,
          ffnLnBias: ffnLnBias,
        ),
      );
    }

    return BertEmbedder._(
      tokenizer: WordPieceTokenizer(
        vocab,
        lowercase: lowercase,
        stripAccents: stripAccents,
        unkTokenId: unkTokenId,
      ),
      vocabSize: vocabSize,
      hiddenSize: hiddenSize,
      dims: outputDims,
      intermediateSize: intermediateSize,
      numLayers: numLayers,
      numHeads: numHeads,
      maxPositions: maxPositions,
      lowercase: lowercase,
      stripAccents: stripAccents,
      clsPooling: clsPooling,
      clsTokenId: clsTokenId,
      sepTokenId: sepTokenId,
      unkTokenId: unkTokenId,
      queryPrefix: queryPrefix,
      wordScales: wordScales,
      wordWeights: wordWeights,
      posEmbeddings: posEmbeddings,
      embLnWeight: embLnWeight,
      embLnBias: embLnBias,
      layers: layers,
      useSimd: enableSimd,
    );
  }

  static const int formatVersion = 1;
  static const int _headerBytes = 64;
  static const int _flagLowercase = 1;
  static const int _flagStripAccents = 2;
  static const int _flagClsPooling = 4;
  static const double _lnEps = 1e-12;
  static const double _invSqrt2 = 0.7071067811865475;

  final WordPieceTokenizer tokenizer;
  final int vocabSize;
  final int hiddenSize;
  @override
  final int dims;
  final int intermediateSize;
  final int numLayers;
  final int numHeads;
  final int maxPositions;
  final bool lowercase;
  final bool stripAccents;
  final bool clsPooling;
  final int clsTokenId;
  final int sepTokenId;
  final int unkTokenId;
  final String queryPrefix;

  final bool _useSimd;
  final int _headDim;
  final double _attnScale;
  final Float32List _wordScales;
  final Int8List _wordWeights;
  final Float32List _posEmbeddings;
  final Float32List _embLnWeight;
  final Float32List _embLnBias;
  final List<_Layer> _layers;

  /// Encodes quantized BERT weights into the binary `MNB1` format.
  static Uint8List encodeBytes({
    required List<String> vocab,
    required int hiddenSize,
    required int outputDims,
    required int intermediateSize,
    required int numHeads,
    required int maxPositions,
    required int clsTokenId,
    required int sepTokenId,
    required int unkTokenId,
    required Float32List wordScales,
    required Int8List wordWeights,
    required Float32List posEmbeddings,
    required Float32List embLnWeight,
    required Float32List embLnBias,
    required List<BertLayerWeights> layers,
    String queryPrefix = '',
    bool lowercase = false,
    bool stripAccents = false,
    bool clsPooling = false,
  }) {
    final vocabSize = vocab.length;
    if (vocabSize == 0 ||
        hiddenSize == 0 ||
        hiddenSize % 4 != 0 ||
        outputDims < hiddenSize ||
        intermediateSize == 0 ||
        intermediateSize % 4 != 0 ||
        layers.isEmpty ||
        numHeads == 0 ||
        hiddenSize % numHeads != 0 ||
        maxPositions < 4) {
      throw ArgumentError('Invalid MNB1 model configuration');
    }

    final encodedTokens = [for (final t in vocab) utf8.encode(t)];
    final vocabSectionBytes = encodedTokens.fold<int>(
      0,
      (sum, b) => sum + 2 + b.length,
    );
    final prefixBytes = utf8.encode(queryPrefix);
    final weightsStart = _align4(
      _headerBytes + vocabSectionBytes + prefixBytes.length,
    );

    int linearByteSize(BertLinearWeights l) =>
        l.scales.length * 4 + l.weights.length + l.bias.length * 4;

    var totalBytes =
        weightsStart +
        wordScales.length * 4 +
        wordWeights.length +
        posEmbeddings.length * 4 +
        embLnWeight.length * 4 +
        embLnBias.length * 4;
    for (final layer in layers) {
      totalBytes +=
          linearByteSize(layer.q) +
          linearByteSize(layer.k) +
          linearByteSize(layer.v) +
          linearByteSize(layer.o) +
          layer.attnLnWeight.length * 4 +
          layer.attnLnBias.length * 4 +
          linearByteSize(layer.ffnUp) +
          linearByteSize(layer.ffnDown) +
          layer.ffnLnWeight.length * 4 +
          layer.ffnLnBias.length * 4;
    }

    final out = Uint8List(totalBytes);
    final data = ByteData.sublistView(out);
    out[0] = 0x4D; // 'M'
    out[1] = 0x4E; // 'N'
    out[2] = 0x42; // 'B'
    out[3] = 0x31; // '1'
    final flags =
        (lowercase ? _flagLowercase : 0) |
        (stripAccents ? _flagStripAccents : 0) |
        (clsPooling ? _flagClsPooling : 0);
    data
      ..setUint32(4, formatVersion, Endian.little)
      ..setUint32(8, vocabSize, Endian.little)
      ..setUint32(12, hiddenSize, Endian.little)
      ..setUint32(16, outputDims, Endian.little)
      ..setUint32(20, intermediateSize, Endian.little)
      ..setUint32(24, layers.length, Endian.little)
      ..setUint32(28, numHeads, Endian.little)
      ..setUint32(32, maxPositions, Endian.little)
      ..setUint32(36, flags, Endian.little)
      ..setUint32(40, clsTokenId, Endian.little)
      ..setUint32(44, sepTokenId, Endian.little)
      ..setUint32(48, unkTokenId, Endian.little)
      ..setUint32(52, vocabSectionBytes, Endian.little)
      ..setUint32(56, prefixBytes.length, Endian.little)
      ..setUint32(60, 0, Endian.little);

    var cursor = _headerBytes;
    for (final tokenBytes in encodedTokens) {
      data.setUint16(cursor, tokenBytes.length, Endian.little);
      cursor += 2;
      out.setRange(cursor, cursor + tokenBytes.length, tokenBytes);
      cursor += tokenBytes.length;
    }
    out.setRange(cursor, cursor + prefixBytes.length, prefixBytes);
    cursor = weightsStart;

    void writeF32(Float32List values) {
      for (var i = 0; i < values.length; i++) {
        data.setFloat32(cursor + i * 4, values[i], Endian.little);
      }
      cursor += values.length * 4;
    }

    void writeI8(Int8List values) {
      final raw = values.buffer.asUint8List(
        values.offsetInBytes,
        values.lengthInBytes,
      );
      out.setRange(cursor, cursor + values.length, raw);
      cursor += values.length;
    }

    void writeLinear(BertLinearWeights l) {
      writeF32(l.scales);
      writeI8(l.weights);
      writeF32(l.bias);
    }

    writeF32(wordScales);
    writeI8(wordWeights);
    writeF32(posEmbeddings);
    writeF32(embLnWeight);
    writeF32(embLnBias);
    for (final layer in layers) {
      writeLinear(layer.q);
      writeLinear(layer.k);
      writeLinear(layer.v);
      writeLinear(layer.o);
      writeF32(layer.attnLnWeight);
      writeF32(layer.attnLnBias);
      writeLinear(layer.ffnUp);
      writeLinear(layer.ffnDown);
      writeF32(layer.ffnLnWeight);
      writeF32(layer.ffnLnBias);
    }

    return out;
  }

  @override
  Float32List? embed(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;

    final input = queryPrefix.isEmpty ? trimmed : '$queryPrefix$trimmed';
    final rawIds = tokenizer.tokenize(input);
    final maxBody = maxPositions - 2;
    final bodyLen = rawIds.length > maxBody ? maxBody : rawIds.length;
    final seqLen = bodyLen + 2;

    final ids = Int32List(seqLen);
    ids[0] = clsTokenId;
    for (var i = 0; i < bodyLen; i++) {
      ids[i + 1] = rawIds[i];
    }
    ids[seqLen - 1] = sepTokenId;

    final h = hiddenSize;
    final ffn = intermediateSize;
    final x = Float32List(seqLen * h);
    for (var t = 0; t < seqLen; t++) {
      final tokenId = ids[t];
      final scale = _wordScales[tokenId];
      final wBase = tokenId * h;
      final pBase = t * h;
      for (var d = 0; d < h; d++) {
        x[pBase + d] =
            _wordWeights[wBase + d] * scale + _posEmbeddings[pBase + d];
      }
    }
    _layerNormInPlace(x, seqLen, h, _embLnWeight, _embLnBias);

    final q = Float32List(seqLen * h);
    final k = Float32List(seqLen * h);
    final v = Float32List(seqLen * h);
    final attnOut = Float32List(seqLen * h);
    final proj = Float32List(seqLen * h);
    final mid = Float32List(seqLen * ffn);
    final scores = Float32List(seqLen);

    for (final layer in _layers) {
      _linear(x, seqLen, layer.q, q);
      _linear(x, seqLen, layer.k, k);
      _linear(x, seqLen, layer.v, v);
      _selfAttention(q, k, v, seqLen, attnOut, scores);
      _linear(attnOut, seqLen, layer.o, proj);
      for (var i = 0; i < x.length; i++) {
        x[i] += proj[i];
      }
      _layerNormInPlace(x, seqLen, h, layer.attnLnWeight, layer.attnLnBias);

      _linear(x, seqLen, layer.ffnUp, mid);
      for (var i = 0; i < mid.length; i++) {
        mid[i] = _gelu(mid[i]);
      }
      _linear(mid, seqLen, layer.ffnDown, proj);
      for (var i = 0; i < x.length; i++) {
        x[i] += proj[i];
      }
      _layerNormInPlace(x, seqLen, h, layer.ffnLnWeight, layer.ffnLnBias);
    }

    final pooled = Float32List(dims);
    if (clsPooling) {
      for (var d = 0; d < h; d++) {
        pooled[d] = x[d];
      }
    } else {
      final invSeq = 1.0 / seqLen;
      for (var t = 0; t < seqLen; t++) {
        final base = t * h;
        for (var d = 0; d < h; d++) {
          pooled[d] += x[base + d];
        }
      }
      for (var d = 0; d < h; d++) {
        pooled[d] *= invSeq;
      }
    }

    var sumSq = 0.0;
    for (var d = 0; d < h; d++) {
      final val = pooled[d];
      sumSq += val * val;
    }
    if (sumSq <= 0.0 || !sumSq.isFinite) return null;

    final invNorm = 1.0 / math.sqrt(sumSq);
    for (var d = 0; d < h; d++) {
      pooled[d] *= invNorm;
    }
    return pooled;
  }

  void _linear(Float32List x, int seqLen, _Linear linear, Float32List out) {
    if (_useSimd) {
      _linearSimd(x, seqLen, linear, out);
    } else {
      _linearScalar(x, seqLen, linear, out);
    }
  }

  void _linearScalar(
    Float32List x,
    int seqLen,
    _Linear linear,
    Float32List out,
  ) {
    final w = linear.weights;
    final inDim = linear.inDim;
    final outDim = linear.outDim;
    final bias = linear.bias;

    for (var t = 0; t < seqLen; t++) {
      final xBase = t * inDim;
      final oBase = t * outDim;
      for (var o = 0; o < outDim; o++) {
        final wBase = o * inDim;
        var s0 = 0.0;
        var s1 = 0.0;
        var s2 = 0.0;
        var s3 = 0.0;
        for (var i = 0; i < inDim; i += 4) {
          s0 += x[xBase + i] * w[wBase + i];
          s1 += x[xBase + i + 1] * w[wBase + i + 1];
          s2 += x[xBase + i + 2] * w[wBase + i + 2];
          s3 += x[xBase + i + 3] * w[wBase + i + 3];
        }
        out[oBase + o] = s0 + s1 + s2 + s3 + bias[o];
      }
    }
  }

  void _linearSimd(Float32List x, int seqLen, _Linear linear, Float32List out) {
    final x4 = Float32x4List.view(x.buffer);
    final w4 = linear.weights4!;
    final vecLen = linear.inVecLen;
    final outDim = linear.outDim;
    final bias = linear.bias;
    final pairs = vecLen & ~1;

    for (var t = 0; t < seqLen; t++) {
      final xBase = t * vecLen;
      final oBase = t * outDim;
      for (var o = 0; o < outDim; o++) {
        final wBase = o * vecLen;
        var acc0 = Float32x4.zero();
        var acc1 = Float32x4.zero();
        var idx = 0;
        for (; idx < pairs; idx += 2) {
          acc0 += x4[xBase + idx] * w4[wBase + idx];
          acc1 += x4[xBase + idx + 1] * w4[wBase + idx + 1];
        }
        var acc = acc0 + acc1;
        if (idx < vecLen) {
          acc += x4[xBase + idx] * w4[wBase + idx];
        }
        out[oBase + o] = acc.x + acc.y + acc.z + acc.w + bias[o];
      }
    }
  }

  void _selfAttention(
    Float32List q,
    Float32List k,
    Float32List v,
    int seqLen,
    Float32List out,
    Float32List scores,
  ) {
    final h = hiddenSize;
    final hd = _headDim;
    final scale = _attnScale;

    for (var head = 0; head < numHeads; head++) {
      final headOff = head * hd;
      for (var t = 0; t < seqLen; t++) {
        final qBase = t * h + headOff;
        var maxScore = double.negativeInfinity;
        for (var s = 0; s < seqLen; s++) {
          final kBase = s * h + headOff;
          var dot = 0.0;
          for (var d = 0; d < hd; d++) {
            dot += q[qBase + d] * k[kBase + d];
          }
          final scaled = dot * scale;
          scores[s] = scaled;
          if (scaled > maxScore) maxScore = scaled;
        }

        var sumExp = 0.0;
        for (var s = 0; s < seqLen; s++) {
          final e = math.exp(scores[s] - maxScore);
          scores[s] = e;
          sumExp += e;
        }
        final invSum = 1.0 / sumExp;

        final oBase = t * h + headOff;
        for (var d = 0; d < hd; d++) {
          var acc = 0.0;
          for (var s = 0; s < seqLen; s++) {
            acc += scores[s] * v[s * h + headOff + d];
          }
          out[oBase + d] = acc * invSum;
        }
      }
    }
  }

  static void _layerNormInPlace(
    Float32List x,
    int seqLen,
    int dim,
    Float32List weight,
    Float32List bias,
  ) {
    final invDim = 1.0 / dim;
    for (var t = 0; t < seqLen; t++) {
      final base = t * dim;
      var mean = 0.0;
      for (var d = 0; d < dim; d++) {
        mean += x[base + d];
      }
      mean *= invDim;

      var variance = 0.0;
      for (var d = 0; d < dim; d++) {
        final diff = x[base + d] - mean;
        variance += diff * diff;
      }
      final invStd = 1.0 / math.sqrt(variance * invDim + _lnEps);

      for (var d = 0; d < dim; d++) {
        x[base + d] = (x[base + d] - mean) * invStd * weight[d] + bias[d];
      }
    }
  }

  static double _gelu(double x) => 0.5 * x * (1.0 + _erf(x * _invSqrt2));

  /// Abramowitz & Stegun 7.1.26 erf approximation (max error ~1.5e-7).
  static double _erf(double x) {
    final sign = x < 0.0 ? -1.0 : 1.0;
    final ax = x.abs();
    final t = 1.0 / (1.0 + 0.3275911 * ax);
    final poly =
        (((((1.061405429 * t) - 1.453152027) * t) + 1.421413741) * t -
                0.284496736) *
            t +
        0.254829592;
    return sign * (1.0 - poly * t * math.exp(-ax * ax));
  }

  static int _align4(int value) => (value + 3) & ~3;
}
