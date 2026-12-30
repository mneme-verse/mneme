import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/recitation_engine_config.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';

void main() {
  group('RecitationVadConfig', () {
    test('defaults match VoiceActivityDetector defaults and serialize', () {
      const cfg = RecitationVadConfig.defaults;
      final vad = VoiceActivityDetector();

      expect(cfg.sampleRate, 16000);
      expect(cfg.frameSize, vad.frameSize);
      expect(cfg.speechThreshold, vad.speechThreshold);
      expect(cfg.noiseFloorRatio, vad.noiseFloorRatio);
      expect(cfg.maxNoiseFloor, vad.maxNoiseFloor);
      expect(cfg.probThreshold, vad.probThreshold);
      expect(cfg.probNegThreshold, vad.probNegThreshold);
      expect(cfg.minSpeechFrames, vad.minSpeechFrames);
      expect(cfg.minSilenceFrames, vad.minSilenceFrames);
      expect(cfg.preRollFrames, vad.preRollFrames);
      expect(cfg.maxSpeechFrames, vad.maxSpeechFrames);
      expect(cfg.minSpeechDurationSec, closeTo(0.256, 1e-9));
      expect(cfg.minSilenceDurationSec, closeTo(0.768, 1e-9));
      expect(cfg.preRollDurationSec, closeTo(0.384, 1e-9));
      expect(cfg.maxSpeechDurationSec, 15);

      expect(cfg.toJson(), {
        'sampleRate': 16000,
        'frameSize': 512,
        'speechThreshold': 0.015,
        'noiseFloorRatio': 2.5,
        'maxNoiseFloor': 0.02,
        'probThreshold': 0.5,
        'probNegThreshold': 0.35,
        'minSpeechFrames': 8,
        'minSilenceFrames': 24,
        'preRollFrames': 12,
        'maxSpeechFrames': 468,
        'minSpeechDuration': closeTo(0.256, 1e-9),
        'minSilenceDuration': closeTo(0.768, 1e-9),
        'maxSpeechDuration': 15.0,
      });
    });
  });

  group('RecitationOfflineConfig', () {
    test('defaults serialize expected values', () {
      const cfg = RecitationOfflineConfig.defaults;
      expect(cfg.maxUnboostedSegments, 3);
      expect(cfg.maxUnboostedSamples, 45 * 16000);
      expect(cfg.beamSize, 4);
      expect(cfg.hotwordsScore, 0.8);
      expect(cfg.hotwordsWordScore, 0.8);
      expect(cfg.hotwordsPrepScore, 0.8);
      expect(cfg.hotwordsPhraseScore, 0.8);
      expect(cfg.toJson(), {
        'maxUnboostedSegments': 3,
        'maxUnboostedSamples': 720000,
        'beamSize': 4,
        'hotwordsScore': 0.8,
        'hotwordsWordScore': 0.8,
        'hotwordsPrepScore': 0.8,
        'hotwordsPhraseScore': 0.8,
      });
    });
  });
}
