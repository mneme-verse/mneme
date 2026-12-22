import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';

void main() {
  group('RecordedAudio', () {
    test('reports empty state and zero duration for empty PCM', () {
      final audio = RecordedAudio(pcm16Bytes: Uint8List(0));
      expect(audio.isEmpty, isTrue);
      expect(audio.bytesPerSecond, 32000);
      expect(audio.duration, Duration.zero);

      final wav = audio.toWavBytes();
      expect(wav.length, 44);
      final data = ByteData.sublistView(wav);
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(data.getUint32(4, Endian.little), 36);
      expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
      expect(data.getUint32(40, Endian.little), 0);
    });

    test('computes duration and encodes valid RIFF/WAVE PCM16 header', () {
      // 16000 Hz * 1 ch * 2 bytes/sample = 32000 bytes/s -> 0.5 s = 16000 bytes
      final pcm = Uint8List(16000);
      final pcmData = ByteData.sublistView(pcm);
      for (var i = 0; i < 8000; i++) {
        pcmData.setInt16(i * 2, i - 4000, Endian.little);
      }
      final audio = RecordedAudio(pcm16Bytes: pcm);
      expect(audio.isEmpty, isFalse);
      expect(audio.duration, const Duration(milliseconds: 500));

      final wav = audio.toWavBytes();
      expect(wav.length, 44 + 16000);
      final data = ByteData.sublistView(wav);

      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(data.getUint32(4, Endian.little), 36 + 16000);
      expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
      expect(ascii.decode(wav.sublist(12, 16)), 'fmt ');
      expect(data.getUint32(16, Endian.little), 16);
      expect(data.getUint16(20, Endian.little), 1);
      expect(data.getUint16(22, Endian.little), 1);
      expect(data.getUint32(24, Endian.little), 16000);
      expect(data.getUint32(28, Endian.little), 32000);
      expect(data.getUint16(32, Endian.little), 2);
      expect(data.getUint16(34, Endian.little), 16);
      expect(ascii.decode(wav.sublist(36, 40)), 'data');
      expect(data.getUint32(40, Endian.little), 16000);
      expect(wav.sublist(44), pcm);
    });

    test('truncates trailing odd byte and supports stereo sample rates', () {
      final pcm = Uint8List.fromList([1, 2, 3, 4, 5]);
      final audio = RecordedAudio(
        pcm16Bytes: pcm,
        sampleRate: 8000,
        numChannels: 2,
      );
      expect(audio.bytesPerSecond, 32000);
      final wav = audio.toWavBytes();
      expect(wav.length, 44 + 4);
      final data = ByteData.sublistView(wav);
      expect(data.getUint16(22, Endian.little), 2);
      expect(data.getUint32(24, Endian.little), 8000);
      expect(data.getUint32(28, Endian.little), 32000);
      expect(data.getUint16(32, Endian.little), 4);
      expect(data.getUint32(40, Endian.little), 4);
      expect(wav.sublist(44), [1, 2, 3, 4]);
    });

    test('returns zero duration for non-positive bytesPerSecond', () {
      final audio = RecordedAudio(pcm16Bytes: Uint8List(4), sampleRate: 0);
      expect(audio.duration, Duration.zero);
    });
  });
}
