// coverage:ignore-file
import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/resource_types.dart';

export 'package:mneme/resources/resource_types.dart';

/// Handle to a resource stored in browser Cache Storage / OPFS.
class ResourceHandle {
  const ResourceHandle(this.path);

  final String path;
}

@JS('MnemeWebStorage.downloadAndStore')
external JSPromise<JSString> _jsDownloadAndStore(
  JSString namespace,
  JSString id,
  JSString url,
  JSString expectedSha256,
  JSNumber expectedSize,
  JSFunction onProgress,
);

@JS('MnemeWebStorage.downloadStoreAndGunzip')
external JSPromise<JSUint8Array?> _jsDownloadStoreAndGunzip(
  JSString namespace,
  JSString id,
  JSString url,
  JSString expectedSha256,
  JSNumber expectedSize,
  JSFunction onProgress,
);

@JS('MnemeWebStorage.hasKeySync')
external JSBoolean _jsHasKeySync(JSString namespace, JSString id);

@JS('MnemeWebStorage.getShaSync')
external JSString? _jsGetShaSync(JSString namespace, JSString id);

@JS('MnemeWebStorage.hasMatchingSha')
external JSPromise<JSBoolean> _jsHasMatchingSha(
  JSString namespace,
  JSString id,
  JSString expectedSha256,
);

@JS('MnemeWebStorage.markReadySync')
external void _jsMarkReadySync(
  JSString namespace,
  JSString id,
  JSString sha256,
);

@JS('MnemeWebStorage.unmarkReadySync')
external void _jsUnmarkReadySync(JSString namespace, JSString id);

@JS('MnemeWebStorage.readGunzipped')
external JSPromise<JSUint8Array?> _jsReadGunzipped(
  JSString namespace,
  JSString id, [
  JSFunction? onProgress,
]);

@JS('MnemeWebStorage.remove')
external JSPromise<JSAny?> _jsRemove(JSString namespace, JSString id);

@JS('MnemeWebStorage.abort')
external void _jsAbort(JSString namespace, JSString id);

@JS('MnemeWebStorage.getActiveCorpusDbSync')
external JSString? _jsGetActiveCorpusDbSync(JSString lang);

@JS('MnemeWebStorage.setActiveCorpusDbSync')
external void _jsSetActiveCorpusDbSync(JSString lang, JSString dbName);

/// Reads the last active browser corpus database name for [language].
String? readActiveCorpusDbSync(String language) =>
    _jsGetActiveCorpusDbSync(language.toJS)?.toDart;

/// Records the active browser corpus database name for [language].
void writeActiveCorpusDbSync(String language, String dbName) =>
    _jsSetActiveCorpusDbSync(language.toJS, dbName.toJS);

/// Reads the recorded SHA-256 hex digest for a cached resource synchronously.
String? readCachedResourceShaSync(String namespace, String id) =>
    _jsGetShaSync(namespace.toJS, id.toJS)?.toDart;

/// Reads the recorded SHA-256 hex digest for a cached corpus pack.
String? readCachedCorpusShaSync(String id) =>
    readCachedResourceShaSync('corpora', id);

/// Removes only the sync presence marker for [id] while preserving its
/// verified blob in Cache Storage so retries skip network transfer.
void unmarkReadyCachedResource(String namespace, String id) =>
    _jsUnmarkReadySync(namespace.toJS, id.toJS);

/// Reads and decompresses a cached corpus/module archive from browser storage.
Future<Uint8List?> readCachedResourceBytes(
  String namespace,
  String id, {
  InstallCancelToken? cancelToken,
  void Function(int processedBytes, int totalBytes)? onProgress,
}) async {
  if (cancelToken?.isCanceled ?? false) {
    throw InstallCanceledException(id);
  }
  void onCancel() => _jsAbort(namespace.toJS, id.toJS);
  cancelToken?.addListener(onCancel);
  try {
    final progressFn = (onProgress != null && id.endsWith('.gz'))
        ? ((JSNumber processed, JSNumber total) {
            if (cancelToken?.isCanceled ?? false) {
              _jsAbort(namespace.toJS, id.toJS);
              return;
            }
            onProgress(processed.toDartInt, total.toDartInt);
          }).toJS
        : null;
    final result = progressFn != null
        ? await _jsReadGunzipped(namespace.toJS, id.toJS, progressFn).toDart
        : await _jsReadGunzipped(namespace.toJS, id.toJS).toDart;
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(id);
    }
    final bytes = result?.toDart;
    if (bytes == null) return null;
    if (id.endsWith('.zst') || isZstdBytes(bytes)) {
      if (onProgress != null || cancelToken != null) {
        return await decodeZstdBytesAsync(
          bytes,
          onProgress: onProgress,
          isCanceled: () => cancelToken?.isCanceled ?? false,
          resourceId: id,
        );
      }
      return decodeZstdBytes(bytes);
    }
    return bytes;
  } on Object catch (error) {
    if ((cancelToken?.isCanceled ?? false) ||
        '$error'.contains('MNEME_CANCELED')) {
      throw InstallCanceledException(id);
    }
    rethrow;
  } finally {
    cancelToken?.removeListener(onCancel);
  }
}

/// Reads and decompresses a cached corpus pack from browser storage.
Future<Uint8List?> readCachedCorpusBytes(
  String id, {
  InstallCancelToken? cancelToken,
  void Function(int processedBytes, int totalBytes)? onProgress,
}) => readCachedResourceBytes(
  'corpora',
  id,
  cancelToken: cancelToken,
  onProgress: onProgress,
);

/// Browser-backed [ResourceInstaller] storing verified packs in Cache Storage.
class ResourceInstaller {
  ResourceInstaller({
    required this.namespace,
  });

  final String namespace;

  Future<ResourceHandle> install(
    String id,
    Uri url,
    String expectedSha256, {
    int? expectedSize,
    InstallCancelToken? cancelToken,
    void Function(InstallProgress progress)? onProgress,
  }) async {
    _assertSafeId(id);
    if (await isInstalled(id, expectedSha256)) {
      return pathFor(id);
    }
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(id);
    }

    final progressFn = ((JSNumber received, JSNumber total) {
      if (cancelToken?.isCanceled ?? false) {
        _jsAbort(namespace.toJS, id.toJS);
        return;
      }
      onProgress?.call(
        InstallProgress(
          receivedBytes: received.toDartInt,
          totalBytes: total.toDartInt,
        ),
      );
    }).toJS;

    try {
      final actualSha = (await _jsDownloadAndStore(
        namespace.toJS,
        id.toJS,
        url.toString().toJS,
        expectedSha256.toLowerCase().toJS,
        (expectedSize ?? 0).toJS,
        progressFn,
      ).toDart).toDart;

      if (cancelToken?.isCanceled ?? false) {
        await uninstall(id);
        throw InstallCanceledException(id);
      }
      if (actualSha != expectedSha256.toLowerCase()) {
        throw HashMismatchException(id, actualSha);
      }
      return pathFor(id);
    } on Object catch (error) {
      if (cancelToken?.isCanceled ?? false) {
        throw InstallCanceledException(id);
      }
      final message = '$error';
      if (message.contains('MNEME_CANCELED')) {
        throw InstallCanceledException(id);
      }
      if (message.startsWith('MNEME_HASH_MISMATCH:')) {
        throw HashMismatchException(
          id,
          message.substring('MNEME_HASH_MISMATCH:'.length),
        );
      }
      rethrow;
    }
  }

  /// Downloads (if absent or hash mismatched), verifies SHA-256, persists the
  /// gzipped bytes in Cache Storage, and returns the gunzipped payload in a
  /// single pass.
  Future<Uint8List?> installAndReadGunzipped(
    String id,
    Uri url,
    String expectedSha256, {
    int? expectedSize,
    InstallCancelToken? cancelToken,
    void Function(InstallProgress progress)? onProgress,
  }) async {
    _assertSafeId(id);
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(id);
    }

    final progressFn = _buildProgressCallback(
      id,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );

    try {
      final result = await _jsDownloadStoreAndGunzip(
        namespace.toJS,
        id.toJS,
        url.toString().toJS,
        expectedSha256.toLowerCase().toJS,
        (expectedSize ?? 0).toJS,
        progressFn,
      ).toDart;

      if (cancelToken?.isCanceled ?? false) {
        await uninstall(id);
        throw InstallCanceledException(id);
      }
      final bytes = result?.toDart;
      if (bytes == null) return null;
      return id.endsWith('.zst') ? decodeZstdBytes(bytes) : bytes;
    } on Object catch (error, stackTrace) {
      _rethrowMappedError(id, error, stackTrace, cancelToken: cancelToken);
    }
  }

  JSFunction _buildProgressCallback(
    String id, {
    InstallCancelToken? cancelToken,
    void Function(InstallProgress progress)? onProgress,
  }) {
    return ((JSNumber received, JSNumber total) {
      if (cancelToken?.isCanceled ?? false) {
        _jsAbort(namespace.toJS, id.toJS);
        return;
      }
      onProgress?.call(
        InstallProgress(
          receivedBytes: received.toDartInt,
          totalBytes: total.toDartInt,
        ),
      );
    }).toJS;
  }

  Never _rethrowMappedError(
    String id,
    Object error,
    StackTrace stackTrace, {
    InstallCancelToken? cancelToken,
  }) {
    if (cancelToken?.isCanceled ?? false) {
      throw InstallCanceledException(id);
    }
    final message = '$error';
    if (message.contains('MNEME_CANCELED')) {
      throw InstallCanceledException(id);
    }
    if (message.startsWith('MNEME_HASH_MISMATCH:')) {
      throw HashMismatchException(
        id,
        message.substring('MNEME_HASH_MISMATCH:'.length),
      );
    }
    Error.throwWithStackTrace(error, stackTrace);
  }

  void abort(String id) => _jsAbort(namespace.toJS, id.toJS);

  void markReady(String id, String sha256) {
    _assertSafeId(id);
    _jsMarkReadySync(namespace.toJS, id.toJS, sha256.toLowerCase().toJS);
  }

  ResourceHandle pathFor(String id) {
    _assertSafeId(id);
    return ResourceHandle('$namespace/$id');
  }

  Future<void> uninstall(String id) async {
    _assertSafeId(id);
    await _jsRemove(namespace.toJS, id.toJS).toDart;
  }

  Future<bool> isInstalled(String id, String expectedSha256) async {
    _assertSafeId(id);
    final result = await _jsHasMatchingSha(
      namespace.toJS,
      id.toJS,
      expectedSha256.toLowerCase().toJS,
    ).toDart;
    return result.toDart;
  }

  bool exists(String id) {
    _assertSafeId(id);
    return _jsHasKeySync(namespace.toJS, id.toJS).toDart;
  }

  void _assertSafeId(String id) {
    if (id.isEmpty ||
        id == '.' ||
        id == '..' ||
        !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'must be a plain file name');
    }
  }
}
