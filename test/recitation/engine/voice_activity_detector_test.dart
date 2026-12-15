import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';

Float32List _tone(int samples, double amplitude) {
  final out = Float32List(samples);
  for (var i = 0; i < samples; i++) {
    out[i] = i.isEven ? amplitude : -amplitude;
  }
  return out;
}

Float32List _silence(int samples) => Float32List(samples);

void main() {
  group('VoiceActivityDetector', () {
    test('ignores empty input and pure silence', () {
      final vad = VoiceActivityDetector();
      expect(vad.accept(Float32List(0)), isEmpty);
      expect(vad.accept(_silence(512 * 30)), isEmpty);
      expect(vad.flush(), isNull);
    });

    test('emits speech segment on pause with pre-roll preserved', () {
      final vad = VoiceActivityDetector(
        frameSize: 16,
        minSpeechFrames: 3,
        minSilenceFrames: 4,
        preRollFrames: 2,
      );

      // 5 leading silent frames -> pre-roll keeps only the last 2.
      expect(vad.accept(_silence(16 * 5)), isEmpty);
      // 4 voiced frames -> speech starts, still active.
      expect(vad.accept(_tone(16 * 4, 0.2)), isEmpty);
      // 4 silent frames -> pause reached, segment emitted.
      final segments = vad.accept(_silence(16 * 4));
      expect(segments, hasLength(1));
      // 2 pre-roll + 4 speech + 4 trailing silence = 10 frames.
      expect(segments.single.length, 16 * 10);
      expect(vad.flush(), isNull);
    });

    test('drops brief clicks shorter than minSpeechFrames', () {
      final vad = VoiceActivityDetector(
        frameSize: 16,
        minSpeechFrames: 4,
        minSilenceFrames: 2,
      );

      expect(vad.accept(_tone(16 * 2, 0.2)), isEmpty);
      expect(vad.accept(_silence(16 * 2)), isEmpty);
      expect(vad.flush(), isNull);
    });

    test('splits continuous speech at maxSpeechFrames', () {
      final vad = VoiceActivityDetector(
        frameSize: 16,
        minSpeechFrames: 2,
        minSilenceFrames: 4,
        preRollFrames: 0,
        maxSpeechFrames: 5,
      );

      final segments = vad.accept(_tone(16 * 5, 0.2));
      expect(segments, hasLength(1));
      expect(segments.single.length, 16 * 5);
    });

    test('flush returns in-progress speech including partial tail', () {
      final vad = VoiceActivityDetector(
        frameSize: 16,
        minSpeechFrames: 2,
        minSilenceFrames: 4,
        preRollFrames: 0,
      );

      expect(vad.accept(_tone(16 * 3 + 5, 0.2)), isEmpty);
      final flushed = vad.flush();
      expect(flushed, isNotNull);
      expect(flushed!.length, 16 * 3 + 5);
    });

    test('flush returns short voiced tail when no segment was emitted yet', () {
      final vad = VoiceActivityDetector();
      expect(vad.accept(Float32List.fromList([0.25, -0.25, 0.5])), isEmpty);
      expect(vad.flush(), Float32List.fromList([0.25, -0.25, 0.5]));
    });

    test('reset clears buffered state for a fresh take', () {
      final vad =
          VoiceActivityDetector(
              frameSize: 16,
              minSpeechFrames: 2,
              minSilenceFrames: 2,
              preRollFrames: 0,
            )
            ..accept(_tone(16 * 3, 0.2))
            ..reset();
      expect(vad.flush(), isNull);
    });
  });
}
