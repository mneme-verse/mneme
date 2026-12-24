import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mneme/search/text_embedder.dart';
import 'package:mneme/search/wordpiece_tokenizer.dart';

/// Pure Dart static embedding model backed by the compact binary `MNE1` format.
///
/// Format layout (little-endian):
/// - Header (24 bytes):
///   - `[0..4]`   magic `"MNE1"` (`0x4D, 0x4E, 0x45, 0x31`)
///   - `[4..8]`   `uint32 version = 1`
///   - `[8..12]`  `uint32 vocabSize`
///   - `[12..16]` `uint32 dims`
///   - `[16..20]` `uint32 flags` (`bit 0 = lowercase`, `bit 1 = stripAccents`)
///   - `[20..24]` `uint32 vocabSectionBytes`
/// - Vocab section (`vocabSectionBytes` bytes):
///   `vocabSize` entries of `uint16 byteLen` + UTF-8 bytes
/// - Zero padding to 4-byte boundary
/// - Scales section: `vocabSize * 4` bytes (`Float32List`, one scale per token)
/// - Weights section: `vocabSize * dims` bytes (`Int8List`, row-major)
class StaticEmbedder implements TextEmbedder {
  StaticEmbedder._({
    required this.tokenizer,
    required this.vocabSize,
    required this.dims,
    required this.lowercase,
    required this.stripAccents,
    required this._scales,
    required this._weights,
  });

  /// Parses an `MNE1` binary payload into a ready-to-use [StaticEmbedder].
  ///
  /// Throws [FormatException] when the header or section bounds are invalid.
  factory StaticEmbedder.fromBytes(Uint8List bytes) {
    if (bytes.lengthInBytes < _headerBytes) {
      throw FormatException(
        'MNE1 payload too short: ${bytes.lengthInBytes} bytes',
      );
    }
    final data = ByteData.sublistView(bytes);
    if (bytes[0] != 0x4D ||
        bytes[1] != 0x4E ||
        bytes[2] != 0x45 ||
        bytes[3] != 0x31) {
      throw const FormatException('Invalid MNE1 magic header');
    }
    final version = data.getUint32(4, Endian.little);
    if (version != formatVersion) {
      throw FormatException('Unsupported MNE1 version: $version');
    }
    final vocabSize = data.getUint32(8, Endian.little);
    final dims = data.getUint32(12, Endian.little);
    final flags = data.getUint32(16, Endian.little);
    final vocabSectionBytes = data.getUint32(20, Endian.little);

    if (dims == 0) {
      throw const FormatException('MNE1 dims must be positive');
    }
    final lowercase = (flags & _flagLowercase) != 0;
    final stripAccents = (flags & _flagStripAccents) != 0;

    final vocabEnd = _headerBytes + vocabSectionBytes;
    if (vocabEnd > bytes.lengthInBytes) {
      throw const FormatException('MNE1 vocab section exceeds payload length');
    }

    final vocab = <String, int>{};
    var offset = _headerBytes;
    for (var i = 0; i < vocabSize; i++) {
      if (offset + 2 > vocabEnd) {
        throw FormatException('MNE1 truncated vocab entry at index $i');
      }
      final len = data.getUint16(offset, Endian.little);
      offset += 2;
      if (offset + len > vocabEnd) {
        throw FormatException('MNE1 truncated vocab token at index $i');
      }
      final token = utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + len),
      );
      offset += len;
      vocab.putIfAbsent(token, () => i);
    }

    final scalesOffset = _align4(vocabEnd);
    final scalesByteLen = vocabSize * 4;
    final weightsOffset = scalesOffset + scalesByteLen;
    final weightsByteLen = vocabSize * dims;
    final expectedEnd = weightsOffset + weightsByteLen;

    if (expectedEnd > bytes.lengthInBytes) {
      throw FormatException(
        'MNE1 payload truncated: need $expectedEnd bytes, '
        'got ${bytes.lengthInBytes}',
      );
    }

    final scales = Float32List(vocabSize);
    for (var i = 0; i < vocabSize; i++) {
      scales[i] = data.getFloat32(scalesOffset + i * 4, Endian.little);
    }
    final weights = Int8List.fromList(
      Int8List.sublistView(
        bytes,
        weightsOffset,
        weightsOffset + weightsByteLen,
      ),
    );

    return StaticEmbedder._(
      tokenizer: WordPieceTokenizer(
        vocab,
        lowercase: lowercase,
        stripAccents: stripAccents,
      ),
      vocabSize: vocabSize,
      dims: dims,
      lowercase: lowercase,
      stripAccents: stripAccents,
      scales: scales,
      weights: weights,
    );
  }

  static const int formatVersion = 1;
  static const int _headerBytes = 24;
  static const int _flagLowercase = 1;
  static const int _flagStripAccents = 2;

  final WordPieceTokenizer tokenizer;
  final int vocabSize;
  @override
  final int dims;
  final bool lowercase;
  final bool stripAccents;
  final Float32List _scales;
  final Int8List _weights;

  /// Encodes vocabulary, scales, and quantized `int8` weights into `MNE1`.
  static Uint8List encodeBytes({
    required List<String> vocab,
    required int dims,
    required Float32List scales,
    required Int8List weights,
    bool lowercase = true,
    bool stripAccents = false,
  }) {
    final vocabSize = vocab.length;
    if (dims <= 0) {
      throw ArgumentError.value(dims, 'dims', 'must be positive');
    }
    if (scales.length != vocabSize) {
      throw ArgumentError.value(
        scales.length,
        'scales',
        'must match vocab size ($vocabSize)',
      );
    }
    if (weights.length != vocabSize * dims) {
      throw ArgumentError.value(
        weights.length,
        'weights',
        'must equal vocabSize * dims (${vocabSize * dims})',
      );
    }

    final encodedTokens = <List<int>>[];
    var vocabSectionBytes = 0;
    for (final token in vocab) {
      final utf8Bytes = utf8.encode(token);
      if (utf8Bytes.length > 0xFFFF) {
        throw ArgumentError('Token exceeds uint16 UTF-8 length: $token');
      }
      encodedTokens.add(utf8Bytes);
      vocabSectionBytes += 2 + utf8Bytes.length;
    }

    final vocabEnd = _headerBytes + vocabSectionBytes;
    final scalesOffset = _align4(vocabEnd);
    final weightsOffset = scalesOffset + vocabSize * 4;
    final totalBytes = weightsOffset + vocabSize * dims;

    final out = Uint8List(totalBytes);
    final data = ByteData.sublistView(out);
    out[0] = 0x4D; // 'M'
    out[1] = 0x4E; // 'N'
    out[2] = 0x45; // 'E'
    out[3] = 0x31; // '1'
    final flags =
        (lowercase ? _flagLowercase : 0) |
        (stripAccents ? _flagStripAccents : 0);
    data
      ..setUint32(4, formatVersion, Endian.little)
      ..setUint32(8, vocabSize, Endian.little)
      ..setUint32(12, dims, Endian.little)
      ..setUint32(16, flags, Endian.little)
      ..setUint32(20, vocabSectionBytes, Endian.little);

    var offset = _headerBytes;
    for (final tokenBytes in encodedTokens) {
      data.setUint16(offset, tokenBytes.length, Endian.little);
      offset += 2;
      out.setRange(offset, offset + tokenBytes.length, tokenBytes);
      offset += tokenBytes.length;
    }

    for (var i = 0; i < vocabSize; i++) {
      data.setFloat32(scalesOffset + i * 4, scales[i], Endian.little);
    }
    final weightBytes = weights.buffer.asUint8List(
      weights.offsetInBytes,
      weights.lengthInBytes,
    );
    out.setRange(weightsOffset, totalBytes, weightBytes);
    return out;
  }

  /// Computes an L2-normalized embedding for [text], or `null` when no tokens
  /// match the vocabulary or the resulting vector has zero norm.
  @override
  Float32List? embed(String text) {
    final ids = tokenizer.tokenize(text);
    if (ids.isEmpty) return null;

    final vec = Float32List(dims);
    var used = 0;
    for (final id in ids) {
      if (id < 0 || id >= vocabSize) continue;
      final scale = _scales[id];
      final base = id * dims;
      for (var d = 0; d < dims; d++) {
        vec[d] += _weights[base + d] * scale;
      }
      used++;
    }
    if (used == 0) return null;

    var sumSq = 0.0;
    final invUsed = 1.0 / used;
    for (var d = 0; d < dims; d++) {
      final v = vec[d] * invUsed;
      vec[d] = v;
      sumSq += v * v;
    }
    if (sumSq <= 0.0 || !sumSq.isFinite) return null;

    final invNorm = 1.0 / math.sqrt(sumSq);
    for (var d = 0; d < dims; d++) {
      vec[d] *= invNorm;
    }
    return vec;
  }

  static int _align4(int value) => (value + 3) & ~3;
}
