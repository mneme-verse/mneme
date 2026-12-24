import 'dart:typed_data';

import 'package:mneme/search/bert_embedder.dart';
import 'package:mneme/search/static_embedder.dart';

/// Common interface for offline pure-Dart text embedding models.
abstract interface class TextEmbedder {
  /// Output embedding dimensionality matching the paired vector index.
  int get dims;

  /// Returns an L2-normalized embedding for [text], or `null` when [text]
  /// produces no valid embedding.
  Float32List? embed(String text);
}

/// Decodes a binary embedding model payload (`MNE1` static or `MNB1` BERT).
///
/// Throws [FormatException] when the payload is too short or uses an
/// unsupported magic header.
TextEmbedder decodeEmbedderBytes(Uint8List bytes) {
  if (bytes.lengthInBytes < 4) {
    throw const FormatException('Embedder payload too short');
  }
  final m0 = bytes[0];
  final m1 = bytes[1];
  final m2 = bytes[2];
  final m3 = bytes[3];
  if (m0 == 0x4D && m1 == 0x4E && m2 == 0x45 && m3 == 0x31) {
    return StaticEmbedder.fromBytes(bytes);
  }
  if (m0 == 0x4D && m1 == 0x4E && m2 == 0x42 && m3 == 0x31) {
    return BertEmbedder.fromBytes(bytes);
  }
  throw const FormatException('Unsupported embedder magic header');
}
