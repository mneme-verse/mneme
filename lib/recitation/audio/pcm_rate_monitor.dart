/// Measures the effective sample rate of a live PCM16 mono stream.
///
/// A microphone stream that is labelled 16 kHz but actually arrives at a
/// different rate sounds slow and low-pitched (or fast and high) when played
/// back and is transcribed poorly. Comparing received bytes against wall-clock
/// time exposes such a mismatch.
class PcmRateMonitor {
  /// Creates a monitor for a stream declared as [expectedSampleRate] Hz.
  PcmRateMonitor({
    this.expectedSampleRate = 16000,
    this.minWindow = const Duration(seconds: 3),
    this.tolerance = 0.15,
    Stopwatch? stopwatch,
  }) : _stopwatch = stopwatch ?? Stopwatch();

  /// Declared sample rate in hertz.
  final int expectedSampleRate;

  /// Minimum observation time before an estimate is trusted.
  final Duration minWindow;

  /// Allowed relative deviation from [expectedSampleRate].
  final double tolerance;

  final Stopwatch _stopwatch;
  var _bytes = 0;

  /// Records a received PCM16 chunk.
  void add(int byteLength) {
    if (!_stopwatch.isRunning) _stopwatch.start();
    _bytes += byteLength;
  }

  /// Effective rate in hertz, or `null` until [minWindow] has elapsed.
  double? get effectiveSampleRate {
    if (_stopwatch.elapsed < minWindow) return null;
    final seconds = _stopwatch.elapsedMicroseconds / 1e6;
    return _bytes / 2 / seconds;
  }

  /// Whether the measured rate deviates from the declared one by more than
  /// [tolerance]. `false` while there is not enough data.
  bool get isMismatched {
    final rate = effectiveSampleRate;
    if (rate == null) return false;
    return (rate / expectedSampleRate - 1).abs() > tolerance;
  }
}
