import 'dart:typed_data';

/// Captured little-endian PCM16 audio from a recitation take.
class RecordedAudio {
  /// Creates a recorded audio buffer.
  const RecordedAudio({
    required this.pcm16Bytes,
    this.sampleRate = 16000,
    this.numChannels = 1,
  });

  /// Raw little-endian 16-bit PCM sample bytes.
  final Uint8List pcm16Bytes;

  /// Sample rate in hertz.
  final int sampleRate;

  /// Number of interleaved audio channels.
  final int numChannels;

  /// Number of PCM16 bytes per second.
  int get bytesPerSecond => sampleRate * numChannels * 2;

  /// Whether no audio bytes were captured.
  bool get isEmpty => pcm16Bytes.isEmpty;

  /// Duration computed from the even-aligned PCM16 payload length.
  Duration get duration {
    if (pcm16Bytes.isEmpty || bytesPerSecond <= 0) return Duration.zero;
    final evenLength = pcm16Bytes.length & ~1;
    return Duration(
      microseconds:
          (evenLength * Duration.microsecondsPerSecond) ~/ bytesPerSecond,
    );
  }

  /// Encodes [pcm16Bytes] as a standard 44-byte RIFF/WAVE PCM16 buffer.
  Uint8List toWavBytes() {
    final dataLength = pcm16Bytes.length & ~1;
    final byteRate = bytesPerSecond;
    final blockAlign = numChannels * 2;
    final out = Uint8List(44 + dataLength);
    final data = ByteData.sublistView(out);

    // RIFF chunk descriptor.
    out[0] = 0x52; // 'R'
    out[1] = 0x49; // 'I'
    out[2] = 0x46; // 'F'
    out[3] = 0x46; // 'F'
    data.setUint32(4, 36 + dataLength, Endian.little);
    out[8] = 0x57; // 'W'
    out[9] = 0x41; // 'A'
    out[10] = 0x56; // 'V'
    out[11] = 0x45; // 'E'

    // fmt sub-chunk.
    out[12] = 0x66; // 'f'
    out[13] = 0x6D; // 'm'
    out[14] = 0x74; // 't'
    out[15] = 0x20; // ' '
    data
      ..setUint32(16, 16, Endian.little) // PCM sub-chunk size.
      ..setUint16(20, 1, Endian.little) // Audio format: PCM.
      ..setUint16(22, numChannels, Endian.little)
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, byteRate, Endian.little)
      ..setUint16(32, blockAlign, Endian.little)
      ..setUint16(34, 16, Endian.little); // Bits per sample.

    // data sub-chunk.
    out[36] = 0x64; // 'd'
    out[37] = 0x61; // 'a'
    out[38] = 0x74; // 't'
    out[39] = 0x61; // 'a'
    data.setUint32(40, dataLength, Endian.little);
    if (dataLength > 0) {
      out.setRange(44, 44 + dataLength, pcm16Bytes);
    }
    return out;
  }
}
