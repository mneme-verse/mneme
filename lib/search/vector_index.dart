import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Single semantic search match mapped back to a stable corpus `poem_key`.
class VectorSearchHit {
  const VectorSearchHit({required this.poemKey, required this.score});

  final String poemKey;
  final double score;
}

/// Two-stage pure Dart vector index (`1-bit Hamming → int8 dot-product
/// rescore`) backed by the binary `MNV1` format.
///
/// Format layout (little-endian):
/// - Header (32 bytes):
///   - `[0..4]`   magic `"MNV1"` (`0x4D, 0x4E, 0x56, 0x31`)
///   - `[4..8]`   `uint32 version = 1`
///   - `[8..12]`  `uint32 count`
///   - `[12..16]` `uint32 dims` (multiple of 32)
///   - `[16..20]` `uint32 flags` (`bit 0 = hasInt8Rescore`)
///   - `[20..24]` `uint32 uniquePoemCount`
///   - `[24..28]` `uint32 keysSectionBytes`
///   - `[28..32]` `uint32 reserved = 0`
/// - Keys section (`keysSectionBytes` bytes):
///   `uniquePoemCount` entries of `uint16 byteLen` + UTF-8 `poem_key`
/// - Zero padding to 4-byte boundary
/// - `poemKeyIndices`: `count * 4` bytes (`Uint32List`)
/// - `binaryCodes`: `count * (dims ~/ 32) * 4` bytes (`Uint32List`)
/// - If `hasInt8Rescore`:
///   - `scales`: `count * 4` bytes (`Float32List`, `maxAbs / 127.0`)
///   - `int8Vectors`: `count * dims` bytes (`Int8List`)
class VectorIndex {
  VectorIndex._({
    required this.count,
    required this.dims,
    required this.hasInt8Rescore,
    required this._uniqueKeys,
    required this._poemKeyIndices,
    required this._binaryCodes,
    this._scales,
    this._int8Vectors,
  }) : _wordsPerVec = dims ~/ 32;

  /// Parses an `MNV1` binary payload into a searchable [VectorIndex].
  ///
  /// Throws [FormatException] when the header or section bounds are invalid.
  factory VectorIndex.fromBytes(Uint8List bytes) {
    if (bytes.lengthInBytes < _headerBytes) {
      throw FormatException(
        'MNV1 payload too short: ${bytes.lengthInBytes} bytes',
      );
    }
    final data = ByteData.sublistView(bytes);
    if (bytes[0] != 0x4D ||
        bytes[1] != 0x4E ||
        bytes[2] != 0x56 ||
        bytes[3] != 0x31) {
      throw const FormatException('Invalid MNV1 magic header');
    }
    final version = data.getUint32(4, Endian.little);
    if (version != formatVersion) {
      throw FormatException('Unsupported MNV1 version: $version');
    }
    final count = data.getUint32(8, Endian.little);
    final dims = data.getUint32(12, Endian.little);
    final flags = data.getUint32(16, Endian.little);
    final uniquePoemCount = data.getUint32(20, Endian.little);
    final keysSectionBytes = data.getUint32(24, Endian.little);

    if (dims == 0 || dims % 32 != 0) {
      throw FormatException(
        'MNV1 dims must be a positive multiple of 32: $dims',
      );
    }
    final hasInt8Rescore = (flags & _flagHasInt8Rescore) != 0;
    final wordsPerVec = dims ~/ 32;

    final keysEnd = _headerBytes + keysSectionBytes;
    if (keysEnd > bytes.lengthInBytes) {
      throw const FormatException('MNV1 keys section exceeds payload length');
    }

    final uniqueKeys = <String>[];
    var offset = _headerBytes;
    for (var i = 0; i < uniquePoemCount; i++) {
      if (offset + 2 > keysEnd) {
        throw FormatException('MNV1 truncated key entry at index $i');
      }
      final len = data.getUint16(offset, Endian.little);
      offset += 2;
      if (offset + len > keysEnd) {
        throw FormatException('MNV1 truncated key bytes at index $i');
      }
      uniqueKeys.add(
        utf8.decode(Uint8List.sublistView(bytes, offset, offset + len)),
      );
      offset += len;
    }

    final indicesOffset = _align4(keysEnd);
    final indicesBytes = count * 4;
    final codesOffset = indicesOffset + indicesBytes;
    final codesWordCount = count * wordsPerVec;
    final codesBytes = codesWordCount * 4;
    var expectedEnd = codesOffset + codesBytes;

    final scalesOffset = expectedEnd;
    final int8Offset = scalesOffset + count * 4;
    if (hasInt8Rescore) {
      expectedEnd = int8Offset + count * dims;
    }
    if (expectedEnd > bytes.lengthInBytes) {
      throw FormatException(
        'MNV1 payload truncated: need $expectedEnd bytes, '
        'got ${bytes.lengthInBytes}',
      );
    }

    final poemKeyIndices = Uint32List(count);
    for (var i = 0; i < count; i++) {
      final idx = data.getUint32(indicesOffset + i * 4, Endian.little);
      if (idx >= uniquePoemCount) {
        throw FormatException(
          'MNV1 key index out of bounds at $i: $idx >= $uniquePoemCount',
        );
      }
      poemKeyIndices[i] = idx;
    }

    final binaryCodes = Uint32List(codesWordCount);
    for (var i = 0; i < codesWordCount; i++) {
      binaryCodes[i] = data.getUint32(codesOffset + i * 4, Endian.little);
    }

    Float32List? scales;
    Int8List? int8Vectors;
    if (hasInt8Rescore) {
      scales = Float32List(count);
      for (var i = 0; i < count; i++) {
        scales[i] = data.getFloat32(scalesOffset + i * 4, Endian.little);
      }
      int8Vectors = Int8List.fromList(
        Int8List.sublistView(bytes, int8Offset, int8Offset + count * dims),
      );
    }

    return VectorIndex._(
      count: count,
      dims: dims,
      hasInt8Rescore: hasInt8Rescore,
      uniqueKeys: uniqueKeys,
      poemKeyIndices: poemKeyIndices,
      binaryCodes: binaryCodes,
      scales: scales,
      int8Vectors: int8Vectors,
    );
  }

  static const int formatVersion = 1;
  static const int _headerBytes = 32;
  static const int _flagHasInt8Rescore = 1;

  final int count;
  final int dims;
  final bool hasInt8Rescore;
  final int _wordsPerVec;
  final List<String> _uniqueKeys;
  final Uint32List _poemKeyIndices;
  final Uint32List _binaryCodes;
  final Float32List? _scales;
  final Int8List? _int8Vectors;

  /// Number of unique `poem_key` entries indexed.
  int get uniquePoemCount => _uniqueKeys.length;

  /// Encodes normalized vectors into the binary `MNV1` format.
  static Uint8List encode({
    required List<({String poemKey, Float32List vector})> entries,
    required int dims,
    bool includeInt8Rescore = true,
  }) {
    if (dims <= 0 || dims % 32 != 0) {
      throw ArgumentError.value(
        dims,
        'dims',
        'must be a positive multiple of 32',
      );
    }
    final count = entries.length;
    final wordsPerVec = dims ~/ 32;

    final keyToIndex = <String, int>{};
    final uniqueKeys = <List<int>>[];
    var keysSectionBytes = 0;
    final keyIndices = Uint32List(count);

    for (var i = 0; i < count; i++) {
      final entry = entries[i];
      if (entry.vector.length != dims) {
        throw ArgumentError(
          'Vector at index $i has length ${entry.vector.length}, '
          'expected $dims',
        );
      }
      var idx = keyToIndex[entry.poemKey];
      if (idx == null) {
        final keyBytes = utf8.encode(entry.poemKey);
        if (keyBytes.length > 0xFFFF) {
          throw ArgumentError(
            'poemKey exceeds uint16 length: ${entry.poemKey}',
          );
        }
        idx = uniqueKeys.length;
        keyToIndex[entry.poemKey] = idx;
        uniqueKeys.add(keyBytes);
        keysSectionBytes += 2 + keyBytes.length;
      }
      keyIndices[i] = idx;
    }

    final keysEnd = _headerBytes + keysSectionBytes;
    final indicesOffset = _align4(keysEnd);
    final codesOffset = indicesOffset + count * 4;
    final scalesOffset = codesOffset + count * wordsPerVec * 4;
    final int8Offset = scalesOffset + count * 4;
    final totalBytes = includeInt8Rescore
        ? int8Offset + count * dims
        : scalesOffset;

    final out = Uint8List(totalBytes);
    final data = ByteData.sublistView(out);
    out[0] = 0x4D; // 'M'
    out[1] = 0x4E; // 'N'
    out[2] = 0x56; // 'V'
    out[3] = 0x31; // '1'
    final flags = includeInt8Rescore ? _flagHasInt8Rescore : 0;
    data
      ..setUint32(4, formatVersion, Endian.little)
      ..setUint32(8, count, Endian.little)
      ..setUint32(12, dims, Endian.little)
      ..setUint32(16, flags, Endian.little)
      ..setUint32(20, uniqueKeys.length, Endian.little)
      ..setUint32(24, keysSectionBytes, Endian.little)
      ..setUint32(28, 0, Endian.little);

    var offset = _headerBytes;
    for (final keyBytes in uniqueKeys) {
      data.setUint16(offset, keyBytes.length, Endian.little);
      offset += 2;
      out.setRange(offset, offset + keyBytes.length, keyBytes);
      offset += keyBytes.length;
    }

    for (var i = 0; i < count; i++) {
      data.setUint32(indicesOffset + i * 4, keyIndices[i], Endian.little);
    }

    final normalized = Float32List(dims);
    final qCode = Uint32List(wordsPerVec);
    for (var i = 0; i < count; i++) {
      final raw = entries[i].vector;
      var sumSq = 0.0;
      for (var d = 0; d < dims; d++) {
        sumSq += raw[d] * raw[d];
      }
      final invNorm = sumSq > 0.0 ? 1.0 / math.sqrt(sumSq) : 0.0;
      var maxAbs = 0.0;
      for (var d = 0; d < dims; d++) {
        final v = raw[d] * invNorm;
        normalized[d] = v;
        final absV = v.abs();
        if (absV > maxAbs) maxAbs = absV;
      }

      _quantizeBinary(normalized, qCode, wordsPerVec);
      final codeBase = codesOffset + i * wordsPerVec * 4;
      for (var w = 0; w < wordsPerVec; w++) {
        data.setUint32(codeBase + w * 4, qCode[w], Endian.little);
      }

      if (includeInt8Rescore) {
        final scale = maxAbs > 0.0 ? maxAbs / 127.0 : 0.0;
        data.setFloat32(scalesOffset + i * 4, scale, Endian.little);
        final invScale = scale > 0.0 ? 1.0 / scale : 0.0;
        final vecBase = int8Offset + i * dims;
        for (var d = 0; d < dims; d++) {
          final q = (normalized[d] * invScale).round().clamp(-127, 127);
          out[vecBase + d] = q & 0xFF;
        }
      }
    }

    return out;
  }

  /// Searches the index for the closest unique poems to [queryVector].
  ///
  /// Stage 1 filters to [oversample] candidates using 1-bit Hamming distance.
  /// Stage 2 rescores those candidates using quantized `int8` cosine similarity
  /// when available, then deduplicates by `poemKey` keeping the maximum score.
  /// When [allowedPoemKeys] is provided, only poems in that set are considered.
  List<VectorSearchHit> search(
    Float32List queryVector, {
    int limit = 20,
    int oversample = 200,
    Set<String>? allowedPoemKeys,
  }) {
    if (count == 0 || limit <= 0) return const <VectorSearchHit>[];
    if (allowedPoemKeys != null && allowedPoemKeys.isEmpty) {
      return const <VectorSearchHit>[];
    }
    if (queryVector.length != dims) {
      throw ArgumentError(
        'Query vector length ${queryVector.length} '
        'does not match index dims $dims',
      );
    }

    Uint8List? allowedMask;
    if (allowedPoemKeys != null) {
      allowedMask = Uint8List(_uniqueKeys.length);
      var anyAllowed = false;
      for (var u = 0; u < _uniqueKeys.length; u++) {
        if (allowedPoemKeys.contains(_uniqueKeys[u])) {
          allowedMask[u] = 1;
          anyAllowed = true;
        }
      }
      if (!anyAllowed) return const <VectorSearchHit>[];
    }

    var sumSq = 0.0;
    for (var d = 0; d < dims; d++) {
      sumSq += queryVector[d] * queryVector[d];
    }
    if (sumSq <= 0.0 || !sumSq.isFinite) return const <VectorSearchHit>[];

    final normalizedQuery = Float32List(dims);
    final invNorm = 1.0 / math.sqrt(sumSq);
    for (var d = 0; d < dims; d++) {
      normalizedQuery[d] = queryVector[d] * invNorm;
    }

    final queryCode = Uint32List(_wordsPerVec);
    _quantizeBinary(normalizedQuery, queryCode, _wordsPerVec);

    final candidateCap = math.min(count, math.max(oversample, limit));
    final topIdx = Int32List(candidateCap);
    final topDist = Int32List(candidateCap);
    var filled = 0;
    var worstPos = 0;
    var worstDist = -1;

    for (var i = 0; i < count; i++) {
      if (allowedMask != null && allowedMask[_poemKeyIndices[i]] == 0) {
        continue;
      }
      final base = i * _wordsPerVec;
      var dist = 0;
      for (var w = 0; w < _wordsPerVec; w++) {
        dist += _popcount32(queryCode[w] ^ _binaryCodes[base + w]);
      }

      if (filled < candidateCap) {
        topIdx[filled] = i;
        topDist[filled] = dist;
        if (dist > worstDist) {
          worstDist = dist;
          worstPos = filled;
        }
        filled++;
      } else if (dist < worstDist) {
        topIdx[worstPos] = i;
        topDist[worstPos] = dist;
        worstDist = -1;
        for (var j = 0; j < candidateCap; j++) {
          if (topDist[j] > worstDist) {
            worstDist = topDist[j];
            worstPos = j;
          }
        }
      }
    }

    final bestByKey = <String, double>{};
    final scales = _scales;
    final int8Vectors = _int8Vectors;
    final useRescore = hasInt8Rescore && scales != null && int8Vectors != null;

    for (var j = 0; j < filled; j++) {
      final rowIdx = topIdx[j];
      final key = _uniqueKeys[_poemKeyIndices[rowIdx]];
      final double score;
      if (useRescore) {
        final scale = scales[rowIdx];
        final base = rowIdx * dims;
        var dot = 0.0;
        for (var d = 0; d < dims; d++) {
          dot += normalizedQuery[d] * int8Vectors[base + d];
        }
        score = dot * scale;
      } else {
        score = 1.0 - (2.0 * topDist[j] / dims);
      }

      final prev = bestByKey[key];
      if (prev == null || score > prev) {
        bestByKey[key] = score;
      }
    }

    final hits = [
      for (final entry in bestByKey.entries)
        VectorSearchHit(poemKey: entry.key, score: entry.value),
    ]..sort((a, b) => b.score.compareTo(a.score));

    return hits.length > limit ? hits.sublist(0, limit) : hits;
  }

  static void _quantizeBinary(
    Float32List vec,
    Uint32List outCode,
    int wordsPerVec,
  ) {
    for (var w = 0; w < wordsPerVec; w++) {
      var word = 0;
      final base = w * 32;
      for (var b = 0; b < 32; b++) {
        if (vec[base + b] >= 0.0) {
          word |= 1 << b;
        }
      }
      outCode[w] = word;
    }
  }

  /// JS-safe 32-bit population count (avoids 32-bit multiply precision loss in
  /// Dart Web / IEEE-754 doubles).
  static int _popcount32(int value) {
    var x = value & 0xFFFFFFFF;
    x = x - ((x >>> 1) & 0x55555555);
    x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
    x = (x + (x >>> 4)) & 0x0F0F0F0F;
    x = x + (x >>> 8);
    x = x + (x >>> 16);
    return x & 0x3F;
  }

  static int _align4(int value) => (value + 3) & ~3;
}
