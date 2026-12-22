// coverage:ignore-file
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/audio/recording_player_types.dart';

@JS('MnemeAudioPlayer.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeAudioPlayer.create')
external JSNumber _jsCreate();

@JS('MnemeAudioPlayer.load')
external void _jsLoad(JSNumber id, JSUint8Array wavBytes, JSFunction onEvent);

@JS('MnemeAudioPlayer.play')
external JSPromise<JSAny?> _jsPlay(JSNumber id);

@JS('MnemeAudioPlayer.pause')
external void _jsPause(JSNumber id);

@JS('MnemeAudioPlayer.seek')
external void _jsSeek(JSNumber id, JSNumber positionMs);

@JS('MnemeAudioPlayer.clear')
external void _jsClear(JSNumber id);

@JS('MnemeAudioPlayer.dispose')
external void _jsDispose(JSNumber id);

/// Creates the browser recording player backed by `HTMLAudioElement`.
RecordingPlayer createRecordingPlayer() => WebRecordingPlayer();

/// [RecordingPlayer] backed by `web/mneme_audio_player.js` and Blob URLs.
class WebRecordingPlayer implements RecordingPlayer {
  /// Creates a web recording player.
  WebRecordingPlayer() {
    if (_isBridgeAvailable()) {
      _playerId = _jsCreate().toDartInt;
    }
  }

  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());
  int? _playerId;
  var _disposed = false;

  static bool _isBridgeAvailable() {
    try {
      return _jsIsAvailable().toDart;
    } on Object catch (_) {
      return false;
    }
  }

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> load(RecordedAudio recording) async {
    if (_disposed) return;
    if (recording.isEmpty) {
      await clear();
      return;
    }
    final duration = recording.duration;
    final id = _playerId;
    if (id == null) {
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
      );
      return;
    }
    try {
      final onEvent = ((JSString payload) {
        _handleEvent(payload.toDart);
      }).toJS;
      _jsLoad(id.toJS, recording.toWavBytes().toJS, onEvent);
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
      );
    } on Object catch (error) {
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
        error: '$error',
      );
    }
  }

  void _handleEvent(String payload) {
    if (_disposed || !_state.value.hasRecording) return;
    try {
      final map = jsonDecode(payload) as Map<String, dynamic>;
      final type = map['type'] as String?;
      final positionMs = (map['positionMs'] as num?)?.toInt();
      final durationMs = (map['durationMs'] as num?)?.toInt();
      final ended = map['ended'] as bool? ?? false;
      final duration = durationMs != null && durationMs > 0
          ? Duration(milliseconds: durationMs)
          : _state.value.duration;
      final position = positionMs != null && positionMs >= 0
          ? Duration(milliseconds: positionMs)
          : _state.value.position;

      switch (type) {
        case 'play':
          _state.value = _state.value.copyWith(
            status: RecordingPlaybackStatus.playing,
            duration: duration,
            clearError: true,
          );
        case 'pause':
          if (!ended && _state.value.status != RecordingPlaybackStatus.idle) {
            _state.value = _state.value.copyWith(
              status: RecordingPlaybackStatus.paused,
              position: position,
              duration: duration,
            );
          }
        case 'timeupdate':
          _state.value = _state.value.copyWith(
            position: duration > Duration.zero && position > duration
                ? duration
                : position,
            duration: duration,
          );
        case 'loadedmetadata':
          _state.value = _state.value.copyWith(duration: duration);
        case 'ended':
          _state.value = _state.value.copyWith(
            status: RecordingPlaybackStatus.idle,
            position: Duration.zero,
            duration: duration,
            clearError: true,
          );
        case 'error':
          _state.value = _state.value.copyWith(
            status: RecordingPlaybackStatus.idle,
            error: 'Playback could not decode recording',
          );
      }
    } on Object catch (_) {}
  }

  @override
  Future<void> play() async {
    if (_disposed || !_state.value.hasRecording) return;
    final id = _playerId;
    if (id == null) {
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.idle,
        error: 'Audio playback is unavailable in this browser',
      );
      return;
    }
    try {
      await _jsPlay(id.toJS).toDart;
      if (!_disposed) {
        _state.value = _state.value.copyWith(
          status: RecordingPlaybackStatus.playing,
          clearError: true,
        );
      }
    } on Object catch (error) {
      if (!_disposed) {
        _state.value = _state.value.copyWith(
          status: RecordingPlaybackStatus.idle,
          error: '$error',
        );
      }
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed || !_state.value.isPlaying) return;
    final id = _playerId;
    if (id != null) {
      _jsPause(id.toJS);
    }
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.paused,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || !_state.value.hasRecording) return;
    final duration = _state.value.duration;
    var clamped = position;
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (duration > Duration.zero && clamped > duration) clamped = duration;
    _state.value = _state.value.copyWith(position: clamped, clearError: true);
    final id = _playerId;
    if (id != null) {
      _jsSeek(id.toJS, clamped.inMilliseconds.toJS);
    }
  }

  @override
  Future<void> clear() async {
    final id = _playerId;
    if (id != null) {
      try {
        _jsClear(id.toJS);
      } on Object catch (_) {}
    }
    if (!_disposed) {
      _state.value = const RecordingPlaybackState();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final id = _playerId;
    _playerId = null;
    if (id != null) {
      try {
        _jsDispose(id.toJS);
      } on Object catch (_) {}
    }
    _state.dispose();
  }
}
