import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/wake_lock.dart';

export 'package:mneme/recitation/engine/timed_transcript.dart';

/// Microphone permission was denied.
class RecitationPermissionDenied implements Exception {
  /// Creates a denial notice.
  const RecitationPermissionDenied();

  @override
  String toString() => 'RecitationPermissionDenied()';
}

/// Drives one recitation take: microphone permission, PCM16 capture,
/// native streaming transcription, and transcript delivery.
///
/// The driver owns the engine session, the recorder subscription, and
/// best-effort keep-awake guards (screen wake lock + Android microphone
/// foreground service) so screen dimming or locking does not interrupt
/// capture or recognition. Callers forward [onTranscript] text into the
/// scoring cubit and call [stop] for the final transcript. [dispose]
/// always releases native memory and keep-awake guards, even mid-take.
class RecitationDriver {
  /// Creates a driver for [modelPath]. [_openEngine], [audio], [wakeLock],
  /// and [backgroundService] inject fakes so takes run in unit tests
  /// without a microphone, platform channels, or native library.
  /// [onTranscript] receives interim and final transcripts; it is
  /// settable so owners can rewire delivery after construction.
  /// [onError] reports a take torn down by a mid-take engine or
  /// microphone failure; without it the take would stall silently.
  RecitationDriver({
    required this.modelPath,
    this.vadModelPath,
    this.language,
    List<String> vocabulary = const [],
    FutureOr<void> Function(String text)? onTranscript,
    void Function(Object error)? onError,
    this.onPrepareProgress,
    this.onAudioLevel,
    AudioInput? audio,
    this._openEngine,
    DeviceWakeLock? wakeLock,
    BackgroundRecitationService? backgroundService,
    this.notificationText = _defaultNotificationText,
  }) : onTranscript = onTranscript ?? _ignore,
       onError = onError ?? _ignoreError,
       _audio = audio ?? RecordAudioInput(),
       _vocabulary = List<String>.unmodifiable(vocabulary),
       _wakeLock = wakeLock ?? const WakelockPlusDevice(),
       _backgroundService =
           backgroundService ?? const PlatformBackgroundRecitationService();

  static const _notificationTitle = 'Mneme';
  static const _defaultNotificationText = 'Listening to recitation…';

  /// Notification body shown by the Android microphone foreground service.
  String notificationText;

  /// Receives interim and final transcripts. Async listeners are awaited
  /// on [stop] so the final transcript settles before teardown finishes.
  FutureOr<void> Function(String text) onTranscript;

  /// Reports a torn-down take. Settable like [onTranscript].
  void Function(Object error) onError;

  /// Reports engine preparation progress before audio capture starts, and
  /// `null` once preparation finishes or fails.
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  /// Reports normalized RMS microphone input level in `0.0..1.0` while
  /// listening, and `0.0` when stopped or torn down.
  void Function(double level)? onAudioLevel;

  /// Model file fed to the native session.
  final String modelPath;

  /// Optional native VAD model file (e.g. Silero VAD v6.2) for offline models.
  final String? vadModelPath;

  /// Optional corpus language code (e.g. `ru`, `en`) for multilingual engines.
  final String? language;

  final AudioInput _audio;
  final TranscribeEngine Function(String)? _openEngine;
  final DeviceWakeLock _wakeLock;
  final BackgroundRecitationService _backgroundService;
  List<String> _vocabulary;
  TranscribeEngine? _engine;
  StreamSubscription<Uint8List>? _subscription;
  var _listening = false;
  var _starting = false;
  var _disposed = false;
  var _keepAliveActive = false;
  String? _lastText;
  List<TimedToken> _lastTokens = const [];
  var _isFinalDelivery = false;
  BytesBuilder? _recordedPcm;
  RecordedAudio? _lastRecording;
  Future<void>? _stopping;

  /// The PCM16 audio captured during the most recent completed take, or null.
  RecordedAudio? get lastRecording => _lastRecording;

  /// Token-level timestamps corresponding to the most recently delivered
  /// transcript snapshot.
  List<TimedToken> get lastTokens => _lastTokens;

  /// True while the driver is delivering the finalized transcript snapshot.
  bool get isFinalTranscript => _isFinalDelivery;

  /// Scores a disputed span acoustically against the active native session,
  /// returning `null` when idle, disposed, or unsupported.
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async {
    final engine = _engine;
    if (engine == null || _disposed) return null;
    return engine.rescoreSpan(
      t0Ms: t0Ms,
      t1Ms: t1Ms,
      leftContext: leftContext,
      expectedSpan: expectedSpan,
      heardSpan: heardSpan,
      rightContext: rightContext,
      ilmWeight: ilmWeight,
    );
  }

  /// Re-decodes a disputed span locally against the active native session,
  /// returning `null` when idle, disposed, or unsupported.
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async {
    final engine = _engine;
    if (engine == null || _disposed) return null;
    return engine.redecodeSpan(
      t0Ms: t0Ms,
      t1Ms: t1Ms,
      leftContext: leftContext,
      expectedSpan: expectedSpan,
      rightContext: rightContext,
      beamSize: beamSize,
    );
  }

  /// Drops transcripts when no owner is wired.
  static void _ignore(String _) {}

  /// Drops errors when no owner is wired.
  static void _ignoreError(Object _) {}

  /// Updates reference-text vocabulary terms for ASR phrase boosting on the
  /// active and future takes.
  void setVocabulary(List<String> vocabulary) {
    _vocabulary = List<String>.unmodifiable(vocabulary);
    _engine?.setVocabulary(_vocabulary);
  }

  /// Whether a take is in progress.
  bool get isListening => _listening;

  /// Whether the driver is preparing the engine before capture starts.
  bool get isPreparing => _starting && !_listening;

  /// Starts a take: opens the engine session, begins the stream, and
  /// subscribes to microphone PCM. Throws [RecitationPermissionDenied]
  /// or [TranscribeEngineException].
  ///
  /// If a previous [stop] is still finalizing, waits for it to settle before
  /// opening the next take instead of dropping the request.
  Future<void> start() async {
    if (_listening || _starting || _disposed) return;
    _starting = true;
    try {
      final pendingStop = _stopping;
      if (pendingStop != null) {
        try {
          await pendingStop;
        } on Object catch (_) {}
      }
      if (_listening || _disposed) return;
      if (!await _audio.ensurePermission()) {
        throw const RecitationPermissionDenied();
      }
      if (_disposed) return;
      onPrepareProgress?.call(
        const TranscribePrepareProgress(stage: TranscribePrepareStage.loading),
      );
      final engine = _openEngine != null
          ? _openEngine(modelPath)
          : TranscribeEngine(
              modelPath,
              vadModelPath: vadModelPath,
              language: language,
              vocabulary: _vocabulary,
            );
      try {
        await _acquireKeepAlive();
        await engine.prepare(
          onProgress: (progress) {
            if (!_disposed) onPrepareProgress?.call(progress);
          },
        );
        if (_disposed) {
          engine.dispose();
          await _releaseKeepAlive();
          return;
        }
        engine
          ..onText = (text) {
            if (!_listening || _disposed) return;
            _deliverTranscript(text);
          }
          ..onError = (error) {
            if (!_listening || _disposed) return;
            unawaited(_fail(error));
          }
          ..begin();
        final stream = await _audio.startPcm16();
        if (_disposed) {
          await _audio.stop();
          engine
            ..onText = null
            ..onError = null
            ..dispose();
          await _releaseKeepAlive();
          return;
        }
        _engine = engine;
        _listening = true;
        _lastText = null;
        _lastTokens = const [];
        _isFinalDelivery = false;
        _lastRecording = null;
        _recordedPcm = BytesBuilder();
        _subscription = stream.listen(
          (chunk) {
            try {
              if (chunk.isNotEmpty) {
                _recordedPcm?.add(chunk);
              }
              final samples = _toFloat32(chunk);
              onAudioLevel?.call(_computeAudioLevel(samples));
              engine.feed(samples);
              _deliverTranscript(engine.text());
            } on Object catch (error) {
              // A broken engine must surface, not stall the take: tear it
              // down and report. Never rethrow into the stream (unhandled),
              // and the guard in [_fail] keeps the report singular.
              unawaited(_fail(error));
            }
          },
          onError: (Object error) {
            // A dying microphone stalls the take the same way: surface it.
            unawaited(_fail(error));
          },
          onDone: () {
            // If the recorder closes the stream mid-take, tear down instead of
            // stalling silently in the listening state.
            unawaited(
              _fail(StateError('Audio input stream ended unexpectedly')),
            );
          },
        );
      } catch (_) {
        engine
          ..onText = null
          ..onError = null
          ..dispose();
        await _releaseKeepAlive();
        rethrow;
      }
    } finally {
      _starting = false;
      if (!_disposed) onPrepareProgress?.call(null);
    }
  }

  /// Acquires keep-awake guards (microphone foreground service + screen wake
  /// lock). Best-effort: never fail a take if a platform plugin rejects them.
  Future<void> _acquireKeepAlive() async {
    _keepAliveActive = true;
    try {
      await _backgroundService.start(
        title: _notificationTitle,
        text: notificationText,
      );
    } on Object catch (_) {}
    try {
      await _wakeLock.acquire();
    } on Object catch (_) {}
  }

  /// Releases keep-awake guards if held by this driver. Best-effort.
  Future<void> _releaseKeepAlive() async {
    if (!_keepAliveActive) return;
    _keepAliveActive = false;
    try {
      await _wakeLock.release();
    } on Object catch (_) {}
    try {
      await _backgroundService.stop();
    } on Object catch (_) {}
  }

  /// Delivers a transcript snapshot once, skipping consecutive duplicates so
  /// rapid audio chunks do not repeatedly cancel in-flight passage lookups.
  void _deliverTranscript(String text) {
    if (text != _lastText) {
      _lastText = text;
      _lastTokens = _engine?.lastTokens ?? const [];
      final pending = onTranscript(text);
      if (pending is Future<void>) unawaited(pending);
    }
  }

  /// Tears a broken take down and reports the failure through [onError].
  ///
  /// Releases the subscription, recorder, and session (skipping the final
  /// transcript: the engine is broken, so finalizing would only throw
  /// again), then reports. Singular: concurrent chunk errors collapse
  /// into the first report via [_listening].
  Future<void> _fail(Object error) async {
    if (!_listening) return;
    _listening = false;
    _lastText = null;
    _lastTokens = const [];
    _isFinalDelivery = false;
    _recordedPcm = null;
    onAudioLevel?.call(0);
    try {
      await _subscription?.cancel();
    } on Object catch (_) {}
    _subscription = null;
    try {
      await _audio.stop();
    } on Object catch (_) {}
    final engine = _engine;
    _engine = null;
    if (engine != null) {
      engine
        ..onText = null
        ..onError = null;
    }
    try {
      engine?.dispose();
    } on Object catch (_) {}
    await _releaseKeepAlive();
    onError(error);
  }

  /// Stops the take, delivers the final transcript, and frees the
  /// session. Safe to call when idle. Concurrent callers share the
  /// in-flight stop future so none proceed before final delivery settles.
  /// A failing recorder stop still releases the session: teardown runs
  /// to completion either way.
  Future<void> stop() {
    final pending = _stopping;
    if (pending != null) return pending;
    if (!_listening) return Future<void>.value();
    late final Future<void> future;
    future = _stopImpl().whenComplete(() {
      if (identical(_stopping, future)) _stopping = null;
    });
    _stopping = future;
    return future;
  }

  Future<void> _stopImpl() async {
    _listening = false;
    _lastText = null;
    onAudioLevel?.call(0);
    try {
      try {
        await _subscription?.cancel();
        _subscription = null;
        final captured = _recordedPcm?.takeBytes();
        _recordedPcm = null;
        if (captured != null) {
          final evenLength = captured.length & ~1;
          if (evenLength > 0) {
            _lastRecording = RecordedAudio(
              pcm16Bytes: evenLength == captured.length
                  ? captured
                  : Uint8List.sublistView(captured, 0, evenLength),
            );
          }
        }
        await _audio.stop();
      } finally {
        await _releaseEngine();
      }
    } finally {
      await _releaseKeepAlive();
    }
  }

  /// Finalizes the session, delivers the final transcript while keeping the
  /// engine alive for optional post-take acoustic span rescoring, then frees
  /// native resources.
  Future<void> _releaseEngine() async {
    final engine = _engine;
    if (engine == null) return;
    engine
      ..onText = null
      ..onError = null;
    try {
      final finalText = await engine.finalize();
      if (_disposed) return;
      _lastTokens = engine.lastTokens;
      _isFinalDelivery = true;
      await onTranscript(finalText);
    } finally {
      _isFinalDelivery = false;
      _lastTokens = const [];
      if (identical(_engine, engine)) _engine = null;
      engine.dispose();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _listening = false;
    _lastText = null;
    _lastTokens = const [];
    _isFinalDelivery = false;
    _recordedPcm = null;
    _lastRecording = null;
    await _subscription?.cancel();
    _subscription = null;
    _audio.dispose();
    final engine = _engine;
    _engine = null;
    if (engine != null) {
      engine
        ..onText = null
        ..onError = null
        ..dispose();
    }
    await _releaseKeepAlive();
  }

  /// Converts little-endian PCM16 bytes to normalized float32 samples.
  static Float32List _toFloat32(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final out = Float32List(bytes.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768;
    }
    return out;
  }

  /// Computes a normalized RMS level in `0.0..1.0` for UI metering.
  static double _computeAudioLevel(Float32List samples) {
    if (samples.isEmpty) return 0;
    var sumSquares = 0.0;
    for (final s in samples) {
      sumSquares += s * s;
    }
    final rms = math.sqrt(sumSquares / samples.length);
    return (rms * 4.0).clamp(0.0, 1.0);
  }
}
