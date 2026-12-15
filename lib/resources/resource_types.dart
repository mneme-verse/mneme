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

/// Cooperative cancellation for installs.
class InstallCancelToken {
  bool _canceled = false;

  bool get isCanceled => _canceled;

  void cancel() => _canceled = true;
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

/// Lifecycle of one offline resource.
enum ResourcePhase {
  /// No install attempted yet.
  notInstalled,

  /// Bytes are being downloaded.
  downloading,

  /// Download finished; SHA-256 verification is running.
  verifying,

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
