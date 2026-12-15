import 'dart:async';
import 'dart:typed_data';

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
  RecordAudioInput({AudioRecorder? recorder})
    : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;
  StreamSubscription<RecordState>? _stateSubscription;
  var _capturing = false;

  @override
  Future<bool> ensurePermission() => _recorder.hasPermission();

  @override
  Future<Stream<Uint8List>> startPcm16() async {
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        audioInterruption: AudioInterruptionMode.none,
      ),
    );
    _capturing = true;
    _stateSubscription = _recorder.onStateChanged().listen((state) {
      if (_capturing && state == RecordState.pause) {
        unawaited(_resumeBestEffort());
      }
    });
    return stream;
  }

  Future<void> _resumeBestEffort() async {
    try {
      await _recorder.resume();
    } on Object catch (_) {}
  }

  @override
  Future<void> stop() async {
    _capturing = false;
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    await _recorder.stop();
  }

  @override
  void dispose() {
    _capturing = false;
    unawaited(_stateSubscription?.cancel());
    _stateSubscription = null;
    unawaited(_recorder.dispose());
  }
}
// coverage:ignore-end
