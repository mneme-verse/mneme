import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/resource_installer_io.dart';
import 'package:mneme/resources/resource_locks.dart';

export 'package:mneme/resources/resource_types.dart';

/// Tracks and installs offline resources: locked speech models and corpus
/// packs. All installs are cancellable; cancellation returns the resource
/// to [ResourcePhase.notInstalled] while keeping the partial download so
/// the next attempt resumes where it stalled (verified by hash before
/// install, so a corrupt prefix can never ship).
class ResourceRepository {
  ResourceRepository({
    required Directory modelDir,
    required Directory corpusDir,
    http.Client? client,
    BackgroundDownloadService? backgroundDownloadService,
    this._notificationThrottle = const Duration(milliseconds: 400),
  }) : _models = ResourceInstaller(
         client: client ?? http.Client(),
         destinationDir: modelDir,
       ),
       _corpora = ResourceInstaller(
         client: client ?? http.Client(),
         destinationDir: corpusDir,
       ),
       _backgroundDownloadService =
           backgroundDownloadService ??
           const PlatformBackgroundDownloadService(owner: 'resources');

  /// Browser-only constructor; unavailable on native IO targets.
  // coverage:ignore-start
  // ignore: avoid_unused_constructor_parameters
  factory ResourceRepository.web({bool demoMode = false}) {
    throw UnsupportedError('ResourceRepository.web is only supported on web');
  }
  // coverage:ignore-end

  final ResourceInstaller _models;
  final ResourceInstaller _corpora;
  final BackgroundDownloadService _backgroundDownloadService;
  final Duration _notificationThrottle;

  /// Localized notification body shown on Android while downloads are active.
  String backgroundNotificationText = 'Downloading offline resources…';

  /// Localized notification body shown on Android while extracting archives.
  String backgroundExtractionNotificationText = 'Extracting offline resources…';

  // Synchronous delivery: progress states reach listeners in emission
  // order, so install markers never overtake the install they describe.
  final _statesController = StreamController<ResourceState>.broadcast(
    sync: true,
  );
  final _states = <String, ResourceState>{};
  final _cancelTokens = <String, InstallCancelToken>{};
  final _activeDownloads = <String, ({int receivedBytes, int totalBytes})>{};
  final _activeExtractions =
      <String, ({int processedBytes, int totalBytes, bool preparing})>{};
  DateTime? _lastNotificationUpdate;
  bool _backgroundRunning = false;

  /// Broadcast stream of state changes.
  Stream<ResourceState> get states => _statesController.stream;

  /// Current state of [id]; unknown ids report [ResourcePhase.notInstalled].
  ResourceState stateOf(String id) =>
      _states[id] ?? ResourceState.notInstalled(id);

  /// True when the given locked speech model is installed.
  Future<bool> isSpeechModelInstalled(LockedResource model) {
    return _models.isInstalled(model.id, model.sha256);
  }

  /// True when a file with the model [id] exists. No hash check: install
  /// verified the bytes, and this is a cheap launch gate, not verification.
  bool isModelPresent(String id) => _models.exists(id);

  /// Installed file for the model [id] without touching the filesystem.
  /// Callers must ensure presence first ([isModelPresent]); the engine
  /// reports a missing file as an open failure otherwise.
  File modelFile(String id) => _models.pathFor(id);

  /// True when the language pack file exists. Same cheap-gate contract
  /// as [isModelPresent].
  bool isCorpusPackPresent(String id) => _corpora.exists(id);

  /// True when corpus pack [id] exists and matches [expectedSha256].
  Future<bool> isCorpusPackInstalled(String id, String expectedSha256) =>
      _corpora.isInstalled(id, expectedSha256);

  /// True when a full (`<lang>.db.{zst,gz}`) or L0 catalog
  /// (`<lang>.catalog.db.{zst,gz}`) pack is installed for [language].
  bool isLanguageInstalled(String language) =>
      corpusPackCandidates(language).any(isCorpusPackPresent);

  /// Removes a corpus pack or module file by [id].
  Future<void> uninstallCorpusPack(String id) => _corpora.uninstall(id);

  /// Installs a modular resource (catalog, shard, FTS index, vector index, or
  /// embedding model) with SHA-256 verification and optional [fallbackUrl].
  Future<File> installModule(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    bool isModel = false,
    String? fallbackUrl,
  }) {
    return _installWithFallback(
      id: id,
      url: url,
      fallbackUrl: fallbackUrl,
      sha256: sha256,
      sizeBytes: sizeBytes,
      installer: isModel ? _models : _corpora,
    );
  }

  /// True when module [id] exists locally (cheap launch gate).
  bool isModulePresent(String id, {bool isModel = false}) =>
      (isModel ? _models : _corpora).exists(id);

  /// True when module [id] exists locally and matches [expectedSha256].
  Future<bool> isModuleInstalled(
    String id,
    String expectedSha256, {
    bool isModel = false,
  }) => (isModel ? _models : _corpora).isInstalled(id, expectedSha256);

  /// Removes module [id] from local storage.
  Future<void> uninstallModule(String id, {bool isModel = false}) =>
      (isModel ? _models : _corpora).uninstall(id);

  /// Reads and (when `.zst` or `.gz`) decompresses module [id] off the UI
  /// isolate. Returns `null` when the module is not installed.
  Future<Uint8List?> readGunzippedModuleBytes(
    String id, {
    bool isModel = false,
  }) async {
    final installer = isModel ? _models : _corpora;
    if (!installer.exists(id)) return null;
    final path = installer.pathFor(id).path;
    final decodeZstd = id.endsWith('.zst');
    final decodeGzip = id.endsWith('.gz');
    final bytes = await Isolate.run(() {
      final raw = File(path).readAsBytesSync();
      if (decodeZstd) return decodeZstdBytes(raw);
      return Uint8List.fromList(decodeGzip ? GZipCodec().decode(raw) : raw);
    });
    return bytes;
  }

  /// Installs module [id] (if absent/mismatched) and returns its gunzipped
  /// bytes.
  Future<Uint8List?> installAndReadGunzippedModuleBytes(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    bool isModel = false,
    String? fallbackUrl,
  }) async {
    await installModule(
      id,
      url,
      sha256,
      sizeBytes: sizeBytes,
      isModel: isModel,
      fallbackUrl: fallbackUrl,
    );
    return readGunzippedModuleBytes(id, isModel: isModel);
  }

  /// Starts installing [model] (no-op when already installed).
  ///
  /// Progress and errors surface through [states]; the returned future
  /// completes with the installed file or the failure exception.
  Future<File> installSpeechModel(LockedResource model) {
    return _install(model, _models);
  }

  /// Installs one corpus pack described by a manifest entry.
  ///
  /// [id] is the pack filename, e.g. `ru.db.gz`; [sha256] and [sizeBytes]
  /// come from the published manifest.json and are enforced exactly like
  /// speech models.
  Future<File> installCorpusPack(
    String id,
    String url,
    String sha256, {
    int? sizeBytes,
    String? fallbackUrl,
  }) {
    return _installWithFallback(
      id: id,
      url: url,
      fallbackUrl: fallbackUrl,
      sha256: sha256,
      sizeBytes: sizeBytes,
      installer: _corpora,
    );
  }

  Future<File> _installWithFallback({
    required String id,
    required String url,
    required String sha256,
    required ResourceInstaller installer,
    int? sizeBytes,
    String? fallbackUrl,
  }) async {
    try {
      return await _install(
        LockedResource(
          id: id,
          url: url,
          sha256: sha256,
          sizeBytes: sizeBytes ?? 0,
        ),
        installer,
      );
    } on InstallCanceledException {
      rethrow;
    } on Object {
      if (fallbackUrl == null || fallbackUrl == url) rethrow;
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

  /// Cancels the in-flight install of [id], if any.
  void cancel(String id) => _cancelTokens[id]?.cancel();

  /// Installs started through [_install], keyed by resource id. Concurrent
  /// calls for the same id and bytes share one download instead of
  /// truncating each other's partial file or stealing each other's
  /// cancel token. A different descriptor waits out the current install
  /// and then installs its own bytes.
  final _ongoing = <String, _OngoingInstall>{};

  Future<File> _install(
    LockedResource resource,
    ResourceInstaller installer,
  ) async {
    while (true) {
      final ongoing = _ongoing[resource.id];
      if (ongoing == null) break;
      if (_sameBytes(ongoing.resource, resource)) {
        return ongoing.future;
      }
      try {
        await ongoing.future;
      } on Exception catch (_) {
        // The conflicting install failed; fall through and try ours.
      }
    }
    late final Future<File> future;
    future = _runInstall(resource, installer).whenComplete(() {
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

  Future<File> _runInstall(
    LockedResource resource,
    ResourceInstaller installer,
  ) async {
    if (await installer.isInstalled(resource.id, resource.sha256)) {
      _emit(
        ResourceState(
          id: resource.id,
          phase: ResourcePhase.installed,
          receivedBytes: resource.sizeBytes,
          totalBytes: resource.sizeBytes,
        ),
      );
      return installer.pathFor(resource.id);
    }

    final token = InstallCancelToken();
    _cancelTokens[resource.id] = token;
    _activeDownloads[resource.id] = (
      receivedBytes: 0,
      totalBytes: resource.sizeBytes,
    );
    if (!_backgroundRunning) {
      _backgroundRunning = true;
      _lastNotificationUpdate = null;
      unawaited(_syncBackgroundDownload(starting: true));
    } else {
      unawaited(_syncBackgroundDownload(starting: false));
    }
    _emit(
      ResourceState.notInstalled(resource.id).copyWith(
        phase: ResourcePhase.downloading,
        totalBytes: resource.sizeBytes,
      ),
    );

    try {
      final file = await installer.install(
        resource.id,
        Uri.parse(resource.url),
        resource.sha256,
        expectedSize: resource.sizeBytes > 0 ? resource.sizeBytes : null,
        cancelToken: token,
        onProgress: (progress) {
          _activeDownloads[resource.id] = (
            receivedBytes: progress.receivedBytes,
            totalBytes: progress.totalBytes,
          );
          final now = DateTime.now();
          final finished =
              progress.totalBytes > 0 &&
              progress.receivedBytes >= progress.totalBytes;
          final elapsed = _lastNotificationUpdate == null
              ? _notificationThrottle
              : now.difference(_lastNotificationUpdate!);
          if (finished || elapsed >= _notificationThrottle) {
            _lastNotificationUpdate = now;
            unawaited(_syncBackgroundDownload(starting: false));
          }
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
      return file;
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
      _activeDownloads.remove(resource.id);
      if (_activeDownloads.isEmpty &&
          _activeExtractions.isEmpty &&
          _backgroundRunning) {
        _backgroundRunning = false;
        unawaited(_stopBackgroundDownload());
      }
    }
  }

  /// Runs archive extraction for [id], emitting [ResourcePhase.extracting] /
  /// [ResourcePhase.preparing] updates on [states], honoring [cancel], and
  /// keeping the Android foreground notification alive until finished.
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
    _activeExtractions[id] = (
      processedBytes: 0,
      totalBytes: 0,
      preparing: false,
    );
    if (!_backgroundRunning) {
      _backgroundRunning = true;
      _lastNotificationUpdate = null;
      unawaited(_syncBackgroundDownload(starting: true));
    } else {
      unawaited(_syncBackgroundDownload(starting: false));
    }
    _emit(ResourceState(id: id, phase: ResourcePhase.extracting));
    try {
      final result = await run(token, (progress) {
        final preparing = progress.stage == ExtractionStage.preparing;
        if (progress.totalBytes > 0) lastTotalBytes = progress.totalBytes;
        _activeExtractions[id] = (
          processedBytes: progress.processedBytes,
          totalBytes: progress.totalBytes,
          preparing: preparing,
        );
        final now = DateTime.now();
        final finished =
            progress.totalBytes > 0 &&
            progress.processedBytes >= progress.totalBytes;
        final elapsed = _lastNotificationUpdate == null
            ? _notificationThrottle
            : now.difference(_lastNotificationUpdate!);
        if (preparing || finished || elapsed >= _notificationThrottle) {
          _lastNotificationUpdate = now;
          unawaited(_syncBackgroundDownload(starting: false));
        }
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
      _cancelTokens.remove(id);
      _activeExtractions.remove(id);
      if (_activeDownloads.isEmpty &&
          _activeExtractions.isEmpty &&
          _backgroundRunning) {
        _backgroundRunning = false;
        unawaited(_stopBackgroundDownload());
      }
    }
  }

  Future<void> _syncBackgroundDownload({required bool starting}) async {
    var receivedBytes = 0;
    var totalBytes = 0;
    final String text;
    if (_activeDownloads.isNotEmpty) {
      text = backgroundNotificationText;
      for (final entry in _activeDownloads.values) {
        receivedBytes += entry.receivedBytes;
        totalBytes += entry.totalBytes;
      }
    } else {
      text = backgroundExtractionNotificationText;
      for (final entry in _activeExtractions.values) {
        if (!entry.preparing) {
          receivedBytes += entry.processedBytes;
          totalBytes += entry.totalBytes;
        }
      }
    }
    try {
      if (starting) {
        await _backgroundDownloadService.start(
          title: 'Mneme',
          text: text,
          receivedBytes: receivedBytes,
          totalBytes: totalBytes,
        );
      } else {
        await _backgroundDownloadService.updateProgress(
          title: 'Mneme',
          text: text,
          receivedBytes: receivedBytes,
          totalBytes: totalBytes,
        );
      }
    } on Object catch (_) {}
  }

  Future<void> _stopBackgroundDownload() async {
    try {
      await _backgroundDownloadService.stop();
    } on Object catch (_) {}
  }

  void _emit(ResourceState state) {
    _states[state.id] = state;
    if (!_statesController.isClosed) {
      _statesController.add(state);
    }
  }

  /// Releases the state stream. Installs in flight are canceled.
  Future<void> dispose() async {
    for (final token in _cancelTokens.values) {
      token.cancel();
    }
    _activeDownloads.clear();
    _activeExtractions.clear();
    if (_backgroundRunning) {
      _backgroundRunning = false;
      await _stopBackgroundDownload();
    }
    await _statesController.close();
  }
}

/// An install started for one resource descriptor.
class _OngoingInstall {
  const _OngoingInstall({required this.resource, required this.future});

  final LockedResource resource;
  final Future<File> future;
}

/// True when both descriptors would install byte-identical content.
bool _sameBytes(LockedResource a, LockedResource b) =>
    a.url == b.url && a.sha256 == b.sha256 && a.sizeBytes == b.sizeBytes;
