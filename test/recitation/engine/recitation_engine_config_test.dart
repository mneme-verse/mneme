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
      expect(cfg.hotwordsScore, 1.5);
      expect(cfg.toJson(), {
        'maxUnboostedSegments': 3,
        'maxUnboostedSamples': 720000,
        'beamSize': 4,
        'hotwordsScore': 1.5,
      });
    });
  });

  group('resolveTinyAsrContext', () {
    test('prefers explicit title and text over vocabulary', () {
      final payload = resolveTinyAsrContext(
        title: '  Бородино  ',
        text: '  Скажи-ка, дядя  ',
        vocabulary: const ['ignored', 'words'],
        score: 1.5,
      );
      expect(payload.isEmpty, isFalse);
      expect(payload.title, 'Бородино');
      expect(payload.description, 'Скажи-ка, дядя');
      expect(payload.caption, isNull);
      expect(payload.score, 1.5);
      expect(payload.toJson(), {
        'title': 'Бородино',
        'description': 'Скажи-ка, дядя',
        'caption': null,
        'score': 1.5,
      });
    });

    test('supports title-only and text-only explicit context', () {
      final titleOnly = resolveTinyAsrContext(title: 'Title', text: '   ');
      expect(titleOnly.title, 'Title');
      expect(titleOnly.description, isNull);
      expect(titleOnly.caption, isNull);

      final textOnly = resolveTinyAsrContext(title: '  ', text: 'Line one');
      expect(textOnly.title, isNull);
      expect(textOnly.description, 'Line one');
      expect(textOnly.caption, isNull);
    });

    test(
      'falls back to space-joined vocabulary when explicit context empty',
      () {
        final payload = resolveTinyAsrContext(
          title: '  ',
          text: '',
          vocabulary: const ['  чудное ', '', '  мгновенье', '   '],
        );
        expect(payload.isEmpty, isFalse);
        expect(payload.title, isNull);
        expect(payload.description, 'чудное мгновенье');
        expect(payload.caption, isNull);
        expect(payload.score, 0);
      },
    );

    test(
      'returns empty payload when nothing provided and supports equality',
      () {
        final empty1 = resolveTinyAsrContext(vocabulary: const [' ', '']);
        const TinyAsrContextPayload empty2 = (
          title: null,
          description: null,
          caption: null,
          score: 0.0,
        );
        expect(empty1.isEmpty, isTrue);
        expect(empty1, equals(empty2));
        expect(empty1.hashCode, equals(empty2.hashCode));
        expect(
          resolveTinyAsrContext(title: 'A'),
          isNot(equals(resolveTinyAsrContext(title: 'B'))),
        );
        const TinyAsrContextPayload withCaption = (
          title: null,
          description: null,
          caption: 'cap',
          score: 0.0,
        );
        expect(withCaption.isEmpty, isFalse);
      },
    );
  });
}
