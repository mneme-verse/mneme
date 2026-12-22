import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/audio/pcm_rate_monitor.dart';

class _FakeStopwatch implements Stopwatch {
  Duration now = Duration.zero;
  var _running = false;

  @override
  void start() => _running = true;

  @override
  bool get isRunning => _running;

  @override
  Duration get elapsed => now;

  @override
  int get elapsedMicroseconds => now.inMicroseconds;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('PcmRateMonitor', () {
    test('reports nothing before the minimum window', () {
      final clock = _FakeStopwatch();
      final monitor = PcmRateMonitor(stopwatch: clock)..add(64000);
      clock.now = const Duration(seconds: 1);
      expect(monitor.effectiveSampleRate, isNull);
      expect(monitor.isMismatched, isFalse);
    });

    test('accepts a stream at the declared rate', () {
      final clock = _FakeStopwatch();
      final monitor = PcmRateMonitor(stopwatch: clock)..add(16000 * 2 * 4);
      clock.now = const Duration(seconds: 4);
      expect(monitor.effectiveSampleRate, closeTo(16000, 1));
      expect(monitor.isMismatched, isFalse);
    });

    test('flags a stream arriving at a different rate', () {
      final clock = _FakeStopwatch();
      final monitor = PcmRateMonitor(stopwatch: clock)..add(48000 * 2 * 4);
      clock.now = const Duration(seconds: 4);
      expect(monitor.effectiveSampleRate, closeTo(48000, 1));
      expect(monitor.isMismatched, isTrue);
    });
  });
}
