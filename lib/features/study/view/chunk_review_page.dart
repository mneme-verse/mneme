import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostics_launcher.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart'
    show formatPrepareLabel, maybeReadNumberNormalizer, maybeReadPhonemizer;
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

/// How the chunk text is presented during active-recall review.
enum ChunkDisplayMode {
  /// Uniform letter concealment with tap-to-peek for self-testing.
  hidden,

  /// Previous recitation mistakes highlighted inline.
  mistakes,

  /// Clean full chunk text revealed.
  revealed,
}

class _ChunkUndoEntry {
  const _ChunkUndoEntry({
    required this.previousRow,
    required this.previousChunks,
    required this.previousIndex,
    required this.previousMode,
    required this.previousConcealment,
  });

  final StudyChunk previousRow;
  final List<StudyChunkItem> previousChunks;
  final int previousIndex;
  final ChunkDisplayMode previousMode;
  final double previousConcealment;
}

/// Interactive review session over one or more poem chunks (mistakes,
/// unlearned, or due). Can be pushed full-screen or embedded inside the
/// Desktop Study detail pane.
class ChunkReviewPage extends StatefulWidget {
  const ChunkReviewPage({
    required this.chunks,
    this.initialIndex = 0,
    this.speechModelId,
    this.recitationDriver,
    this.recordingPlayer,
    this.embedded = false,
    this.onCompleted,
    this.onUndone,
    this.onAuthorTap,
    this.initialDisplayMode,
    this.initialBeforeContext = 0,
    this.initialAfterContext = 0,
    this.onViewStateChanged,
    this.autoStopGraceDuration = const Duration(milliseconds: 1200),
    this.platform,
    super.key,
  });

  final List<StudyChunkItem> chunks;
  final int initialIndex;
  final String? speechModelId;
  final RecitationDriver? recitationDriver;
  final RecordingPlayer? recordingPlayer;

  /// When true, renders without its own [Scaffold] AppBar so it fits inside
  /// the Desktop two-pane Study detail panel.
  final bool embedded;

  /// Called when a review completes or updates in [embedded] mode.
  final VoidCallback? onCompleted;

  /// Called with the restored chunk id when the last grade is undone in
  /// [embedded] mode.
  final ValueChanged<int>? onUndone;

  /// Optional callback invoked when the learner taps an author name.
  final ValueChanged<String>? onAuthorTap;

  /// Optional restored display mode.
  final ChunkDisplayMode? initialDisplayMode;

  /// Optional restored number of context stanzas shown above the chunk.
  final int initialBeforeContext;

  /// Optional restored number of context stanzas shown below the chunk.
  final int initialAfterContext;

  /// Notifies the host (used in [embedded] mode) when display mode or context
  /// expansion changes.
  final void Function(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  )?
  onViewStateChanged;

  /// Grace pause before auto-stopping voice check after the chunk's final word.
  final Duration autoStopGraceDuration;

  /// Optional platform override for testing OS-specific settings affordances.
  final TargetPlatform? platform;

  static Route<bool> route({
    required List<StudyChunkItem> chunks,
    int initialIndex = 0,
    String? speechModelId,
    RecitationDriver? recitationDriver,
    RecordingPlayer? recordingPlayer,
    ValueChanged<String>? onAuthorTap,
    ChunkDisplayMode? initialDisplayMode,
    int initialBeforeContext = 0,
    int initialAfterContext = 0,
    Duration autoStopGraceDuration = const Duration(milliseconds: 1200),
    TargetPlatform? platform,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ChunkReviewPage(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: speechModelId,
        recitationDriver: recitationDriver,
        recordingPlayer: recordingPlayer,
        onAuthorTap: onAuthorTap,
        initialDisplayMode: initialDisplayMode,
        initialBeforeContext: initialBeforeContext,
        initialAfterContext: initialAfterContext,
        autoStopGraceDuration: autoStopGraceDuration,
        platform: platform,
      ),
    );
  }

  @override
  State<ChunkReviewPage> createState() => _ChunkReviewPageState();
}

class _ChunkReviewPageState extends State<ChunkReviewPage> {
  static const _busyReason = 'chunk_review_voice';
  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(32, 40),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );

  late List<StudyChunkItem> _chunks;
  late final RecitationCubit _recitationCubit;
  late final RecordingPlayer _player;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  WebSessionController? _webSession;
  Object? _routeToken;
  RecitationDriver? _driver;
  String? _driverLanguage;
  String? _driverModelId;
  late int _index;
  late ChunkDisplayMode _mode;
  late double _concealment;
  final Set<int> _peekedTokens = <int>{};
  final Set<int> _peekedListeningLines = <int>{};
  int _beforeContextCount = 0;
  int _afterContextCount = 0;
  String _query = '';
  int _activeMatchIndex = 0;
  int _totalMatchCount = 0;
  bool _submitting = false;
  bool _dirty = false;
  String? _voiceError;
  Object? _voiceDownloadError;
  bool _permissionDenied = false;
  bool _finalizingVoice = false;
  bool _cancelingVoice = false;
  Timer? _autoStopTimer;
  int _voiceSessionEpoch = 0;
  String? _activeDownloadResourceId;
  String? _activeDownloadTaskId;
  DownloadManagerCubit? _downloadManager;
  StreamSubscription<DownloadManagerState>? _managerDownloadSub;
  bool _hasPendingVoiceTake = false;
  List<SavedWordMistake>? _pendingVoiceMistakes;
  double? _pendingVoiceScore;
  fsrs.Rating? _suggestedRating;
  TranscribePrepareProgress? _prepareProgress;
  Map<fsrs.Rating, Duration> _intervalDurations =
      const <fsrs.Rating, Duration>{};
  _ChunkUndoEntry? _lastUndo;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  void _clearSearchState() {
    _searchController.clear();
    _query = '';
    _activeMatchIndex = 0;
    _totalMatchCount = 0;
  }

  void _resetVoiceTakeState() {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _peekedListeningLines.clear();
    _voiceError = null;
    _voiceDownloadError = null;
    _permissionDenied = false;
    _finalizingVoice = false;
    _hasPendingVoiceTake = false;
    _pendingVoiceMistakes = null;
    _pendingVoiceScore = null;
    _suggestedRating = null;
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.keyF &&
        (kb.isControlPressed || kb.isMetaPressed)) {
      _searchFocusNode.requestFocus();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && _searchFocusNode.hasFocus) {
      _searchFocusNode.unfocus();
      return true;
    }
    return false;
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        HardwareKeyboard.instance.isShiftPressed) {
      _previousMatch();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _nextMatch() {
    if (_totalMatchCount == 0) return;
    setState(() {
      _activeMatchIndex = (_activeMatchIndex + 1) % _totalMatchCount;
    });
  }

  void _previousMatch() {
    if (_totalMatchCount == 0) return;
    setState(() {
      _activeMatchIndex =
          (_activeMatchIndex - 1 + _totalMatchCount) % _totalMatchCount;
    });
  }

  (ChunkDisplayMode, double) _defaultDisplayState(StudyChunkItem item) {
    if (item.mistakes.isNotEmpty) {
      return (ChunkDisplayMode.mistakes, 0.0);
    }
    if (item.status == StudyChunkStatus.unlearned) {
      return (ChunkDisplayMode.revealed, 0.0);
    }
    return (ChunkDisplayMode.hidden, 1.0);
  }

  void _applyDefaultDisplayForCurrent({ChunkDisplayMode? explicitMode}) {
    _peekedTokens.clear();
    if (explicitMode != null) {
      _mode = explicitMode;
      _concealment = explicitMode == ChunkDisplayMode.hidden ? 1.0 : 0.0;
      return;
    }
    final (mode, level) = _defaultDisplayState(_chunks[_index]);
    _mode = mode;
    _concealment = level;
  }

  Future<void> _loadIntervalPreviews() async {
    final chunkId = _current.chunkId;
    final study = context.read<StudyRepository>();
    try {
      final intervals = await study.previewChunkIntervals(chunkId);
      if (!mounted || _current.chunkId != chunkId) return;
      setState(() => _intervalDurations = intervals);
    } on Object {
      // Optional UI preview; keep grading functional if preview fails.
    }
  }

  SavedChunkReviewRoute get _savedRoute => SavedChunkReviewRoute(
    chunkIds: [for (final chunk in _chunks) chunk.chunkId],
    index: _index,
    displayMode: _mode.name,
    beforeContext: _beforeContextCount,
    afterContext: _afterContextCount,
  );

  void _syncSessionViewState() {
    if (widget.embedded) {
      widget.onViewStateChanged?.call(
        _mode,
        _beforeContextCount,
        _afterContextCount,
      );
      return;
    }
    final token = _routeToken;
    if (token != null) {
      _webSession?.updateRoute(token, _savedRoute);
    }
  }

  void _syncSessionBusy() {
    final busy =
        _submitting ||
        _finalizingVoice ||
        _prepareProgress != null ||
        (_driver?.isListening ?? false);
    _webSession?.setBusy(_busyReason, busy: busy);
  }

  @override
  void initState() {
    super.initState();
    _searchFocusNode.onKeyEvent = _handleSearchKeyEvent;
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    _chunks = List<StudyChunkItem>.of(widget.chunks);
    _index = widget.initialIndex.clamp(0, _chunks.length - 1);
    _applyDefaultDisplayForCurrent(explicitMode: widget.initialDisplayMode);
    _beforeContextCount = widget.initialBeforeContext;
    _afterContextCount = widget.initialAfterContext;
    _recitationCubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
      target: _targetFor(_chunks[_index]),
      phonemizer: maybeReadPhonemizer(context),
      numberNormalizer: maybeReadNumberNormalizer(context),
      redecodeSpan:
          ({
            required t0Ms,
            required t1Ms,
            required leftContext,
            required expectedSpan,
            required rightContext,
            beamSize = 4,
          }) async => _driver?.redecodeSpan(
            t0Ms: t0Ms,
            t1Ms: t1Ms,
            leftContext: leftContext,
            expectedSpan: expectedSpan,
            rightContext: rightContext,
            beamSize: beamSize,
          ),
    );
    _player = widget.recordingPlayer ?? createRecordingPlayer();
    _webSession = maybeReadWebSession(context);
    if (!widget.embedded) {
      _routeToken = _webSession?.registerRoute(_savedRoute);
    }
    unawaited(_loadIntervalPreviews());
  }

  void _detachManagedDownload() {
    unawaited(_managerDownloadSub?.cancel());
    _managerDownloadSub = null;
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    if (taskId != null) {
      _downloadManager?.setForegroundWaiting(taskId, waiting: false);
    }
  }

  @override
  void didUpdateWidget(ChunkReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.embedded && widget.chunks.isNotEmpty) {
      final oldChunkId = oldWidget
          .chunks[oldWidget.initialIndex.clamp(0, oldWidget.chunks.length - 1)]
          .chunkId;
      final newChunkId = widget
          .chunks[widget.initialIndex.clamp(0, widget.chunks.length - 1)]
          .chunkId;
      if (oldWidget.initialIndex != widget.initialIndex ||
          oldChunkId != newChunkId ||
          oldWidget.chunks.length != widget.chunks.length) {
        _voiceSessionEpoch++;
        _detachManagedDownload();
        if (_driver?.isListening ?? false) {
          unawaited(_driver?.stop());
          _recitationCubit.stop();
        }
        unawaited(_player.clear());
        _chunks = List<StudyChunkItem>.of(widget.chunks);
        _index = widget.initialIndex.clamp(0, _chunks.length - 1);
        _applyDefaultDisplayForCurrent(explicitMode: widget.initialDisplayMode);
        _beforeContextCount = widget.initialBeforeContext;
        _afterContextCount = widget.initialAfterContext;
        _clearSearchState();
        _resetVoiceTakeState();
        _prepareProgress = null;
        _recitationCubit.setTarget(_targetFor(_chunks[_index]));
        unawaited(_loadIntervalPreviews());
      }
    }
  }

  @override
  void dispose() {
    _voiceSessionEpoch++;
    _detachManagedDownload();
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    _searchFocusNode.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    _webSession?.setBusy(_busyReason, busy: false);
    final driver = _driver;
    if (driver != null) {
      driver
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(driver.dispose());
    }
    _audioLevel.dispose();
    unawaited(_player.dispose());
    unawaited(_recitationCubit.close());
    super.dispose();
  }

  RecitationTarget _targetFor(StudyChunkItem item) => RecitationTarget(
    poemId: item.poemId,
    poemKey: item.poemKey,
    poemTitle: item.poemTitle,
    poemAuthorNames: item.authorNames,
    language: item.language,
    poemBody: item.poemBody,
    startToken: item.startToken,
    endToken: item.endToken,
  );

  StudyChunkItem get _current => _chunks[_index];

  String _resolvedModelIdFor(StudyChunkItem item) {
    final explicit = widget.speechModelId;
    if (explicit != null && item.language == _chunks.first.language) {
      return explicit;
    }
    return _maybeReadSelectedModel(context, item.language) ??
        speechModelIdForLanguage(item.language);
  }

  RecitationDriver _ensureDriver() {
    final item = _current;
    final modelId = _resolvedModelIdFor(item);
    final existing = _driver;
    if (existing != null &&
        (identical(existing, widget.recitationDriver) ||
            (_driverLanguage == item.language && _driverModelId == modelId))) {
      return existing;
    }
    if (existing != null) {
      existing
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(existing.dispose());
      _driver = null;
    }
    final vadModel = requiredVadModelFor(modelId);
    final driver =
        (widget.recitationDriver ??
              RecitationDriver(
                modelPath: resolveRecitationModelPath(
                  isWeb: kIsWeb,
                  language: item.language,
                  modelId: modelId,
                  nativeModelPath: () => context
                      .read<ResourceRepository>()
                      .modelFile(modelId)
                      .path,
                ),
                vadModelPath: kIsWeb || vadModel == null
                    ? null
                    // coverage:ignore-start
                    : context
                          .read<ResourceRepository>()
                          .modelFile(vadModel.id)
                          .path,
                // coverage:ignore-end
                language: item.language,
              ))
          ..onTranscript = (text) async {
            await _recitationCubit.onTranscript(
              text,
              tokens: _driver?.lastTokens,
              isFinal: _driver?.isFinalTranscript ?? false,
            );
            if (!mounted ||
                _finalizingVoice ||
                !(_driver?.isListening ?? false)) {
              return;
            }
            final feedback = _recitationCubit.state.feedback;
            final deferredToken = deferredTrailingErrorToken(
              feedback,
              deferTrailingError: true,
            );
            final lastToken = _current.endToken - 1;
            final reachedEnd = feedback.any(
              (w) =>
                  w.tokenIndex == lastToken &&
                  w.tokenIndex != deferredToken &&
                  w.verdict != WordVerdict.pending,
            );
            _autoStopTimer?.cancel();
            _autoStopTimer = null;
            if (reachedEnd) {
              _autoStopTimer = Timer(widget.autoStopGraceDuration, () {
                _autoStopTimer = null;
                if (mounted &&
                    (_driver?.isListening ?? false) &&
                    !_finalizingVoice) {
                  unawaited(_stopVoiceCheck());
                }
              });
            }
          }
          ..onError = (error) {
            _autoStopTimer?.cancel();
            _autoStopTimer = null;
            _recitationCubit.stop();
            _audioLevel.value = 0;
            maybeReadDiagnosticLogStore(context)?.record(
              category: DiagnosticCategory.audio,
              code: 'chunk_stream:${error.runtimeType}',
              summary: '$error',
            );
            if (mounted) {
              setState(() {
                _voiceError = '$error';
                _prepareProgress = null;
                _finalizingVoice = false;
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
    _driver = driver;
    _driverLanguage = item.language;
    _driverModelId = modelId;
    return driver;
  }

  String? _maybeReadSelectedModel(BuildContext context, String language) {
    try {
      final holder = context.read<SelectedSpeechModel>();
      if (holder.byLanguage.containsKey(language)) {
        return holder.byLanguage[language];
      }
      return holder.value;
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<bool> _ensureModelsPresent(StudyChunkItem item, int epoch) async {
    if (kIsWeb || widget.recitationDriver != null) return true;
    final ResourceRepository resources;
    try {
      resources = context.read<ResourceRepository>();
    } on ProviderNotFoundException {
      return true;
    }
    final modelId = _resolvedModelIdFor(item);
    final missing = missingSpeechModelsForLanguage(
      resources,
      language: item.language,
      modelId: modelId,
    );
    if (missing.isEmpty) return true;
    final l10n = context.l10n;
    final manager = maybeReadDownloadManager(context);
    final taskId = DownloadManagerCubit.speechModelTaskId(modelId);
    final alreadyActive = manager?.state.taskFor(taskId)?.isActive ?? false;
    if (!alreadyActive) {
      final confirmed = await confirmSpeechModelDownload(
        context,
        modelName: localizedSpeechModelName(l10n, modelId),
        sizeMb: totalDownloadSizeMb(missing),
      );
      if (!confirmed || !mounted || epoch != _voiceSessionEpoch) return false;
    }

    final totalAll = missing.fold<int>(0, (sum, r) => sum + r.sizeBytes);
    if (manager != null) {
      _downloadManager = manager;
      _activeDownloadTaskId = taskId;
      manager.setForegroundWaiting(taskId, waiting: true);
      setState(() {
        _voiceError = null;
        _voiceDownloadError = null;
        _prepareProgress = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          totalBytes: totalAll,
        );
      });
      _syncSessionBusy();
      final future = manager.enqueueSpeechModel(
        language: item.language,
        modelId: modelId,
        priority: DownloadPriority.urgent,
      );
      unawaited(_managerDownloadSub?.cancel());
      _managerDownloadSub = manager.stream.listen((s) {
        if (!mounted || epoch != _voiceSessionEpoch) return;
        final task = s.taskFor(taskId);
        if (task == null || !task.isActive) return;
        setState(() {
          _prepareProgress = TranscribePrepareProgress(
            stage: TranscribePrepareStage.downloading,
            receivedBytes: task.receivedBytes,
            totalBytes: task.totalBytes > 0 ? task.totalBytes : totalAll,
          );
        });
        _syncSessionBusy();
      });
      try {
        final succeeded = await future;
        if (!mounted || epoch != _voiceSessionEpoch) return false;
        if (!succeeded) {
          final current = manager.state.taskFor(taskId);
          if (current != null && current.isFailed) {
            setState(() {
              _voiceDownloadError = current.error;
              _voiceError = formatDownloadError(context.l10n, current.error);
              _prepareProgress = null;
            });
            _syncSessionBusy();
          } else {
            setState(() => _prepareProgress = null);
            _syncSessionBusy();
          }
          return false;
        }
        return true;
      } finally {
        unawaited(_managerDownloadSub?.cancel());
        _managerDownloadSub = null;
        if (_activeDownloadTaskId == taskId) {
          _activeDownloadTaskId = null;
          manager.setForegroundWaiting(taskId, waiting: false);
        }
      }
    }

    var completedBytes = 0;
    var activeResourceId = missing.first.id;
    _activeDownloadResourceId = activeResourceId;
    setState(() {
      _voiceError = null;
      _voiceDownloadError = null;
      _prepareProgress = TranscribePrepareProgress(
        stage: TranscribePrepareStage.downloading,
        totalBytes: totalAll,
      );
    });
    _syncSessionBusy();
    final downloadSub = resources.states.listen((update) {
      if (!mounted ||
          epoch != _voiceSessionEpoch ||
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
        if (!mounted || epoch != _voiceSessionEpoch) return false;
        activeResourceId = resource.id;
        _activeDownloadResourceId = resource.id;
        await resources.installSpeechModel(resource);
        completedBytes += resource.sizeBytes;
      }
    } on InstallCanceledException {
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() => _prepareProgress = null);
        _syncSessionBusy();
      }
      return false;
    } on Object catch (e) {
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _voiceDownloadError = e;
          _voiceError = formatDownloadError(context.l10n, e);
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return false;
    } finally {
      if (_activeDownloadResourceId == activeResourceId) {
        _activeDownloadResourceId = null;
      }
      await downloadSub.cancel();
    }
    return mounted && epoch == _voiceSessionEpoch;
  }

  Future<void> _startVoiceCheck() async {
    if (_prepareProgress != null ||
        _finalizingVoice ||
        (_driver?.isListening ?? false)) {
      return;
    }
    final epoch = ++_voiceSessionEpoch;
    final l10n = context.l10n;
    final item = _current;
    final ready = await _ensureModelsPresent(item, epoch);
    if (!ready || !mounted || epoch != _voiceSessionEpoch) return;
    unawaited(HapticFeedback.selectionClick());
    _audioLevel.value = 0;
    await _player.clear();
    if (!mounted || epoch != _voiceSessionEpoch) return;
    setState(() {
      _resetVoiceTakeState();
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
    });
    _syncSessionBusy();
    final RecitationDriver driver;
    try {
      driver = _ensureDriver()
        ..notificationText = l10n.recitationNotificationText;
    } on Object catch (e) {
      setState(() {
        _voiceError = '$e';
        _prepareProgress = null;
      });
      _syncSessionBusy();
      return;
    }
    driver.setVocabulary(
      extractRecitationVocabulary(
        item.poemBody,
        startToken: item.startToken,
        endToken: item.endToken,
      ),
    );
    _recitationCubit.start();
    try {
      await driver.start();
    } on RecitationPermissionDenied {
      _recitationCubit.stop();
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _permissionDenied = true;
          _voiceError = l10n.microphonePermissionDeniedHint;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on TranscribeEngineException catch (e) {
      _recitationCubit.stop();
      if (mounted && epoch == _voiceSessionEpoch) {
        maybeReadDiagnosticLogStore(context)?.record(
          category: DiagnosticCategory.speech,
          code: 'chunk_engine:${e.runtimeType}',
          summary: e.message,
        );
        setState(() {
          _voiceError = e.message;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on Object catch (e) {
      _recitationCubit.stop();
      if (mounted && epoch == _voiceSessionEpoch) {
        maybeReadDiagnosticLogStore(context)?.record(
          category: DiagnosticCategory.audio,
          code: 'chunk_start:${e.runtimeType}',
          summary: '$e',
        );
        setState(() {
          _voiceError = '$e';
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    }
    if (mounted && epoch == _voiceSessionEpoch) {
      setState(() => _prepareProgress = null);
      _syncSessionBusy();
    }
  }

  Future<void> _stopVoiceCheck() async {
    if (_finalizingVoice) return;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    final epoch = _voiceSessionEpoch;
    unawaited(HapticFeedback.lightImpact());
    setState(() => _finalizingVoice = true);
    _syncSessionBusy();
    try {
      await _driver?.stop();
    } on Object catch (e) {
      if (mounted && epoch == _voiceSessionEpoch) _voiceError = '$e';
    }
    if (!mounted || epoch != _voiceSessionEpoch) return;
    _recitationCubit.stop();
    setState(() => _finalizingVoice = false);
    _syncSessionBusy();
    final recording = _driver?.lastRecording;
    if (recording != null) {
      await _player.load(recording);
    }
    if (!mounted || epoch != _voiceSessionEpoch) return;
    _evaluateVoiceCheck();
    _syncSessionViewState();
  }

  Future<void> _cancelVoiceCheck() async {
    _voiceSessionEpoch++;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    unawaited(_managerDownloadSub?.cancel());
    _managerDownloadSub = null;
    final taskId = _activeDownloadTaskId;
    _activeDownloadTaskId = null;
    final downloadId = _activeDownloadResourceId;
    _activeDownloadResourceId = null;
    _audioLevel.value = 0;
    _recitationCubit
      ..stop()
      ..setTarget(_targetFor(_current));
    if (mounted) {
      setState(() {
        _cancelingVoice = true;
        _prepareProgress = null;
        _finalizingVoice = false;
        _voiceError = null;
        _voiceDownloadError = null;
        _permissionDenied = false;
      });
      _syncSessionBusy();
    }
    if (taskId != null) {
      _downloadManager?.setForegroundWaiting(taskId, waiting: false);
      _downloadManager?.cancelTask(taskId);
    } else if (downloadId != null && mounted) {
      context.read<ResourceRepository>().cancel(downloadId);
    }
    final driver = _driver;
    if (driver != null && driver.isListening) {
      try {
        await driver.stop();
      } on Object catch (_) {}
    }
    if (mounted) {
      setState(() => _cancelingVoice = false);
      _syncSessionBusy();
    }
  }

  void _evaluateVoiceCheck() {
    final located = _recitationCubit.state.located;
    if (located == null || located.poemKey.isEmpty) {
      setState(() {
        _hasPendingVoiceTake = true;
        _pendingVoiceMistakes = const <SavedWordMistake>[];
        _pendingVoiceScore = 0;
        _suggestedRating = null;
      });
      return;
    }
    final evaluations = evaluateRecitationChunks(
      normalized: located.normalizedText,
      feedback: _recitationCubit.state.feedback,
    );
    final eval = evaluations
        .where(
          (e) =>
              e.chunk.startToken == _current.startToken &&
              e.chunk.endToken == _current.endToken,
        )
        .firstOrNull;
    if (eval != null && eval.status == StudyChunkStatus.mastered) {
      unawaited(HapticFeedback.mediumImpact());
    }
    setState(() {
      _hasPendingVoiceTake = true;
      if (eval == null || !eval.wasAttempted) {
        _pendingVoiceMistakes = null;
        _pendingVoiceScore = 0;
        _suggestedRating = null;
      } else {
        _pendingVoiceMistakes = eval.mistakes;
        _pendingVoiceScore = eval.score;
        _suggestedRating = eval.status == StudyChunkStatus.mastered
            ? fsrs.Rating.good
            : fsrs.Rating.again;
      }
      final activeMistakes = _pendingVoiceMistakes ?? _current.mistakes;
      if (_mode == ChunkDisplayMode.hidden) {
        _mode = activeMistakes.isNotEmpty
            ? ChunkDisplayMode.mistakes
            : ChunkDisplayMode.revealed;
      } else if (_mode == ChunkDisplayMode.mistakes && activeMistakes.isEmpty) {
        _mode = ChunkDisplayMode.revealed;
        _concealment = 0.0;
      }
    });
  }

  Future<void> _discardVoiceTake() async {
    await _player.clear();
    if (!mounted) return;
    setState(() {
      _resetVoiceTakeState();
      _applyDefaultDisplayForCurrent();
    });
    _recitationCubit.setTarget(_targetFor(_current));
    _syncSessionViewState();
  }

  Future<void> _grade(fsrs.Rating rating) async {
    if (_submitting) return;
    final study = context.read<StudyRepository>();
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    setState(() => _submitting = true);
    _syncSessionBusy();
    await _player.clear();
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
      if (mounted) _evaluateVoiceCheck();
    }
    try {
      final previousRow = await study.getChunkById(_current.chunkId);
      final updated = await study.submitChunkReview(
        chunkId: _current.chunkId,
        rating: rating,
        voiceMistakes: _hasPendingVoiceTake ? _pendingVoiceMistakes : null,
        voiceScore: _hasPendingVoiceTake ? _pendingVoiceScore : null,
      );
      unawaited(HapticFeedback.lightImpact());
      _dirty = true;
      if (!mounted) return;
      final undoEntry = previousRow == null
          ? null
          : _ChunkUndoEntry(
              previousRow: previousRow,
              previousChunks: List<StudyChunkItem>.of(_chunks),
              previousIndex: _index,
              previousMode: _mode,
              previousConcealment: _concealment,
            );
      if (widget.embedded) {
        setState(() {
          _lastUndo = undoEntry;
          _submitting = false;
          _resetVoiceTakeState();
        });
        _syncSessionBusy();
        widget.onCompleted?.call();
        return;
      }
      if (rating == fsrs.Rating.again) {
        _chunks.add(_current.copyFromChunk(updated));
      }
      if (_index + 1 < _chunks.length) {
        setState(() {
          _lastUndo = undoEntry;
          _index++;
          _applyDefaultDisplayForCurrent();
          _beforeContextCount = 0;
          _afterContextCount = 0;
          _clearSearchState();
          _resetVoiceTakeState();
          _submitting = false;
        });
        _recitationCubit.setTarget(_targetFor(_chunks[_index]));
        unawaited(_loadIntervalPreviews());
        _syncSessionBusy();
        _syncSessionViewState();
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted) {
        setState(() => _submitting = false);
        _syncSessionBusy();
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.reviewSaveFailed)),
        );
      }
    }
  }

  Future<void> _undoLastGrade() async {
    final undo = _lastUndo;
    if (undo == null || _submitting) return;
    final study = context.read<StudyRepository>();
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    setState(() => _submitting = true);
    _syncSessionBusy();
    await _player.clear();
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
      _audioLevel.value = 0;
    }
    try {
      await study.restoreChunkSnapshot(undo.previousRow);
      if (!mounted) return;
      setState(() {
        _lastUndo = null;
        _chunks = List<StudyChunkItem>.of(undo.previousChunks);
        _index = undo.previousIndex.clamp(0, _chunks.length - 1);
        _mode = undo.previousMode;
        _concealment = undo.previousConcealment;
        _peekedTokens.clear();
        _clearSearchState();
        _resetVoiceTakeState();
      });
      _recitationCubit.setTarget(_targetFor(_chunks[_index]));
      unawaited(_loadIntervalPreviews());
      _syncSessionViewState();
      if (widget.embedded) {
        if (widget.onUndone != null) {
          widget.onUndone!(undo.previousRow.id);
        } else {
          widget.onCompleted?.call();
        }
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        _syncSessionBusy();
      }
    }
  }

  List<WordFeedback> _localFeedback(
    List<WordFeedback> feedback,
    int startToken,
  ) {
    return [
      for (final word in feedback)
        (
          tokenIndex: word.tokenIndex - startToken,
          verdict: word.verdict,
          heard: word.heard,
        ),
    ];
  }

  void _openFullPoem() {
    unawaited(_player.pause());
    final item = _current;
    Navigator.of(context).push(
      ReaderPage.route(
        poemId: item.poemId,
        poemKey: item.poemKey,
        language: item.language,
        onAuthorTap: widget.onAuthorTap,
      ),
    );
  }

  Future<void> _handleAuthorTap(String authorName) async {
    unawaited(_player.pause());
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
      _audioLevel.value = 0;
      if (mounted) {
        setState(() {});
        _syncSessionBusy();
      }
    }
    if (!mounted) return;
    final callback = widget.onAuthorTap;
    if (callback != null) {
      callback(authorName);
      return;
    }
    await Navigator.of(context).push(
      AuthorPage.route(
        authorName: authorName,
        activeLanguages: [_current.language],
        speechModelId: widget.speechModelId,
      ),
    );
  }

  Widget _buildOverflowMenu(BuildContext context) {
    final l10n = context.l10n;
    final errorColor = Theme.of(context).colorScheme.error;
    return PopupMenuButton<String>(
      key: const ValueKey('chunk-review-overflow-menu'),
      tooltip: l10n.moreOptions,
      onSelected: (value) {
        if (value == 'remove_chunk') {
          _confirmRemove(entirePoem: false).ignore();
        } else if (value == 'remove_poem') {
          _confirmRemove(entirePoem: true).ignore();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'remove_chunk',
          child: Row(
            children: [
              Icon(Icons.delete_outline, color: errorColor),
              const SizedBox(width: 12),
              Flexible(child: Text(l10n.removeChunkFromStudy)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'remove_poem',
          child: Row(
            children: [
              Icon(Icons.bookmark_remove_outlined, color: errorColor),
              const SizedBox(width: 12),
              Flexible(child: Text(l10n.removePoemFromStudy)),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _confirmRemove({required bool entirePoem}) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          entirePoem
              ? l10n.removeFromStudyTitle
              : l10n.removeChunkFromStudyTitle,
        ),
        content: Text(
          entirePoem ? l10n.removeFromStudyBody : l10n.removeChunkFromStudyBody,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.remove),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final study = context.read<StudyRepository>();
    final item = _current;
    unawaited(_player.pause());
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
    }
    if (entirePoem) {
      await study.removePoemFromStudy(item.poemKey);
    } else {
      await study.removeChunkFromStudy(item.chunkId);
    }
    _dirty = true;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          entirePoem ? l10n.removedFromStudy : l10n.removedChunkFromStudy,
        ),
      ),
    );
    if (widget.embedded) {
      widget.onCompleted?.call();
      return;
    }
    final remaining = _chunks
        .where(
          (chunk) => entirePoem
              ? chunk.poemKey != item.poemKey
              : chunk.chunkId != item.chunkId,
        )
        .toList();
    if (remaining.isEmpty) {
      Navigator.of(context).pop(true);
      return;
    }
    final nextIndex = _index >= remaining.length
        ? remaining.length - 1
        : _index;
    setState(() {
      _lastUndo = null;
      _chunks = remaining;
      _index = nextIndex;
      _applyDefaultDisplayForCurrent();
      _beforeContextCount = 0;
      _afterContextCount = 0;
      _clearSearchState();
      _resetVoiceTakeState();
    });
    _recitationCubit.setTarget(_targetFor(_chunks[_index]));
    unawaited(_loadIntervalPreviews());
    _syncSessionViewState();
  }

  Widget _buildSearchBar(
    BuildContext context, {
    required bool isListening,
    required int activeMatchIndex,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasQuery = _query.trim().isNotEmpty;
    final voiceState = (_finalizingVoice || _prepareProgress != null)
        ? VoiceButtonVisualState.busy
        : isListening
        ? VoiceButtonVisualState.listening
        : VoiceButtonVisualState.idle;
    final countText = activeMatchIndex < 0
        ? '0/0'
        : '${activeMatchIndex + 1}/$_totalMatchCount';

    return VoiceSearchBar(
      key: const ValueKey('chunk-search-input'),
      controller: _searchController,
      focusNode: _searchFocusNode,
      hintText: l10n.searchOrReciteHint,
      voiceState: voiceState,
      isFinalizing: _finalizingVoice,
      audioLevel: isListening ? _audioLevel : null,
      voiceButtonKey: const ValueKey('chunk-voice-search-button'),
      onVoicePressed: _finalizingVoice
          ? null
          : isListening
          ? () => unawaited(_stopVoiceCheck())
          : _prepareProgress != null
          ? () => unawaited(_cancelVoiceCheck())
          : () => unawaited(_startVoiceCheck()),
      onVoiceCancel: isListening ? () => unawaited(_cancelVoiceCheck()) : null,
      onChanged: (value) {
        setState(() {
          _query = value;
          _activeMatchIndex = 0;
        });
      },
      onSubmitted: (_) {
        _nextMatch();
        _searchFocusNode.requestFocus();
      },
      trailing: [
        if (hasQuery) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              countText,
              key: const ValueKey('chunk-search-count'),
              style: theme.textTheme.labelMedium?.copyWith(
                color: _totalMatchCount == 0
                    ? scheme.error
                    : scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('chunk-search-prev'),
            style: _searchBarActionStyle,
            tooltip: l10n.previousMatch,
            icon: const Icon(Icons.keyboard_arrow_up, size: 20),
            onPressed: _totalMatchCount > 1 ? _previousMatch : null,
          ),
          IconButton(
            key: const ValueKey('chunk-search-next'),
            style: _searchBarActionStyle,
            tooltip: l10n.nextMatch,
            icon: const Icon(Icons.keyboard_arrow_down, size: 20),
            onPressed: _totalMatchCount > 1 ? _nextMatch : null,
          ),
          if (!isListening)
            IconButton(
              key: const ValueKey('chunk-search-clear'),
              style: _searchBarActionStyle,
              tooltip: l10n.clearSearch,
              icon: const Icon(Icons.close, size: 20),
              onPressed: () {
                setState(_clearSearchState);
              },
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final l10n = context.l10n;
    final item = _current;
    final normalizedPoem = normalizeRecitationText(item.poemBody);
    final chunkText = extractChunkText(
      normalizedPoem,
      startToken: item.startToken,
      endToken: item.endToken,
    );
    final normalizedChunk = normalizeRecitationText(chunkText);
    final contextWindow = extractChunkContext(
      normalizedPoem,
      startToken: item.startToken,
      endToken: item.endToken,
      beforeCount: _beforeContextCount,
      afterCount: _afterContextCount,
    );
    final activeMistakes = _pendingVoiceMistakes ?? item.mistakes;
    final hasMistakes = activeMistakes.isNotEmpty;
    final isListening = !_cancelingVoice && (_driver?.isListening ?? false);
    final trimmedQuery = _query.trim();
    final beforeText = contextWindow.beforeStanzas.join('\n\n');
    final afterText = contextWindow.afterStanzas.join('\n\n');
    final beforeMatches = trimmedQuery.isEmpty || beforeText.isEmpty
        ? const <PoemTextMatch>[]
        : findPoemTextMatches(beforeText, trimmedQuery);
    final chunkMatches =
        trimmedQuery.isEmpty || _mode == ChunkDisplayMode.hidden
        ? const <PoemTextMatch>[]
        : findPoemTextMatches(chunkText, trimmedQuery);
    final afterMatches = trimmedQuery.isEmpty || afterText.isEmpty
        ? const <PoemTextMatch>[]
        : findPoemTextMatches(afterText, trimmedQuery);
    final totalMatches =
        beforeMatches.length + chunkMatches.length + afterMatches.length;
    _totalMatchCount = totalMatches;
    final effectiveActiveIndex = totalMatches == 0
        ? -1
        : _activeMatchIndex.clamp(0, totalMatches - 1);
    final activeBeforeIndex =
        effectiveActiveIndex >= 0 && effectiveActiveIndex < beforeMatches.length
        ? effectiveActiveIndex
        : -1;
    final chunkOffset = beforeMatches.length;
    final activeChunkIndex =
        effectiveActiveIndex >= chunkOffset &&
            effectiveActiveIndex < chunkOffset + chunkMatches.length
        ? effectiveActiveIndex - chunkOffset
        : -1;
    final afterOffset = chunkOffset + chunkMatches.length;
    final activeAfterIndex =
        effectiveActiveIndex >= afterOffset &&
            effectiveActiveIndex < afterOffset + afterMatches.length
        ? effectiveActiveIndex - afterOffset
        : -1;

    final intervalLabels = _intervalDurations.isEmpty
        ? null
        : <fsrs.Rating, String>{
            for (final entry in _intervalDurations.entries)
              entry.key: formatFsrsInterval(l10n, entry.value),
          };
    final gradeBar = FsrsGradeBar(
      enabled: !_submitting,
      recommendedRating: _suggestedRating,
      intervalLabels: intervalLabels,
      onGrade: _grade,
    );

    final content = BlocBuilder<RecitationCubit, RecitationState>(
      bloc: _recitationCubit,
      builder: (context, recitationState) {
        final error = _voiceError ?? recitationState.error?.toString();
        final VoiceSearchPhase dockPhase;
        if (_prepareProgress != null) {
          dockPhase =
              _prepareProgress!.stage == TranscribePrepareStage.downloading
              ? VoiceSearchPhase.downloading
              : VoiceSearchPhase.preparing;
        } else if (isListening || _finalizingVoice) {
          dockPhase = VoiceSearchPhase.listening;
        } else if (error != null) {
          dockPhase = VoiceSearchPhase.error;
        } else {
          dockPhase = VoiceSearchPhase.idle;
        }
        final dockStatusLabel = switch (dockPhase) {
          VoiceSearchPhase.listening =>
            _finalizingVoice ? l10n.transcribing : l10n.listening,
          VoiceSearchPhase.error =>
            _voiceDownloadError != null
                ? formatDownloadError(l10n, _voiceDownloadError)
                : (error ?? ''),
          _ =>
            _prepareProgress != null
                ? formatPrepareLabel(l10n, _prepareProgress!)
                : l10n.preparingSpeechModel,
        };
        return Column(
          children: [
            if (widget.embedded)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: _buildSearchBar(
                        context,
                        isListening: isListening,
                        activeMatchIndex: effectiveActiveIndex,
                      ),
                    ),
                    if (_lastUndo != null) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        key: const ValueKey('chunk-undo-grade'),
                        tooltip: l10n.undo,
                        onPressed: () => unawaited(_undoLastGrade()),
                        icon: const Icon(Icons.undo),
                      ),
                    ],
                    IconButton(
                      key: const ValueKey('chunk-open-full-poem'),
                      tooltip: l10n.openFullPoem,
                      onPressed: _openFullPoem,
                      icon: const Icon(Icons.menu_book_outlined),
                    ),
                    _buildOverflowMenu(context),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildSearchBar(
                  context,
                  isListening: isListening,
                  activeMatchIndex: effectiveActiveIndex,
                ),
              ),
            if (_chunks.length > 1)
              LinearProgressIndicator(value: (_index + 1) / _chunks.length),
            Expanded(
              child: ListView(
                controller: _scrollController,
                padding: const EdgeInsets.all(20),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.embedded) ...[
                            Text(
                              l10n.chunkReviewTitle(_index + 1, _chunks.length),
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
                          Text(
                            item.poemTitle,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (item.authorNames.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            AuthorLinks(
                              authorNames: item.authorNames,
                              onAuthorTap: (author) =>
                                  unawaited(_handleAuthorTap(author)),
                              style: theme.textTheme.titleMedium,
                              keyPrefix: 'chunk-author-link',
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  l10n.linesRange(
                                    item.startLine + 1,
                                    item.endLine + 1,
                                  ),
                                ),
                              ),
                              if (item.status == StudyChunkStatus.mistake)
                                Chip(
                                  key: const ValueKey('chunk-mistake-badge'),
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: scheme.errorContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: scheme.onErrorContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(
                                    '${l10n.mistakesCount(
                                      item.wrongWordsCount,
                                    )} · ${(item.lastScore * 100).round()}%',
                                  ),
                                )
                              else if (item.status ==
                                  StudyChunkStatus.unlearned)
                                Chip(
                                  key: const ValueKey('chunk-unlearned-badge'),
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: scheme.secondaryContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: scheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(l10n.studyTabUnlearned),
                                )
                              else
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: semantics.successContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: semantics.onSuccessContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(l10n.studyTabDue),
                                ),
                            ],
                          ),
                          if (_hasPendingVoiceTake) ...[
                            const SizedBox(height: 12),
                            _ChunkVoiceResultBanner(
                              score: _pendingVoiceScore ?? 0,
                              mistakesCount: activeMistakes.length,
                              suggestedRating: _suggestedRating,
                              onDiscard: () => unawaited(_discardVoiceTake()),
                            ),
                          ],
                          const SizedBox(height: 16),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final useChips =
                                  constraints.maxWidth < 380 ||
                                  MediaQuery.textScalerOf(context).scale(14) >=
                                      19;
                              if (useChips) {
                                return Wrap(
                                  key: const ValueKey('chunk-display-mode'),
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    ChoiceChip(
                                      showCheckmark: false,
                                      avatar: const Icon(
                                        Icons.visibility_off_outlined,
                                        size: 18,
                                      ),
                                      label: Text(l10n.hideText),
                                      selected:
                                          _mode == ChunkDisplayMode.hidden,
                                      onSelected: (_) {
                                        setState(() {
                                          _mode = ChunkDisplayMode.hidden;
                                          _concealment = 1.0;
                                          _peekedTokens.clear();
                                          _peekedListeningLines.clear();
                                        });
                                        _syncSessionViewState();
                                      },
                                    ),
                                    if (hasMistakes)
                                      ChoiceChip(
                                        showCheckmark: false,
                                        avatar: const Icon(
                                          Icons.error_outline,
                                          size: 18,
                                        ),
                                        label: Text(l10n.showMistakes),
                                        selected:
                                            _mode == ChunkDisplayMode.mistakes,
                                        onSelected: (_) {
                                          setState(() {
                                            _mode = ChunkDisplayMode.mistakes;
                                            _peekedTokens.clear();
                                            _peekedListeningLines.clear();
                                          });
                                          _syncSessionViewState();
                                        },
                                      ),
                                    ChoiceChip(
                                      showCheckmark: false,
                                      avatar: const Icon(
                                        Icons.visibility_outlined,
                                        size: 18,
                                      ),
                                      label: Text(l10n.showText),
                                      selected:
                                          _mode == ChunkDisplayMode.revealed,
                                      onSelected: (_) {
                                        setState(() {
                                          _mode = ChunkDisplayMode.revealed;
                                          _concealment = 0.0;
                                          _peekedTokens.clear();
                                          _peekedListeningLines.clear();
                                        });
                                        _syncSessionViewState();
                                      },
                                    ),
                                  ],
                                );
                              }
                              return SegmentedButton<ChunkDisplayMode>(
                                key: const ValueKey('chunk-display-mode'),
                                showSelectedIcon: false,
                                style: const ButtonStyle(
                                  padding: WidgetStatePropertyAll<EdgeInsets>(
                                    EdgeInsets.symmetric(horizontal: 8),
                                  ),
                                ),
                                segments: [
                                  ButtonSegment<ChunkDisplayMode>(
                                    value: ChunkDisplayMode.hidden,
                                    label: Text(
                                      l10n.hideText,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    icon: const Icon(
                                      Icons.visibility_off_outlined,
                                    ),
                                  ),
                                  if (hasMistakes)
                                    ButtonSegment<ChunkDisplayMode>(
                                      value: ChunkDisplayMode.mistakes,
                                      label: Text(
                                        l10n.showMistakes,
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      icon: const Icon(Icons.error_outline),
                                    ),
                                  ButtonSegment<ChunkDisplayMode>(
                                    value: ChunkDisplayMode.revealed,
                                    label: Text(
                                      l10n.showText,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    icon: const Icon(Icons.visibility_outlined),
                                  ),
                                ],
                                selected: {_mode},
                                onSelectionChanged: (selection) {
                                  final next = selection.first;
                                  setState(() {
                                    _mode = next;
                                    _peekedTokens.clear();
                                    _peekedListeningLines.clear();
                                    if (next == ChunkDisplayMode.hidden) {
                                      _concealment = 1.0;
                                    } else if (next ==
                                        ChunkDisplayMode.revealed) {
                                      _concealment = 0.0;
                                    }
                                  });
                                  _syncSessionViewState();
                                },
                              );
                            },
                          ),
                          if (_mode != ChunkDisplayMode.mistakes) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    l10n.concealmentLabel(
                                      (_concealment * 100).round(),
                                    ),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                  ),
                                ),
                                if (_mode == ChunkDisplayMode.hidden)
                                  Text(
                                    l10n.tapWordToPeekHint,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                            Slider(
                              key: const ValueKey('chunk-concealment-slider'),
                              divisions: 10,
                              value: _concealment,
                              label: '${(_concealment * 100).round()}%',
                              onChanged: (value) {
                                setState(() {
                                  _concealment = value;
                                  _peekedTokens.clear();
                                  _peekedListeningLines.clear();
                                  _mode = value == 0
                                      ? ChunkDisplayMode.revealed
                                      : ChunkDisplayMode.hidden;
                                });
                                _syncSessionViewState();
                              },
                            ),
                          ],
                          const SizedBox(height: 12),
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (contextWindow.totalBefore > 0) ...[
                                  _ChunkContextControlBar(
                                    isBefore: true,
                                    isExpanded: _beforeContextCount > 0,
                                    hasMore: contextWindow.hasMoreBefore,
                                    onExpand: () {
                                      setState(() => _beforeContextCount++);
                                      _syncSessionViewState();
                                    },
                                    onHide: () {
                                      setState(() => _beforeContextCount = 0);
                                      _syncSessionViewState();
                                    },
                                  ),
                                  if (contextWindow.beforeStanzas.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        4,
                                        20,
                                        16,
                                      ),
                                      child: _buildHighlightedText(
                                        context,
                                        beforeText,
                                        key: const ValueKey(
                                          'chunk-context-before-text',
                                        ),
                                        matches: beforeMatches,
                                        activeMatchIndex: activeBeforeIndex,
                                        style:
                                            MnemeTypography.poemStyle(
                                              context,
                                            ).copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  Divider(
                                    height: 1,
                                    color: scheme.outlineVariant,
                                  ),
                                ],
                                Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: _ChunkContentBody(
                                    mode: _mode,
                                    concealment: _concealment,
                                    peekedTokens: _peekedTokens,
                                    onTogglePeek: (tokenIndex) {
                                      setState(() {
                                        if (!_peekedTokens.add(tokenIndex)) {
                                          _peekedTokens.remove(tokenIndex);
                                        }
                                      });
                                    },
                                    isListening: isListening,
                                    chunkText: chunkText,
                                    normalizedChunk: normalizedChunk,
                                    item: item,
                                    mistakes: activeMistakes,
                                    searchMatches: chunkMatches,
                                    activeSearchMatchIndex: activeChunkIndex,
                                    peekedListeningLines: _peekedListeningLines,
                                    onTogglePeekListeningLine: (lineIndex) {
                                      unawaited(
                                        HapticFeedback.selectionClick(),
                                      );
                                      setState(() {
                                        if (!_peekedListeningLines.add(
                                          lineIndex,
                                        )) {
                                          _peekedListeningLines.remove(
                                            lineIndex,
                                          );
                                        }
                                      });
                                    },
                                    liveFeedback:
                                        recitationState.located == null
                                        ? null
                                        : _localFeedback(
                                            recitationState.feedback,
                                            item.startToken,
                                          ),
                                  ),
                                ),
                                if (contextWindow.totalAfter > 0) ...[
                                  Divider(
                                    height: 1,
                                    color: scheme.outlineVariant,
                                  ),
                                  if (contextWindow.afterStanzas.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        16,
                                        20,
                                        4,
                                      ),
                                      child: _buildHighlightedText(
                                        context,
                                        afterText,
                                        key: const ValueKey(
                                          'chunk-context-after-text',
                                        ),
                                        matches: afterMatches,
                                        activeMatchIndex: activeAfterIndex,
                                        style:
                                            MnemeTypography.poemStyle(
                                              context,
                                            ).copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  _ChunkContextControlBar(
                                    isBefore: false,
                                    isExpanded: _afterContextCount > 0,
                                    hasMore: contextWindow.hasMoreAfter,
                                    onExpand: () {
                                      setState(() => _afterContextCount++);
                                      _syncSessionViewState();
                                    },
                                    onHide: () {
                                      setState(() => _afterContextCount = 0);
                                      _syncSessionViewState();
                                    },
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (_mode == ChunkDisplayMode.mistakes ||
                              (isListening &&
                                  recitationState.located != null)) ...[
                            const SizedBox(height: 8),
                            Text(
                              l10n.studyLegend,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (!isListening &&
                              _prepareProgress == null &&
                              !_finalizingVoice)
                            ValueListenableBuilder<RecordingPlaybackState>(
                              valueListenable: _player.state,
                              builder: (context, playbackState, _) {
                                if (!playbackState.hasRecording) {
                                  return const SizedBox.shrink();
                                }
                                return Padding(
                                  padding: const EdgeInsets.only(top: 16),
                                  child: RecitationPlaybackBar(player: _player),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            VoiceDockPanel(
              isOpen:
                  dockPhase == VoiceSearchPhase.downloading ||
                  dockPhase == VoiceSearchPhase.preparing ||
                  dockPhase == VoiceSearchPhase.error,
              phase: dockPhase,
              statusLabel: dockStatusLabel,
              prepareProgress: _prepareProgress,
              isPermissionDenied: _permissionDenied,
              platform: widget.platform,
              onCancel: () => unawaited(_cancelVoiceCheck()),
              onRetry: () => unawaited(_startVoiceCheck()),
              onOpenDiagnostics: () {
                final item = _chunks[_index];
                Navigator.of(context).push(
                  buildDiagnosticsRoute(
                    context,
                    activeLanguages: <String>[item.language],
                    activeLanguage: item.language,
                    activeModelId: widget.speechModelId,
                    platform: widget.platform,
                  ),
                );
              },
            ),
            if (widget.embedded) gradeBar,
          ],
        );
      },
    );

    if (widget.embedded) return content;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_dirty);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.chunkReviewTitle(_index + 1, _chunks.length)),
          actions: [
            const DownloadsActionButton(),
            if (_lastUndo != null)
              IconButton(
                key: const ValueKey('chunk-undo-grade'),
                tooltip: l10n.undo,
                onPressed: () => unawaited(_undoLastGrade()),
                icon: const Icon(Icons.undo),
              ),
            IconButton(
              key: const ValueKey('chunk-open-full-poem'),
              tooltip: l10n.openFullPoem,
              onPressed: _openFullPoem,
              icon: const Icon(Icons.menu_book_outlined),
            ),
            _buildOverflowMenu(context),
          ],
        ),
        body: content,
        bottomNavigationBar: gradeBar,
      ),
    );
  }
}

Widget _buildHighlightedText(
  BuildContext context,
  String text, {
  required List<PoemTextMatch> matches,
  required int activeMatchIndex,
  required TextStyle style,
  Key? key,
}) {
  if (matches.isEmpty) {
    return Text(text, key: key, style: style);
  }
  final scheme = Theme.of(context).colorScheme;
  final spans = <TextSpan>[];
  var cursor = 0;
  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    if (match.start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, match.start)));
    }
    final isActive = i == activeMatchIndex;
    spans.add(
      TextSpan(
        text: text.substring(match.start, match.end),
        style: TextStyle(
          backgroundColor: isActive
              ? scheme.primary
              : scheme.primaryContainer.withValues(alpha: 0.55),
          color: isActive ? scheme.onPrimary : null,
        ),
      ),
    );
    cursor = match.end;
  }
  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor)));
  }
  return Text.rich(
    TextSpan(style: style, children: spans),
    key: key,
  );
}

class _ChunkContentBody extends StatelessWidget {
  const _ChunkContentBody({
    required this.mode,
    required this.concealment,
    required this.peekedTokens,
    required this.onTogglePeek,
    required this.peekedListeningLines,
    required this.onTogglePeekListeningLine,
    required this.isListening,
    required this.chunkText,
    required this.normalizedChunk,
    required this.item,
    required this.mistakes,
    required this.searchMatches,
    required this.activeSearchMatchIndex,
    required this.liveFeedback,
  });

  final ChunkDisplayMode mode;
  final double concealment;
  final Set<int> peekedTokens;
  final ValueChanged<int> onTogglePeek;
  final Set<int> peekedListeningLines;
  final ValueChanged<int> onTogglePeekListeningLine;
  final bool isListening;
  final String chunkText;
  final NormalizedText normalizedChunk;
  final StudyChunkItem item;
  final List<SavedWordMistake> mistakes;
  final List<PoemTextMatch> searchMatches;
  final int activeSearchMatchIndex;
  final List<WordFeedback>? liveFeedback;

  @override
  Widget build(BuildContext context) {
    final bodyStyle = MnemeTypography.poemStyle(context);
    final seed = chunkConcealmentSeed(item.chunkId, item.startToken);

    if (isListening && mode == ChunkDisplayMode.hidden) {
      return RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: liveFeedback ?? const <WordFeedback>[],
        hidePending: true,
        deferTrailingError: true,
        peekedLines: peekedListeningLines,
        onTogglePeekLine: onTogglePeekListeningLine,
        searchMatches: searchMatches,
        activeSearchMatchIndex: activeSearchMatchIndex,
      );
    }

    if (isListening && liveFeedback != null) {
      return RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: liveFeedback!,
        deferTrailingError: true,
        searchMatches: searchMatches,
        activeSearchMatchIndex: activeSearchMatchIndex,
      );
    }

    return switch (mode) {
      ChunkDisplayMode.hidden => _ConcealableChunkText(
        normalized: normalizedChunk,
        fraction: concealment,
        seed: seed,
        peekedTokens: peekedTokens,
        onTogglePeek: onTogglePeek,
        style: bodyStyle,
      ),
      ChunkDisplayMode.mistakes => RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: buildChunkMistakeFeedback(
          startToken: item.startToken,
          endToken: item.endToken,
          mistakes: mistakes,
        ),
        searchMatches: searchMatches,
        activeSearchMatchIndex: activeSearchMatchIndex,
      ),
      ChunkDisplayMode.revealed => _buildHighlightedText(
        context,
        chunkText,
        key: const ValueKey('chunk-revealed-text'),
        matches: searchMatches,
        activeMatchIndex: activeSearchMatchIndex,
        style: bodyStyle,
      ),
    };
  }
}

class _ConcealableChunkText extends StatefulWidget {
  const _ConcealableChunkText({
    required this.normalized,
    required this.fraction,
    required this.seed,
    required this.peekedTokens,
    required this.onTogglePeek,
    required this.style,
  });

  final NormalizedText normalized;
  final double fraction;
  final int seed;
  final Set<int> peekedTokens;
  final ValueChanged<int> onTogglePeek;
  final TextStyle style;

  @override
  State<_ConcealableChunkText> createState() => _ConcealableChunkTextState();
}

class _ConcealableChunkTextState extends State<_ConcealableChunkText> {
  final Map<int, TapGestureRecognizer> _recognizers =
      <int, TapGestureRecognizer>{};

  void _disposeRecognizers() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final original = widget.normalized.original;
    final tokens = widget.normalized.tokens;
    final activeIndices = <int>{};
    final spans = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.start > cursor) {
        spans.add(TextSpan(text: original.substring(cursor, token.start)));
      }
      final surface = original.substring(token.start, token.end);
      final masked = concealWordLetters(
        surface,
        fraction: widget.fraction,
        seed: widget.seed ^ (i * 0x9e3779b1),
      );
      final hasHiddenLetters = masked != surface;
      final isPeeked = widget.peekedTokens.contains(i);
      if (hasHiddenLetters) {
        activeIndices.add(i);
        final recognizer = _recognizers.putIfAbsent(i, TapGestureRecognizer.new)
          ..onTap = () => widget.onTogglePeek(i);
        spans.add(
          TextSpan(
            text: isPeeked ? surface : masked,
            style: isPeeked
                ? widget.style.copyWith(
                    color: scheme.primary,
                    decoration: TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                  )
                : widget.style,
            recognizer: recognizer,
          ),
        );
      } else {
        spans.add(TextSpan(text: surface));
      }
      cursor = token.end;
    }
    _recognizers.removeWhere((index, recognizer) {
      if (activeIndices.contains(index)) return false;
      recognizer.dispose();
      return true;
    });
    if (cursor < original.length) {
      spans.add(TextSpan(text: original.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: widget.style, children: spans),
      key: const ValueKey('chunk-hidden-text'),
    );
  }
}

class _ChunkVoiceResultBanner extends StatelessWidget {
  const _ChunkVoiceResultBanner({
    required this.score,
    required this.mistakesCount,
    required this.suggestedRating,
    required this.onDiscard,
  });

  final double score;
  final int mistakesCount;
  final fsrs.Rating? suggestedRating;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final semantics = MnemeSemanticColors.of(context);
    final noWords = suggestedRating == null;
    final hasMistakes = mistakesCount > 0;
    final isPartial =
        !noWords && !hasMistakes && suggestedRating == fsrs.Rating.again;
    final label = noWords
        ? l10n.voiceCheckNoWords
        : (isPartial
              ? '${(score * 100).round()}%'
              : l10n.voiceCheckScoreMistakes(
                  mistakesCount,
                  (score * 100).round(),
                ));
    final background = noWords
        ? theme.colorScheme.surfaceContainerHighest
        : (hasMistakes
              ? theme.colorScheme.errorContainer
              : (isPartial
                    ? theme.colorScheme.secondaryContainer
                    : semantics.successContainer));
    final foreground = noWords
        ? theme.colorScheme.onSurfaceVariant
        : (hasMistakes
              ? theme.colorScheme.onErrorContainer
              : (isPartial
                    ? theme.colorScheme.onSecondaryContainer
                    : semantics.onSuccessContainer));
    final icon = noWords
        ? Icons.info_outline
        : (hasMistakes
              ? Icons.warning_amber_rounded
              : (isPartial ? Icons.timelapse : Icons.check_circle));
    return DecoratedBox(
      key: const ValueKey('chunk-voice-result'),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: foreground),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
            TextButton(
              key: const ValueKey('chunk-discard-voice'),
              style: TextButton.styleFrom(
                foregroundColor: foreground,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
              onPressed: onDiscard,
              child: Text(l10n.discardAndRetry),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChunkContextControlBar extends StatelessWidget {
  const _ChunkContextControlBar({
    required this.isBefore,
    required this.isExpanded,
    required this.hasMore,
    required this.onExpand,
    required this.onHide,
  });

  final bool isBefore;
  final bool isExpanded;
  final bool hasMore;
  final VoidCallback onExpand;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: mutedColor,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    );

    final expandKey = ValueKey(
      isBefore ? 'chunk-context-before-expand' : 'chunk-context-after-expand',
    );
    final hideKey = ValueKey(
      isBefore ? 'chunk-context-before-hide' : 'chunk-context-after-hide',
    );
    final boundaryKey = ValueKey(
      isBefore ? 'chunk-context-start-label' : 'chunk-context-end-label',
    );

    final Widget leading;
    if (!isExpanded || hasMore) {
      final label = isBefore
          ? (isExpanded ? l10n.contextShowEarlier : l10n.contextShowPrevious)
          : (isExpanded ? l10n.contextShowMore : l10n.contextShowNext);
      leading = TextButton.icon(
        key: expandKey,
        style: buttonStyle,
        onPressed: onExpand,
        icon: Icon(
          isBefore ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          size: 18,
        ),
        label: Text(label),
      );
    } else {
      leading = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text(
          isBefore ? l10n.contextStartOfPoem : l10n.contextEndOfPoem,
          key: boundaryKey,
          style: theme.textTheme.labelMedium?.copyWith(color: mutedColor),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          leading,
          if (isExpanded)
            TextButton(
              key: hideKey,
              style: buttonStyle,
              onPressed: onHide,
              child: Text(l10n.contextHide),
            ),
        ],
      ),
    );
  }
}
