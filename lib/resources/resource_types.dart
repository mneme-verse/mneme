/// Thrown when a download is canceled through [InstallCancelToken].
class InstallCanceledException implements Exception {
  const InstallCanceledException(this.resourceId);

  final String resourceId;

  @override
  String toString() => 'InstallCanceledException($resourceId)';
}

/// Thrown when downloaded bytes do not match the locked SHA-256.
class HashMismatchException implements Exception {
  const HashMismatchException(this.resourceId, this.actualSha256);

  final String resourceId;
  final String actualSha256;

  @override
  String toString() => 'HashMismatchException($resourceId, $actualSha256)';
}

/// Cooperative cancellation for installs and archive extractions.
class InstallCancelToken {
  bool _canceled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCanceled => _canceled;

  /// Registers [listener] to be called when [cancel] runs.
  ///
  /// If already canceled, [listener] is invoked immediately.
  void addListener(void Function() listener) {
    if (_canceled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  /// Unregisters a previously added [listener].
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_canceled) return;
    _canceled = true;
    final listeners = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

/// Progress of an in-flight download.
class InstallProgress {
  const InstallProgress({
    required this.receivedBytes,
    required this.totalBytes,
  });

  final int receivedBytes;

  /// Total bytes from the locked resource, or the server's content length
  /// when unknown.
  final int totalBytes;
}

/// Stage within archive extraction and database preparation.
enum ExtractionStage {
  /// Decompressing archive bytes (progress reported in compressed bytes).
  extracting,

  /// Finalizing the extracted database (body carry-over, rename, OPFS write).
  preparing,
}

/// Progress update emitted while unpacking a compressed database archive.
class ExtractionProgress {
  const ExtractionProgress({
    required this.stage,
    this.processedBytes = 0,
    this.totalBytes = 0,
  });

  final ExtractionStage stage;
  final int processedBytes;
  final int totalBytes;
}

/// Lifecycle of one offline resource.
enum ResourcePhase {
  /// No install attempted yet.
  notInstalled,

  /// Bytes are being downloaded.
  downloading,

  /// Download finished; SHA-256 verification is running.
  verifying,

  /// Verified archive bytes are being decompressed.
  extracting,

  /// Decompressed database is being finalized (carry-over, rename, OPFS init).
  preparing,

  /// Verified bytes are being moved into place.
  installing,

  /// The resource is installed with the expected hash.
  installed,

  /// The last install attempt failed or was canceled.
  failed,
}

/// State of one resource, exposed through `ResourceRepository.states`.
class ResourceState {
  const ResourceState({
    required this.id,
    required this.phase,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  const ResourceState.notInstalled(this.id)
    : phase = ResourcePhase.notInstalled,
      receivedBytes = 0,
      totalBytes = 0,
      error = null;

  final String id;
  final ResourcePhase phase;
  final int receivedBytes;
  final int totalBytes;
  final Object? error;

  ResourceState copyWith({
    ResourcePhase? phase,
    int? receivedBytes,
    int? totalBytes,
    Object? error,
  }) {
    return ResourceState(
      id: id,
      phase: phase ?? this.phase,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      error: error,
    );
  }
}
