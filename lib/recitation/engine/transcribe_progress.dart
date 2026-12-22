/// Stage of preparing a transcription engine before audio capture starts.
enum TranscribePrepareStage {
  /// Fetching WebAssembly runtime or speech model files over the network.
  downloading,

  /// Decompressing and initializing the speech model in memory.
  loading,
}

/// Snapshot of engine preparation progress reported before live capture begins.
class TranscribePrepareProgress {
  /// Creates a preparation progress snapshot.
  const TranscribePrepareProgress({
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
  });

  /// Active preparation stage.
  final TranscribePrepareStage stage;

  /// Total bytes received so far across active downloads.
  final int receivedBytes;

  /// Combined expected size in bytes across active downloads, or `0` when
  /// unknown.
  final int totalBytes;

  /// Progress fraction in `0.0..1.0` when downloading with a known total size,
  /// or `null` for indeterminate progress (loading or unknown size).
  double? get fraction =>
      stage == TranscribePrepareStage.downloading && totalBytes > 0
      ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
      : null;
}
