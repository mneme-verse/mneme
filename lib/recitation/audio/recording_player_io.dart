import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/audio/recording_player_types.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Creates the platform recording player for IO targets.
RecordingPlayer createRecordingPlayer() => PlatformRecordingPlayer();

/// [RecordingPlayer] backed by a platform [MethodChannel] (Android
/// `MediaPlayer` in production) and a temporary WAV file.
class PlatformRecordingPlayer implements RecordingPlayer {
  /// Creates a platform-channel-backed recording player.
  PlatformRecordingPlayer({
    MethodChannel? channel,
    this._tempDirectory,
    this._pollInterval = const Duration(milliseconds: 100),
    bool? supported,
  }) : _channel = channel ?? _defaultChannel,
       _supported = supported ?? Platform.isAndroid,
       _playerId = ++_nextId {
    if (identical(_channel, _defaultChannel)) {
      _instances[_playerId] = this;
      if (!_defaultHandlerInstalled) {
        _defaultHandlerInstalled = true;
        _defaultChannel.setMethodCallHandler(_dispatchDefaultChannel);
      }
    } else {
      _channel.setMethodCallHandler(_handleCall);
    }
  }

  static const _defaultChannel = MethodChannel(
    'io.github.mneme_verse.mneme/audio_player',
  );
  static var _nextId = 0;
  static var _defaultHandlerInstalled = false;
  static final _instances = <int, PlatformRecordingPlayer>{};

  static Future<Object?> _dispatchDefaultChannel(MethodCall call) async {
    final args = call.arguments;
    if (args is Map<Object?, Object?>) {
      final id = args['playerId'];
      if (id is int) {
        await _instances[id]?._handleCall(call);
      }
    }
    return null;
  }

  final MethodChannel _channel;
  final Future<Directory> Function()? _tempDirectory;
  final Duration _pollInterval;
  final bool _supported;
  final int _playerId;
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  Timer? _pollTimer;
  File? _tempFile;
  var _nativeLoaded = false;
  var _disposed = false;
  var _loadGeneration = 0;

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  Future<Object?> _handleCall(MethodCall call) async {
    if (call.method == 'onComplete') {
      _onCompleted();
    }
    return null;
  }

  @override
  Future<void> load(RecordedAudio recording) async {
    final gen = ++_loadGeneration;
    _stopPolling();
    await _releaseNative();
    await _deleteTempFile();
    if (_disposed) return;

    if (recording.isEmpty) {
      _state.value = const RecordingPlaybackState();
      return;
    }

    final duration = recording.duration;
    if (!_supported) {
      _nativeLoaded = false;
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
      );
      return;
    }

    final dir = await _resolveTempDir();
    if (_disposed || gen != _loadGeneration) return;
    if (dir == null) {
      _nativeLoaded = false;
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
      );
      return;
    }

    final file = File(
      p.join(dir.path, 'mneme_recitation_${_playerId}_$gen.wav'),
    );
    await file.writeAsBytes(recording.toWavBytes(), flush: true);
    if (_disposed || gen != _loadGeneration) {
      await _deleteFileBestEffort(file);
      return;
    }

    try {
      final nativeMs = await _channel.invokeMethod<int>('load', {
        'playerId': _playerId,
        'path': file.path,
      });
      if (_disposed || gen != _loadGeneration) {
        _nativeLoaded = true;
        await _releaseNative();
        await _deleteFileBestEffort(file);
        return;
      }
      _tempFile = file;
      _nativeLoaded = true;
      final finalDuration = nativeMs != null && nativeMs > 0
          ? Duration(milliseconds: nativeMs)
          : duration;
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: finalDuration,
      );
    } on MissingPluginException catch (_) {
      await _deleteFileBestEffort(file);
      _nativeLoaded = false;
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
      );
    } on PlatformException catch (e) {
      await _deleteFileBestEffort(file);
      _nativeLoaded = false;
      _state.value = RecordingPlaybackState(
        hasRecording: true,
        duration: duration,
        error: e.message ?? '$e',
      );
    }
  }

  @override
  Future<void> play() async {
    if (_disposed || !_state.value.hasRecording) return;
    if (!_nativeLoaded) {
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.idle,
        error: 'Playback is not supported on this platform',
      );
      return;
    }
    try {
      await _channel.invokeMethod<void>('play', {'playerId': _playerId});
      if (_disposed) return;
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.playing,
        clearError: true,
      );
      _startPolling();
    } on MissingPluginException catch (e) {
      _stopPolling();
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.idle,
        error: '$e',
      );
    } on PlatformException catch (e) {
      _stopPolling();
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.idle,
        error: e.message ?? '$e',
      );
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed || !_state.value.isPlaying) return;
    _stopPolling();
    try {
      await _channel.invokeMethod<void>('pause', {'playerId': _playerId});
      if (_disposed) return;
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.paused,
      );
    } on MissingPluginException catch (e) {
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.paused,
        error: '$e',
      );
    } on PlatformException catch (e) {
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.paused,
        error: e.message ?? '$e',
      );
    }
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || !_state.value.hasRecording) return;
    final clamped = _clampDuration(position, _state.value.duration);
    _state.value = _state.value.copyWith(position: clamped, clearError: true);
    if (!_nativeLoaded) return;
    try {
      await _channel.invokeMethod<void>('seek', {
        'playerId': _playerId,
        'positionMs': clamped.inMilliseconds,
      });
    } on MissingPluginException catch (e) {
      _state.value = _state.value.copyWith(error: '$e');
    } on PlatformException catch (e) {
      _state.value = _state.value.copyWith(error: e.message ?? '$e');
    }
  }

  @override
  Future<void> clear() async {
    ++_loadGeneration;
    _stopPolling();
    await _releaseNative();
    await _deleteTempFile();
    if (!_disposed) {
      _state.value = const RecordingPlaybackState();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_loadGeneration;
    _stopPolling();
    if (identical(_channel, _defaultChannel)) {
      _instances.remove(_playerId);
    } else {
      _channel.setMethodCallHandler(null);
    }
    await _releaseNative();
    await _deleteTempFile();
    _state.dispose();
  }

  void _startPolling() {
    _stopPolling();
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      unawaited(_pollPosition());
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _pollPosition() async {
    if (_disposed || !_state.value.isPlaying) return;
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'position',
        {'playerId': _playerId},
      );
      if (_disposed || !_state.value.isPlaying || result == null) return;
      final isPlaying = result['isPlaying'] as bool? ?? false;
      if (!isPlaying) {
        _onCompleted();
        return;
      }
      final positionMs = (result['positionMs'] as num?)?.toInt() ?? 0;
      final rawDurationMs = (result['durationMs'] as num?)?.toInt();
      final duration = rawDurationMs != null && rawDurationMs > 0
          ? Duration(milliseconds: rawDurationMs)
          : _state.value.duration;
      final position = _clampDuration(
        Duration(milliseconds: positionMs),
        duration,
      );
      _state.value = _state.value.copyWith(
        position: position,
        duration: duration,
      );
    } on Object catch (_) {
      // Best-effort polling.
    }
  }

  void _onCompleted() {
    _stopPolling();
    if (!_disposed && _state.value.hasRecording) {
      _state.value = _state.value.copyWith(
        status: RecordingPlaybackStatus.idle,
        position: Duration.zero,
        clearError: true,
      );
    }
  }

  Future<Directory?> _resolveTempDir() async {
    final getter = _tempDirectory;
    try {
      // coverage:ignore-start
      return getter != null ? await getter() : await getTemporaryDirectory();
      // coverage:ignore-end
    } on MissingPluginException catch (_) {
      return null;
      // ignore: avoid_catching_errors -- pure Dart/widget tests may lack a binding or plugin.
    } on FlutterError catch (_) {
      return null;
    }
  }

  Future<void> _releaseNative() async {
    final wasLoaded = _nativeLoaded;
    _nativeLoaded = false;
    if (!wasLoaded) return;
    try {
      await _channel.invokeMethod<void>('release', {'playerId': _playerId});
    } on Object catch (_) {}
  }

  Future<void> _deleteTempFile() async {
    final file = _tempFile;
    _tempFile = null;
    if (file != null) {
      await _deleteFileBestEffort(file);
    }
  }

  static Future<void> _deleteFileBestEffort(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } on Object catch (_) {}
  }

  static Duration _clampDuration(Duration value, Duration max) {
    if (value < Duration.zero) return Duration.zero;
    if (max > Duration.zero && value > max) return max;
    return value;
  }
}
