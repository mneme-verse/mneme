import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mneme/recitation/audio/pcm_stream_normalizer.dart';
import 'package:record/record.dart';

/// PCM16 microphone source for the transcription engine.
///
/// A thin seam over the `record` plugin so the session driver stays
/// unit-testable: production uses [RecordAudioInput], tests use fakes.
abstract class AudioInput {
  /// Checks (and requests) microphone permission.
  Future<bool> ensurePermission();

  /// Starts a 16 kHz mono PCM16 stream. Throws when permission is denied
  /// or the recorder fails to start.
  Future<Stream<Uint8List>> startPcm16();

  /// Stops the stream. Safe to call when idle.
  Future<void> stop();

  /// Releases recorder resources.
  void dispose();
}

/// [AudioInput] backed by the `record` plugin.
///
/// Unit tests cover the [AudioInput] contract through fakes; this wrapper
/// only forwards to platform channels, which need a device. The ignore
/// markers match the existing convention for platform-bound code.
// coverage:ignore-start
class RecordAudioInput implements AudioInput {
  /// Creates a recorder-backed input.
  RecordAudioInput({
    AudioRecorder? recorder,
    this.onFormatTelemetry,
  }) : _recorder = recorder ?? AudioRecorder();

  static const _targetSampleRate = 16000;

  /// Optional observer invoked when platform audio format or detected sample
  /// rate changes (used by local microphone diagnostics).
  final void Function({
    required int declaredSampleRate,
    required double effectiveSampleRate,
    required int numChannels,
  })?
  onFormatTelemetry;

  final AudioRecorder _recorder;
  StreamSubscription<RecordState>? _stateSubscription;
  PcmStreamNormalizer? _normalizer;
  var _capturing = false;

  @override
  Future<bool> ensurePermission() => _recorder.hasPermission();

  @override
  Future<Stream<Uint8List>> startPcm16() async {
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    late final PcmStreamNormalizer normalizer;
    normalizer = PcmStreamNormalizer(
      onRateChanged: (rate) {
        debugPrint(
          'Microphone stream resampled: expected $_targetSampleRate Hz, '
          'detected ${rate.round()} Hz',
        );
        onFormatTelemetry?.call(
          declaredSampleRate: normalizer.declaredSampleRate,
          effectiveSampleRate: rate,
          numChannels: normalizer.numChannels,
        );
      },
    );
    _normalizer = normalizer;
    await _recorder.setOnConfigChanged((config) {
      if (!identical(_normalizer, normalizer)) return;
      normalizer.updateDeclaredFormat(
        sampleRate: config.sampleRate,
        numChannels: config.numChannels,
      );
      onFormatTelemetry?.call(
        declaredSampleRate: normalizer.declaredSampleRate,
        effectiveSampleRate: normalizer.effectiveSampleRate,
        numChannels: normalizer.numChannels,
      );
    });
    final Stream<Uint8List> stream;
    try {
      stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: _targetSampleRate,
          numChannels: 1,
          audioInterruption: AudioInterruptionMode.none,
        ),
      );
    } catch (_) {
      _normalizer = null;
      unawaited(_clearOnConfigChangedBestEffort());
      rethrow;
    }
    _capturing = true;
    _stateSubscription = _recorder.onStateChanged().listen((state) {
      if (_capturing && state == RecordState.pause) {
        _normalizer?.resetTiming();
        unawaited(_resumeBestEffort());
      }
    });
    return stream.map(normalizer.process).where((chunk) => chunk.isNotEmpty);
  }

  Future<void> _resumeBestEffort() async {
    try {
      await _recorder.resume();
    } on Object catch (_) {}
  }

  Future<void> _clearOnConfigChangedBestEffort() async {
    try {
      await _recorder.setOnConfigChanged(null);
    } on Object catch (_) {}
  }

  @override
  Future<void> stop() async {
    _capturing = false;
    _normalizer = null;
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    await _clearOnConfigChangedBestEffort();
    await _recorder.stop();
  }

  @override
  void dispose() {
    _capturing = false;
    _normalizer = null;
    unawaited(_stateSubscription?.cancel());
    _stateSubscription = null;
    unawaited(_clearOnConfigChangedBestEffort());
    unawaited(_recorder.dispose());
  }
}
// coverage:ignore-end
