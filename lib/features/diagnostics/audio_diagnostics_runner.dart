import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';

/// Audio capture format telemetry reported by the recorder pipeline.
@immutable
class AudioFormatTelemetry {
  /// Creates a format telemetry snapshot.
  const AudioFormatTelemetry({
    required this.declaredSampleRate,
    required this.effectiveSampleRate,
    required this.numChannels,
  });

  /// Sample rate declared by the platform recorder in hertz.
  final int declaredSampleRate;

  /// Effective input sample rate measured or selected by the normalizer.
  final double effectiveSampleRate;

  /// Channel count declared by the platform recorder.
  final int numChannels;
}

/// Result of a single interactive microphone and speech check.
///
/// [ephemeralPreviewTranscript] is strictly UI-only and MUST NEVER be written
/// to logs or included in [toSafeReportMetrics].
@immutable
class AudioDiagnosticResult {
  /// Creates an audio diagnostic result.
  const AudioDiagnosticResult({
    required this.permissionGranted,
    required this.captureDuration,
    required this.peakLevel,
    required this.receivedBytes,
    required this.wasResampled,
    required this.speechModelInstalled,
    required this.speechDetected,
    this.declaredSampleRate,
    this.detectedSampleRate,
    this.modelLoadMs,
    this.transcribeMs,
    this.ephemeralPreviewTranscript,
    this.errorCode,
    this.errorSummary,
  });

  /// Whether microphone permission was granted for the check.
  final bool permissionGranted;

  /// Total wall-clock capture duration.
  final Duration captureDuration;

  /// Peak normalized sample amplitude in `0.0..1.0`.
  final double peakLevel;

  /// Total PCM16 bytes received from [AudioInput].
  final int receivedBytes;

  /// Declared input sample rate in hertz, if available.
  final int? declaredSampleRate;

  /// Detected/effective input sample rate in hertz, if available.
  final double? detectedSampleRate;

  /// Whether the input stream differed from 16 kHz mono and required
  /// resampling or downmixing.
  final bool wasResampled;

  /// Whether an offline speech model path was supplied for this check.
  final bool speechModelInstalled;

  /// Time spent creating, preparing, and starting the speech engine in ms.
  final int? modelLoadMs;

  /// Time spent finalizing the speech engine transcript in ms.
  final int? transcribeMs;

  /// Whether speech-level audio (or non-empty preview text) was observed.
  final bool speechDetected;

  /// Ephemeral UI-only transcript preview. Never logged or exported.
  final String? ephemeralPreviewTranscript;

  /// Short machine-readable error code when the check failed.
  final String? errorCode;

  /// Sanitized human-readable failure summary when the check failed.
  final String? errorSummary;

  /// Privacy-safe technical metrics suitable for diagnostic reports.
  ///
  /// Explicitly omits [ephemeralPreviewTranscript].
  Map<String, Object?> toSafeReportMetrics() {
    return <String, Object?>{
      'permissionGranted': permissionGranted,
      'captureDurationMs': captureDuration.inMilliseconds,
      'peakLevel': double.parse(peakLevel.toStringAsFixed(3)),
      'receivedBytes': receivedBytes,
      'declaredSampleRate': declaredSampleRate,
      'detectedSampleRate': detectedSampleRate?.round(),
      'wasResampled': wasResampled,
      'speechModelInstalled': speechModelInstalled,
      'modelLoadMs': modelLoadMs,
      'transcribeMs': transcribeMs,
      'speechDetected': speechDetected,
      'errorCode': errorCode,
      'errorSummary': errorSummary,
    };
  }
}

/// Runs a short local microphone check and optional on-device speech engine
/// smoke test without recording files or storing transcripts.
class AudioDiagnosticsRunner {
  /// Creates an audio diagnostics runner.
  AudioDiagnosticsRunner({
    required this._audio,
    this._engineFactory,
    this.testDuration = const Duration(seconds: 4),
    this._logStore,
    this._formatTelemetry,
    Stopwatch Function()? stopwatchFactory,
  }) : _stopwatchFactory = stopwatchFactory ?? Stopwatch.new;

  /// Expected transcription input sample rate in hertz.
  static const int targetSampleRate = 16000;

  /// Normalized peak amplitude threshold above which audio counts as speech.
  static const double speechPeakThreshold = 0.05;

  /// Maximum duration of a single microphone check unless stopped earlier.
  final Duration testDuration;

  final AudioInput _audio;
  final TranscribeEngine Function(String modelPath)? _engineFactory;
  final DiagnosticLogStore? _logStore;
  final Stream<AudioFormatTelemetry>? _formatTelemetry;
  final Stopwatch Function() _stopwatchFactory;

  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);
  Completer<void>? _stopCompleter;
  var _running = false;
  var _disposed = false;

  /// Live normalized RMS meter level in `0.0..1.0`.
  ValueNotifier<double> get audioLevel => _audioLevel;

  /// Whether a diagnostic capture is currently running.
  bool get isRunning => _running;

  /// Runs a microphone check and, when [modelPath] is provided, tests loading
  /// and finalizing the local speech engine.
  ///
  /// Any transcript text is returned strictly in
  /// [AudioDiagnosticResult.ephemeralPreviewTranscript] for immediate UI
  /// display and is never logged or exported.
  Future<AudioDiagnosticResult> run({
    String? modelPath,
    String? vadModelPath,
    String? language,
  }) async {
    if (_disposed) {
      throw StateError('AudioDiagnosticsRunner is disposed');
    }
    if (_running) {
      throw StateError('Audio diagnostic check is already running');
    }
    _running = true;
    _audioLevel.value = 0;
    final hasModel = modelPath != null && modelPath.trim().isNotEmpty;
    final stopCompleter = Completer<void>();
    _stopCompleter = stopCompleter;

    TranscribeEngine? engine;
    StreamSubscription<Uint8List>? audioSub;
    StreamSubscription<AudioFormatTelemetry>? telemetrySub;
    Timer? timer;
    AudioFormatTelemetry? latestTelemetry;
    var receivedBytes = 0;
    var peakLevel = 0.0;
    int? modelLoadMs;
    int? transcribeMs;
    String? ephemeralTranscript;
    String? errorCode;
    String? errorSummary;
    final captureWatch = _stopwatchFactory();

    void completeStop() {
      if (!stopCompleter.isCompleted) {
        stopCompleter.complete();
      }
    }

    void recordFailure(
      DiagnosticCategory category,
      String code,
      String rawSummary,
    ) {
      if (errorCode != null) return;
      final sanitized = sanitizeDiagnosticText(rawSummary);
      errorCode = code;
      errorSummary = sanitized;
      _logStore?.record(category: category, code: code, summary: sanitized);
    }

    try {
      final bool permissionGranted;
      try {
        permissionGranted = await _audio.ensurePermission();
      } on Object catch (error) {
        recordFailure(
          DiagnosticCategory.audio,
          'permission_check_failed',
          '$error',
        );
        return AudioDiagnosticResult(
          permissionGranted: false,
          captureDuration: Duration.zero,
          peakLevel: 0,
          receivedBytes: 0,
          wasResampled: false,
          speechModelInstalled: hasModel,
          speechDetected: false,
          errorCode: errorCode,
          errorSummary: errorSummary,
        );
      }

      if (!permissionGranted) {
        _logStore?.record(
          category: DiagnosticCategory.audio,
          code: 'permission_denied',
          summary: 'Microphone permission was denied during diagnostics check.',
        );
        return AudioDiagnosticResult(
          permissionGranted: false,
          captureDuration: Duration.zero,
          peakLevel: 0,
          receivedBytes: 0,
          wasResampled: false,
          speechModelInstalled: hasModel,
          speechDetected: false,
        );
      }

      if (hasModel) {
        final loadWatch = _stopwatchFactory()..start();
        try {
          engine = _openEngine(
            modelPath,
            vadModelPath: vadModelPath,
            language: language,
          );
          await engine.prepare();
          engine
            ..onText = (text) {
              ephemeralTranscript = _normalizeTranscript(text);
            }
            ..onError = (error) {
              recordFailure(
                DiagnosticCategory.speech,
                'engine_error',
                '$error',
              );
              completeStop();
            }
            ..begin();
          loadWatch.stop();
          modelLoadMs = loadWatch.elapsedMilliseconds;
        } on Object catch (error) {
          loadWatch.stop();
          modelLoadMs = loadWatch.elapsedMilliseconds;
          recordFailure(
            DiagnosticCategory.speech,
            'model_load_failed',
            '$error',
          );
          _disposeEngine(engine);
          engine = null;
          return AudioDiagnosticResult(
            permissionGranted: true,
            captureDuration: Duration.zero,
            peakLevel: 0,
            receivedBytes: 0,
            wasResampled: false,
            speechModelInstalled: true,
            modelLoadMs: modelLoadMs,
            speechDetected: false,
            errorCode: errorCode,
            errorSummary: errorSummary,
          );
        }
      }

      final telemetryStream = _formatTelemetry;
      if (telemetryStream != null) {
        telemetrySub = telemetryStream.listen((snapshot) {
          latestTelemetry = snapshot;
        });
      }

      final Stream<Uint8List> stream;
      try {
        stream = await _audio.startPcm16();
      } on Object catch (error) {
        recordFailure(
          DiagnosticCategory.audio,
          'audio_start_failed',
          '$error',
        );
        _disposeEngine(engine);
        engine = null;
        return AudioDiagnosticResult(
          permissionGranted: true,
          captureDuration: Duration.zero,
          peakLevel: 0,
          receivedBytes: 0,
          wasResampled: false,
          speechModelInstalled: hasModel,
          modelLoadMs: modelLoadMs,
          speechDetected: false,
          errorCode: errorCode,
          errorSummary: errorSummary,
        );
      }

      captureWatch.start();
      if (stopCompleter.isCompleted || _disposed) {
        completeStop();
      } else {
        timer = Timer(testDuration, completeStop);
      }

      audioSub = stream.listen(
        (chunk) {
          if (chunk.isEmpty || stopCompleter.isCompleted) return;
          receivedBytes += chunk.length;
          final samples = _toFloat32(chunk);
          if (samples.isEmpty) return;
          final (chunkPeak, chunkMeter) = _analyzeSamples(samples);
          if (chunkPeak > peakLevel) peakLevel = chunkPeak;
          if (!_disposed) _audioLevel.value = chunkMeter;

          final activeEngine = engine;
          if (activeEngine != null) {
            try {
              activeEngine.feed(samples);
              final liveText = activeEngine.text();
              if (liveText.trim().isNotEmpty) {
                ephemeralTranscript = liveText.trim();
              }
            } on Object catch (error) {
              recordFailure(
                DiagnosticCategory.speech,
                'engine_feed_failed',
                '$error',
              );
              completeStop();
            }
          }
        },
        onError: (Object error) {
          recordFailure(
            DiagnosticCategory.audio,
            'audio_stream_error',
            '$error',
          );
          completeStop();
        },
        onDone: completeStop,
      );

      await stopCompleter.future;
      captureWatch.stop();
      timer?.cancel();
      await audioSub.cancel();
      await telemetrySub?.cancel();
      try {
        await _audio.stop();
      } on Object {
        // Best-effort cleanup after capture completes.
      }
      if (!_disposed) _audioLevel.value = 0;

      final activeEngine = engine;
      if (activeEngine != null) {
        final finalizeWatch = _stopwatchFactory()..start();
        try {
          final finalText = await activeEngine.finalize();
          final normalized = _normalizeTranscript(finalText);
          if (normalized != null) ephemeralTranscript = normalized;
        } on Object catch (error) {
          recordFailure(
            DiagnosticCategory.speech,
            'transcribe_failed',
            '$error',
          );
        } finally {
          finalizeWatch.stop();
          transcribeMs = finalizeWatch.elapsedMilliseconds;
          _disposeEngine(activeEngine);
          engine = null;
        }
      }

      final captureDuration = captureWatch.elapsed;
      final (declaredRate, detectedRate, wasResampled) = _resolveRates(
        telemetry: latestTelemetry,
        receivedBytes: receivedBytes,
        captureDuration: captureDuration,
      );
      final speechDetected =
          peakLevel >= speechPeakThreshold ||
          (ephemeralTranscript != null && ephemeralTranscript!.isNotEmpty);

      return AudioDiagnosticResult(
        permissionGranted: true,
        captureDuration: captureDuration,
        peakLevel: peakLevel,
        receivedBytes: receivedBytes,
        declaredSampleRate: declaredRate,
        detectedSampleRate: detectedRate,
        wasResampled: wasResampled,
        speechModelInstalled: hasModel,
        modelLoadMs: modelLoadMs,
        transcribeMs: transcribeMs,
        speechDetected: speechDetected,
        ephemeralPreviewTranscript: ephemeralTranscript,
        errorCode: errorCode,
        errorSummary: errorSummary,
      );
    } finally {
      timer?.cancel();
      await audioSub?.cancel();
      await telemetrySub?.cancel();
      _disposeEngine(engine);
      if (!_disposed) _audioLevel.value = 0;
      _stopCompleter = null;
      _running = false;
    }
  }

  /// Stops the active microphone check cleanly before [testDuration] elapses.
  void stop() {
    final completer = _stopCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Stops any active check, disposes the audio input, and releases
  /// [audioLevel].
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    stop();
    _audio.dispose();
    _audioLevel.dispose();
  }

  TranscribeEngine _openEngine(
    String modelPath, {
    String? vadModelPath,
    String? language,
  }) {
    final factory = _engineFactory;
    if (factory != null) {
      return factory(modelPath);
    }
    // Native library binding is exercised on device, not unit tests.
    // coverage:ignore-start
    return TranscribeEngine(
      modelPath,
      vadModelPath: vadModelPath,
      language: language,
    );
    // coverage:ignore-end
  }

  static void _disposeEngine(TranscribeEngine? engine) {
    if (engine == null) return;
    engine
      ..onText = null
      ..onError = null
      ..dispose();
  }

  static String? _normalizeTranscript(String text) {
    final trimmed = text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Float32List _toFloat32(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final out = Float32List(bytes.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  static (double peak, double meter) _analyzeSamples(Float32List samples) {
    var peak = 0.0;
    var sumSquares = 0.0;
    for (final sample in samples) {
      final abs = sample.abs();
      if (abs > peak) peak = abs;
      sumSquares += sample * sample;
    }
    final clampedPeak = peak.clamp(0.0, 1.0);
    final rms = math.sqrt(sumSquares / samples.length);
    final meter = (rms * 4.0).clamp(0.0, 1.0);
    return (clampedPeak, meter);
  }

  static (int declared, double? detected, bool resampled) _resolveRates({
    required AudioFormatTelemetry? telemetry,
    required int receivedBytes,
    required Duration captureDuration,
  }) {
    if (telemetry != null) {
      final resampled =
          telemetry.declaredSampleRate != targetSampleRate ||
          telemetry.numChannels != 1 ||
          (telemetry.effectiveSampleRate - targetSampleRate).abs() > 500;
      return (
        telemetry.declaredSampleRate,
        telemetry.effectiveSampleRate,
        resampled,
      );
    }
    final frames = receivedBytes ~/ 2;
    if (frames <= 0 || captureDuration.inMicroseconds <= 0) {
      return (targetSampleRate, null, false);
    }
    final measuredRate = frames * 1e6 / captureDuration.inMicroseconds;
    final resampled = (measuredRate - targetSampleRate).abs() > 1500;
    return (targetSampleRate, measuredRate, resampled);
  }
}
