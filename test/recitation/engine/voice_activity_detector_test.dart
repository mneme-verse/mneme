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

    test('uses neural scoreFrame with Silero hysteresis and onReset', () {
      var resets = 0;
      // Probabilities: idle(0.1), speech(0.8), hysteresis-hold(0.4 >= 0.35),
      // speech(0.7), silence(0.2), silence(0.1).
      final probs = [0.1, 0.8, 0.4, 0.7, 0.2, 0.1];
      var idx = 0;
      final vad = VoiceActivityDetector(
        frameSize: 16,
        minSpeechFrames: 3,
        minSilenceFrames: 2,
        preRollFrames: 1,
        scoreFrame: (_) => probs[idx++],
        onReset: () => resets++,
      );

      final segments = vad.accept(_silence(16 * probs.length));
      expect(segments, hasLength(1));
      // 1 pre-roll + 3 speech (0.8, 0.4, 0.7) + 2 silence = 6 frames.
      expect(segments.single.length, 16 * 6);
      vad.reset();
      expect(resets, 1);
    });

    test(
      'caps adaptive noise floor so quiet speech does not silence later speech',
      () {
        final vad = VoiceActivityDetector(
          frameSize: 16,
          minSpeechFrames: 3,
          minSilenceFrames: 2,
          preRollFrames: 0,
        );

        // Background noise just below speechThreshold raises the adaptive
        // noise floor, then quiet speech below the raised threshold would
        // ratchet an uncapped floor upward until normal speech stops matching.
        expect(vad.accept(_tone(16 * 60, 0.014)), isEmpty);
        expect(vad.accept(_tone(16 * 60, 0.032)), isEmpty);
        expect(vad.accept(_tone(16 * 60, 0.045)), isEmpty);

        // Normal speech above maxNoiseFloor * noiseFloorRatio (0.05) still
        // triggers detection and emits a segment on pause.
        expect(vad.accept(_tone(16 * 4, 0.08)), isEmpty);
        final segments = vad.accept(_silence(16 * 2));
        expect(segments, hasLength(1));
        expect(segments.single.length, 16 * 6);
      },
    );
  });
}
