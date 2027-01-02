import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/recitation_session.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

/// Lifecycle phase of the non-modal voice search dock.
enum VoiceSearchPhase {
  /// Closed; no active session.
  idle,

  /// Downloading required offline speech / VAD models.
  downloading,

  /// Preparing microphone permission and loading the ASR engine.
  preparing,

  /// Actively listening for a search query or poem recitation.
  listening,

  /// The last start/download attempt failed; message is shown in the dock.
  error,
}

/// Optional factory for injecting fake [RecitationDriver] instances in tests.
typedef VoiceDriverFactory = RecitationDriver Function({
  required String language,
  String? modelId,
});

/// Coordinates offline voice search in `HomePage` and `AuthorPage`, streaming
/// live transcripts into the search bar, auto-stopping after silence, and
/// seamlessly handing off the live [RecitationDriver] and [RecitationCubit] to
/// the unified poem view when the user continues reciting a poem.
class VoiceSearchController extends ChangeNotifier {
  VoiceSearchController({
    required this._poetryRepository,
    required this.onTranscriptChanged,
    required this.onClearQuery,
    required this.onEscalate,
    this.resources,
    this.downloadManager,
    this.phonemizer,
    this.numberNormalizer,
    this.autoDownloadGuard,
    this.onCellularAutoDownloadBlocked,
    this.driverFactory,
    this.onLanguagePersisted,
    this.silenceTimeout = defaultSilenceTimeout,
    this.speechLevelThreshold = defaultSpeechLevelThreshold,
    this.modelNameResolver,
    this.allowEscalation = true,
  });

  /// Default silence window after speech that auto-stops voice search.
  ///
  /// Listening never auto-stops before any speech was heard: the dock stays
  /// open until the user speaks, stops, or cancels.
  static const Duration defaultSilenceTimeout = Duration(milliseconds: 2800);

  /// Minimum normalized audio RMS level treated as active speech.
  static const double defaultSpeechLevelThreshold = 0.06;

  final PoetryRepository _poetryRepository;
  final ResourceRepository? resources;
  final DownloadManagerCubit? downloadManager;
  final Phonemizer? phonemizer;
  final NumberNormalizer? numberNormalizer;
  final AutoDownloadGuard? autoDownloadGuard;
  final void Function(VoidCallback onAllowAlways)?
  onCellularAutoDownloadBlocked;
  final VoiceDriverFactory? driverFactory;
  final ValueChanged<String> onTranscriptChanged;
  final VoidCallback onClearQuery;
  final ValueChanged<RecitationHandoff> onEscalate;
  final ValueChanged<String>? onLanguagePersisted;
  final Duration silenceTimeout;
  final double speechLevelThreshold;
  final String Function(String modelId)? modelNameResolver;
  final bool allowEscalation;

  /// Normalized RMS microphone level in `0.0..1.0` for the waveform indicator.
  final ValueNotifier<double> audioLevel = ValueNotifier<double>(0);

  /// Remaining silence auto-stop fraction (`1.0` down to `0.0`), or `null`
  /// when the silence countdown is not active.
  final ValueNotifier<double?> silenceProgress = ValueNotifier<double?>(null);

  VoiceSearchPhase _phase = VoiceSearchPhase.idle;
  String _transcript = '';
  String? _errorMessage;
  Object? _downloadError;
  bool _permissionDenied = false;
  TranscribePrepareProgress? _prepareProgress;
  String? _activeLanguage;
  List<String> _availableLanguages = const <String>[];
  String? _activeModelId;
  String? _languageFilter;
  String? _preferredAuthor;
  RecitationTarget? _target;
  String _notificationText = 'Listening…';
  String _permissionDeniedMessage = 'Microphone permission denied';
  LocatedPassage? _locatedMatch;

  RecitationDriver? _driver;
  RecitationCubit? _cubit;
  StreamSubscription<RecitationState>? _cubitSub;
  StreamSubscription<ResourceState>? _downloadSub;
  StreamSubscription<DownloadManagerState>? _managerSub;
  String? _activeDownloadId;
  String? _activeDownloadTaskId;
  Timer? _silenceTimer;
  Timer? _silenceTickTimer;
  bool _heardSpeech = false;
  bool _suppressEscalation = false;
  bool _disposed = false;
  int _sessionEpoch = 0;
  Future<void>? _pendingFinalization;

  /// Discards any final transcript arriving from a background
  /// [stopAndKeepQuery] finalization so manual typing or clearing is never
  /// overwritten.
  void discardPendingFinalTranscript() {
    if (_pendingFinalization != null) _sessionEpoch++;
  }

  /// Current lifecycle phase.
  VoiceSearchPhase get phase => _phase;

  /// True while the bottom voice search dock should be displayed.
  bool get isOpen => _phase != VoiceSearchPhase.idle;

  /// Human-readable error message when [phase] is [VoiceSearchPhase.error].
  String? get errorMessage => _errorMessage;

  /// Raw error from a failed model download, formatted by the UI layer.
  Object? get downloadError => _downloadError;

  /// True when the latest error was caused by denied microphone permission.
  bool get isPermissionDenied => _permissionDenied;

  /// Current model download or engine loading progress, if any.
  TranscribePrepareProgress? get prepareProgress => _prepareProgress;

  /// Currently selected ASR language code.
  String? get activeLanguage => _activeLanguage;

  /// Active corpus languages selectable inside the dock.
  List<String> get availableLanguages => _availableLanguages;

  /// Confident early match (`3..6` words) shown as a quick manual check chip.
  LocatedPassage? get locatedMatch => _locatedMatch;

  /// Poem title to show on the quick recitation escalation chip, if any.
  ///
  /// When a focused [RecitationTarget] is active, the chip is shown
  /// immediately while listening so the user can jump straight into
  /// closed-book checking from word 1.
  String? get escalationChipTitle =>
      allowEscalation ? (_locatedMatch?.poemTitle ?? _target?.poemTitle) : null;

  /// Starts a voice search session for [language].
  ///
  /// On native platforms, if the required speech or VAD model is missing,
  /// [confirmDownload] is awaited before clearing the existing search query or
  /// opening the dock.
  Future<void> start({
    required String language,
    required List<String> availableLanguages,
    required Future<bool> Function(String modelName, int sizeMb)
    confirmDownload,
    required String notificationText,
    required String permissionDeniedMessage,
    String? modelId,
    String? languageFilter,
    String? preferredAuthor,
    RecitationTarget? target,
    bool persistLanguage = false,
  }) async {
    if (_disposed) return;
    final preConfirmEpoch = _sessionEpoch;
    final repo = resources;
    final missing = (!kIsWeb && repo != null && driverFactory == null)
        ? missingSpeechModelsForLanguage(
            repo,
            language: language,
            modelId: modelId,
          )
        : const <LockedResource>[];

    if (missing.isNotEmpty) {
      final resolvedId = modelId ?? speechModelIdForLanguage(language);
      final taskId = DownloadManagerCubit.speechModelTaskId(resolvedId);
      final alreadyActive =
          downloadManager?.state.taskFor(taskId)?.isActive ?? false;
      if (!alreadyActive) {
        final modelName = modelNameResolver?.call(resolvedId) ?? resolvedId;
        final sizeMb = totalDownloadSizeMb(missing);
        final approved = await confirmDownload(modelName, sizeMb);
        if (!approved || _disposed || preConfirmEpoch != _sessionEpoch) return;
      }
    }

    final epoch = ++_sessionEpoch;
    _activeLanguage = language;
    _availableLanguages = List<String>.unmodifiable(availableLanguages);
    _activeModelId = modelId;
    _languageFilter = languageFilter;
    _preferredAuthor = preferredAuthor;
    _target = target;
    _notificationText = notificationText;
    _permissionDeniedMessage = permissionDeniedMessage;

    if (persistLanguage) {
      onLanguagePersisted?.call(language);
    }

    final pendingFinalization = _pendingFinalization;
    if (pendingFinalization != null) {
      await pendingFinalization;
      if (_disposed || epoch != _sessionEpoch) return;
    }

    await _teardownOwnedSession();
    if (_disposed || epoch != _sessionEpoch) return;

    _cancelTimers();
    _heardSpeech = false;
    _suppressEscalation = false;
    _transcript = '';
    _errorMessage = null;
    _downloadError = null;
    _permissionDenied = false;
    _locatedMatch = null;
    audioLevel.value = 0;

    if (missing.isNotEmpty && repo != null) {
      final totalAll = missing.fold<int>(
        0,
        (sum, item) => sum + item.sizeBytes,
      );
      final manager = downloadManager;
      final resolvedId = modelId ?? speechModelIdForLanguage(language);
      if (manager != null) {
        final taskId = DownloadManagerCubit.speechModelTaskId(resolvedId);
        _activeDownloadTaskId = taskId;
        manager.setForegroundWaiting(taskId, waiting: true);
        _phase = VoiceSearchPhase.downloading;
        _prepareProgress = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          totalBytes: totalAll,
        );
        _notify();

        _managerSub = manager.stream.listen((dlState) {
          if (_disposed || epoch != _sessionEpoch) return;
          final task = dlState.taskFor(taskId);
          if (task == null || !task.isActive) return;
          _prepareProgress = TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: task.receivedBytes,
            totalBytes: task.totalBytes > 0 ? task.totalBytes : totalAll,
          );
          _notify();
        });

        final ok = await manager.enqueueSpeechModel(
          language: language,
          modelId: resolvedId,
          priority: DownloadPriority.urgent,
        );
        manager.setForegroundWaiting(taskId, waiting: false);
        await _managerSub?.cancel();
        _managerSub = null;
        if (_disposed || epoch != _sessionEpoch) return;
        _activeDownloadTaskId = null;
        if (!ok) {
          final failedTask = manager.state.taskFor(taskId);
          if (failedTask != null && failedTask.isFailed) {
            _setError(
              '${failedTask.error}',
              downloadError: failedTask.error,
            );
          } else {
            _resetToIdle();
          }
          return;
        }
      } else {
        var completedBytes = 0;
        _activeDownloadId = missing.first.id;
        _phase = VoiceSearchPhase.downloading;
        _prepareProgress = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          totalBytes: totalAll,
        );
        _notify();

        _downloadSub = repo.states.listen((update) {
          if (_disposed ||
              epoch != _sessionEpoch ||
              update.id != _activeDownloadId ||
              update.phase != ResourcePhase.downloading) {
            return;
          }
          _prepareProgress = TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: completedBytes + update.receivedBytes,
            totalBytes: totalAll,
          );
          _notify();
        });

        try {
          for (final resource in missing) {
            if (_disposed || epoch != _sessionEpoch) return;
            _activeDownloadId = resource.id;
            await repo.installSpeechModel(resource);
            completedBytes += resource.sizeBytes;
          }
        } on InstallCanceledException {
          if (_disposed || epoch != _sessionEpoch) return;
          _activeDownloadId = null;
          await _downloadSub?.cancel();
          _downloadSub = null;
          _resetToIdle();
          return;
        } on Object catch (error) {
          if (_disposed || epoch != _sessionEpoch) return;
          _activeDownloadId = null;
          await _downloadSub?.cancel();
          _downloadSub = null;
          _setError('$error', downloadError: error);
          return;
        }
        _activeDownloadId = null;
        await _downloadSub?.cancel();
        _downloadSub = null;
        if (_disposed || epoch != _sessionEpoch) return;
      }
    }

    _phase = VoiceSearchPhase.preparing;
    _prepareProgress = const TranscribePrepareProgress(
      stage: TranscribePrepareStage.loading,
    );
    _notify();

    final driver = _createDriver(language: language, modelId: modelId)
      ..notificationText = notificationText;
    final cubit = RecitationCubit(
      poetryRepository: _poetryRepository,
      target: target,
      phonemizer: phonemizer,
      numberNormalizer: numberNormalizer,
      autoDownloadGuard: autoDownloadGuard,
      onCellularAutoDownloadBlocked: onCellularAutoDownloadBlocked,
      languageFilter: languageFilter,
      preferredAuthor: preferredAuthor,
      redecodeSpan: driver.redecodeSpan,
    );
    if (target != null) {
      driver.setVocabulary(
        extractRecitationVocabulary(
          target.poemBody,
          startToken: target.startToken,
          endToken: target.endToken,
        ),
      );
    }
    _cubit = cubit;
    _driver = driver;
    _cubitSub = cubit.stream.listen(
      (recState) => _onRecitationState(epoch, cubit, recState),
    );

    driver
      ..onTranscript = (text) {
        return _handleTranscript(epoch, driver, cubit, text);
      }
      ..onError = (error) {
        if (_disposed || epoch != _sessionEpoch) return;
        unawaited(_handleDriverError(epoch, error));
      }
      ..onPrepareProgress = (progress) {
        if (_disposed || epoch != _sessionEpoch) return;
        if (_phase == VoiceSearchPhase.preparing && progress != null) {
          _prepareProgress = progress;
          _notify();
        }
      }
      ..onAudioLevel = (level) {
        if (_disposed || epoch != _sessionEpoch) return;
        final current = audioLevel.value;
        if (level == 0 || (current - level).abs() >= 0.02) {
          audioLevel.value = level;
        }
        if (_phase == VoiceSearchPhase.listening &&
            level >= speechLevelThreshold) {
          _onSpeechActivity();
        }
      };

    cubit.start();
    try {
      await driver.start();
    } on Object catch (error) {
      await _teardownOrDispose(epoch, driver, cubit);
      if (_disposed || epoch != _sessionEpoch) return;
      _permissionDenied = error is RecitationPermissionDenied;
      final message = switch (error) {
        RecitationPermissionDenied() => permissionDeniedMessage,
        TranscribeEngineException(:final message) => message,
        _ => '$error',
      };
      _setError(message, preservePermissionDenied: _permissionDenied);
      return;
    }

    if (_disposed || epoch != _sessionEpoch) {
      await _teardownOwnedSession();
      return;
    }

    onClearQuery();
    _prepareProgress = null;
    _phase = VoiceSearchPhase.listening;
    _notify();
  }

  /// Retries the most recent voice search configuration after an error.
  Future<void> retry({
    required Future<bool> Function(String modelName, int sizeMb)
    confirmDownload,
  }) {
    final lang = _activeLanguage ?? _availableLanguages.firstOrNull;
    if (lang == null) return Future<void>.value();
    return start(
      language: lang,
      availableLanguages: _availableLanguages,
      modelId: _activeModelId,
      languageFilter: _languageFilter,
      preferredAuthor: _preferredAuthor,
      target: _target,
      confirmDownload: confirmDownload,
      notificationText: _notificationText,
      permissionDeniedMessage: _permissionDeniedMessage,
    );
  }

  /// Switches the active ASR language, persists it, and restarts listening.
  Future<void> switchLanguage(
    String language, {
    required Future<bool> Function(String modelName, int sizeMb)
    confirmDownload,
    String? modelId,
  }) async {
    if (_disposed || language == _activeLanguage) return;
    await start(
      language: language,
      availableLanguages: _availableLanguages,
      modelId: modelId ?? _activeModelId,
      languageFilter: _languageFilter,
      preferredAuthor: _preferredAuthor,
      target: _target,
      confirmDownload: confirmDownload,
      notificationText: _notificationText,
      permissionDeniedMessage: _permissionDeniedMessage,
      persistLanguage: true,
    );
  }

  /// Immediately hands off the active voice search session to `RecitationPage`
  /// when the user taps the quick recitation chip.
  void escalateNow() {
    if (_disposed ||
        !allowEscalation ||
        _phase != VoiceSearchPhase.listening ||
        _driver == null ||
        _cubit == null ||
        (_locatedMatch == null && _target == null)) {
      return;
    }
    _performHandoff();
  }

  /// Detaches the dock from any in-flight managed download without cancelling
  /// the background transfer.
  Future<void> detachDownload() async {
    if (_disposed || _phase != VoiceSearchPhase.downloading) return;
    _sessionEpoch++;
    _cancelTimers();
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    if (taskId != null) {
      downloadManager?.setForegroundWaiting(taskId, waiting: false);
    }
    final mSub = _managerSub;
    _managerSub = null;
    _resetToIdle();
    await mSub?.cancel();
  }

  /// Stops voice search, finalizes the last transcript into the search bar
  /// without escalating, and closes the dock. When backed by
  /// [downloadManager], an active model download keeps running in background.
  Future<void> stopAndKeepQuery() async {
    if (_disposed || _phase == VoiceSearchPhase.idle) return;
    _suppressEscalation = true;
    _cancelTimers();
    if (_phase == VoiceSearchPhase.downloading) {
      if (downloadManager != null) {
        await detachDownload();
      } else {
        await cancel();
      }
      return;
    }
    final epoch = _sessionEpoch;
    final driver = _driver;
    final cubit = _cubit;
    final cubitSub = _cubitSub;
    _driver = null;
    _cubit = null;
    _cubitSub = null;
    _phase = VoiceSearchPhase.idle;
    _prepareProgress = null;
    _locatedMatch = null;
    audioLevel.value = 0;
    _notify();
    if (cubitSub != null) {
      unawaited(cubitSub.cancel());
    }

    Future<void> finalize() async {
      if (driver != null) {
        driver.onTranscript = (text) {
          if (_disposed || epoch != _sessionEpoch) return;
          _applyFinalTranscript(text);
        };
        try {
          await driver.stop();
        } on Object catch (_) {}
        driver
          ..onTranscript = (_) {}
          ..onError = (_) {}
          ..onPrepareProgress = null
          ..onAudioLevel = null;
        await driver.dispose();
      }
      if (cubit != null) {
        cubit.stop();
        await cubit.close();
      }
    }

    final future = finalize();
    _pendingFinalization = future;
    try {
      await future;
    } finally {
      if (identical(_pendingFinalization, future)) {
        _pendingFinalization = null;
      }
    }
  }

  /// Cancels any active download or listening session and closes the dock.
  Future<void> cancel({bool clearTranscript = false}) async {
    if (_disposed) return;
    _sessionEpoch++;
    _suppressEscalation = true;
    _cancelTimers();
    final downloadId = _activeDownloadId;
    _activeDownloadId = null;
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    final sub = _downloadSub;
    _downloadSub = null;
    final mSub = _managerSub;
    _managerSub = null;
    if (clearTranscript) {
      _transcript = '';
      onClearQuery();
    }
    _resetToIdle();
    if (taskId != null) {
      downloadManager?.setForegroundWaiting(taskId, waiting: false);
      downloadManager?.cancelTask(taskId);
    } else if (downloadId != null) {
      resources?.cancel(downloadId);
    }
    await mSub?.cancel();
    await sub?.cancel();
    await _teardownOwnedSession();
  }

  RecitationDriver _createDriver({required String language, String? modelId}) {
    final factory = driverFactory;
    if (factory != null) {
      return factory(language: language, modelId: modelId);
    }
    final resolvedModelId = modelId ?? speechModelIdForLanguage(language);
    final vadModel = requiredVadModelFor(resolvedModelId);
    final repo = resources;
    return RecitationDriver(
      modelPath: resolveRecitationModelPath(
        isWeb: kIsWeb,
        language: language,
        modelId: resolvedModelId,
        nativeModelPath: () => repo!.modelFile(resolvedModelId).path,
      ),
      vadModelPath: kIsWeb || vadModel == null || repo == null
          ? null
          // coverage:ignore-start
          : repo.modelFile(vadModel.id).path,
      // coverage:ignore-end
      language: language,
    );
  }

  void _applyFinalTranscript(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (text != _transcript) {
      _transcript = text;
      onTranscriptChanged(text);
    }
  }

  void _onRecitationState(
    int epoch,
    RecitationCubit cubit,
    RecitationState recState,
  ) {
    if (_disposed ||
        !allowEscalation ||
        epoch != _sessionEpoch ||
        _suppressEscalation ||
        _phase != VoiceSearchPhase.listening ||
        !identical(_cubit, cubit)) {
      return;
    }
    if (shouldAutoEscalateRecitation(recState)) {
      _performHandoff();
      return;
    }
    if (_locatedMatch != recState.located) {
      _locatedMatch = recState.located;
      _notify();
    }
  }

  Future<void> _handleTranscript(
    int epoch,
    RecitationDriver driver,
    RecitationCubit cubit,
    String text,
  ) async {
    if (_disposed || epoch != _sessionEpoch) return;
    if (text != _transcript) {
      _transcript = text;
      onTranscriptChanged(text);
    }
    if (_phase == VoiceSearchPhase.listening && text.trim().isNotEmpty) {
      _onSpeechActivity();
    }
    await cubit.onTranscript(
      text,
      tokens: driver.lastTokens,
      isFinal: driver.isFinalTranscript,
    );
    _onRecitationState(epoch, cubit, cubit.state);
  }

  void _performHandoff() {
    if (_phase != VoiceSearchPhase.listening) return;
    final driver = _driver;
    final cubit = _cubit;
    if (driver == null || cubit == null) return;
    final initialQuery = _transcript;
    _sessionEpoch++;
    _cancelTimers();
    final cubitSub = _cubitSub;
    _cubitSub = null;
    if (cubitSub != null) {
      unawaited(cubitSub.cancel());
    }
    driver
      ..onTranscript = (_) {}
      ..onError = (_) {}
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    _driver = null;
    _cubit = null;
    _phase = VoiceSearchPhase.idle;
    _prepareProgress = null;
    _locatedMatch = null;
    audioLevel.value = 0;
    _notify();
    onEscalate(
      RecitationHandoff(
        driver: driver,
        cubit: cubit,
        initialQuery: initialQuery,
      ),
    );
  }

  Future<void> _handleDriverError(int epoch, Object error) async {
    if (_disposed || epoch != _sessionEpoch) return;
    _cancelTimers();
    await _teardownOwnedSession();
    _setError('$error');
  }

  void _onSpeechActivity() {
    _heardSpeech = true;
    _silenceTimer?.cancel();
    _silenceTickTimer?.cancel();
    final totalMs = silenceTimeout.inMilliseconds;
    if (totalMs > 0) {
      final startedAt = DateTime.now();
      silenceProgress.value = 1;
      _silenceTickTimer = Timer.periodic(const Duration(milliseconds: 100), (
        _,
      ) {
        final elapsed = DateTime.now().difference(startedAt).inMilliseconds;
        silenceProgress.value = (1 - elapsed / totalMs).clamp(0.0, 1.0);
      });
    }
    _silenceTimer = Timer(silenceTimeout, () {
      if (_disposed || _phase != VoiceSearchPhase.listening || !_heardSpeech) {
        return;
      }
      unawaited(stopAndKeepQuery());
    });
  }

  void _cancelTimers() {
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _silenceTickTimer?.cancel();
    _silenceTickTimer = null;
    silenceProgress.value = null;
  }

  Future<void> _teardownOrDispose(
    int epoch,
    RecitationDriver driver,
    RecitationCubit cubit,
  ) async {
    if (_disposed || epoch != _sessionEpoch) {
      await _disposePair(driver, cubit);
      return;
    }
    await _teardownOwnedSession();
  }

  Future<void> _teardownOwnedSession() async {
    final cubitSub = _cubitSub;
    _cubitSub = null;
    if (cubitSub != null) {
      unawaited(cubitSub.cancel());
    }
    final driver = _driver;
    final cubit = _cubit;
    _driver = null;
    _cubit = null;
    if (driver != null && cubit != null) {
      await _disposePair(driver, cubit);
    }
  }

  Future<void> _disposePair(
    RecitationDriver driver,
    RecitationCubit cubit,
  ) async {
    driver
      ..onTranscript = (_) {}
      ..onError = (_) {}
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    await driver.dispose();
    if (!cubit.isClosed) {
      cubit.stop();
      await cubit.close();
    }
  }

  void _resetToIdle() {
    _phase = VoiceSearchPhase.idle;
    _errorMessage = null;
    _downloadError = null;
    _permissionDenied = false;
    _prepareProgress = null;
    _locatedMatch = null;
    audioLevel.value = 0;
    silenceProgress.value = null;
    _notify();
  }

  void _setError(
    String message, {
    bool preservePermissionDenied = false,
    Object? downloadError,
  }) {
    _phase = VoiceSearchPhase.error;
    _errorMessage = message;
    _downloadError = downloadError;
    if (!preservePermissionDenied) _permissionDenied = false;
    _prepareProgress = null;
    _locatedMatch = null;
    audioLevel.value = 0;
    silenceProgress.value = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionEpoch++;
    _cancelTimers();
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    if (taskId != null) {
      downloadManager?.setForegroundWaiting(taskId, waiting: false);
    }
    unawaited(_managerSub?.cancel());
    _managerSub = null;
    final downloadId = _activeDownloadId;
    _activeDownloadId = null;
    if (downloadId != null) {
      resources?.cancel(downloadId);
    }
    unawaited(_downloadSub?.cancel());
    _downloadSub = null;
    unawaited(_cubitSub?.cancel());
    _cubitSub = null;
    final driver = _driver;
    final cubit = _cubit;
    _driver = null;
    _cubit = null;
    if (driver != null) {
      driver
        ..onTranscript = (_) {}
        ..onError = (_) {}
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(driver.dispose());
    }
    if (cubit != null) {
      cubit.stop();
      unawaited(cubit.close());
    }
    audioLevel.dispose();
    silenceProgress.dispose();
    super.dispose();
  }
}
