import 'package:flutter/foundation.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';

/// Playback lifecycle status for a recorded recitation.
enum RecordingPlaybackStatus {
  /// Stopped or ready at the beginning.
  idle,

  /// Actively playing audio.
  playing,

  /// Paused mid-recording.
  paused,
}

/// Snapshot of post-recitation audio playback state.
@immutable
class RecordingPlaybackState {
  /// Creates a playback state snapshot.
  const RecordingPlaybackState({
    this.status = RecordingPlaybackStatus.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.hasRecording = false,
    this.error,
  });

  /// Current playback status.
  final RecordingPlaybackStatus status;

  /// Current playback position.
  final Duration position;

  /// Total duration of the loaded recording.
  final Duration duration;

  /// Whether a recording is currently loaded and available to show.
  final bool hasRecording;

  /// Last playback failure message, if any.
  final String? error;

  /// Whether audio is currently playing.
  bool get isPlaying => status == RecordingPlaybackStatus.playing;

  /// Whether audio is currently paused.
  bool get isPaused => status == RecordingPlaybackStatus.paused;

  /// Returns a copy with updated fields.
  RecordingPlaybackState copyWith({
    RecordingPlaybackStatus? status,
    Duration? position,
    Duration? duration,
    bool? hasRecording,
    String? error,
    bool clearError = false,
  }) {
    return RecordingPlaybackState(
      status: status ?? this.status,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      hasRecording: hasRecording ?? this.hasRecording,
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RecordingPlaybackState &&
        other.status == status &&
        other.position == position &&
        other.duration == duration &&
        other.hasRecording == hasRecording &&
        other.error == error;
  }

  @override
  int get hashCode =>
      Object.hash(status, position, duration, hasRecording, error);
}

/// Platform abstraction for playing back a recorded recitation take.
abstract class RecordingPlayer {
  /// Observable playback state.
  ValueListenable<RecordingPlaybackState> get state;

  /// Loads [recording] into the player, replacing any previous take.
  Future<void> load(RecordedAudio recording);

  /// Starts or resumes playback of the loaded recording.
  Future<void> play();

  /// Pauses active playback.
  Future<void> pause();

  /// Seeks playback to [position].
  Future<void> seek(Duration position);

  /// Clears and releases any loaded recording.
  Future<void> clear();

  /// Releases all player resources.
  Future<void> dispose();
}
