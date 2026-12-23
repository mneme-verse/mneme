/// Shared platform-independent configuration for native (Android/IO) and Web
/// recitation recognition engines so VAD timing, offline re-decoding caps,
/// beam settings, and `tinyasr` context payloads stay in sync.
library;

/// Shared Voice Activity Detection settings for 16 kHz mono float32 PCM.
class RecitationVadConfig {
  /// Creates a VAD configuration matching native `VoiceActivityDetector`
  /// defaults.
  const RecitationVadConfig({
    this.sampleRate = defaultSampleRate,
    this.frameSize = defaultFrameSize,
    this.speechThreshold = defaultSpeechThreshold,
    this.noiseFloorRatio = defaultNoiseFloorRatio,
    this.maxNoiseFloor = defaultMaxNoiseFloor,
    this.probThreshold = defaultProbThreshold,
    this.probNegThreshold = defaultProbNegThreshold,
    this.minSpeechFrames = defaultMinSpeechFrames,
    this.minSilenceFrames = defaultMinSilenceFrames,
    this.preRollFrames = defaultPreRollFrames,
    this.maxSpeechFrames = defaultMaxSpeechFrames,
    this.maxSpeechDurationSec = defaultMaxSpeechDurationSec,
  });

  /// Target PCM sample rate in Hz.
  static const int defaultSampleRate = 16000;

  /// Samples per analysis frame (512 samples = 32 ms at 16 kHz).
  static const int defaultFrameSize = 512;

  /// Minimum RMS energy to classify a frame as speech in energy mode.
  static const double defaultSpeechThreshold = 0.015;

  /// Multiplier over the adaptive background noise floor in energy mode.
  static const double defaultNoiseFloorRatio = 2.5;

  /// Upper bound for the adaptive background noise floor in energy mode.
  static const double defaultMaxNoiseFloor = 0.02;

  /// Speech probability at or above which idle audio enters speech (Silero).
  static const double defaultProbThreshold = 0.5;

  /// Speech probability below which active speech becomes silence (Silero).
  static const double defaultProbNegThreshold = 0.35;

  /// Minimum voiced frames before a segment is emitted (~256 ms).
  static const int defaultMinSpeechFrames = 8;

  /// Consecutive silent frames that end an active speech segment (~768 ms).
  static const int defaultMinSilenceFrames = 24;

  /// Leading frames prepended before speech onset (~384 ms).
  static const int defaultPreRollFrames = 12;

  /// Maximum frames in a single segment before forcing a split (~15 s).
  static const int defaultMaxSpeechFrames = 468;

  /// Maximum segment duration in seconds for Silero VAD.
  static const double defaultMaxSpeechDurationSec = 15;

  /// Default shared VAD configuration.
  static const RecitationVadConfig defaults = RecitationVadConfig();

  /// Target PCM sample rate in Hz.
  final int sampleRate;

  /// Samples per analysis frame.
  final int frameSize;

  /// Minimum RMS energy in energy mode.
  final double speechThreshold;

  /// Noise floor multiplier in energy mode.
  final double noiseFloorRatio;

  /// Noise floor cap in energy mode.
  final double maxNoiseFloor;

  /// Silero speech onset probability threshold.
  final double probThreshold;

  /// Silero speech offset probability threshold.
  final double probNegThreshold;

  /// Minimum voiced frames to emit a segment.
  final int minSpeechFrames;

  /// Consecutive silent frames to close a segment.
  final int minSilenceFrames;

  /// Leading pre-roll frames kept before speech onset.
  final int preRollFrames;

  /// Maximum frames per speech segment before forcing a split.
  final int maxSpeechFrames;

  /// Maximum duration per speech segment in seconds.
  final double maxSpeechDurationSec;

  /// Minimum speech duration in seconds derived from [minSpeechFrames].
  double get minSpeechDurationSec => minSpeechFrames * frameSize / sampleRate;

  /// Minimum silence duration in seconds derived from [minSilenceFrames].
  double get minSilenceDurationSec => minSilenceFrames * frameSize / sampleRate;

  /// Pre-roll duration in seconds derived from [preRollFrames].
  double get preRollDurationSec => preRollFrames * frameSize / sampleRate;

  /// Serializes this configuration for JS Web Workers.
  Map<String, Object> toJson() => {
    'sampleRate': sampleRate,
    'frameSize': frameSize,
    'speechThreshold': speechThreshold,
    'noiseFloorRatio': noiseFloorRatio,
    'maxNoiseFloor': maxNoiseFloor,
    'probThreshold': probThreshold,
    'probNegThreshold': probNegThreshold,
    'minSpeechFrames': minSpeechFrames,
    'minSilenceFrames': minSilenceFrames,
    'preRollFrames': preRollFrames,
    'maxSpeechFrames': maxSpeechFrames,
    'minSpeechDuration': minSpeechDurationSec,
    'minSilenceDuration': minSilenceDurationSec,
    'maxSpeechDuration': maxSpeechDurationSec,
  };
}

/// Shared offline decoding and pre-locate re-decoding settings.
class RecitationOfflineConfig {
  /// Creates an offline configuration matching native `TranscribeEngine` and
  /// GigaAM defaults.
  const RecitationOfflineConfig({
    this.maxUnboostedSegments = defaultMaxUnboostedSegments,
    this.maxUnboostedSamples = defaultMaxUnboostedSamples,
    this.beamSize = defaultBeamSize,
    this.hotwordsScore = defaultHotwordsScore,
  });

  /// Maximum pre-locate unboosted segments retained for one-shot re-decoding
  /// after vocabulary arrives (~45 s / < 3 MB RAM cap for O(1) memory).
  static const int defaultMaxUnboostedSegments = 3;

  /// Maximum total PCM samples retained across pre-locate unboosted segments.
  static const int defaultMaxUnboostedSamples = 45 * 16000;

  /// Default beam width for modified beam search hotword decoding.
  static const int defaultBeamSize = 4;

  /// Default hotwords boosting score for `sherpa-onnx` biasing.
  static const double defaultHotwordsScore = 1.5;

  /// Default shared offline configuration.
  static const RecitationOfflineConfig defaults = RecitationOfflineConfig();

  /// Maximum pre-locate unboosted segments retained.
  final int maxUnboostedSegments;

  /// Maximum pre-locate PCM samples retained.
  final int maxUnboostedSamples;

  /// Beam width for modified beam search.
  final int beamSize;

  /// Hotword boosting score.
  final double hotwordsScore;

  /// Serializes this configuration for JS Web Workers.
  Map<String, Object> toJson() => {
    'maxUnboostedSegments': maxUnboostedSegments,
    'maxUnboostedSamples': maxUnboostedSamples,
    'beamSize': beamSize,
    'hotwordsScore': hotwordsScore,
  };
}

/// Normalized context-biasing payload passed to
/// `tinyasr_session_set_context` on both Android and Web.
typedef TinyAsrContextPayload = ({
  String? title,
  String? description,
  String? caption,
  double score,
});

/// Helpers for [TinyAsrContextPayload].
extension TinyAsrContextPayloadX on TinyAsrContextPayload {
  /// Whether all text slots are empty.
  bool get isEmpty =>
      (title == null || title!.isEmpty) &&
      (description == null || description!.isEmpty) &&
      (caption == null || caption!.isEmpty);

  /// Serializes this payload for JS Web Workers.
  Map<String, Object?> toJson() => {
    'title': title,
    'description': description,
    'caption': caption,
    'score': score,
  };
}

String? _trimToNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Resolves raw recitation context and vocabulary into the canonical
/// [TinyAsrContextPayload] shared by Android and Web.
///
/// Explicit [title] or [text] always takes precedence over [vocabulary], and
/// `caption` is always `null`. When neither is present, non-empty trimmed
/// [vocabulary] terms are joined with spaces into `description`.
TinyAsrContextPayload resolveTinyAsrContext({
  String? title,
  String? text,
  List<String> vocabulary = const [],
  double score = 0,
}) {
  final cleanTitle = _trimToNull(title);
  final cleanText = _trimToNull(text);
  if (cleanTitle != null || cleanText != null) {
    return (
      title: cleanTitle,
      description: cleanText,
      caption: null,
      score: score,
    );
  }
  final cleanVocab = <String>[
    for (final term in vocabulary)
      if (term.trim().isNotEmpty) term.trim(),
  ];
  if (cleanVocab.isNotEmpty) {
    return (
      title: null,
      description: cleanVocab.join(' '),
      caption: null,
      score: score,
    );
  }
  return (title: null, description: null, caption: null, score: score);
}
