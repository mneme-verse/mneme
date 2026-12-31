import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/audio/pcm_stream_normalizer.dart';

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

Uint8List _encodePcm16(List<int> samples) {
  final out = Uint8List(samples.length * 2);
  final data = ByteData.sublistView(out);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(i * 2, samples[i], Endian.little);
  }
  return out;
}

List<int> _decodePcm16(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final out = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    out.add(data.getInt16(i, Endian.little));
  }
  return out;
}

List<int> _sineWave({
  required int sampleRate,
  required double frequency,
  required int frameCount,
  double amplitude = 16000,
}) {
  return List<int>.generate(
    frameCount,
    (i) => (math.sin(2 * math.pi * frequency * i / sampleRate) * amplitude)
        .round(),
  );
}

double _estimateFrequency(List<int> samples, int sampleRate) {
  var crossings = 0;
  for (var i = 1; i < samples.length; i++) {
    if (samples[i - 1] <= 0 && samples[i] > 0) {
      crossings++;
    }
  }
  final durationSeconds = samples.length / sampleRate;
  return crossings / durationSeconds;
}

void _feedTimedChunks({
  required PcmStreamNormalizer normalizer,
  required _FakeStopwatch clock,
  required int chunkFrames,
  required Duration chunkInterval,
  required int count,
  int value = 1000,
  List<int> Function(int index)? samplesBuilder,
  List<Uint8List>? outputs,
}) {
  for (var i = 0; i < count; i++) {
    clock.now += chunkInterval;
    final samples = samplesBuilder != null
        ? samplesBuilder(i)
        : List<int>.filled(chunkFrames, value);
    final out = normalizer.process(_encodePcm16(samples));
    outputs?.add(out);
  }
}

void main() {
  group('PcmStreamNormalizer', () {
    test('returns empty bytes for empty input', () {
      final normalizer = PcmStreamNormalizer();
      expect(normalizer.process(Uint8List(0)), isEmpty);
      expect(normalizer.declaredSampleRate, 16000);
      expect(normalizer.numChannels, 1);
      expect(normalizer.effectiveSampleRate, 16000);
    });

    test('passes through 16 kHz mono bit-exact with odd-byte carryover', () {
      final normalizer = PcmStreamNormalizer();
      final samples = [0, 1234, -5678, 32767, -32768];
      final raw = _encodePcm16(samples);

      // Single byte cannot complete a frame yet.
      expect(normalizer.process(Uint8List.sublistView(raw, 0, 1)), isEmpty);
      // Completing the first sample plus leaving one trailing byte.
      final part1 = normalizer.process(Uint8List.sublistView(raw, 1, 5));
      expect(_decodePcm16(part1), [0, 1234]);
      // Remaining bytes finish the stream.
      final part2 = normalizer.process(Uint8List.sublistView(raw, 5));
      expect(_decodePcm16(part2), [-5678, 32767, -32768]);
    });

    test('handles updateDeclaredFormat validation and stereo downmix', () {
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(onRateChanged: rateChanges.add)
        ..updateDeclaredFormat(sampleRate: 0, numChannels: 1)
        ..updateDeclaredFormat(sampleRate: 16000, numChannels: 0);
      expect(normalizer.declaredSampleRate, 16000);
      expect(normalizer.numChannels, 1);

      // Seed an odd-byte carryover that must be discarded on channel change.
      normalizer
        ..process(Uint8List.fromList([0x42]))
        ..updateDeclaredFormat(sampleRate: 16000, numChannels: 2);
      expect(normalizer.numChannels, 2);
      expect(rateChanges, isEmpty);

      // Stereo frame: (1000, 3000) -> 2000; (-1000, 1000) -> 0.
      final stereo = _encodePcm16([1000, 3000, -1000, 1000, 4000, 6000]);
      // Split mid-frame to verify stereo carryover alignment.
      final first = normalizer.process(Uint8List.sublistView(stereo, 0, 6));
      final second = normalizer.process(Uint8List.sublistView(stereo, 6));
      expect(_decodePcm16(first), [2000]);
      expect(_decodePcm16(second), [0, 5000]);

      // Updating sampleRate switches active rate and triggers callback.
      normalizer.updateDeclaredFormat(sampleRate: 48000, numChannels: 2);
      expect(normalizer.declaredSampleRate, 48000);
      expect(normalizer.effectiveSampleRate, 48000);
      expect(rateChanges, [48000]);
    });

    test('downsamples 48 kHz mono and stereo to 16 kHz preserving pitch', () {
      const srcRate = 48000;
      const frames = 4800; // 100 ms
      final sine = _sineWave(
        sampleRate: srcRate,
        frequency: 440,
        frameCount: frames,
      );

      final monoNormalizer = PcmStreamNormalizer(initialSampleRate: srcRate);
      final wholeOut = _decodePcm16(monoNormalizer.process(_encodePcm16(sine)));
      expect(wholeOut.length, 1600);
      expect(_estimateFrequency(wholeOut, 16000), closeTo(440, 15));

      // Chunk-size invariance.
      final chunkedNormalizer = PcmStreamNormalizer(initialSampleRate: srcRate);
      final chunkedOut = <int>[];
      final encoded = _encodePcm16(sine);
      const chunkBytes = 142; // intentionally not a multiple of 6 bytes.
      for (var i = 0; i < encoded.length; i += chunkBytes) {
        final end = math.min(i + chunkBytes, encoded.length);
        chunkedOut.addAll(
          _decodePcm16(
            chunkedNormalizer.process(Uint8List.sublistView(encoded, i, end)),
          ),
        );
      }
      expect(chunkedOut, wholeOut);

      // Stereo 48 kHz -> mono 16 kHz.
      final stereoSamples = <int>[];
      for (final s in sine) {
        stereoSamples
          ..add(s)
          ..add(s);
      }
      final stereoNormalizer = PcmStreamNormalizer(
        initialSampleRate: srcRate,
        initialNumChannels: 2,
      );
      final stereoOut = _decodePcm16(
        stereoNormalizer.process(_encodePcm16(stereoSamples)),
      );
      expect(stereoOut.length, 1600);
      expect(_estimateFrequency(stereoOut, 16000), closeTo(440, 15));
    });

    test('downsamples fractional 44.1 kHz to 16 kHz preserving pitch', () {
      const srcRate = 44100;
      const frames = 44100; // 1 s
      final sine = _sineWave(
        sampleRate: srcRate,
        frequency: 440,
        frameCount: frames,
      );
      final normalizer = PcmStreamNormalizer(initialSampleRate: srcRate);
      final out = _decodePcm16(normalizer.process(_encodePcm16(sine)));
      expect(out.length, closeTo(16000, 2));
      expect(_estimateFrequency(out, 16000), closeTo(440, 5));
    });

    test('upsamples 8 kHz to 16 kHz with exact linear interpolation', () {
      final normalizer = PcmStreamNormalizer(initialSampleRate: 8000);
      final out1 = _decodePcm16(
        normalizer.process(_encodePcm16([0, 1000, 2000])),
      );
      final out2 = _decodePcm16(normalizer.process(_encodePcm16([1000, 0])));
      expect(out1, [0, 500, 1000, 1500]);
      expect(out2, [2000, 1500, 1000, 500]);

      // Frequency preservation on a 1 s 440 Hz tone.
      final sine = _sineWave(
        sampleRate: 8000,
        frequency: 440,
        frameCount: 8000,
      );
      final toneNormalizer = PcmStreamNormalizer(initialSampleRate: 8000);
      final toneOut = _decodePcm16(
        toneNormalizer.process(_encodePcm16(sine)),
      );
      expect(toneOut.length, 15998);
      expect(_estimateFrequency(toneOut, 16000), closeTo(440, 5));
    });

    test('ignores ±10% jitter around declared 16 kHz stream', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );
      // Alternate +10% and -10% frame counts at 200 ms intervals.
      for (var i = 0; i < 12; i++) {
        clock.now += const Duration(milliseconds: 200);
        final frames = i.isEven ? 3520 : 2880;
        final samples = List<int>.filled(frames, 123);
        final out = normalizer.process(_encodePcm16(samples));
        expect(out.length, frames * 2);
      }
      expect(normalizer.effectiveSampleRate, 16000);
      expect(rateChanges, isEmpty);
    });

    test('detects unreported 48 kHz stream and switches to 16 kHz output', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      // Anchor + 5 timed chunks of 200 ms each at 48 kHz (9600 frames/chunk).
      final outputs = <Uint8List>[];
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
        outputs: outputs,
      );

      expect(rateChanges, [48000]);
      expect(normalizer.effectiveSampleRate, 48000);
      // Once locked at 48 kHz, a 9600-frame chunk outputs 3200 frames (6400 B).
      expect(outputs.last.length, 3200 * 2);
    });

    test('detects unreported stereo 16 kHz as 32 kHz and averages L+R', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      final outputs = <Uint8List>[];
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 6400, // 3200 L/R pairs per 200 ms
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
        samplesBuilder: (_) {
          final pair = <int>[];
          for (var i = 0; i < 3200; i++) {
            pair
              ..add(1000)
              ..add(3000);
          }
          return pair;
        },
        outputs: outputs,
      );

      expect(rateChanges, [32000]);
      final decoded = _decodePcm16(outputs.last);
      expect(decoded.length, 3200);
      expect(decoded.every((s) => s == 2000), isTrue);
    });

    test('detects unreported 8 kHz stream and upsamples to 16 kHz', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      final outputs = <Uint8List>[];
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 1600, // 200 ms at 8 kHz
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
        outputs: outputs,
      );

      expect(rateChanges, [8000]);
      expect(normalizer.effectiveSampleRate, 8000);
      expect(outputs.last.length, 3200 * 2);
    });

    test('locks to non-standard rate and adapts only when shift > 6%', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      // 20,000 Hz is outside ±18% of 16 kHz and outside ±4% of 22,050 Hz.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 4000, // 200 ms at 20 kHz
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
      );
      expect(rateChanges, hasLength(1));
      expect(rateChanges.first, closeTo(20000, 1));

      // Small shift (20,500 Hz, +2.5% <= 6%) must not retrigger.
      normalizer.resetTiming();
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 4100,
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
      );
      expect(rateChanges, hasLength(1));

      // Large shift (28,000 Hz, +40% > 6%) must adapt.
      normalizer.resetTiming();
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 5600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
      );
      expect(rateChanges, hasLength(2));
      expect(rateChanges.last, closeTo(28000, 1));
    });

    test('trims sliding window over 2 s and recovers 16 -> 48 -> 16 kHz', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      // Lock onto 48 kHz.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 6,
      );
      expect(rateChanges, [48000]);

      // Switch back to 16 kHz long enough to trim old 48 kHz samples.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 3200,
        chunkInterval: const Duration(milliseconds: 200),
        count: 18,
      );
      expect(rateChanges.first, 48000);
      expect(rateChanges.last, 16000);
      expect(normalizer.effectiveSampleRate, 16000);
    });

    test('resets downsample accumulator when ratio drops below weight', () {
      final clock = _FakeStopwatch();
      // 2 frames at 48 kHz (ratio = 3.0) leaves _downWeight == 2.0.
      // Switching to 24 kHz (ratio = 1.5 <= 2.0) must reset _downWeight.
      final normalizer =
          PcmStreamNormalizer(
              initialSampleRate: 48000,
              stopwatch: clock,
            )
            ..process(_encodePcm16([1000, 2000]))
            ..updateDeclaredFormat(sampleRate: 24000, numChannels: 1);
      final out = _decodePcm16(
        normalizer.process(_encodePcm16([3000, 3000, 3000])),
      );
      expect(out, [3000, 3000]);
    });

    test('requires consecutive agreeing estimates to switch rate', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );

      // Anchor + two 200 ms chunks at 48 kHz (400 ms < minWindow).
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 3,
      );
      // Third chunk hits 600 ms -> first candidate 48 kHz (pending = 1).
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 1,
      );
      expect(rateChanges, isEmpty);

      // Next chunk produces a disagreeing candidate (~28.8 kHz) — resets
      // pending rate to the new candidate (still count = 1).
      clock.now += const Duration(milliseconds: 400);
      normalizer.process(_encodePcm16([0]));
      expect(rateChanges, isEmpty);

      // Reset timing and confirm a large gap resets pending count.
      normalizer.resetTiming();
      // Anchor + 3 timed chunks (600 ms) -> pending = 1 for 48 kHz.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 4,
      );
      clock.now += const Duration(seconds: 2);
      normalizer.process(_encodePcm16(List<int>.filled(3200, 0)));
      expect(rateChanges, isEmpty);
      expect(normalizer.effectiveSampleRate, 16000);
    });

    test('ignores periodic UI stalls followed by queued chunk bursts', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );
      final chunk = _encodePcm16(List<int>.generate(1600, (i) => i % 500));

      // Anchor chunk.
      normalizer.process(chunk);
      for (var round = 0; round < 6; round++) {
        // Stall of 600 ms (instantRate ~2,667 Hz < 3,000 Hz).
        clock.now += const Duration(milliseconds: 600);
        final afterStall = normalizer.process(chunk);
        expect(afterStall, chunk);
        // Queued burst draining 2 ms apart (instantRate ~800 kHz > 200 kHz).
        for (var b = 0; b < 4; b++) {
          clock.now += const Duration(milliseconds: 2);
          final burstOut = normalizer.process(chunk);
          expect(burstOut, chunk);
        }
      }
      expect(normalizer.effectiveSampleRate, 16000);
      expect(rateChanges, isEmpty);
    });

    test(
      'rejects moderate stall-and-burst jitter via maxWindowJitterRatio',
      () {
        final clock = _FakeStopwatch();
        final rateChanges = <double>[];
        final normalizer = PcmStreamNormalizer(
          stopwatch: clock,
          onRateChanged: rateChanges.add,
        );
        // 3200 frames in 400 ms = 8,000 Hz; 3200 frames in 80 ms = 40,000 Hz.
        // Both are inside [3000, 200000] Hz, but ratio is 5.0 > 2.5.
        final chunk = _encodePcm16(List<int>.filled(3200, 42));
        normalizer.process(chunk);
        for (var i = 0; i < 6; i++) {
          clock.now += Duration(milliseconds: i.isEven ? 400 : 80);
          expect(normalizer.process(chunk), chunk);
        }
        expect(normalizer.effectiveSampleRate, 16000);
        expect(rateChanges, isEmpty);
      },
    );

    test('requires minConfirmationInterval between agreeing confirmations', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );
      // Reach 600 ms window at 48 kHz -> pending = 1.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 4,
      );
      expect(rateChanges, isEmpty);

      // Chunk arriving 80 ms later at 48 kHz (3840 frames) still cannot
      // confirm because 80 ms < 150 ms minConfirmationInterval.
      clock.now += const Duration(milliseconds: 80);
      normalizer.process(_encodePcm16(List<int>.filled(3840, 0)));
      expect(rateChanges, isEmpty);

      // After another 100 ms (total 180 ms >= 150 ms), confirmation completes.
      clock.now += const Duration(milliseconds: 100);
      normalizer.process(_encodePcm16(List<int>.filled(4800, 0)));
      expect(rateChanges, [48000]);
    });

    test('resets pending candidate when a valid disagreeing rate arrives', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        minWindow: const Duration(milliseconds: 300),
        windowDuration: const Duration(milliseconds: 600),
        minIntervals: 2,
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );
      // Anchor + two 200 ms chunks at 48 kHz -> pending = 48 kHz (count = 1).
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 9600,
        chunkInterval: const Duration(milliseconds: 200),
        count: 3,
      );
      expect(rateChanges, isEmpty);

      // Shift to 24 kHz cadence with consistent instant rates so the window
      // trims onto 24 kHz without violating maxWindowJitterRatio.
      _feedTimedChunks(
        normalizer: normalizer,
        clock: clock,
        chunkFrames: 4800,
        chunkInterval: const Duration(milliseconds: 200),
        count: 4,
      );
      expect(rateChanges, [24000]);
      expect(normalizer.effectiveSampleRate, 24000);
    });

    test('resets timing cleanly when chunk interval is zero or negative', () {
      final clock = _FakeStopwatch();
      final rateChanges = <double>[];
      final normalizer = PcmStreamNormalizer(
        stopwatch: clock,
        onRateChanged: rateChanges.add,
      );
      final chunk = _encodePcm16(List<int>.filled(3200, 10));
      normalizer
        ..process(chunk)
        ..process(chunk); // dtUs == 0
      expect(normalizer.effectiveSampleRate, 16000);
      expect(rateChanges, isEmpty);
    });
  });
}
