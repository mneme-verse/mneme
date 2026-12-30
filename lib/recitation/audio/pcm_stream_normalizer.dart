import 'dart:collection';
import 'dart:typed_data';

/// Normalizes a live PCM16 stream to a fixed mono target sample rate.
///
/// Handles both platform-reported config adjustments (via
/// [updateDeclaredFormat]) and unreported or mid-stream hardware sample-rate
/// changes (detected by comparing received frame counts against wall-clock
/// time over a sliding window).
class PcmStreamNormalizer {
  /// Creates a normalizer outputting mono PCM16 at [targetSampleRate] Hz.
  PcmStreamNormalizer({
    this.targetSampleRate = 16000,
    int initialSampleRate = 16000,
    int initialNumChannels = 1,
    this.minWindow = const Duration(milliseconds: 500),
    this.windowDuration = const Duration(seconds: 2),
    this.maxChunkGap = const Duration(seconds: 1),
    this.minIntervals = 3,
    this.confirmationsRequired = 2,
    this.minConfirmationInterval = const Duration(milliseconds: 150),
    this.maxWindowJitterRatio = 2.5,
    this.declaredDeadband = 0.18,
    this.snapTolerance = 0.04,
    this.nonStandardChangeThreshold = 0.06,
    Stopwatch? stopwatch,
    this.onRateChanged,
  }) : _declaredSampleRate = initialSampleRate,
       _activeInputRate = initialSampleRate.toDouble(),
       _numChannels = initialNumChannels,
       _stopwatch = stopwatch ?? Stopwatch();

  static const _minPlausibleInstantRate = 3000.0;
  static const _maxPlausibleInstantRate = 200000.0;

  static const _standardRates = <int>[
    8000,
    11025,
    12000,
    16000,
    22050,
    24000,
    32000,
    44100,
    48000,
    64000,
    88200,
    96000,
  ];

  /// Output sample rate in hertz.
  final int targetSampleRate;

  /// Minimum time span required before trusting a rate estimate.
  final Duration minWindow;

  /// Maximum duration retained in the sliding rate-estimation window.
  final Duration windowDuration;

  /// Gap between chunks above which timing state resets (e.g. after a pause).
  final Duration maxChunkGap;

  /// Minimum number of timed chunk intervals required before updating rate.
  final int minIntervals;

  /// Consecutive agreeing rate estimates required to switch active rate.
  final int confirmationsRequired;

  /// Minimum wall-clock separation required between consecutive rate
  /// confirmations so queued chunk bursts cannot trigger a switch.
  final Duration minConfirmationInterval;

  /// Maximum allowed `maxInstantRate / minInstantRate` ratio across the active
  /// timing window before suppressing rate updates as stall/burst jitter.
  final double maxWindowJitterRatio;

  /// Relative deadband around [declaredSampleRate] to prevent jitter switching.
  final double declaredDeadband;

  /// Relative tolerance for snapping estimates to standard audio rates.
  final double snapTolerance;

  /// Relative delta required to treat a non-standard estimate as changed.
  final double nonStandardChangeThreshold;

  /// Called whenever [effectiveSampleRate] changes.
  final void Function(double effectiveSampleRate)? onRateChanged;

  final Stopwatch _stopwatch;
  final Queue<_RateSample> _window = Queue<_RateSample>();

  int _declaredSampleRate;
  double _activeInputRate;
  int _numChannels;

  Uint8List _carryover = Uint8List(0);

  int? _anchorTimestampUs;
  int? _lastTimestampUs;
  int _windowFrames = 0;

  double? _pendingRate;
  int _pendingConsecutive = 0;
  int? _pendingTimestampUs;

  int _prevSample = 0;
  bool _hasPrevSample = false;

  double _downAccum = 0;
  double _downWeight = 0;
  double _upPhase = 0;

  /// Sample rate declared by the recorder platform.
  int get declaredSampleRate => _declaredSampleRate;

  /// Interleaved channel count declared by the recorder platform.
  int get numChannels => _numChannels;

  /// Sample rate currently assumed for incoming frames.
  double get effectiveSampleRate => _activeInputRate;

  /// Updates the declared input format reported by the recorder platform.
  ///
  /// Invalid formats (`sampleRate <= 0` or `numChannels < 1`) are ignored.
  void updateDeclaredFormat({
    required int sampleRate,
    required int numChannels,
  }) {
    if (sampleRate <= 0 || numChannels < 1) return;
    if (numChannels != _numChannels) {
      _carryover = Uint8List(0);
    }
    _declaredSampleRate = sampleRate;
    _numChannels = numChannels;
    resetTiming();
    if (_activeInputRate != sampleRate.toDouble()) {
      _setActiveRate(sampleRate.toDouble());
    }
  }

  /// Clears sliding-window timing state without changing [effectiveSampleRate].
  void resetTiming() {
    _window.clear();
    _windowFrames = 0;
    _anchorTimestampUs = null;
    _lastTimestampUs = null;
    _pendingConsecutive = 0;
    _pendingRate = null;
    _pendingTimestampUs = null;
  }

  /// Normalizes one incoming little-endian PCM16 [chunk] to mono PCM16 at
  /// [targetSampleRate] Hz.
  Uint8List process(Uint8List chunk) {
    if (chunk.isEmpty) return Uint8List(0);

    final frameBytes = _numChannels * 2;
    final Uint8List bytes;
    if (_carryover.isEmpty) {
      bytes = chunk;
    } else {
      final combined = Uint8List(_carryover.length + chunk.length)
        ..setRange(0, _carryover.length, _carryover)
        ..setRange(_carryover.length, _carryover.length + chunk.length, chunk);
      bytes = combined;
    }

    final usableBytes = (bytes.length ~/ frameBytes) * frameBytes;
    if (usableBytes < bytes.length) {
      _carryover = Uint8List.fromList(bytes.sublist(usableBytes));
    } else {
      _carryover = Uint8List(0);
    }
    if (usableBytes == 0) return Uint8List(0);

    final aligned = usableBytes == bytes.length
        ? bytes
        : Uint8List.sublistView(bytes, 0, usableBytes);
    final frameCount = usableBytes ~/ frameBytes;
    _recordTiming(frameCount);

    if (_numChannels == 1 && _activeInputRate == targetSampleRate) {
      final data = ByteData.sublistView(aligned);
      _prevSample = data.getInt16(aligned.length - 2, Endian.little);
      _hasPrevSample = true;
      _downAccum = 0;
      _downWeight = 0;
      return aligned;
    }

    final mono = _extractMono(aligned, frameCount);
    final ratio = _activeInputRate / targetSampleRate;
    if (ratio == 1) {
      _prevSample = mono.last;
      _hasPrevSample = true;
      return _encodePcm16(mono);
    }

    final resampled = ratio > 1
        ? _downsample(mono, ratio)
        : _upsample(mono, ratio);
    return _encodePcm16(resampled);
  }

  Int16List _extractMono(Uint8List aligned, int frameCount) {
    final data = ByteData.sublistView(aligned);
    final mono = Int16List(frameCount);
    if (_numChannels == 1) {
      for (var i = 0; i < frameCount; i++) {
        mono[i] = data.getInt16(i * 2, Endian.little);
      }
      return mono;
    }
    final frameBytes = _numChannels * 2;
    for (var i = 0; i < frameCount; i++) {
      var sum = 0;
      final base = i * frameBytes;
      for (var ch = 0; ch < _numChannels; ch++) {
        sum += data.getInt16(base + ch * 2, Endian.little);
      }
      mono[i] = (sum / _numChannels).round();
    }
    return mono;
  }

  List<int> _downsample(Int16List mono, double ratio) {
    final out = <int>[];
    for (final s in mono) {
      _prevSample = s;
      _hasPrevSample = true;
      var sampleLeft = 1.0;
      while (sampleLeft > 0) {
        final need = ratio - _downWeight;
        final take = sampleLeft < need ? sampleLeft : need;
        _downAccum += s * take;
        _downWeight += take;
        sampleLeft -= take;
        if (_downWeight >= ratio - 1e-9) {
          out.add((_downAccum / _downWeight).round().clamp(-32768, 32767));
          _downAccum = 0;
          _downWeight = 0;
        }
      }
    }
    return out;
  }

  List<int> _upsample(Int16List mono, double ratio) {
    final out = <int>[];
    for (final s in mono) {
      if (!_hasPrevSample) {
        _prevSample = s;
        _hasPrevSample = true;
        out.add(s);
        _upPhase = ratio;
        continue;
      }
      while (_upPhase < 1) {
        final interpolated = _prevSample + (s - _prevSample) * _upPhase;
        out.add(interpolated.round().clamp(-32768, 32767));
        _upPhase += ratio;
      }
      _upPhase -= 1;
      _prevSample = s;
    }
    return out;
  }

  Uint8List _encodePcm16(List<int> samples) {
    final out = Uint8List(samples.length * 2);
    final data = ByteData.sublistView(out);
    for (var i = 0; i < samples.length; i++) {
      data.setInt16(i * 2, samples[i], Endian.little);
    }
    return out;
  }

  void _recordTiming(int frameCount) {
    if (!_stopwatch.isRunning) _stopwatch.start();
    final nowUs = _stopwatch.elapsedMicroseconds;
    if (_anchorTimestampUs == null) {
      _anchorTimestampUs = nowUs;
      _lastTimestampUs = nowUs;
      return;
    }
    final dtUs = nowUs - _lastTimestampUs!;
    if (dtUs <= 0 || dtUs > maxChunkGap.inMicroseconds) {
      resetTiming();
      _anchorTimestampUs = nowUs;
      _lastTimestampUs = nowUs;
      return;
    }
    final instantRate = frameCount * 1e6 / dtUs;
    if (instantRate < _minPlausibleInstantRate ||
        instantRate > _maxPlausibleInstantRate) {
      resetTiming();
      _anchorTimestampUs = nowUs;
      _lastTimestampUs = nowUs;
      return;
    }

    _window.addLast(
      _RateSample(
        timestampUs: nowUs,
        frames: frameCount,
        instantRate: instantRate,
      ),
    );
    _windowFrames += frameCount;
    _lastTimestampUs = nowUs;

    final maxWindowUs = windowDuration.inMicroseconds;
    final minWindowUs = minWindow.inMicroseconds;
    while (_window.length > minIntervals &&
        nowUs - _anchorTimestampUs! > maxWindowUs &&
        nowUs - _window.first.timestampUs >= minWindowUs) {
      final dropped = _window.removeFirst();
      _anchorTimestampUs = dropped.timestampUs;
      _windowFrames -= dropped.frames;
    }

    final spanUs = nowUs - _anchorTimestampUs!;
    if (spanUs >= minWindowUs && _window.length >= minIntervals) {
      var minRate = _window.first.instantRate;
      var maxRate = minRate;
      for (final sample in _window.skip(1)) {
        final rate = sample.instantRate;
        if (rate < minRate) minRate = rate;
        if (rate > maxRate) maxRate = rate;
      }
      if (maxRate > minRate * maxWindowJitterRatio) {
        _pendingConsecutive = 0;
        _pendingRate = null;
        _pendingTimestampUs = null;
        return;
      }
      _maybeUpdateRate(_windowFrames * 1e6 / spanUs, nowUs);
    }
  }

  (double, bool) _selectTargetRate(double measuredRate) {
    final clamped = measuredRate.clamp(4000.0, 192000.0);
    if ((clamped / _declaredSampleRate - 1).abs() <= declaredDeadband) {
      return (_declaredSampleRate.toDouble(), true);
    }
    var nearest = _standardRates.first;
    var bestError = (clamped / nearest - 1).abs();
    for (final rate in _standardRates.skip(1)) {
      final error = (clamped / rate - 1).abs();
      if (error < bestError) {
        bestError = error;
        nearest = rate;
      }
    }
    if (bestError <= snapTolerance) {
      return (nearest.toDouble(), true);
    }
    return (clamped, false);
  }

  void _maybeUpdateRate(double measuredRate, int nowUs) {
    final (candidate, snapped) = _selectTargetRate(measuredRate);
    final differs = snapped
        ? candidate != _activeInputRate
        : (candidate / _activeInputRate - 1).abs() > nonStandardChangeThreshold;
    if (!differs) {
      _pendingConsecutive = 0;
      _pendingRate = null;
      _pendingTimestampUs = null;
      return;
    }
    final pending = _pendingRate;
    if (pending != null &&
        (candidate / pending - 1).abs() <= nonStandardChangeThreshold) {
      if (nowUs - _pendingTimestampUs! <
          minConfirmationInterval.inMicroseconds) {
        return;
      }
      _pendingConsecutive++;
      _pendingTimestampUs = nowUs;
    } else {
      _pendingRate = candidate;
      _pendingConsecutive = 1;
      _pendingTimestampUs = nowUs;
    }
    if (_pendingConsecutive >= confirmationsRequired) {
      _pendingConsecutive = 0;
      _pendingRate = null;
      _pendingTimestampUs = null;
      _setActiveRate(candidate);
    }
  }

  void _setActiveRate(double newRate) {
    _activeInputRate = newRate;
    final ratio = _activeInputRate / targetSampleRate;
    if (ratio <= 1 || _downWeight >= ratio) {
      _downAccum = 0;
      _downWeight = 0;
    }
    if (ratio < 1) {
      _upPhase = ratio;
    }
    onRateChanged?.call(_activeInputRate);
  }
}

class _RateSample {
  const _RateSample({
    required this.timestampUs,
    required this.frames,
    required this.instantRate,
  });

  final int timestampUs;
  final int frames;
  final double instantRate;
}
