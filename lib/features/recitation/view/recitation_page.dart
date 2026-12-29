import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

/// Reads an optional [Phonemizer] provided by the widget tree.
Phonemizer? maybeReadPhonemizer(BuildContext context) {
  try {
    return context.read<Phonemizer>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Live recitation resources handed off seamlessly from voice search so the
/// microphone, engine session, recorded PCM buffer, and located state stay
/// uninterrupted during escalation.
class RecitationHandoff {
  const RecitationHandoff({
    required this.driver,
    required this.cubit,
    this.initialQuery = '',
  });

  final RecitationDriver driver;
  final RecitationCubit cubit;
  final String initialQuery;
}

/// Live recitation page: microphone capture, offline transcription,
/// and accessible word-level feedback against the corpus.
class RecitationPage extends StatefulWidget {
  const RecitationPage({
    this.language,
    this.availableLanguages,
    this.modelId,
    this.driver,
    this.target,
    this.player,
    this.autoStart = true,
    this.onAuthorTap,
    this.handoff,
    this.escalatedFromSearch = false,
    this.onBackToSearch,
    this.platform,
    super.key,
  });

  final String? language;
  final List<String>? availableLanguages;
  final String? modelId;
  final RecitationDriver? driver;
  final RecitationTarget? target;
  final RecordingPlayer? player;
  final bool autoStart;
  final ValueChanged<String>? onAuthorTap;
  final RecitationHandoff? handoff;
  final bool escalatedFromSearch;
  final ValueChanged<String>? onBackToSearch;
  final TargetPlatform? platform;

  static Route<bool> route({
    String? language,
    List<String>? availableLanguages,
    String? modelId,
    RecitationDriver? driver,
    RecitationTarget? target,
    RecordingPlayer? player,
    bool autoStart = true,
    ValueChanged<String>? onAuthorTap,
    RecitationHandoff? handoff,
    bool escalatedFromSearch = false,
    ValueChanged<String>? onBackToSearch,
    TargetPlatform? platform,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => RecitationPage(
        language: language,
        availableLanguages: availableLanguages,
        modelId: modelId,
        driver: driver,
        target: target,
        player: player,
        autoStart: autoStart,
        onAuthorTap: onAuthorTap,
        handoff: handoff,
        escalatedFromSearch: escalatedFromSearch,
        onBackToSearch: onBackToSearch,
        platform: platform,
      ),
    );
  }

  @override
  State<RecitationPage> createState() => _RecitationPageState();
}

class _RecitationPageState extends State<RecitationPage> {
  static const _busyReason = 'recitation_active';

  late final RecitationCubit _cubit;
  late RecitationDriver _driver;
  late final RecordingPlayer _player;
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _frontierKey = GlobalKey();
  WebSessionController? _webSession;
  Object? _routeToken;
  late String? _activeLanguage;
  StudyRepository? _study;
  String? _error;
  bool _permissionDenied = false;
  bool _finalizing = false;
  RecitationStudySummary? _studySummary;
  TranscribePrepareProgress? _prepareProgress;
  bool _starting = false;
  bool _returningToSearch = false;
  int _pendingSaves = 0;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);
  int? _boostedPoemId;
  int _boostedFrontier = 0;
  int? _lastScrolledPoemId;
  int _lastScrolledFrontier = -1;
  int _savedCompletedCount = 0;
  int _savedPoemsCount = 0;
  bool _readAloudMode = false;
  int _peekedLineEndToken = 0;
  int? _peekedPoemId;
  Future<void> _saveChain = Future<void>.value();
  String? _activeDownloadTaskId;
  String? _activeDownloadResourceId;
  DownloadManagerCubit? _downloadManager;
  bool _downloadFailed = false;

  SavedRecitationRoute get _savedRoute => SavedRecitationRoute(
    language: _activeLanguage,
    targetPoemId: widget.target?.poemId,
    targetPoemKey: widget.target?.poemKey,
    targetLanguage: widget.target != null ? widget.language : null,
    startToken: widget.target?.startToken,
    endToken: widget.target?.endToken,
  );

  void _syncSessionRoute() {
    final token = _routeToken;
    if (token != null) {
      _webSession?.updateRoute(token, _savedRoute);
    }
  }

  void _syncSessionBusy() {
    final busy =
        _starting ||
        _finalizing ||
        _driver.isListening ||
        _prepareProgress != null ||
        _pendingSaves > 0;
    _webSession?.setBusy(_busyReason, busy: busy);
  }

  @override
  void initState() {
    super.initState();
    _activeLanguage = widget.language ?? widget.availableLanguages?.firstOrNull;
    final handoff = widget.handoff;
    AutoDownloadGuard? guard;
    try {
      guard = context.read<AutoDownloadGuard>();
    } on ProviderNotFoundException {
      guard = null;
    }
    _cubit =
        handoff?.cubit ??
        RecitationCubit(
          poetryRepository: context.read<PoetryRepository>(),
          target: widget.target,
          phonemizer: _maybeReadPhonemizer(context),
          autoDownloadGuard: guard,
          onCellularAutoDownloadBlocked: (onAllowAlways) {
            if (!mounted) return;
            guard?.maybeNotifyCellularBlocked(
              context,
              onAllowAlways: onAllowAlways,
            );
          },
        );
    _player = widget.player ?? createRecordingPlayer();
    _study = _maybeReadStudy(context);
    _driver = _buildDriver(
      language: _activeLanguage,
      injectDriver: widget.driver ?? handoff?.driver,
    );
    _webSession = maybeReadWebSession(context);
    _routeToken = _webSession?.registerRoute(_savedRoute);
    if (handoff != null && _driver.isListening) {
      _applyVocabularyForCurrentState();
      _syncSessionBusy();
    } else if (widget.autoStart) {
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
      _syncSessionBusy();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_start());
      });
    }
  }

  RecitationDriver _buildDriver({
    required String? language,
    RecitationDriver? injectDriver,
  }) {
    final modelId =
        widget.modelId ??
        _maybeReadSelectedModel(context, language) ??
        speechModelIdForLanguage(language ?? '');
    final vadModel = requiredVadModelFor(modelId);
    final target = widget.target;
    final targetNormalized = target == null
        ? null
        : normalizeRecitationText(target.poemBody);
    final initialWindow = targetNormalized == null
        ? null
        : recitationVocabularyWindow(
            targetNormalized,
            frontierToken: target!.startToken ?? 0,
            rangeStart: target.startToken,
            rangeEnd: target.endToken,
          );
    final initialNearWindow = targetNormalized == null
        ? null
        : recitationVocabularyWindow(
            targetNormalized,
            frontierToken: target!.startToken ?? 0,
            rangeStart: target.startToken,
            rangeEnd: target.endToken,
            lookbehind: 8,
            lookahead: 44,
          );
    final initialVocabulary = targetNormalized == null
        ? const <String>[]
        : extractVocabularyFromNormalized(
            targetNormalized,
            startToken: initialWindow!.start,
            endToken: initialWindow.end,
            nearStartToken: initialNearWindow!.start,
            nearEndToken: initialNearWindow.end,
          );
    final driver =
        injectDriver ??
        RecitationDriver(
          modelPath: resolveRecitationModelPath(
            isWeb: kIsWeb,
            language: language,
            modelId: modelId,
            nativeModelPath: () =>
                context.read<ResourceRepository>().modelFile(modelId).path,
          ),
          vadModelPath: kIsWeb || vadModel == null
              ? null
              // coverage:ignore-start
              : context.read<ResourceRepository>().modelFile(vadModel.id).path,
          // coverage:ignore-end
          language: language,
          vocabulary: initialVocabulary,
        );
    if (injectDriver != null && initialVocabulary.isNotEmpty) {
      driver.setVocabulary(initialVocabulary);
    }
    _boostedPoemId = target?.poemId;
    _boostedFrontier = target?.startToken ?? 0;
    driver
      ..onTranscript = (text) async {
        await _cubit.onTranscript(text);
        if (!_returningToSearch &&
            _cubit.state.completed.length > _savedCompletedCount) {
          unawaited(_persistCompletedPoems());
        }
        _applyVocabularyForCurrentState();
        final located = _cubit.state.located;
        if (mounted && located != null) {
          final frontier = _readingFrontier(
            _cubit.state.feedback,
            fallback: -1,
          );
          if (located.poemId != _lastScrolledPoemId ||
              frontier > _lastScrolledFrontier) {
            _lastScrolledPoemId = located.poemId;
            _lastScrolledFrontier = frontier;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final ctx = _frontierKey.currentContext;
              if (mounted && ctx != null) {
                Scrollable.ensureVisible(
                  ctx,
                  alignment: 0.6,
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                );
              }
            });
          }
        }
      }
      ..onError = (error) {
        _cubit.stop();
        _audioLevel.value = 0;
        if (mounted) {
          setState(() {
            _error = '$error';
            _prepareProgress = null;
          });
          _syncSessionBusy();
        }
      }
      ..onPrepareProgress = (progress) {
        if (mounted) {
          setState(() => _prepareProgress = progress);
          _syncSessionBusy();
        }
      }
      ..onAudioLevel = (level) {
        if (!mounted) return;
        final current = _audioLevel.value;
        if (level == 0 && current == 0) return;
        if (level == 0 || (current - level).abs() >= 0.02) {
          _audioLevel.value = level;
        }
      };
    return driver;
  }

  void _applyVocabularyForCurrentState() {
    final target = widget.target;
    final located = _cubit.state.located;
    if (target == null && (located == null || _cubit.state.trailingAfterEnd)) {
      _clearDriverBiasing();
      return;
    }
    if (located == null) return;
    final frontier = _readingFrontier(
      _cubit.state.feedback,
      fallback: located.startToken,
    );
    final poemChanged = located.poemId != _boostedPoemId;
    final frontierMoved = (frontier - _boostedFrontier).abs() >= 20;
    if (!poemChanged && !frontierMoved && _boostedPoemId != null) return;
    _boostedPoemId = located.poemId;
    _boostedFrontier = frontier;
    final window = recitationVocabularyWindow(
      located.normalizedText,
      frontierToken: frontier,
      rangeStart: target?.startToken,
      rangeEnd: target?.endToken,
    );
    final nearWindow = recitationVocabularyWindow(
      located.normalizedText,
      frontierToken: frontier,
      rangeStart: target?.startToken,
      rangeEnd: target?.endToken,
      lookbehind: 8,
      lookahead: 44,
    );
    _driver.setVocabulary(
      extractVocabularyFromNormalized(
        located.normalizedText,
        startToken: window.start,
        endToken: window.end,
        nearStartToken: nearWindow.start,
        nearEndToken: nearWindow.end,
      ),
    );
  }

  void _switchLanguage(String language) {
    if (language == _activeLanguage) return;
    if (widget.driver != null) {
      setState(() => _activeLanguage = language);
      _syncSessionRoute();
      return;
    }
    final shouldRestart = _driver.isListening || _starting;
    final oldDriver = _driver
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    unawaited(oldDriver.dispose());
    _cubit.stop();
    _audioLevel.value = 0;
    _starting = false;
    setState(() {
      _activeLanguage = language;
      _error = null;
      _studySummary = null;
      _prepareProgress = null;
      _driver = _buildDriver(language: language);
    });
    _syncSessionRoute();
    _syncSessionBusy();
    if (shouldRestart) {
      unawaited(_start());
    }
  }

  static int _readingFrontier(
    List<WordFeedback> feedback, {
    required int fallback,
  }) {
    for (var i = feedback.length - 1; i >= 0; i--) {
      if (feedback[i].verdict != WordVerdict.pending) {
        return feedback[i].tokenIndex;
      }
    }
    return fallback;
  }

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  String? _maybeReadSelectedModel(BuildContext context, String? language) {
    try {
      final holder = context.read<SelectedSpeechModel>();
      if (language != null && holder.byLanguage.containsKey(language)) {
        return holder.byLanguage[language];
      }
      return holder.value;
    } on ProviderNotFoundException {
      return null;
    }
  }

  Phonemizer? _maybeReadPhonemizer(BuildContext context) =>
      maybeReadPhonemizer(context);

  @override
  void dispose() {
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    _webSession?.setBusy(_busyReason, busy: false);
    _driver
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    if (taskId != null) {
      _downloadManager?.setForegroundWaiting(taskId, waiting: false);
    }
    _scrollController.dispose();
    _audioLevel.dispose();
    unawaited(_player.dispose());
    unawaited(_driver.dispose());
    unawaited(_cubit.close());
    super.dispose();
  }

  void _clearDriverBiasing() {
    if (_boostedPoemId == null && _boostedFrontier == 0) return;
    _boostedPoemId = null;
    _boostedFrontier = 0;
    _driver.setVocabulary(const []);
  }

  void _nextPoem() {
    final committed = _cubit.nextPoem();
    if (committed == null) return;
    _clearDriverBiasing();
    setState(() {
      _peekedLineEndToken = 0;
      _peekedPoemId = null;
    });
    unawaited(_persistCompletedPoems());
  }

  void _cancelDownload() {
    final taskId = _activeDownloadTaskId;
    final resourceId = _activeDownloadResourceId;
    _activeDownloadTaskId = null;
    _activeDownloadResourceId = null;
    if (taskId != null) {
      _downloadManager?.setForegroundWaiting(taskId, waiting: false);
      _downloadManager?.cancelTask(taskId);
    } else if (resourceId != null && mounted) {
      context.read<ResourceRepository>().cancel(resourceId);
    }
    _starting = false;
    _cubit.stop();
    if (mounted) {
      setState(() {
        _prepareProgress = null;
        _downloadFailed = false;
      });
      _syncSessionBusy();
    }
  }

  Future<void> _start() async {
    if (_starting || _driver.isListening) return;
    unawaited(HapticFeedback.selectionClick());
    _starting = true;
    _syncSessionBusy();
    final l10n = context.l10n;
    final driver = _driver..notificationText = l10n.recitationNotificationText;
    _audioLevel.value = 0;
    await _player.clear();
    if (!mounted || !identical(driver, _driver)) return;
    _savedCompletedCount = 0;
    _savedPoemsCount = 0;
    _lastScrolledPoemId = null;
    _lastScrolledFrontier = -1;
    if (widget.target == null) _clearDriverBiasing();
    setState(() {
      _error = null;
      _downloadFailed = false;
      _permissionDenied = false;
      _studySummary = null;
      _peekedLineEndToken = 0;
      _peekedPoemId = null;
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
    });
    _cubit.start();
    String? startError;
    var permissionDenied = false;
    var downloadFailed = false;
    var downloadCanceled = false;
    StreamSubscription<ResourceState>? downloadSub;
    StreamSubscription<DownloadManagerState>? managerSub;
    try {
      if (widget.driver == null && !kIsWeb) {
        final resources = context.read<ResourceRepository>();
        final modelId =
            widget.modelId ??
            _maybeReadSelectedModel(context, _activeLanguage) ??
            speechModelIdForLanguage(_activeLanguage ?? '');
        final model = speechModelById(modelId);
        final vad = requiredVadModelFor(modelId);
        final missing = <LockedResource>[
          if (model != null && !resources.isModelPresent(model.id)) model,
          // coverage:ignore-start
          if (vad != null && !resources.isModelPresent(vad.id)) vad,
          // coverage:ignore-end
        ];
        if (missing.isNotEmpty) {
          final manager = maybeReadDownloadManager(context);
          final taskId = DownloadManagerCubit.speechModelTaskId(modelId);
          final alreadyActive =
              manager?.state.taskFor(taskId)?.isActive ?? false;
          if (!alreadyActive) {
            final confirmed = await confirmSpeechModelDownload(
              context,
              modelName: localizedSpeechModelName(l10n, modelId),
              sizeMb: totalDownloadSizeMb(missing),
            );
            if (!mounted || !identical(driver, _driver)) return;
            if (!confirmed) {
              _starting = false;
              _cubit.stop();
              setState(() => _prepareProgress = null);
              _syncSessionBusy();
              return;
            }
          }
          final totalAll = missing.fold<int>(
            0,
            (sum, item) => sum + item.sizeBytes,
          );
          if (manager != null) {
            _downloadManager = manager;
            _activeDownloadTaskId = taskId;
            manager.setForegroundWaiting(taskId, waiting: true);
            final done = Completer<void>();
            var settled = false;
            void handleTask(DownloadTask? task) {
              if (settled) return;
              if (task == null) {
                settled = true;
                downloadCanceled = true;
                if (!done.isCompleted) done.complete();
                return;
              }
              if (task.isFailed) {
                settled = true;
                downloadFailed = true;
                startError = formatDownloadError(l10n, task.error);
                if (!done.isCompleted) done.complete();
                return;
              }
              if (task.status == DownloadTaskStatus.completed) {
                settled = true;
                if (!done.isCompleted) done.complete();
                return;
              }
              if (mounted && identical(driver, _driver)) {
                setState(() {
                  _prepareProgress = TranscribePrepareProgress(
                    stage: TranscribePrepareStage.downloading,
                    receivedBytes: task.receivedBytes,
                    totalBytes: task.totalBytes > 0
                        ? task.totalBytes
                        : totalAll,
                  );
                });
              }
            }

            final future = manager.enqueueSpeechModel(
              language: _activeLanguage ?? '',
              modelId: modelId,
              priority: DownloadPriority.urgent,
            );
            final initialTask = manager.state.taskFor(taskId);
            if (mounted && identical(driver, _driver)) {
              setState(() {
                _prepareProgress = TranscribePrepareProgress(
                  stage: TranscribePrepareStage.downloading,
                  receivedBytes: initialTask?.receivedBytes ?? 0,
                  totalBytes: (initialTask?.totalBytes ?? 0) > 0
                      ? initialTask!.totalBytes
                      : totalAll,
                );
              });
            }
            managerSub = manager.stream.listen(
              (s) => handleTask(s.taskFor(taskId)),
            );
            unawaited(
              future.then((succeeded) {
                if (!settled) {
                  settled = true;
                  if (!succeeded) {
                    final current = manager.state.taskFor(taskId);
                    if (current != null && current.isFailed) {
                      downloadFailed = true;
                      startError = formatDownloadError(l10n, current.error);
                    } else {
                      downloadCanceled = true;
                    }
                  }
                  if (!done.isCompleted) done.complete();
                }
              }),
            );
            try {
              await done.future;
            } finally {
              await managerSub.cancel();
              managerSub = null;
              if (_activeDownloadTaskId == taskId) {
                _activeDownloadTaskId = null;
                manager.setForegroundWaiting(taskId, waiting: false);
              }
            }
          } else {
            var completedBytes = 0;
            var activeResourceId = missing.first.id;
            _activeDownloadResourceId = activeResourceId;
            setState(() {
              _prepareProgress = TranscribePrepareProgress(
                stage: TranscribePrepareStage.downloading,
                totalBytes: totalAll,
              );
            });
            downloadSub = resources.states.listen((update) {
              if (!mounted ||
                  update.id != activeResourceId ||
                  update.phase != ResourcePhase.downloading) {
                return;
              }
              setState(() {
                _prepareProgress = TranscribePrepareProgress(
                  stage: TranscribePrepareStage.downloading,
                  receivedBytes: completedBytes + update.receivedBytes,
                  totalBytes: totalAll,
                );
              });
            });
            try {
              for (final resource in missing) {
                if (!mounted || !identical(driver, _driver)) return;
                activeResourceId = resource.id;
                _activeDownloadResourceId = resource.id;
                await resources.installSpeechModel(resource);
                completedBytes += resource.sizeBytes;
              }
            } on InstallCanceledException {
              downloadCanceled = true;
            } on Object catch (e) {
              downloadFailed = true;
              startError = formatDownloadError(l10n, e);
            } finally {
              if (_activeDownloadResourceId == activeResourceId) {
                _activeDownloadResourceId = null;
              }
            }
          }
          if (!mounted || !identical(driver, _driver)) return;
          if (downloadCanceled) {
            _starting = false;
            _cubit.stop();
            setState(() => _prepareProgress = null);
            _syncSessionBusy();
            return;
          }
          if (startError == null) {
            setState(() {
              _prepareProgress = const TranscribePrepareProgress(
                stage: TranscribePrepareStage.loading,
              );
            });
          }
        }
      }
      if (startError == null) {
        await driver.start();
      }
    } on RecitationPermissionDenied {
      permissionDenied = true;
      startError = l10n.microphonePermissionDeniedHint;
    } on TranscribeEngineException catch (e) {
      startError = e.message;
    } on Object catch (e) {
      startError = '$e';
    } finally {
      await downloadSub?.cancel();
      await managerSub?.cancel();
    }
    if (!mounted || !identical(driver, _driver)) return;
    _starting = false;
    if (startError != null) {
      _cubit.stop();
      setState(() {
        _error = startError;
        _downloadFailed = downloadFailed;
        _permissionDenied = permissionDenied;
        _prepareProgress = null;
      });
      _syncSessionBusy();
      return;
    }
    setState(() => _prepareProgress = null);
    _syncSessionBusy();
  }

  Future<void> _stop() async {
    if (_finalizing) return;
    unawaited(HapticFeedback.lightImpact());
    setState(() => _finalizing = true);
    _syncSessionBusy();
    try {
      await _driver.stop();
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) {
        setState(() => _finalizing = false);
        _syncSessionBusy();
      }
    }
    if (!mounted) return;
    _cubit.stop();
    _syncSessionBusy();
    final recording = _driver.lastRecording;
    if (recording != null) {
      await _player.load(recording);
    }
    if (!mounted) return;
    await _persistCompletedPoems();
    await _saveChain;
    await _recordToStudy();
    if (mounted) setState(() {});
  }

  Future<void> _persistCompletedPoems() {
    final completed = _cubit.state.completed;
    if (_savedCompletedCount >= completed.length) return _saveChain;
    final unsaved = completed.sublist(_savedCompletedCount);
    _savedCompletedCount = completed.length;
    for (final entry in unsaved) {
      _saveChain = _saveChain.then(
        (_) => _savePoem(entry.passage, entry.feedback),
      );
    }
    return _saveChain;
  }

  Future<void> _recordToStudy() async {
    final located = _cubit.state.located;
    if (located == null) return;
    await _savePoem(located, _cubit.state.feedback);
  }

  Future<void> _savePoem(
    LocatedPassage located,
    List<WordFeedback> feedback,
  ) async {
    final study = _study;
    if (study == null || located.poemKey.isEmpty) return;
    _pendingSaves++;
    _syncSessionBusy();
    try {
      final summary = await study.recordRecitation(
        poemKey: located.poemKey,
        normalizedText: located.normalizedText,
        feedback: feedback,
      );
      if (!mounted) return;
      _savedPoemsCount++;
      final existing = _studySummary;
      _studySummary = existing == null
          ? summary
          : RecitationStudySummary(
              addedPoem: existing.addedPoem || summary.addedPoem,
              mistakeChunks: existing.mistakeChunks + summary.mistakeChunks,
              unlearnedChunks:
                  existing.unlearnedChunks + summary.unlearnedChunks,
              masteredChunks: existing.masteredChunks + summary.masteredChunks,
            );
      setState(() {});
    } on Object catch (e) {
      if (mounted) _error = '$e';
    } finally {
      _pendingSaves--;
      if (mounted) _syncSessionBusy();
    }
  }

  Future<void> _handleAuthorTap(String authorName) async {
    unawaited(_player.pause());
    if (_driver.isListening) {
      try {
        await _driver.stop();
      } on Object catch (_) {}
      _cubit.stop();
    }
    if (!mounted) return;
    final callback = widget.onAuthorTap;
    if (callback != null) {
      callback(authorName);
      return;
    }
    final langs = widget.availableLanguages;
    final activeLangs = langs != null && langs.isNotEmpty
        ? langs
        : <String>[?_activeLanguage];
    await Navigator.of(context).push(
      AuthorPage.route(
        authorName: authorName,
        activeLanguages: activeLangs,
        speechModelId: widget.modelId,
      ),
    );
  }

  Future<void> _returnToSearch() async {
    if (_returningToSearch) return;
    _returningToSearch = true;
    unawaited(_player.pause());
    if (_driver.isListening) {
      try {
        await _driver.stop();
      } on Object catch (_) {}
    }
    final query = _cubit.state.hypothesis.isNotEmpty
        ? _cubit.state.hypothesis
        : (widget.handoff?.initialQuery ?? '');
    _cubit.stop();
    _syncSessionBusy();
    if (!mounted) return;
    widget.onBackToSearch?.call(query);
    Navigator.of(context).pop(false);
  }

  void _peekNextLine() {
    final located = _cubit.state.located;
    if (located == null) return;
    final tokens = located.normalizedText.tokens;
    final original = located.normalizedText.original;
    var lastRecited = -1;
    for (final item in _cubit.state.feedback) {
      if (item.verdict != WordVerdict.pending &&
          item.tokenIndex > lastRecited) {
        lastRecited = item.tokenIndex;
      }
    }
    final spokenFrontier = lastRecited + 1;
    final existingPeek = _peekedPoemId == located.poemId
        ? _peekedLineEndToken
        : 0;
    final currentFrontier = existingPeek > spokenFrontier
        ? existingPeek
        : spokenFrontier;
    if (currentFrontier >= tokens.length) return;
    var end = currentFrontier + 1;
    while (end < tokens.length) {
      final between = original.substring(
        tokens[end - 1].end,
        tokens[end].start,
      );
      if (between.contains('\n')) break;
      end++;
    }
    setState(() {
      _peekedPoemId = located.poemId;
      _peekedLineEndToken = end;
    });
  }

  @override
  Widget build(BuildContext context) {
    final languages = widget.availableLanguages ?? const <String>[];
    final showLangSwitcher = widget.target == null && languages.length > 1;
    final showBackToSearch = widget.escalatedFromSearch;
    return BlocProvider.value(
      value: _cubit,
      child: _RecitationView(
        error: _error,
        isListening: _driver.isListening,
        prepareProgress: _prepareProgress,
        audioLevel: _audioLevel,
        player: _player,
        studySummary: _studySummary,
        savedPoemsCount: _savedPoemsCount,
        target: widget.target,
        activeLanguage: _activeLanguage,
        availableLanguages: showLangSwitcher ? languages : const <String>[],
        onLanguageChanged: _switchLanguage,
        onStart: _start,
        onStop: _stop,
        onNextPoem: _nextPoem,
        onAuthorTap: (author) => unawaited(_handleAuthorTap(author)),
        onBackToSearch: showBackToSearch
            ? () => unawaited(_returnToSearch())
            : null,
        readAloudMode: _readAloudMode,
        peekedLineEndToken: _peekedLineEndToken,
        peekedPoemId: _peekedPoemId,
        onToggleReadAloud: () =>
            setState(() => _readAloudMode = !_readAloudMode),
        onPeekNextLine: _peekNextLine,
        scrollController: _scrollController,
        frontierKey: _frontierKey,
        permissionDenied: _permissionDenied,
        downloadFailed: _downloadFailed,
        platform: widget.platform,
        isFinalizing: _finalizing,
        onCancelDownload: _cancelDownload,
      ),
    );
  }
}

class _RecitationView extends StatelessWidget {
  const _RecitationView({
    required this.error,
    required this.isListening,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.studySummary,
    required this.savedPoemsCount,
    required this.target,
    required this.activeLanguage,
    required this.availableLanguages,
    required this.onLanguageChanged,
    required this.onStart,
    required this.onStop,
    required this.onNextPoem,
    required this.onAuthorTap,
    required this.readAloudMode,
    required this.peekedLineEndToken,
    required this.peekedPoemId,
    required this.onToggleReadAloud,
    required this.onPeekNextLine,
    required this.scrollController,
    required this.frontierKey,
    required this.permissionDenied,
    required this.downloadFailed,
    required this.isFinalizing,
    required this.onCancelDownload,
    this.platform,
    this.onBackToSearch,
  });

  final String? error;
  final bool isListening;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double> audioLevel;
  final RecordingPlayer player;
  final RecitationStudySummary? studySummary;
  final int savedPoemsCount;
  final RecitationTarget? target;
  final String? activeLanguage;
  final List<String> availableLanguages;
  final ValueChanged<String> onLanguageChanged;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;
  final VoidCallback onNextPoem;
  final ValueChanged<String> onAuthorTap;
  final VoidCallback? onBackToSearch;
  final bool readAloudMode;
  final int peekedLineEndToken;
  final int? peekedPoemId;
  final VoidCallback onToggleReadAloud;
  final VoidCallback onPeekNextLine;
  final ScrollController scrollController;
  final GlobalKey frontierKey;
  final bool permissionDenied;
  final bool downloadFailed;
  final TargetPlatform? platform;
  final bool isFinalizing;
  final VoidCallback onCancelDownload;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.recite),
        actions: [
          const DownloadsActionButton(),
          if (onBackToSearch != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton.icon(
                key: const ValueKey('recitation-back-to-search'),
                onPressed: onBackToSearch,
                icon: const Icon(Icons.search, size: 18),
                label: Text(l10n.backToSearchResults),
              ),
            ),
        ],
      ),
      body: BlocBuilder<RecitationCubit, RecitationState>(
        builder: (context, state) {
          final resolvedError = error ?? state.error?.toString();
          final located = state.located;

          final mainContent = ListView(
            controller: scrollController,
            padding: const EdgeInsets.all(24),
            children: [
              if (target != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.menu_book_outlined, color: scheme.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.recitingPoem,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                ),
                              ),
                              Text(
                                target!.poemTitle,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (activeLanguage != null)
                          Chip(
                            label: Text(activeLanguage!.toUpperCase()),
                            visualDensity: VisualDensity.compact,
                          ),
                      ],
                    ),
                  ),
                ),
              if (availableLanguages.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final lang in availableLanguages)
                        ChoiceChip(
                          key: ValueKey('recitation-lang-$lang'),
                          label: Text(lang.toUpperCase()),
                          selected: lang == activeLanguage,
                          onSelected: (_) => onLanguageChanged(lang),
                        ),
                    ],
                  ),
                ),
              if (target == null && activeLanguage != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: VoiceFtsIndexHint(
                    key: ValueKey('recitation-fts-hint-$activeLanguage'),
                    language: activeLanguage!,
                  ),
                ),
              if (resolvedError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        resolvedError,
                        style: TextStyle(color: scheme.error),
                      ),
                      if (downloadFailed && !permissionDenied) ...[
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: const ValueKey('recitation-retry-download'),
                          onPressed: onStart,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(l10n.retry),
                        ),
                      ],
                      if (permissionDenied &&
                          canOpenAppSettings(platform: platform)) ...[
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: const ValueKey('recitation-open-app-settings'),
                          onPressed: () => unawaited(
                            openSystemAppSettings(platform: platform),
                          ),
                          icon: const Icon(Icons.settings_outlined, size: 18),
                          label: Text(l10n.openAppSettings),
                        ),
                      ],
                    ],
                  ),
                ),
              if (studySummary != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: _StudySavedBanner(
                    summary: studySummary!,
                    savedPoemsCount: savedPoemsCount,
                  ),
                ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: Alignment.topLeft,
                  children: [
                    ...previousChildren,
                    ?currentChild,
                  ],
                ),
                child: located != null
                    ? Column(
                        key: ValueKey('recitation-located-${located.poemId}'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            located.poemTitle,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (located.poemAuthorNames.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            AuthorLinks(
                              authorNames: located.poemAuthorNames,
                              onAuthorTap: onAuthorTap,
                              style: theme.textTheme.titleMedium,
                              keyPrefix: 'recitation-located-author-link',
                            ),
                          ],
                          const SizedBox(height: 12),
                          _FeedbackSummary(
                            score: state.score,
                            feedback: state.feedback,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l10n.recitationLegend,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          if (isListening) ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                FilterChip(
                                  key: const ValueKey(
                                    'recitation-read-aloud-toggle',
                                  ),
                                  label: Text(l10n.readAloudMode),
                                  selected: readAloudMode,
                                  onSelected: (_) => onToggleReadAloud(),
                                ),
                                if (!readAloudMode)
                                  TextButton.icon(
                                    key: const ValueKey('recitation-peek-line'),
                                    onPressed: onPeekNextLine,
                                    icon: const Icon(
                                      Icons.visibility_outlined,
                                      size: 18,
                                    ),
                                    label: Text(l10n.peekNextLine),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 20),
                          RecitationPoemText(
                            normalizedText: located.normalizedText,
                            feedback: state.feedback,
                            hidePending: isListening && !readAloudMode,
                            deferTrailingError: isListening,
                            revealUpToToken:
                                peekedPoemId == located.poemId &&
                                    peekedLineEndToken > 0
                                ? peekedLineEndToken
                                : null,
                            frontierKey: frontierKey,
                          ),
                        ],
                      )
                    : state.hypothesis.isNotEmpty
                    ? Text(
                        state.hypothesis,
                        key: const ValueKey('recitation-hypothesis'),
                        style: MnemeTypography.poemStyle(context).copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                    : target != null
                    ? Column(
                        key: ValueKey('recitation-target-${target!.poemId}'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            target!.poemTitle,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (target!.poemAuthorNames.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            AuthorLinks(
                              authorNames: target!.poemAuthorNames,
                              onAuthorTap: onAuthorTap,
                              style: theme.textTheme.titleMedium,
                              keyPrefix: 'recitation-target-author-link',
                            ),
                          ],
                        ],
                      )
                    : state.completed.isNotEmpty
                    ? (isListening
                          ? const _NextPoemListeningPrompt(
                              key: ValueKey('recitation-next-poem-prompt'),
                            )
                          : const SizedBox.shrink(
                              key: ValueKey('recitation-empty'),
                            ))
                    : _RecitationPrompt(
                        key: const ValueKey('recitation-prompt'),
                        isListening: isListening,
                      ),
              ),
              if (state.completed.isNotEmpty) ...[
                const SizedBox(height: 24),
                _CompletedRecitationsSection(
                  completed: state.completed,
                  expandLatest: located == null && !isListening,
                  onAuthorTap: onAuthorTap,
                ),
              ],
            ],
          );

          final controls = _RecitationControls(
            isListening: isListening,
            isFinalizing: isFinalizing,
            prepareProgress: prepareProgress,
            audioLevel: audioLevel,
            player: player,
            canAdvancePoem: target == null && located != null,
            onStart: onStart,
            onStop: onStop,
            onNextPoem: onNextPoem,
            onCancelDownload: onCancelDownload,
          );

          return LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 840) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: mainContent,
                        ),
                      ),
                    ),
                    VerticalDivider(width: 1, color: scheme.outlineVariant),
                    SizedBox(
                      width: 340,
                      child: ColoredBox(
                        color: scheme.surfaceContainerLow,
                        child: controls,
                      ),
                    ),
                  ],
                );
              }
              return Column(
                children: [
                  Expanded(child: mainContent),
                  controls,
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _NextPoemListeningPrompt extends StatelessWidget {
  const _NextPoemListeningPrompt({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Row(
        children: [
          Icon(Icons.mic, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              l10n.listeningForNextPoem,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompletedRecitationsSection extends StatelessWidget {
  const _CompletedRecitationsSection({
    required this.completed,
    required this.expandLatest,
    required this.onAuthorTap,
  });

  final List<CompletedRecitation> completed;
  final bool expandLatest;
  final ValueChanged<String> onAuthorTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    return Column(
      key: const ValueKey('recitation-completed-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.completedPoemsHeader(completed.length),
          style: theme.textTheme.titleSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        for (var i = completed.length - 1; i >= 0; i--)
          Builder(
            builder: (context) {
              final item = completed[i];
              final hasMistakes = item.feedback.any(
                (w) => w.verdict == WordVerdict.wrong,
              );
              final chipBg = hasMistakes
                  ? scheme.errorContainer
                  : semantics.successContainer;
              final chipFg = hasMistakes
                  ? scheme.onErrorContainer
                  : semantics.onSuccessContainer;
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    key: ValueKey('completed-recitation-$i'),
                    initiallyExpanded:
                        expandLatest && i == completed.length - 1,
                    title: Text(
                      item.passage.poemTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: item.passage.poemAuthorNames.isNotEmpty
                        ? AuthorLinks(
                            authorNames: item.passage.poemAuthorNames,
                            onAuthorTap: onAuthorTap,
                            style: theme.textTheme.bodySmall,
                            keyPrefix: 'completed-author-link-$i',
                          )
                        : null,
                    trailing: Chip(
                      visualDensity: VisualDensity.compact,
                      backgroundColor: chipBg,
                      side: BorderSide.none,
                      label: Text(
                        '${(item.score * 100).round()}%',
                        style: TextStyle(
                          color: chipFg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _FeedbackSummary(
                        score: item.score,
                        feedback: item.feedback,
                      ),
                      const SizedBox(height: 12),
                      RecitationPoemText(
                        normalizedText: item.passage.normalizedText,
                        feedback: item.feedback,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _RecitationPrompt extends StatelessWidget {
  const _RecitationPrompt({required this.isListening, super.key});

  final bool isListening;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(
              isListening ? Icons.graphic_eq : Icons.mic_none,
              size: 32,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              l10n.recitationListeningPrompt,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

class _StudySavedBanner extends StatelessWidget {
  const _StudySavedBanner({
    required this.summary,
    this.savedPoemsCount = 1,
  });

  final RecitationStudySummary summary;
  final int savedPoemsCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final semantics = MnemeSemanticColors.of(context);
    final hasMistakes = summary.mistakeChunks > 0;
    final isMulti = savedPoemsCount > 1;
    final label = hasMistakes
        ? (isMulti
              ? l10n.savedPoemsWithMistakes(
                  savedPoemsCount,
                  summary.mistakeChunks,
                )
              : l10n.savedWithMistakes(summary.mistakeChunks))
        : (summary.masteredChunks > 0
              ? (isMulti
                    ? l10n.savedPoemsMastered(
                        savedPoemsCount,
                        summary.masteredChunks,
                      )
                    : l10n.savedMastered(summary.masteredChunks))
              : l10n.savedPoemsToStudy(savedPoemsCount));
    final background = hasMistakes
        ? theme.colorScheme.errorContainer
        : semantics.successContainer;
    final foreground = hasMistakes
        ? theme.colorScheme.onErrorContainer
        : semantics.onSuccessContainer;
    return DecoratedBox(
      key: const ValueKey('recitation-study-saved'),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              hasMistakes ? Icons.warning_amber_rounded : Icons.check_circle,
              size: 18,
              color: foreground,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecitationControls extends StatelessWidget {
  const _RecitationControls({
    required this.isListening,
    required this.isFinalizing,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.canAdvancePoem,
    required this.onStart,
    required this.onStop,
    required this.onNextPoem,
    required this.onCancelDownload,
  });

  final bool isListening;
  final bool isFinalizing;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double> audioLevel;
  final RecordingPlayer player;
  final bool canAdvancePoem;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;
  final VoidCallback onNextPoem;
  final VoidCallback onCancelDownload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final progress = prepareProgress;
    final isDownloading =
        progress != null &&
        progress.stage == TranscribePrepareStage.downloading;
    final prepareLabel = progress == null
        ? null
        : formatPrepareLabel(l10n, progress);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isDownloading)
              Padding(
                padding: const EdgeInsets.all(20),
                child: DownloadProgressBar(
                  key: const ValueKey('recitation-prepare-progress'),
                  label: l10n.downloadingSpeechModel,
                  receivedBytes: progress.receivedBytes,
                  totalBytes: progress.totalBytes,
                  compact: true,
                  onCancel: onCancelDownload,
                  cancelKey: const ValueKey('recitation-download-cancel'),
                ),
              )
            else ...[
              if (progress != null)
                LinearProgressIndicator(
                  key: const ValueKey('recitation-prepare-progress'),
                  value: progress.fraction,
                ),
              if (!isListening && !isFinalizing && progress == null)
                ValueListenableBuilder<RecordingPlaybackState>(
                  valueListenable: player.state,
                  builder: (context, playbackState, _) {
                    if (!playbackState.hasRecording) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: RecitationPlaybackBar(player: player),
                    );
                  },
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (progress != null)
                      FloatingActionButton.large(
                        onPressed: null,
                        tooltip: prepareLabel,
                        child: const SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      )
                    else if (isFinalizing)
                      FloatingActionButton.large(
                        key: const ValueKey('recitation-finalizing-fab'),
                        onPressed: null,
                        tooltip: l10n.transcribing,
                        child: const SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      )
                    else if (isListening)
                      FloatingActionButton.large(
                        onPressed: onStop,
                        tooltip: l10n.stop,
                        backgroundColor: theme.colorScheme.errorContainer,
                        foregroundColor: theme.colorScheme.onErrorContainer,
                        child: const Icon(Icons.stop),
                      )
                    else
                      FloatingActionButton.large(
                        onPressed: onStart,
                        tooltip: l10n.recite,
                        child: const Icon(Icons.mic),
                      ),
                    const SizedBox(height: 10),
                    Text(
                      prepareLabel ??
                          (isFinalizing
                              ? l10n.transcribing
                              : (isListening ? l10n.listening : l10n.recite)),
                      style: theme.textTheme.labelLarge,
                      textAlign: TextAlign.center,
                    ),
                    if (isListening && !isFinalizing && progress == null) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        width: 180,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: ValueListenableBuilder<double>(
                            valueListenable: audioLevel,
                            builder: (context, level, _) =>
                                LinearProgressIndicator(
                                  key: const ValueKey('recitation-audio-level'),
                                  value: level,
                                  minHeight: 6,
                                ),
                          ),
                        ),
                      ),
                      if (canAdvancePoem) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          key: const ValueKey('recitation-next-poem'),
                          onPressed: onNextPoem,
                          icon: const Icon(Icons.skip_next),
                          label: Text(l10n.nextPoem),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Formats a user-facing label for an active [TranscribePrepareProgress].
String formatPrepareLabel(
  AppLocalizations l10n,
  TranscribePrepareProgress progress,
) {
  if (progress.stage == TranscribePrepareStage.downloading) {
    if (progress.totalBytes > 0) {
      const bytesPerMb = 1024 * 1024;
      final totalMb = (progress.totalBytes / bytesPerMb).ceil().clamp(
        1,
        1 << 30,
      );
      final receivedMb = (progress.receivedBytes / bytesPerMb).round().clamp(
        0,
        totalMb,
      );
      return l10n.downloadingSpeechModelProgress(receivedMb, totalMb);
    }
    return l10n.downloadingSpeechModel;
  }
  return l10n.preparingSpeechModel;
}

class _FeedbackSummary extends StatelessWidget {
  const _FeedbackSummary({required this.score, required this.feedback});

  final double score;
  final List<WordFeedback> feedback;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    var correct = 0;
    var skipped = 0;
    var substituted = 0;
    for (final word in feedback) {
      switch (word.verdict) {
        case WordVerdict.correct:
          correct++;
        case WordVerdict.wrong when word.heard != null:
          substituted++;
        case WordVerdict.wrong:
          skipped++;
        case WordVerdict.pending:
          break;
      }
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Chip(
          key: const ValueKey('recitation-score'),
          label: Text('${(score * 100).round()}%'),
        ),
        _VerdictChip(
          key: const ValueKey('tally-correct'),
          icon: Icons.check_circle_outline,
          label: l10n.verdictCorrect(correct),
          background: semantics.successContainer,
          foreground: semantics.onSuccessContainer,
        ),
        if (skipped > 0)
          _VerdictChip(
            key: const ValueKey('tally-skipped'),
            icon: Icons.remove_circle_outline,
            label: l10n.verdictSkipped(skipped),
            background: semantics.warningContainer,
            foreground: semantics.onWarningContainer,
          ),
        if (substituted > 0)
          _VerdictChip(
            key: const ValueKey('tally-substituted'),
            icon: Icons.error_outline,
            label: l10n.verdictSubstituted(substituted),
            background: scheme.errorContainer,
            foreground: scheme.onErrorContainer,
          ),
      ],
    );
  }
}

class _VerdictChip extends StatelessWidget {
  const _VerdictChip({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
    super.key,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: Icon(icon, size: 16, color: foreground),
      backgroundColor: background,
      side: BorderSide.none,
      label: Text(
        label,
        style: TextStyle(color: foreground, fontWeight: FontWeight.w600),
      ),
    );
  }
}
