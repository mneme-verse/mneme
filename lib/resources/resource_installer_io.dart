import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/resources/resource_types.dart';

export 'package:mneme/resources/resource_types.dart';

/// Downloads a locked resource, verifies it against its pinned SHA-256 and
/// installs it atomically: bytes land in a `<id>.part` file next to the
/// final destination, and only a fully verified download is renamed into
/// place.
///
/// A canceled or failed install never touches the destination file.
class ResourceInstaller {
  ResourceInstaller({
    required this._client,
    required this.destinationDir,
    this.maxRetries = 5,
    this.retryDelay = defaultRetryDelay,
    this.chunkTimeout = const Duration(seconds: 30),
  });

  final http.Client _client;
  final Directory destinationDir;

  /// Maximum consecutive retries without forward byte progress before failing.
  final int maxRetries;

  /// Backoff delay before retry `attempt` (0-indexed).
  final Duration Function(int attempt) retryDelay;

  /// Inactivity timeout for response headers and each streamed chunk.
  final Duration chunkTimeout;

  /// Exponential backoff: 1s, 2s, 4s, 8s, 16s.
  static Duration defaultRetryDelay(int attempt) =>
      Duration(seconds: 1 << attempt.clamp(0, 4));

  /// Installs a resource as `destinationDir/<id>` unless a file with the
  /// expected hash is already there.
  ///
  /// [onProgress] receives cumulative byte counts. Throws
  /// [InstallCanceledException] when [cancelToken] is canceled and
  /// [HashMismatchException] when verification fails.
  Future<File> install(
    String id,
    Uri url,
    String expectedSha256, {
    int? expectedSize,
    InstallCancelToken? cancelToken,
    void Function(InstallProgress progress)? onProgress,
  }) async {
    final destination = _destinationFor(id);
    if (await _fileMatches(destination, expectedSha256)) {
      return destination;
    }

    await destinationDir.create(recursive: true);
    final partial = File('${destination.path}.part');
    if (partial.existsSync() &&
        (expectedSize == null || _prefixLength(partial) == expectedSize) &&
        await _fileMatches(partial, expectedSha256)) {
      if (cancelToken?.isCanceled ?? false) {
        throw InstallCanceledException(id);
      }
      return _promotePartial(id, partial, destination);
    }
    // Resume interrupted downloads: a surviving `.part` file restarts the
    // transfer where it stalled (app switch, screen lock, Doze, dead zone)
    // instead of from zero. Both release CDNs honor Range; a server that
    // answers 200 restarts cleanly, and 416 (stale oversized part) does too.
    var consecutiveFailures = 0;
    var restartedCleanly = false;
    while (true) {
      if (cancelToken?.isCanceled ?? false) {
        throw InstallCanceledException(id);
      }
      final resumeFrom = _prefixLength(partial);
      try {
        return await _attemptInstall(
          id: id,
          url: url,
          expectedSha256: expectedSha256,
          expectedSize: expectedSize,
          cancelToken: cancelToken,
          onProgress: onProgress,
          partial: partial,
          destination: destination,
          resumeFrom: resumeFrom,
        );
      } on _RestartCleanly {
        // The prefix cannot be continued: wipe it and transfer once from
        // zero. A second restart signal is a server failure, not a stale
        // prefix, so it propagates.
        if (restartedCleanly) {
          throw HttpException('Server refused range resume for $url');
        }
        restartedCleanly = true;
        if (partial.existsSync()) partial.deleteSync();
      } catch (error) {
        if (cancelToken?.isCanceled ?? false) {
          throw InstallCanceledException(id);
        }
        if (!_isTransientError(error)) {
          rethrow;
        }
        final afterFailure = _prefixLength(partial);
        if (afterFailure > resumeFrom) {
          // Forward progress was saved to `.part`; reset the stall budget
          // so large multi-hundred-MB downloads survive multiple brief drops.
          consecutiveFailures = 0;
          restartedCleanly = false;
        } else {
          consecutiveFailures++;
        }
        if (consecutiveFailures > maxRetries) {
          rethrow;
        }
        await _waitForRetry(
          retryDelay(consecutiveFailures > 0 ? consecutiveFailures - 1 : 0),
          id: id,
          cancelToken: cancelToken,
        );
      }
    }
  }

  /// Transfers one attempt, resuming from [resumeFrom] when positive.
  /// Throws [_RestartCleanly] when the server refuses the prefix.
  Future<File> _attemptInstall({
    required String id,
    required Uri url,
    required String expectedSha256,
    required int? expectedSize,
    required InstallCancelToken? cancelToken,
    required void Function(InstallProgress progress)? onProgress,
    required File partial,
    required File destination,
    required int resumeFrom,
  }) async {
    final digestSink = _DigestCollector();
    final hasher = sha256.startChunkedConversion(digestSink);
    if (resumeFrom > 0) {
      await partial.openRead().forEach(hasher.add);
    }
    var received = resumeFrom;
    var total = expectedSize;
    final sink = partial.openWrite(
      mode: resumeFrom > 0 ? FileMode.append : FileMode.write,
    );

    try {
      final response = await _sendRange(url, resumeFrom).timeout(chunkTimeout);
      if (response.statusCode == 416 && resumeFrom > 0) {
        await response.stream.drain<void>();
        throw const _RestartCleanly();
      }
      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.stream.drain<void>();
        if (_isTransientStatus(response.statusCode)) {
          throw _TransientHttpException(
            'Unexpected status ${response.statusCode} for $url',
          );
        }
        throw HttpException(
          'Unexpected status ${response.statusCode} for $url',
        );
      }
      if (response.statusCode == 200 && resumeFrom > 0) {
        // The server ignored Range: cancel the redundant body at once
        // instead of draining hundreds of megabytes, then restart.
        await response.stream.listen(null).cancel();
        throw const _RestartCleanly();
      }
      if (response.statusCode == 206 && !_rangeStartsAt(response, resumeFrom)) {
        // A proxy answered a different slice than requested: appending
        // it would waste the transfer and fail the hash at the end.
        await response.stream.listen(null).cancel();
        throw const _RestartCleanly();
      }
      total =
          expectedSize ??
          (response.statusCode == 206
              ? resumeFrom + (response.contentLength ?? 0)
              : response.contentLength ?? 0);
      await for (final chunk in response.stream.timeout(chunkTimeout)) {
        if (cancelToken?.isCanceled ?? false) {
          // The `await for` below cancels its subscription when this
          // throws; the stream must not be drained manually here.
          throw InstallCanceledException(id);
        }
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        onProgress?.call(
          InstallProgress(receivedBytes: received, totalBytes: total),
        );
      }
      await sink.flush();
      await sink.close();
      hasher.close();

      final actualSha256 = digestSink.digest.toString();
      if (actualSha256 != expectedSha256) {
        throw HashMismatchException(id, actualSha256);
      }
      if (expectedSize != null && received != expectedSize) {
        throw HashMismatchException(id, actualSha256);
      }
      // A cancel that lands after the last chunk (from a final progress
      // callback, or while flushing and hashing) must still win: the
      // verified file is never installed after cancellation.
      if (cancelToken?.isCanceled ?? false) {
        throw InstallCanceledException(id);
      }

      // Atomic cutover: rename(2) replaces the destination atomically on
      // the supported POSIX targets (Android, Linux), so a crash can
      // leave the old or the new file behind, never a missing resource.
      return await _promotePartial(id, partial, destination);
    } catch (error) {
      await sink.close();
      if (error is HashMismatchException || error is _RestartCleanly) {
        // A wrong prefix can never resume: drop it so the next attempt
        // starts clean. Canceled and failed transfers keep their prefix
        // for resume.
        if (partial.existsSync()) partial.deleteSync();
      }
      rethrow;
    }
  }

  /// Sends GET, asking to resume from [from] when positive.
  Future<http.StreamedResponse> _sendRange(Uri url, int from) {
    final request = http.Request('GET', url)
      ..followRedirects = true
      ..maxRedirects = 5;
    if (from > 0) request.headers['Range'] = 'bytes=$from-';
    return _client.send(request);
  }

  /// Whether a 206 response continues at [from], per its Content-Range.
  /// A missing or mismatched range means a proxy answered a different
  /// slice: appending it would corrupt the file and fail the hash.
  bool _rangeStartsAt(http.StreamedResponse response, int from) {
    final header = response.headers['content-range'];
    if (header == null) return false;
    return header.startsWith('bytes $from-');
  }

  /// Length of a resumable prefix, zero when absent.
  int _prefixLength(File partial) {
    if (!partial.existsSync()) return 0;
    return partial.lengthSync();
  }

  Future<File> _promotePartial(
    String id,
    File partial,
    File destination,
  ) async {
    final staleBackup = File('${destination.path}.bak');
    if (staleBackup.existsSync()) {
      staleBackup.deleteSync();
    }
    await partial.rename(destination.path);
    final staleMarker = _shaMarkerFor(id);
    if (staleMarker.existsSync()) {
      staleMarker.deleteSync();
    }
    return destination;
  }

  /// Destination file for [id] without touching the filesystem.
  File pathFor(String id) => _destinationFor(id);

  /// Removes an installed resource. Missing files are not an error.
  Future<void> uninstall(String id) async {
    final destination = _destinationFor(id);
    if (destination.existsSync()) {
      destination.deleteSync();
    }
    for (final suffix in ['.part', '.bak', '.sha256']) {
      final leftover = File('${destination.path}$suffix');
      if (leftover.existsSync()) {
        leftover.deleteSync();
      }
    }
  }

  /// True when [id] is installed with the expected bytes (either the raw
  /// file or a `.sha256` sidecar written after unpacking and deleting `.gz`).
  Future<bool> isInstalled(String id, String expectedSha256) async {
    final destination = _destinationFor(id);
    if (destination.existsSync()) {
      return _fileMatches(destination, expectedSha256);
    }
    final marker = _shaMarkerFor(id);
    if (marker.existsSync()) {
      return marker.readAsStringSync().trim().toLowerCase() ==
          expectedSha256.toLowerCase();
    }
    return false;
  }

  /// True when a file (or its `.sha256` unpacked marker) exists for [id].
  /// Launch gate only; use [isInstalled] when the bytes must be verified.
  bool exists(String id) =>
      _destinationFor(id).existsSync() || _shaMarkerFor(id).existsSync();

  File _shaMarkerFor(String id) => File('${_destinationFor(id).path}.sha256');

  File _destinationFor(String id) {
    if (!_isSafeFileName(id)) {
      throw ArgumentError.value(id, 'id', 'must be a plain file name');
    }
    return File(
      '${destinationDir.path}${Platform.pathSeparator}$id',
    );
  }

  /// File names must be single path segments so a manifest-controlled id
  /// can never escape [destinationDir]. The allowlist rejects separators,
  /// drive prefixes and dot segments in one check.
  bool _isSafeFileName(String id) {
    if (id.isEmpty || id == '.' || id == '..') return false;
    return RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(id);
  }

  Future<bool> _fileMatches(File file, String expectedSha256) async {
    if (!file.existsSync()) return false;
    // Stream the hash: installed models are hundreds of megabytes and
    // must never be buffered fully in memory for a validity check.
    final collector = _DigestCollector();
    final hasher = sha256.startChunkedConversion(collector);
    try {
      await file.openRead().forEach(hasher.add);
    } finally {
      hasher.close();
    }
    return collector.digest.toString() == expectedSha256.toLowerCase();
  }

  bool _isTransientError(Object error) {
    return error is http.ClientException ||
        error is SocketException ||
        error is TimeoutException ||
        error is TlsException ||
        error is _TransientHttpException;
  }

  bool _isTransientStatus(int statusCode) {
    return statusCode == 408 ||
        statusCode == 429 ||
        (statusCode >= 500 && statusCode < 600);
  }

  Future<void> _waitForRetry(
    Duration delay, {
    required String id,
    required InstallCancelToken? cancelToken,
  }) async {
    const step = Duration(milliseconds: 100);
    var remaining = delay;
    while (remaining > Duration.zero) {
      if (cancelToken?.isCanceled ?? false) {
        throw InstallCanceledException(id);
      }
      final slice = remaining < step ? remaining : step;
      await Future<void>.delayed(slice);
      remaining -= slice;
    }
  }
}

/// Collects the final [Digest] produced by a chunked hash conversion.
class _DigestCollector implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest data) {
    digest = data;
  }

  @override
  void close() {}
}

/// Signals that the server refused the resume prefix: the caller wipes
/// it and transfers once from zero.
class _RestartCleanly implements Exception {
  const _RestartCleanly();
}

/// Transient HTTP status (408, 429, 5xx) that can be retried.
class _TransientHttpException extends HttpException {
  const _TransientHttpException(super.message);
}
