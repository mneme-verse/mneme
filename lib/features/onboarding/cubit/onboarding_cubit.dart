import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phases of first-run resource installation.
enum OnboardingPhase {
  /// The user is choosing a corpus language.
  languageSelection,

  /// Resources are being downloaded and verified.
  installing,

  /// All resources are installed and the language is persisted.
  completed,

  /// The last install attempt failed or was canceled.
  failed,
}

/// Which resource is currently being installed.
enum OnboardingResource { corpus, speechModel }

/// Typed onboarding state. Byte progress refers to the resource named by
/// [resource].
class OnboardingState {
  const OnboardingState({
    required this.phase,
    this.language,
    this.resource,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  const OnboardingState.languageSelection()
    : phase = OnboardingPhase.languageSelection,
      language = null,
      resource = null,
      receivedBytes = 0,
      totalBytes = 0,
      error = null;

  final OnboardingPhase phase;
  final String? language;
  final OnboardingResource? resource;
  final int receivedBytes;
  final int totalBytes;
  final Object? error;

  OnboardingState copyWith({
    OnboardingPhase? phase,
    String? language,
    OnboardingResource? resource,
    int? receivedBytes,
    int? totalBytes,
    Object? error,
  }) {
    return OnboardingState(
      phase: phase ?? this.phase,
      language: language ?? this.language,
      resource: resource,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      error: error,
    );
  }
}

/// Languages offered during onboarding, Russian first.
const onboardingLanguages = ['ru', 'en'];

/// Installs the corpus pack and speech model for the chosen language,
/// then persists the selection.
class OnboardingCubit extends Cubit<OnboardingState> {
  OnboardingCubit({
    required ResourceRepository resources,
    required CorpusManifestClient manifestClient,
    LockedResource? speechModel,
    LockedResource? vadModel,
    SharedPreferences? prefs,
    DeviceWakeLock? wakeLock,
    BackgroundDownloadService? backgroundDownloadService,
  }) : _resources = resources,
       _manifestClient = manifestClient,
       _speechModelOverride = speechModel,
       _vadModel = vadModel ?? sileroVadModel,
       _prefs = prefs,
       _wakeLock = wakeLock ?? const WakelockPlusDevice(),
       _backgroundDownloadService =
           backgroundDownloadService ??
           const PlatformBackgroundDownloadService(),
       super(const OnboardingState.languageSelection());
  final ResourceRepository _resources;
  final CorpusManifestClient _manifestClient;
  final LockedResource? _speechModelOverride;
  final LockedResource _vadModel;
  final SharedPreferences? _prefs;
  final DeviceWakeLock _wakeLock;
  final BackgroundDownloadService _backgroundDownloadService;
  _OnboardingRun? _run;

  static const _notificationTitle = 'Mneme';
  static const _notificationThrottle = Duration(milliseconds: 500);

  LockedResource _modelFor(String language) =>
      _speechModelOverride ?? speechModelForLanguage(language);
  // Run whose enable currently holds the process-wide wake toggle ON.
  // The OS lock is not reference-counted: a superseded run must only undo
  // its own enable when nobody holds the toggle, never a replacement's.
  _OnboardingRun? _wakeOwner;
  // Run that currently owns the Android foreground download service.
  _OnboardingRun? _serviceOwner;

  Future<SharedPreferences> _resolvePrefs() async =>
      _prefs ?? SharedPreferences.getInstance();

  /// Starts installing resources for [language].
  ///
  /// Failures surface as [OnboardingPhase.failed] with [OnboardingState.error];
  /// the error is also rethrown for awaiting callers. A completed install
  /// emits [OnboardingPhase.completed] and persists the language. A newer
  /// run, [cancel], or [close] supersedes this one: only the latest run
  /// may emit or clean up.
  Future<void> selectLanguage(String language) async {
    // A new run supersedes any previous one, including a manifest fetch
    // that has no resource token yet. The old installer keeps running in
    // the background, but its emissions and cleanup no longer apply.
    // Cancel first, synchronously: a predecessor parked in acquire sees
    // the dead token the moment it resumes, even while this run awaits
    // the balance below. Token liveness therefore implies currency.
    _run?.token.cancel();
    // Balance a previous run's lock and foreground service: releases are
    // idempotent, and the superseded run's finally skips its own cleanup.
    if (_run != null) {
      await _releaseLock();
      _wakeOwner = null;
      await _stopBackgroundService();
      _serviceOwner = null;
    }
    await _run?.subscription?.cancel();
    final model = _modelFor(language);
    final run = _run = _OnboardingRun(InstallCancelToken());
    DateTime? lastNotificationUpdate;
    OnboardingResource? lastNotifiedResource;
    run.subscription = _resources.states.listen((update) {
      if (!identical(_run, run)) return;
      if (state.phase != OnboardingPhase.installing) return;
      final resource = update.id == model.id || update.id == sileroVadModel.id
          ? OnboardingResource.speechModel
          : OnboardingResource.corpus;
      emit(
        state.copyWith(
          resource: resource,
          receivedBytes: update.receivedBytes,
          totalBytes: update.totalBytes,
        ),
      );
      final now = DateTime.now();
      final resourceChanged = lastNotifiedResource != resource;
      final finished =
          update.totalBytes > 0 && update.receivedBytes >= update.totalBytes;
      final elapsed = lastNotificationUpdate == null
          ? _notificationThrottle
          : now.difference(lastNotificationUpdate!);
      if (resourceChanged || finished || elapsed >= _notificationThrottle) {
        lastNotificationUpdate = now;
        lastNotifiedResource = resource;
        unawaited(
          _updateBackgroundProgress(
            resource: resource,
            receivedBytes: update.receivedBytes,
            totalBytes: update.totalBytes,
          ),
        );
      }
    });
    emit(
      const OnboardingState.languageSelection().copyWith(
        phase: OnboardingPhase.installing,
        language: language,
        resource: OnboardingResource.corpus,
      ),
    );

    // Start the Android foreground service while the app is in the foreground
    // so switching apps never freezes the process or closes download sockets.
    try {
      await _backgroundDownloadService.start(
        title: _notificationTitle,
        text: _resourceNotificationText(OnboardingResource.corpus),
      );
      if (!run.token.isCanceled && identical(_run, run)) {
        _serviceOwner = run;
      } else if (_serviceOwner == null) {
        await _stopBackgroundService();
      }
    } on Object catch (_) {}

    // Hold the device awake for the whole install: multi-hundred-megabyte
    // downloads stall when the screen locks. Best-effort: onboarding must
    // never fail because the lock is unavailable (desktop shells, broken
    // plugins, or browser wake lock rejections).
    try {
      await _wakeLock.acquire();
      if (!run.token.isCanceled && identical(_run, run)) {
        _wakeOwner = run;
      } else if (_wakeOwner == null) {
        // Stale enable on a toggle nobody holds: undo it. A held toggle
        // means a newer run subsumed this enable; releasing here would
        // drop the replacement run's lock.
        await _releaseLock();
      }
      // A lock that cannot be held is not an install failure; the
      // transfer still resumes where it stalled.
    } on Object catch (_) {}
    try {
      final pack = await _manifestClient.packFor(language);
      if (run.token.isCanceled) throw InstallCanceledException(pack.file);
      emit(
        state.copyWith(
          resource: OnboardingResource.corpus,
          totalBytes: pack.sizeBytes,
        ),
      );
      await _resources.installCorpusPack(
        pack.file,
        _manifestClient.packUrl(pack).toString(),
        pack.sha256,
        sizeBytes: pack.sizeBytes,
      );

      if (run.token.isCanceled) throw InstallCanceledException(model.id);
      emit(
        state.copyWith(
          resource: OnboardingResource.speechModel,
          receivedBytes: 0,
          totalBytes: model.sizeBytes,
        ),
      );
      await _resources.installSpeechModel(model);
      // A cancel that lands after the last byte must still win: never
      // persist completion for a superseded run.
      if (run.token.isCanceled) throw InstallCanceledException(model.id);

      if (model.id == russianSpeechModelId) {
        await _resources.installSpeechModel(_vadModel);
        if (run.token.isCanceled) {
          throw InstallCanceledException(_vadModel.id);
        }
      }

      final prefs = await _resolvePrefs();
      await prefs.setString('selected_language', language);
      // Installed versions, checked on relaunch without network: a corpus
      // bump or model change sends the user back through onboarding.
      await prefs.setString('installed_corpus_version', pack.version);
      await prefs.setString('installed_model_id', model.id);
      await prefs.setString('installed_model_sha256', model.sha256);
      await prefs.setString(selectedSpeechModelPrefKey, model.id);
      await prefs.setBool('onboarding_completed', true);

      emit(state.copyWith(phase: OnboardingPhase.completed));
    } on InstallCanceledException {
      if (identical(_run, run)) {
        emit(state.copyWith(phase: OnboardingPhase.failed));
      }
      rethrow;
    } catch (error) {
      if (identical(_run, run)) {
        emit(state.copyWith(phase: OnboardingPhase.failed, error: error));
      }
      rethrow;
    } finally {
      if (identical(_run, run)) {
        await run.subscription?.cancel();
        _run = null;
        if (_wakeOwner == run) {
          await _releaseLock();
          _wakeOwner = null;
        }
        if (_serviceOwner == run) {
          await _stopBackgroundService();
          _serviceOwner = null;
        }
      }
    }
  }

  /// Cancels the in-flight install of the current language.
  void cancel() {
    _run?.token.cancel();
    final language = state.language;
    if (language == null) return;

    // Cancel both possible in-flight resources for this onboarding run.
    // Pack filenames are language-keyed by the manifest contract, and the
    // model is either the injected override or the language's locked model.
    _resources
      ..cancel('$language.db.gz')
      ..cancel(_modelFor(language).id)
      ..cancel(sileroVadModel.id);
  }

  /// Returns to language selection after a failure.
  void resetToLanguageSelection() {
    emit(const OnboardingState.languageSelection());
  }

  @override
  Future<void> close() async {
    // Clear synchronously before awaiting teardown: a run still parked in
    // acquire must resume as stale (dead token, no ownership) instead of
    // treating itself as current and resurrecting the lock past disposal.
    final run = _run;
    _run = null;
    _wakeOwner = null;
    _serviceOwner = null;
    run?.token.cancel();
    await run?.subscription?.cancel();
    // A run stuck where the token never lands (manifest fetch) would
    // otherwise hold the OS lock and foreground service past disposal.
    await _releaseLock();
    await _stopBackgroundService();
    return super.close();
  }

  /// Releases the OS wake lock without ever failing. Releases are
  /// idempotent: balancing, owner settle, and teardown may each release,
  /// and stray releases are safe no-ops. A superseded enable subsumed by
  /// a newer owner's is deliberately left unpaired.
  Future<void> _releaseLock() async {
    try {
      await _wakeLock.release();
      // A lock that cannot be released is not an install failure.
    } on Object catch (_) {}
  }

  Future<void> _stopBackgroundService() async {
    try {
      await _backgroundDownloadService.stop();
    } on Object catch (_) {}
  }

  Future<void> _updateBackgroundProgress({
    required OnboardingResource resource,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    try {
      await _backgroundDownloadService.updateProgress(
        title: _notificationTitle,
        text: _resourceNotificationText(resource),
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
      );
    } on Object catch (_) {}
  }

  String _resourceNotificationText(OnboardingResource resource) {
    return resource == OnboardingResource.speechModel
        ? 'Downloading speech model'
        : 'Downloading poem corpus';
  }
}

/// One onboarding attempt: emissions and cleanup apply only while this
/// run is still the cubit's latest.
class _OnboardingRun {
  _OnboardingRun(this.token);

  final InstallCancelToken token;
  // ignore: cancel_subscriptions -- canceled on replace, settle, and close.
  StreamSubscription<ResourceState>? subscription;
}
