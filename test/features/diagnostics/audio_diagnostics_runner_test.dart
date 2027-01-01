import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';

class _MemoryLogStorage implements DiagnosticLogStorage {
  @override
  Future<void> clear() async {}

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String contents) async {}
}

class _FakeAudioInput implements AudioInput {
  _FakeAudioInput({
    this.permission = true,
    this.permissionError,
    this.startError,
    this.stopError,
  });

  final bool permission;
  final Error? permissionError;
  final Error? startError;
  final Error? stopError;
  final StreamController<Uint8List> controller =
      StreamController<Uint8List>.broadcast();
  int stopCalls = 0;
  int disposeCalls = 0;
  VoidCallback? onStart;

  @override
  Future<bool> ensurePermission() async {
    if (permissionError != null) throw permissionError!;
    return permission;
  }

  @override
  Future<Stream<Uint8List>> startPcm16() async {
    if (startError != null) throw startError!;
    onStart?.call();
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    if (stopError != null) throw stopError!;
  }

  @override
  void dispose() {
    disposeCalls++;
    unawaited(controller.close());
  }
}

class _FakeEngine implements TranscribeEngine {
  _FakeEngine({
    this.prepareError,
    this.feedError,
    this.finalizeError,
    this.liveText = '',
    this.finalText = '',
  });

  final Error? prepareError;
  final Error? feedError;
  final Error? finalizeError;
  final String liveText;
  final String finalText;
  int feedCalls = 0;
  int disposeCalls = 0;

  @override
  void Function(String text)? onText;

  @override
  void Function(Object error)? onError;

  @override
  String get version => 'fake-1.0';

  @override
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {
    if (prepareError != null) throw prepareError!;
  }

  @override
  void begin() {}

  @override
  void feed(Float32List pcm) {
    feedCalls++;
    if (feedError != null) throw feedError!;
  }

  @override
  String text() => liveText;

  @override
  Future<String> finalize() async {
    if (finalizeError != null) throw finalizeError!;
    return finalText;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  List<TimedToken> get lastTokens => const [];

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  void dispose() {
    disposeCalls++;
  }
}

class _FakeStopwatch implements Stopwatch {
  _FakeStopwatch(this._elapsedMs);

  final int _elapsedMs;
  bool _running = false;

  @override
  int get elapsedMicroseconds => _elapsedMs * 1000;

  @override
  int get elapsedMilliseconds => _elapsedMs;

  @override
  int get elapsedTicks => _elapsedMs;

  @override
  Duration get elapsed => Duration(milliseconds: _elapsedMs);

  @override
  int get frequency => 1000;

  @override
  bool get isRunning => _running;

  @override
  void reset() {}

  @override
  void start() {
    _running = true;
  }

  @override
  void stop() {
    _running = false;
  }
}

Uint8List _pcm16Constant(int frameCount, int sampleValue) {
  final out = Uint8List(frameCount * 2);
  final data = ByteData.sublistView(out);
  for (var i = 0; i < frameCount; i++) {
    data.setInt16(i * 2, sampleValue, Endian.little);
  }
  return out;
}

void main() {
  test('toSafeReportMetrics omits ephemeralPreviewTranscript', () {
    const result = AudioDiagnosticResult(
      permissionGranted: true,
      captureDuration: Duration(seconds: 2),
      peakLevel: 0.4567,
      receivedBytes: 64000,
      declaredSampleRate: 48000,
      detectedSampleRate: 47999.6,
      wasResampled: true,
      speechModelInstalled: true,
      modelLoadMs: 120,
      transcribeMs: 85,
      speechDetected: true,
      ephemeralPreviewTranscript: 'secret spoken poem line',
      errorCode: 'warn',
      errorSummary: 'details',
    );

    final metrics = result.toSafeReportMetrics();
    expect(metrics.containsKey('ephemeralPreviewTranscript'), isFalse);
    expect(metrics.values.join(' '), isNot(contains('secret spoken')));
    expect(metrics['permissionGranted'], isTrue);
    expect(metrics['captureDurationMs'], 2000);
    expect(metrics['peakLevel'], 0.457);
    expect(metrics['declaredSampleRate'], 48000);
    expect(metrics['detectedSampleRate'], 48000);
    expect(metrics['wasResampled'], isTrue);
    expect(metrics['modelLoadMs'], 120);
    expect(metrics['transcribeMs'], 85);
    expect(metrics['errorCode'], 'warn');
  });

  test('returns permissionGranted=false and logs denial', () async {
    final audio = _FakeAudioInput(permission: false);
    final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
    final runner = AudioDiagnosticsRunner(audio: audio, logStore: logStore);
    addTearDown(runner.dispose);

    final result = await runner.run(modelPath: '/tmp/model.gguf');
    expect(result.permissionGranted, isFalse);
    expect(result.speechModelInstalled, isTrue);
    expect(logStore.entries.first.code, 'permission_denied');
  });

  test('handles permission check exception cleanly', () async {
    final audio = _FakeAudioInput(
      permissionError: StateError('check failed /data/user/0/secret'),
    );
    final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
    final runner = AudioDiagnosticsRunner(audio: audio, logStore: logStore);
    addTearDown(runner.dispose);

    final result = await runner.run();
    expect(result.permissionGranted, isFalse);
    expect(result.errorCode, 'permission_check_failed');
    expect(result.errorSummary, contains('<path>'));
    expect(logStore.entries.first.code, 'permission_check_failed');
  });

  test(
    'captures mic-only PCM16, computes fallback rate, and handles stop',
    () async {
      final audio = _FakeAudioInput();
      final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
      final runner = AudioDiagnosticsRunner(
        audio: audio,
        logStore: logStore,
        testDuration: const Duration(seconds: 5),
        stopwatchFactory: () => _FakeStopwatch(1000),
      );
      addTearDown(runner.dispose);

      final levels = <double>[];
      runner.audioLevel.addListener(() => levels.add(runner.audioLevel.value));

      final future = runner.run();
      await Future<void>.delayed(Duration.zero);
      expect(runner.isRunning, isTrue);
      expect(runner.run, throwsStateError);

      // Emit empty chunk, single odd byte chunk, then 16000 frames (~16 kHz).
      audio.controller.add(Uint8List(0));
      audio.controller.add(Uint8List.fromList([1]));
      audio.controller.add(_pcm16Constant(16000, 12000));
      await Future<void>.delayed(Duration.zero);
      runner.stop();

      final result = await future;
      expect(runner.isRunning, isFalse);
      expect(result.permissionGranted, isTrue);
      expect(result.speechModelInstalled, isFalse);
      expect(result.speechDetected, isTrue);
      expect(result.peakLevel, greaterThan(0.3));
      expect(result.declaredSampleRate, 16000);
      expect(result.detectedSampleRate, closeTo(16000, 1));
      expect(result.wasResampled, isFalse);
      expect(result.ephemeralPreviewTranscript, isNull);
      expect(runner.audioLevel.value, 0);
      expect(levels.any((v) => v > 0), isTrue);
      expect(audio.stopCalls, 1);
    },
  );

  test('uses formatTelemetry stream and marks resampled streams', () async {
    final audio = _FakeAudioInput();
    final telemetry = StreamController<AudioFormatTelemetry>.broadcast();
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      formatTelemetry: telemetry.stream,
      stopwatchFactory: () => _FakeStopwatch(500),
      testDuration: const Duration(milliseconds: 50),
    );
    addTearDown(() async {
      runner.dispose();
      await telemetry.close();
    });

    final future = runner.run();
    await Future<void>.delayed(Duration.zero);
    final rates = <int>[48000];
    telemetry.add(
      AudioFormatTelemetry(
        declaredSampleRate: rates.first,
        effectiveSampleRate: rates.first.toDouble(),
        numChannels: 2,
      ),
    );
    audio.controller.add(_pcm16Constant(100, 0));
    final result = await future;

    expect(result.declaredSampleRate, 48000);
    expect(result.detectedSampleRate, 48000);
    expect(result.wasResampled, isTrue);
    expect(result.speechDetected, isFalse);

    final f2 = runner.run();
    await Future<void>.delayed(Duration.zero);
    telemetry.add(
      const AudioFormatTelemetry(
        declaredSampleRate: 16000,
        effectiveSampleRate: 16000,
        numChannels: 1,
      ),
    );
    final result2 = await f2;
    expect(result2.declaredSampleRate, 16000);
    expect(result2.detectedSampleRate, 16000);
    expect(result2.wasResampled, isFalse);
  });

  test('handles zero frames / zero duration fallback rate', () async {
    final audio = _FakeAudioInput();
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      stopwatchFactory: () => _FakeStopwatch(0),
      testDuration: const Duration(milliseconds: 20),
    );
    addTearDown(runner.dispose);

    final result = await runner.run();
    expect(result.receivedBytes, 0);
    expect(result.declaredSampleRate, 16000);
    expect(result.detectedSampleRate, isNull);
    expect(result.wasResampled, isFalse);
    expect(result.speechDetected, isFalse);
  });

  test('runs speech engine and keeps transcript ephemeral', () async {
    final audio = _FakeAudioInput();
    final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
    late _FakeEngine engine;
    final watches = <int>[500, 120, 80];
    var watchIndex = 0;

    final runner = AudioDiagnosticsRunner(
      audio: audio,
      logStore: logStore,
      engineFactory: (_) => engine = _FakeEngine(
        liveText: 'interim whisper',
        finalText: 'secret final poem line',
      ),
      stopwatchFactory: () => _FakeStopwatch(watches[watchIndex++]),
      testDuration: const Duration(seconds: 2),
    );
    addTearDown(runner.dispose);

    final future = runner.run(modelPath: 'model.gguf');
    await Future<void>.delayed(Duration.zero);
    engine.onText?.call('callback text');
    // Very quiet signal — speechDetected should still become true from text.
    audio.controller.add(_pcm16Constant(400, 100));
    await Future<void>.delayed(Duration.zero);
    runner.stop();

    final result = await future;
    expect(result.speechModelInstalled, isTrue);
    expect(result.modelLoadMs, 120);
    expect(result.transcribeMs, 80);
    expect(result.speechDetected, isTrue);
    expect(result.ephemeralPreviewTranscript, 'secret final poem line');
    expect(result.toSafeReportMetrics().toString(), isNot(contains('secret')));
    expect(logStore.entries, isEmpty);
    expect(engine.feedCalls, 1);
    expect(engine.disposeCalls, 1);
  });

  test('handles model load failure and audio start failure', () async {
    final audio = _FakeAudioInput();
    final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      logStore: logStore,
      engineFactory: (_) => _FakeEngine(prepareError: StateError('bad model')),
    );
    addTearDown(runner.dispose);

    final modelFail = await runner.run(modelPath: 'bad.gguf');
    expect(modelFail.permissionGranted, isTrue);
    expect(modelFail.speechModelInstalled, isTrue);
    expect(modelFail.errorCode, 'model_load_failed');
    expect(logStore.entries.first.category, DiagnosticCategory.speech);

    final startFailAudio = _FakeAudioInput(
      startError: StateError('mic busy'),
    );
    final runner2 = AudioDiagnosticsRunner(
      audio: startFailAudio,
      logStore: logStore,
    );
    addTearDown(runner2.dispose);

    final startFail = await runner2.run();
    expect(startFail.permissionGranted, isTrue);
    expect(startFail.errorCode, 'audio_start_failed');
    expect(logStore.entries.first.code, 'audio_start_failed');
  });

  test(
    'handles engine onError, feed error, finalize error, and stream errors',
    () async {
      // Engine async onError
      final audio1 = _FakeAudioInput(stopError: StateError('stop failed'));
      final logStore = DiagnosticLogStore(storage: _MemoryLogStorage());
      late _FakeEngine engine1;
      final runner1 = AudioDiagnosticsRunner(
        audio: audio1,
        logStore: logStore,
        engineFactory: (_) => engine1 = _FakeEngine(),
      );
      final f1 = runner1.run(modelPath: 'm.gguf');
      await Future<void>.delayed(Duration.zero);
      engine1.onError?.call(StateError('decoder crash'));
      final r1 = await f1;
      expect(r1.errorCode, 'engine_error');
      runner1.dispose();

      // Feed error
      final audio2 = _FakeAudioInput();
      final runner2 = AudioDiagnosticsRunner(
        audio: audio2,
        logStore: logStore,
        engineFactory: (_) => _FakeEngine(feedError: StateError('feed crash')),
      );
      final f2 = runner2.run(modelPath: 'm.gguf');
      await Future<void>.delayed(Duration.zero);
      audio2.controller.add(_pcm16Constant(100, 1000));
      final r2 = await f2;
      expect(r2.errorCode, 'engine_feed_failed');
      runner2.dispose();

      // Finalize error
      final audio3 = _FakeAudioInput();
      final runner3 = AudioDiagnosticsRunner(
        audio: audio3,
        logStore: logStore,
        engineFactory: (_) =>
            _FakeEngine(finalizeError: StateError('finalize crash')),
      );
      final f3 = runner3.run(modelPath: 'm.gguf');
      await Future<void>.delayed(Duration.zero);
      runner3.stop();
      final r3 = await f3;
      expect(r3.errorCode, 'transcribe_failed');
      runner3.dispose();

      // Stream error
      final audio4 = _FakeAudioInput();
      final runner4 = AudioDiagnosticsRunner(audio: audio4, logStore: logStore);
      final f4 = runner4.run();
      await Future<void>.delayed(Duration.zero);
      audio4.controller.addError(StateError('mic disconnected'));
      final r4 = await f4;
      expect(r4.errorCode, 'audio_stream_error');
      runner4.dispose();

      // Disposing during startPcm16 finishes immediately and double dispose
      // is safe.
      final audio5 = _FakeAudioInput();
      final runner5 = AudioDiagnosticsRunner(audio: audio5);
      audio5.onStart = runner5.dispose;
      final r5 = await runner5.run();
      expect(r5.permissionGranted, isTrue);
      runner5.dispose();
      expect(runner5.run, throwsStateError);
    },
  );
}
