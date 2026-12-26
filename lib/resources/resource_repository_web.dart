// coverage:ignore-file
import 'dart:async';
import 'dart:typed_data';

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
      isCorpusPackPresent('$language.db.gz') ||
      isCorpusPackPresent('$language.catalog.db.gz');

  Future<void> uninstallCorpusPack(String id) => _corpora.uninstall(id);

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
    return _runInstall(
      LockedResource(
        id: id,
        url: url,
        sha256: sha256,
        sizeBytes: sizeBytes ?? 0,
      ),
      installer,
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
    final token = InstallCancelToken();
    _cancelTokens[id] = token;
    _emit(
      ResourceState.notInstalled(id).copyWith(
        phase: ResourcePhase.downloading,
        totalBytes: sizeBytes ?? 0,
      ),
    );
    try {
      final bytes = await installer.installAndReadGunzipped(
        id,
        Uri.parse(url),
        sha256,
        expectedSize: (sizeBytes ?? 0) > 0 ? sizeBytes : null,
        cancelToken: token,
        onProgress: (progress) {
          _emit(
            ResourceState(
              id: id,
              phase: ResourcePhase.downloading,
              receivedBytes: progress.receivedBytes,
              totalBytes: progress.totalBytes,
            ),
          );
        },
      );
      _emit(
        ResourceState(
          id: id,
          phase: ResourcePhase.installed,
          receivedBytes: sizeBytes ?? 0,
          totalBytes: sizeBytes ?? 0,
        ),
      );
      return bytes;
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
      _cancelTokens.remove(id);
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
    return _runInstall(model, _models);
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
    return _runInstall(
      LockedResource(
        id: id,
        url: url,
        sha256: sha256,
        sizeBytes: sizeBytes ?? 0,
      ),
      _corpora,
    );
  }

  void cancel(String id) {
    _cancelTokens[id]?.cancel();
    _corpora.abort(id);
    _models.abort(id);
  }

  Future<ResourceHandle> _runInstall(
    LockedResource resource,
    ResourceInstaller installer,
  ) async {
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
      _emit(
        ResourceState.notInstalled(resource.id).copyWith(
          phase: ResourcePhase.failed,
          error: error,
        ),
      );
      rethrow;
    } finally {
      _cancelTokens.remove(resource.id);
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
