// coverage:ignore-file
import 'dart:async';
import 'dart:typed_data';

import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/resource_installer_web.dart';
import 'package:mneme/resources/resource_locks.dart';

export 'package:mneme/resources/resource_types.dart';

/// Browser-backed [ResourceRepository].
///
/// When [demoMode] is true (no Cloudflare R2 base URL configured), corpus
/// packs and speech model descriptors complete immediately so the web app
/// opens with the bundled demo seed corpus. When [demoMode] is false, corpus
/// packs download from R2 into browser Cache Storage with SHA-256 verification.
class ResourceRepository {
  ResourceRepository({
    this.demoMode = false,
  }) : _models = ResourceInstaller(namespace: 'models'),
       _corpora = ResourceInstaller(namespace: 'corpora');

  ResourceRepository.web({bool demoMode = false}) : this(demoMode: demoMode);

  final bool demoMode;
  final ResourceInstaller _models;
  final ResourceInstaller _corpora;

  /// Localized notification text used on native platforms while downloading.
  String backgroundNotificationText = 'Downloading offline resources…';

  /// Localized notification text used on native platforms while extracting.
  String backgroundExtractionNotificationText = 'Extracting offline resources…';

  final _statesController = StreamController<ResourceState>.broadcast(
    sync: true,
  );
  final _states = <String, ResourceState>{};
  final _cancelTokens = <String, InstallCancelToken>{};

  Stream<ResourceState> get states => _statesController.stream;

  ResourceState stateOf(String id) =>
      _states[id] ?? ResourceState.notInstalled(id);

  Future<bool> isSpeechModelInstalled(LockedResource model) async {
    if (demoMode || model.url.startsWith('sherpa-onnx://')) {
      return _models.exists(model.id);
    }
    return _models.isInstalled(model.id, model.sha256);
  }

  bool isModelPresent(String id) => _models.exists(id);

  ResourceHandle modelFile(String id) => _models.pathFor(id);

  bool isCorpusPackPresent(String id) => _corpora.exists(id);

  Future<bool> isCorpusPackInstalled(String id, String expectedSha256) async =>
      demoMode ? _corpora.exists(id) : _corpora.isInstalled(id, expectedSha256);

  bool isLanguageInstalled(String language) =>
      corpusPackCandidates(language).any(isCorpusPackPresent);

  Future<void> uninstallCorpusPack(String id) => _corpora.uninstall(id);

  final _ongoing = <String, _OngoingInstall>{};
  final _ongoingGunzip = <String, _OngoingGunzipInstall>{};

  Future<ResourceHandle> installModule(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    bool isModel = false,
    String? fallbackUrl,
  }) async {
    final installer = isModel ? _models : _corpora;
    if (demoMode) {
      installer.markReady(id, sha256);
      _emit(
        ResourceState(
          id: id,
          phase: ResourcePhase.installed,
          receivedBytes: sizeBytes ?? 1,
          totalBytes: sizeBytes ?? 1,
        ),
      );
      return installer.pathFor(id);
    }
    return _installWithFallback(
      id: id,
      url: url,
      fallbackUrl: fallbackUrl,
      sha256: sha256,
      sizeBytes: sizeBytes,
      installer: installer,
    );
  }

  bool isModulePresent(String id, {bool isModel = false}) =>
      (isModel ? _models : _corpora).exists(id);

  Future<bool> isModuleInstalled(
    String id,
    String expectedSha256, {
    bool isModel = false,
  }) async {
    final installer = isModel ? _models : _corpora;
    return demoMode
        ? installer.exists(id)
        : installer.isInstalled(id, expectedSha256);
  }

  Future<void> uninstallModule(String id, {bool isModel = false}) =>
      (isModel ? _models : _corpora).uninstall(id);

  Future<Uint8List?> readGunzippedModuleBytes(
    String id, {
    bool isModel = false,
  }) {
    if (demoMode) return Future.value();
    return readCachedResourceBytes(isModel ? 'models' : 'corpora', id);
  }

  /// Downloads (if absent/mismatched), verifies SHA-256, stores in Cache
  /// Storage, and returns gunzipped bytes in a single pass.
  Future<Uint8List?> installAndReadGunzippedModuleBytes(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    bool isModel = false,
    String? fallbackUrl,
  }) async {
    if (demoMode) return null;
    final installer = isModel ? _models : _corpora;
    final primary = LockedResource(
      id: id,
      url: url,
      sha256: sha256,
      sizeBytes: sizeBytes ?? 0,
    );
    final hasFallback = fallbackUrl != null && fallbackUrl != url;
    try {
      return await _installAndReadSingleFlight(
        primary,
        installer,
        suppressFailureEmit: hasFallback,
      );
    } on InstallCanceledException {
      rethrow;
    } on Object {
      if (!hasFallback) rethrow;
      return _installAndReadSingleFlight(
        LockedResource(
          id: id,
          url: fallbackUrl,
          sha256: sha256,
          sizeBytes: sizeBytes ?? 0,
        ),
        installer,
      );
    }
  }

  Future<Uint8List?> _installAndReadSingleFlight(
    LockedResource resource,
    ResourceInstaller installer, {
    bool suppressFailureEmit = false,
  }) async {
    while (true) {
      final ongoing = _ongoingGunzip[resource.id];
      if (ongoing == null) break;
      if (_sameBytes(ongoing.resource, resource)) {
        return ongoing.future;
      }
      try {
        await ongoing.future;
      } on Object catch (_) {
        // Conflicting install failed; fall through and try ours.
      }
    }
    late final Future<Uint8List?> future;
    future =
        _runInstallAndRead(
          resource,
          installer,
          suppressFailureEmit: suppressFailureEmit,
        ).whenComplete(() {
          final current = _ongoingGunzip[resource.id];
          if (current != null && identical(current.future, future)) {
            _ongoingGunzip.remove(resource.id);
          }
        });
    _ongoingGunzip[resource.id] = _OngoingGunzipInstall(
      resource: resource,
      future: future,
    );
    return future;
  }

  Future<Uint8List?> _runInstallAndRead(
    LockedResource resource,
    ResourceInstaller installer, {
    bool suppressFailureEmit = false,
  }) async {
    final token = InstallCancelToken();
    _cancelTokens[resource.id] = token;
    _emit(
      ResourceState.notInstalled(resource.id).copyWith(
        phase: ResourcePhase.downloading,
        totalBytes: resource.sizeBytes,
      ),
    );
    try {
      final bytes = await installer.installAndReadGunzipped(
        resource.id,
        Uri.parse(resource.url),
        resource.sha256,
        expectedSize: resource.sizeBytes > 0 ? resource.sizeBytes : null,
        cancelToken: token,
        onProgress: (progress) {
          _emit(
            ResourceState(
              id: resource.id,
              phase: ResourcePhase.downloading,
              receivedBytes: progress.receivedBytes,
              totalBytes: progress.totalBytes,
            ),
          );
        },
      );
      _emit(
        ResourceState(
          id: resource.id,
          phase: ResourcePhase.installed,
          receivedBytes: resource.sizeBytes,
          totalBytes: resource.sizeBytes,
        ),
      );
      return bytes;
    } on InstallCanceledException {
      _emit(ResourceState.notInstalled(resource.id));
      rethrow;
    } catch (error) {
      if (!suppressFailureEmit) {
        _emit(
          ResourceState.notInstalled(resource.id).copyWith(
            phase: ResourcePhase.failed,
            error: error,
          ),
        );
      }
      rethrow;
    } finally {
      if (identical(_cancelTokens[resource.id], token)) {
        _cancelTokens.remove(resource.id);
      }
    }
  }

  Future<ResourceHandle> installSpeechModel(LockedResource model) async {
    // Web uses sherpa-onnx WASM streaming models loaded lazily inside the
    // recitation Web Worker rather than the 750 MB native GGUF file.
    if (demoMode || model.url.startsWith('sherpa-onnx://')) {
      _models.markReady(model.id, model.sha256);
      _emit(
        ResourceState(
          id: model.id,
          phase: ResourcePhase.installed,
          receivedBytes: model.sizeBytes,
          totalBytes: model.sizeBytes,
        ),
      );
      return _models.pathFor(model.id);
    }
    return _install(model, _models);
  }

  Future<ResourceHandle> installCorpusPack(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    String? fallbackUrl,
  }) async {
    if (demoMode) {
      _corpora.markReady(id, sha256);
      _emit(
        ResourceState(
          id: id,
          phase: ResourcePhase.installed,
          receivedBytes: sizeBytes ?? 1,
          totalBytes: sizeBytes ?? 1,
        ),
      );
      return _corpora.pathFor(id);
    }
    return _installWithFallback(
      id: id,
      url: url,
      fallbackUrl: fallbackUrl,
      sha256: sha256,
      sizeBytes: sizeBytes,
      installer: _corpora,
    );
  }

  Future<ResourceHandle> _installWithFallback({
    required String id,
    required String url,
    required String sha256,
    required ResourceInstaller installer,
    int? sizeBytes,
    String? fallbackUrl,
  }) async {
    final hasFallback = fallbackUrl != null && fallbackUrl != url;
    try {
      return await _install(
        LockedResource(
          id: id,
          url: url,
          sha256: sha256,
          sizeBytes: sizeBytes ?? 0,
        ),
        installer,
        suppressFailureEmit: hasFallback,
      );
    } on InstallCanceledException {
      rethrow;
    } on Object {
      if (!hasFallback) rethrow;
      return _install(
        LockedResource(
          id: id,
          url: fallbackUrl,
          sha256: sha256,
          sizeBytes: sizeBytes ?? 0,
        ),
        installer,
      );
    }
  }

  Future<ResourceHandle> _install(
    LockedResource resource,
    ResourceInstaller installer, {
    bool suppressFailureEmit = false,
  }) async {
    while (true) {
      final ongoing = _ongoing[resource.id];
      if (ongoing == null) break;
      if (_sameBytes(ongoing.resource, resource)) {
        return ongoing.future;
      }
      try {
        await ongoing.future;
      } on Object catch (_) {
        // Conflicting install failed; fall through and try ours.
      }
    }
    late final Future<ResourceHandle> future;
    future =
        _runInstall(
          resource,
          installer,
          suppressFailureEmit: suppressFailureEmit,
        ).whenComplete(() {
          final current = _ongoing[resource.id];
          if (current != null && identical(current.future, future)) {
            _ongoing.remove(resource.id);
          }
        });
    _ongoing[resource.id] = _OngoingInstall(
      resource: resource,
      future: future,
    );
    return future;
  }

  void cancel(String id) {
    _cancelTokens[id]?.cancel();
    _corpora.abort(id);
    _models.abort(id);
  }

  /// Runs archive extraction for [id], emitting [ResourcePhase.extracting] /
  /// [ResourcePhase.preparing] updates on [states] and honoring [cancel].
  Future<T> runExtraction<T>(
    String id,
    Future<T> Function(
      InstallCancelToken cancelToken,
      void Function(ExtractionProgress progress) onProgress,
    )
    run,
  ) async {
    final token = InstallCancelToken();
    _cancelTokens[id] = token;
    var lastTotalBytes = 0;
    _emit(ResourceState(id: id, phase: ResourcePhase.extracting));
    try {
      final result = await run(token, (progress) {
        final preparing = progress.stage == ExtractionStage.preparing;
        if (progress.totalBytes > 0) lastTotalBytes = progress.totalBytes;
        _emit(
          ResourceState(
            id: id,
            phase: preparing
                ? ResourcePhase.preparing
                : ResourcePhase.extracting,
            receivedBytes: preparing ? 0 : progress.processedBytes,
            totalBytes: preparing ? 0 : progress.totalBytes,
          ),
        );
      });
      _emit(
        ResourceState(
          id: id,
          phase: ResourcePhase.installed,
          receivedBytes: lastTotalBytes,
          totalBytes: lastTotalBytes,
        ),
      );
      return result;
    } on InstallCanceledException {
      _emit(ResourceState.notInstalled(id));
      rethrow;
    } catch (error) {
      _emit(
        ResourceState.notInstalled(id).copyWith(
          phase: ResourcePhase.failed,
          error: error,
        ),
      );
      rethrow;
    } finally {
      if (identical(_cancelTokens[id], token)) {
        _cancelTokens.remove(id);
      }
    }
  }

  Future<ResourceHandle> _runInstall(
    LockedResource resource,
    ResourceInstaller installer, {
    bool suppressFailureEmit = false,
  }) async {
    if (await installer.isInstalled(resource.id, resource.sha256)) {
      _emit(
        ResourceState(
          id: resource.id,
          phase: ResourcePhase.installed,
          totalBytes: resource.sizeBytes,
        ),
      );
      return installer.pathFor(resource.id);
    }

    final token = InstallCancelToken();
    _cancelTokens[resource.id] = token;
    _emit(
      ResourceState.notInstalled(resource.id).copyWith(
        phase: ResourcePhase.downloading,
        totalBytes: resource.sizeBytes,
      ),
    );

    try {
      final handle = await installer.install(
        resource.id,
        Uri.parse(resource.url),
        resource.sha256,
        expectedSize: resource.sizeBytes > 0 ? resource.sizeBytes : null,
        cancelToken: token,
        onProgress: (progress) {
          _emit(
            ResourceState(
              id: resource.id,
              phase: ResourcePhase.downloading,
              receivedBytes: progress.receivedBytes,
              totalBytes: progress.totalBytes,
            ),
          );
        },
      );
      _emit(
        ResourceState(
          id: resource.id,
          phase: ResourcePhase.installed,
          receivedBytes: resource.sizeBytes,
          totalBytes: resource.sizeBytes,
        ),
      );
      return handle;
    } on InstallCanceledException {
      _emit(ResourceState.notInstalled(resource.id));
      rethrow;
    } catch (error) {
      if (!suppressFailureEmit) {
        _emit(
          ResourceState.notInstalled(resource.id).copyWith(
            phase: ResourcePhase.failed,
            error: error,
          ),
        );
      }
      rethrow;
    } finally {
      if (identical(_cancelTokens[resource.id], token)) {
        _cancelTokens.remove(resource.id);
      }
    }
  }

  void _emit(ResourceState state) {
    _states[state.id] = state;
    if (!_statesController.isClosed) {
      _statesController.add(state);
    }
  }

  Future<void> dispose() async {
    for (final entry in _cancelTokens.entries) {
      entry.value.cancel();
      _corpora.abort(entry.key);
      _models.abort(entry.key);
    }
    await _statesController.close();
  }
}

class _OngoingInstall {
  const _OngoingInstall({required this.resource, required this.future});

  final LockedResource resource;
  final Future<ResourceHandle> future;
}

class _OngoingGunzipInstall {
  const _OngoingGunzipInstall({required this.resource, required this.future});

  final LockedResource resource;
  final Future<Uint8List?> future;
}

bool _sameBytes(LockedResource a, LockedResource b) =>
    a.url == b.url && a.sha256 == b.sha256 && a.sizeBytes == b.sizeBytes;
