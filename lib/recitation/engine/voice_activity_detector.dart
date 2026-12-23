import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mneme/recitation/engine/recitation_engine_config.dart';

/// Voice Activity Detector for 16 kHz mono float32 PCM.
///
/// Segments continuous microphone audio into speech utterances separated by
/// natural pauses so offline-only native models (such as GigaAM v4) can
/// transcribe stanza-by-stanza in the background and skip silence.
///
/// When `scoreFrame` is provided (e.g. backed by native Silero VAD v6.2 from
/// `transcribe.cpp`), frame classification uses neural speech probabilities
/// with Silero hysteresis ([probThreshold] / [probNegThreshold]). Otherwise
/// falls back to adaptive RMS energy detection.
class VoiceActivityDetector {
  /// Creates a VAD configured for 16 kHz mono float32 PCM.
  VoiceActivityDetector({
    this.frameSize = RecitationVadConfig.defaultFrameSize,
    this.speechThreshold = RecitationVadConfig.defaultSpeechThreshold,
    this.noiseFloorRatio = RecitationVadConfig.defaultNoiseFloorRatio,
    this.maxNoiseFloor = RecitationVadConfig.defaultMaxNoiseFloor,
    this.probThreshold = RecitationVadConfig.defaultProbThreshold,
    this.probNegThreshold = RecitationVadConfig.defaultProbNegThreshold,
    this.minSpeechFrames = RecitationVadConfig.defaultMinSpeechFrames,
    this.minSilenceFrames = RecitationVadConfig.defaultMinSilenceFrames,
    this.preRollFrames = RecitationVadConfig.defaultPreRollFrames,
    this.maxSpeechFrames = RecitationVadConfig.defaultMaxSpeechFrames,
    this._scoreFrame,
    this._onReset,
  });

  /// Samples per analysis frame (512 samples = 32 ms at 16 kHz).
  final int frameSize;

  /// Minimum RMS energy required to classify a frame as speech in energy mode.
  final double speechThreshold;

  /// Multiplier over the adaptive background noise floor in energy mode.
  final double noiseFloorRatio;

  /// Upper bound for the adaptive background noise floor in energy mode so
  /// quiet speech cannot ratchet the threshold above normal voice levels.
  final double maxNoiseFloor;

  /// Speech probability at or above which idle audio enters speech (Silero).
  final double probThreshold;

  /// Speech probability below which active speech becomes silence (Silero).
  final double probNegThreshold;

  /// Minimum voiced frames before a segment is emitted (~256 ms).
  final int minSpeechFrames;

  /// Consecutive silent frames that end an active speech segment (~768 ms).
  final int minSilenceFrames;

  /// Leading frames prepended before speech onset so quiet initial consonants
  /// stay intact (~384 ms).
  final int preRollFrames;

  /// Maximum frames in a single segment before forcing a split (~15 s).
  final int maxSpeechFrames;

  final double Function(Float32List frame)? _scoreFrame;
  final void Function()? _onReset;

  final List<double> _pendingSamples = [];
  final ListQueue<Float32List> _preRoll = ListQueue<Float32List>();
  final List<Float32List> _activeFrames = [];

  var _inSpeech = false;
  var _voicedFrames = 0;
  var _silentFrames = 0;
  var _processedFrames = 0;
  var _emittedAny = false;
  var _noiseFloor = 0.002;

  /// Feeds normalized float32 PCM samples and returns any completed speech
  /// segments ready for transcription.
  List<Float32List> accept(Float32List samples) {
    if (samples.isEmpty) return const [];
    _pendingSamples.addAll(samples);

    final completed = <Float32List>[];
    var offset = 0;
    while (_pendingSamples.length - offset >= frameSize) {
      final frame = Float32List(frameSize);
      for (var i = 0; i < frameSize; i++) {
        frame[i] = _pendingSamples[offset + i];
      }
      offset += frameSize;
      _processedFrames++;
      final segment = _processFrame(frame);
      if (segment != null) completed.add(segment);
    }
    if (offset > 0) {
      _pendingSamples.removeRange(0, offset);
    }
    return completed;
  }

  /// Flushes any in-progress speech segment (or short non-zero tail when no
  /// full VAD frame has been analyzed yet) and resets internal state.
  Float32List? flush() {
    Float32List? segment;
    if (_inSpeech) {
      if (_pendingSamples.isNotEmpty) {
        _activeFrames.add(Float32List.fromList(_pendingSamples));
      }
      if (_voicedFrames >= minSpeechFrames || !_emittedAny) {
        segment = _concatFrames(_activeFrames);
        _emittedAny = true;
      }
    } else if (!_emittedAny &&
        _processedFrames == 0 &&
        _pendingSamples.isNotEmpty) {
      final tail = Float32List.fromList(_pendingSamples);
      if (_rms(tail) > 0) {
        segment = tail;
        _emittedAny = true;
      }
    }
    reset();
    return segment;
  }

  /// Clears buffered audio and resets speech detection state for a new take.
  void reset() {
    _pendingSamples.clear();
    _preRoll.clear();
    _activeFrames.clear();
    _inSpeech = false;
    _voicedFrames = 0;
    _silentFrames = 0;
    _processedFrames = 0;
    _emittedAny = false;
    _noiseFloor = 0.002;
    _onReset?.call();
  }

  Float32List? _processFrame(Float32List frame) {
    final scorer = _scoreFrame;
    final bool isSpeech;
    if (scorer != null) {
      final prob = scorer(frame);
      isSpeech = _inSpeech ? prob >= probNegThreshold : prob >= probThreshold;
    } else {
      final energy = _rms(frame);
      final threshold = math.max(
        speechThreshold,
        _noiseFloor * noiseFloorRatio,
      );
      isSpeech = energy >= threshold;
      if (!_inSpeech && !isSpeech) {
        // Track steady background noise slowly when idle, capped so quiet
        // speech cannot ratchet the threshold above normal voice levels.
        final clamped = math.min(energy, maxNoiseFloor);
        _noiseFloor = _noiseFloor * 0.95 + clamped * 0.05;
      }
    }

    if (!_inSpeech) {
      if (isSpeech) {
        _inSpeech = true;
        _voicedFrames = 1;
        _silentFrames = 0;
        _activeFrames
          ..addAll(_preRoll)
          ..add(frame);
        _preRoll.clear();
      } else {
        _preRoll.addLast(frame);
        while (_preRoll.length > preRollFrames) {
          _preRoll.removeFirst();
        }
      }
      return null;
    }

    _activeFrames.add(frame);
    if (isSpeech) {
      _voicedFrames++;
      _silentFrames = 0;
    } else {
      _silentFrames++;
    }

    final pauseReached = _silentFrames >= minSilenceFrames;
    final limitReached = _activeFrames.length >= maxSpeechFrames;
    if (!pauseReached && !limitReached) return null;

    Float32List? segment;
    if (_voicedFrames >= minSpeechFrames) {
      segment = _concatFrames(_activeFrames);
      _emittedAny = true;
    }
    _activeFrames.clear();
    _inSpeech = false;
    _voicedFrames = 0;
    _silentFrames = 0;
    return segment;
  }

  static Float32List _concatFrames(List<Float32List> frames) {
    var total = 0;
    for (final frame in frames) {
      total += frame.length;
    }
    final out = Float32List(total);
    var offset = 0;
    for (final frame in frames) {
      out.setAll(offset, frame);
      offset += frame.length;
    }
    return out;
  }

  static double _rms(Float32List samples) {
    var sum = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      sum += s * s;
    }
    return math.sqrt(sum / samples.length);
  }
}
