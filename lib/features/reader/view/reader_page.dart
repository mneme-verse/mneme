import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
import 'package:mneme/features/reader/view/poem_concealable_text.dart';
import 'package:mneme/features/reader/view/poem_display_controls.dart';
import 'package:mneme/features/reader/view/poem_recitation_banners.dart';
import 'package:mneme/features/reader/view/poem_recitation_controls.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/recitation_session.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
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
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/external_url_launcher.dart';
import 'package:mneme/resources/poem_attribution.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

export 'package:mneme/features/reader/view/poem_display_controls.dart'
    show ChunkDisplayMode;
export 'package:mneme/features/recitation/recitation_session.dart';

enum _PoemScreenEntryMode { reading, chunkReview, recitation }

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

class _ExpandedQueueUndoSnapshot {
  const _ExpandedQueueUndoSnapshot({
    required this.chunks,
    required this.index,
    required this.mode,
    required this.concealment,
  });

  final List<StudyChunkItem> chunks;
  final int index;
  final ChunkDisplayMode mode;
  final double concealment;
}

/// Unified poem screen covering distraction-free reading, whole-poem and chunk
/// spaced-repetition review, targeted voice recitation with boundary expansion,
/// and free recitation discovery (both full-screen mobile and Desktop
/// embedded detail pane).
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    required int this.poemId,
    this.poemKey,
    this.language,
    this.reviewMode = false,
    this.initialSearchQuery,
    this.speechModelId,
    this.voiceDriverFactory,
    this.recitationDriver,
    this.recordingPlayer,
    this.platform,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    this.autoStopGraceDuration = const Duration(milliseconds: 1500),
    super.key,
  }) : _entryMode = _PoemScreenEntryMode.reading,
       chunks = const <StudyChunkItem>[],
       initialIndex = 0,
       embedded = false,
       onCompleted = null,
       onUndone = null,
       initialDisplayMode = null,
       initialBeforeContext = 0,
       initialAfterContext = 0,
       onViewStateChanged = null,
       availableLanguages = null,
       target = null,
       autoStart = false,
       handoff = null,
       escalatedFromSearch = false,
       onBackToSearch = null,
       sessionController = null,
       onPoemAdvanced = null;

  /// Creates the unified screen pre-focused on a spaced-repetition chunk queue.
  const ReaderPage.chunkReview({
    required this.chunks,
    this.initialIndex = 0,
    this.speechModelId,
    this.recitationDriver,
    this.recordingPlayer,
    this.embedded = false,
    this.onCompleted,
    this.onUndone,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    this.initialDisplayMode,
    this.initialBeforeContext = 0,
    this.initialAfterContext = 0,
    this.onViewStateChanged,
    this.autoStopGraceDuration = const Duration(milliseconds: 1500),
    this.platform,
    super.key,
  }) : _entryMode = _PoemScreenEntryMode.chunkReview,
       poemId = null,
       poemKey = null,
       language = null,
       reviewMode = false,
       initialSearchQuery = null,
       voiceDriverFactory = null,
       availableLanguages = null,
       target = null,
       autoStart = false,
       handoff = null,
       escalatedFromSearch = false,
       onBackToSearch = null,
       sessionController = null,
       onPoemAdvanced = null;

  /// Creates the unified screen in standalone or embedded recitation mode.
  const ReaderPage.recitation({
    this.language,
    this.availableLanguages,
    String? modelId,
    RecitationDriver? driver,
    this.target,
    RecordingPlayer? player,
    this.autoStart = true,
    this.onAuthorTap,
    this.handoff,
    this.escalatedFromSearch = false,
    this.onBackToSearch,
    this.platform,
    this.embedded = false,
    this.sessionController,
    this.onStudyChanged,
    this.onPoemAdvanced,
    this.onPoemChanged,
    this.onPoemDeleted,
    this.autoStopGraceDuration = const Duration(milliseconds: 1500),
    super.key,
  }) : _entryMode = _PoemScreenEntryMode.recitation,
       poemId = null,
       poemKey = null,
       reviewMode = false,
       initialSearchQuery = null,
       speechModelId = modelId,
       voiceDriverFactory = null,
       recitationDriver = driver,
       recordingPlayer = player,
       chunks = const <StudyChunkItem>[],
       initialIndex = 0,
       onCompleted = null,
       onUndone = null,
       initialDisplayMode = null,
       initialBeforeContext = 0,
       initialAfterContext = 0,
       onViewStateChanged = null;

  final _PoemScreenEntryMode _entryMode;

  final int? poemId;
  final String? poemKey;
  final String? language;
  final bool reviewMode;
  final String? initialSearchQuery;
  final String? speechModelId;
  final VoiceDriverFactory? voiceDriverFactory;
  final RecitationDriver? recitationDriver;
  final RecordingPlayer? recordingPlayer;
  final TargetPlatform? platform;

  final List<StudyChunkItem> chunks;
  final int initialIndex;
  final bool embedded;
  final VoidCallback? onCompleted;
  final ValueChanged<int>? onUndone;
  final ChunkDisplayMode? initialDisplayMode;
  final int initialBeforeContext;
  final int initialAfterContext;
  final void Function(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  )?
  onViewStateChanged;
  final Duration autoStopGraceDuration;

  final List<String>? availableLanguages;
  final RecitationTarget? target;
  final bool autoStart;
  final RecitationHandoff? handoff;
  final bool escalatedFromSearch;
  final ValueChanged<String>? onBackToSearch;
  final RecitationSessionController? sessionController;
  final VoidCallback? onPoemAdvanced;

  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;

  static Route<bool> route({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
    String? initialSearchQuery,
    String? speechModelId,
    VoiceDriverFactory? voiceDriverFactory,
    RecitationDriver? recitationDriver,
    RecordingPlayer? recordingPlayer,
    TargetPlatform? platform,
    ValueChanged<String>? onAuthorTap,
    VoidCallback? onStudyChanged,
    VoidCallback? onPoemChanged,
    VoidCallback? onPoemDeleted,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ReaderPage(
        poemId: poemId,
        poemKey: poemKey,
        language: language,
        reviewMode: reviewMode,
        initialSearchQuery: initialSearchQuery,
        speechModelId: speechModelId,
        voiceDriverFactory: voiceDriverFactory,
        recitationDriver: recitationDriver,
        recordingPlayer: recordingPlayer,
        platform: platform,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
      ),
    );
  }

  static Route<bool> chunkReviewRoute({
    required List<StudyChunkItem> chunks,
    int initialIndex = 0,
    String? speechModelId,
    RecitationDriver? recitationDriver,
    RecordingPlayer? recordingPlayer,
    ValueChanged<String>? onAuthorTap,
    VoidCallback? onStudyChanged,
    VoidCallback? onPoemChanged,
    VoidCallback? onPoemDeleted,
    ChunkDisplayMode? initialDisplayMode,
    int initialBeforeContext = 0,
    int initialAfterContext = 0,
    Duration autoStopGraceDuration = const Duration(milliseconds: 1500),
    TargetPlatform? platform,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ReaderPage.chunkReview(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: speechModelId,
        recitationDriver: recitationDriver,
        recordingPlayer: recordingPlayer,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
        initialDisplayMode: initialDisplayMode,
        initialBeforeContext: initialBeforeContext,
        initialAfterContext: initialAfterContext,
        autoStopGraceDuration: autoStopGraceDuration,
        platform: platform,
      ),
    );
  }

  static Route<bool> recitationRoute({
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
    VoidCallback? onStudyChanged,
    VoidCallback? onPoemAdvanced,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ReaderPage.recitation(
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
        onStudyChanged: onStudyChanged,
        onPoemAdvanced: onPoemAdvanced,
      ),
    );
  }

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  ReaderCubit? _cubit;
  WebSessionController? _webSession;
  Object? _routeToken;

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  PoetryRepository? _maybeReadPoetry(BuildContext context) {
    try {
      return context.read<PoetryRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  SavedRouteState get _initialSavedRoute {
    return switch (widget._entryMode) {
      _PoemScreenEntryMode.reading => SavedReaderRoute(
        poemId: widget.poemId!,
        poemKey: widget.poemKey,
        language: widget.language,
        reviewMode: widget.reviewMode,
      ),
      _PoemScreenEntryMode.chunkReview => SavedChunkReviewRoute(
        chunkIds: [for (final chunk in widget.chunks) chunk.chunkId],
        index: widget.initialIndex.clamp(0, widget.chunks.length - 1),
        displayMode: widget.initialDisplayMode?.name,
        beforeContext: widget.initialBeforeContext,
        afterContext: widget.initialAfterContext,
      ),
      _PoemScreenEntryMode.recitation => SavedRecitationRoute(
        language: widget.language ?? widget.availableLanguages?.firstOrNull,
        targetPoemId: widget.target?.poemId,
        targetPoemKey: widget.target?.poemKey,
        targetLanguage: widget.target != null ? widget.language : null,
        startToken: widget.target?.startToken,
        endToken: widget.target?.endToken,
      ),
    };
  }

  @override
  void initState() {
    super.initState();
    final poetry = _maybeReadPoetry(context);
    final study = _maybeReadStudy(context);
    if (poetry != null) {
      final cubit = ReaderCubit(
        poetry,
        widget.reviewMode ? context.read<StudyRepository>() : study,
      );
      _cubit = cubit;
      switch (widget._entryMode) {
        case _PoemScreenEntryMode.reading:
          unawaited(
            cubit.load(
              widget.poemId!,
              language: widget.language,
              poemKey: widget.poemKey,
            ),
          );
        case _PoemScreenEntryMode.chunkReview:
          final item =
              widget.chunks[widget.initialIndex.clamp(
                0,
                widget.chunks.length - 1,
              )];
          unawaited(
            cubit.load(
              item.poemId,
              language: item.language,
              poemKey: item.poemKey,
            ),
          );
        case _PoemScreenEntryMode.recitation:
          final target = widget.target;
          if (target != null) {
            unawaited(
              cubit.load(
                target.poemId,
                language: target.language,
                poemKey: target.poemKey,
              ),
            );
          }
      }
    }
    _webSession = maybeReadWebSession(context);
    if (!widget.embedded) {
      _routeToken = _webSession?.registerRoute(_initialSavedRoute);
    }
  }

  @override
  void dispose() {
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    final cubit = _cubit;
    if (cubit != null) {
      unawaited(cubit.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = ReaderView(
      reviewMode: widget.reviewMode,
      embedded: widget.embedded,
      initialSearchQuery: widget.initialSearchQuery,
      speechModelId: widget.speechModelId,
      voiceDriverFactory: widget.voiceDriverFactory,
      recitationDriver: widget.recitationDriver,
      recordingPlayer: widget.recordingPlayer,
      platform: widget.platform,
      chunks: widget.chunks,
      initialIndex: widget.initialIndex,
      initialDisplayMode: widget.initialDisplayMode,
      initialBeforeContext: widget.initialBeforeContext,
      initialAfterContext: widget.initialAfterContext,
      onViewStateChanged: widget.onViewStateChanged,
      onCompleted: widget.onCompleted,
      onUndone: widget.onUndone,
      autoStopGraceDuration: widget.autoStopGraceDuration,
      isRecitationMode: widget._entryMode == _PoemScreenEntryMode.recitation,
      recitationLanguage: widget.language,
      availableLanguages: widget.availableLanguages,
      recitationTarget: widget.target,
      autoStartRecitation: widget.autoStart,
      handoff: widget.handoff,
      escalatedFromSearch: widget.escalatedFromSearch,
      onBackToSearch: widget.onBackToSearch,
      sessionController: widget.sessionController,
      onPoemAdvanced: widget.onPoemAdvanced,
      onAuthorTap: widget.onAuthorTap,
      onStudyChanged: widget.onStudyChanged,
      onPoemChanged: widget.onPoemChanged,
      onPoemDeleted: widget.onPoemDeleted,
      routeToken: _routeToken,
    );
    final cubit = _cubit;
    if (cubit == null) return view;
    return BlocProvider<ReaderCubit>.value(value: cubit, child: view);
  }
}

/// Unified poem body; separated for testability and Desktop embedded panes.
class ReaderView extends StatefulWidget {
  const ReaderView({
    required this.reviewMode,
    this.embedded = false,
    this.initialSearchQuery,
    this.externalSearchQuery,
    this.speechModelId,
    this.voiceDriverFactory,
    this.recitationDriver,
    this.recordingPlayer,
    this.platform,
    this.chunks = const <StudyChunkItem>[],
    this.initialIndex = 0,
    this.initialDisplayMode,
    this.initialBeforeContext = 0,
    this.initialAfterContext = 0,
    this.onViewStateChanged,
    this.onCompleted,
    this.onUndone,
    this.autoStopGraceDuration = const Duration(milliseconds: 1500),
    this.isRecitationMode = false,
    this.recitationLanguage,
    this.availableLanguages,
    this.recitationTarget,
    this.autoStartRecitation = false,
    this.handoff,
    this.escalatedFromSearch = false,
    this.onBackToSearch,
    this.sessionController,
    this.onPoemAdvanced,
    this.onReviewCompleted,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    this.routeToken,
    super.key,
  });

  final bool reviewMode;
  final bool embedded;
  final String? initialSearchQuery;
  final String? externalSearchQuery;
  final String? speechModelId;
  final VoiceDriverFactory? voiceDriverFactory;
  final RecitationDriver? recitationDriver;
  final RecordingPlayer? recordingPlayer;
  final TargetPlatform? platform;

  final List<StudyChunkItem> chunks;
  final int initialIndex;
  final ChunkDisplayMode? initialDisplayMode;
  final int initialBeforeContext;
  final int initialAfterContext;
  final void Function(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  )?
  onViewStateChanged;
  final VoidCallback? onCompleted;
  final ValueChanged<int>? onUndone;
  final Duration autoStopGraceDuration;

  final bool isRecitationMode;
  final String? recitationLanguage;
  final List<String>? availableLanguages;
  final RecitationTarget? recitationTarget;
  final bool autoStartRecitation;
  final RecitationHandoff? handoff;
  final bool escalatedFromSearch;
  final ValueChanged<String>? onBackToSearch;
  final RecitationSessionController? sessionController;
  final VoidCallback? onPoemAdvanced;

  final VoidCallback? onReviewCompleted;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;
  final Object? routeToken;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  static const _busyReason = 'poem_screen_active';
  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(32, 40),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );
  static final ButtonStyle _headerTonalActionStyle = FilledButton.styleFrom(
    visualDensity: VisualDensity.compact,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    minimumSize: const Size(0, 36),
  );
  static final ButtonStyle _headerOutlinedActionStyle =
      OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 36),
      );

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final GlobalKey _bodyKey = GlobalKey();
  final GlobalKey _activeChunkKey = GlobalKey();
  final GlobalKey _frontierKey = GlobalKey();
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  AppPreferencesCubit? _prefsCubit;
  WebSessionController? _webSession;
  DownloadManagerCubit? _downloadManager;
  VoiceSearchController? _voice;

  // Loaded poem metadata from ReaderCubit (kept in sync without resetting UI).
  Poem? _activePoem;
  String? _activePoemKey;
  String? _activePoemLanguage;
  String? _activePoemBody;
  String? _restoredPoemKey;
  double _currentScrollOffset = 0;
  double _lastSavedOffset = 0;
  double? _pendingRestoreOffset;

  // Search state.
  String _query = '';
  bool _externalSearchDismissed = false;
  String? _cachedMatchBody;
  String? _cachedMatchQuery;
  List<PoemTextMatch> _matches = const [];
  int _activeMatchIndex = 0;
  bool _didAutoScrollInitialQuery = false;

  // Unified chunk / display state.
  List<StudyChunkItem> _chunks = const <StudyChunkItem>[];
  int _chunkIndex = 0;
  bool _enteredPracticeInPlace = false;
  ChunkDisplayMode _displayMode = ChunkDisplayMode.revealed;
  double _concealment = 0;
  final Set<int> _peekedTokens = <int>{};
  final Set<int> _peekedListeningLines = <int>{};
  int? _peekedPoemId;
  int _beforeContextCount = 0;
  int _afterContextCount = 0;
  bool _submittingGrade = false;
  bool _dirty = false;
  Map<fsrs.Rating, Duration> _chunkIntervalDurations =
      const <fsrs.Rating, Duration>{};
  _ChunkUndoEntry? _lastChunkUndo;

  // Pending single-chunk or whole-poem review voice take.
  bool _hasPendingVoiceTake = false;
  List<SavedWordMistake>? _pendingVoiceMistakes;
  double? _pendingVoiceScore;
  fsrs.Rating? _suggestedRating;
  bool _expandedVoicePastChunk = false;

  // Active or finished full/expanded recitation session state.
  bool _recitationActive = false;
  bool _hasRecitationResult = false;
  bool _isStandaloneRecitation = false;
  RecitationCubit? _recitationCubit;
  StreamSubscription<RecitationState>? _recitationSub;
  RecitationDriver? _recitationDriver;
  String? _driverLanguage;
  String? _driverModelId;
  RecordingPlayer? _player;
  String? _recitationLanguage;
  String? _recitationError;
  bool _permissionDenied = false;
  bool _downloadFailed = false;
  bool _finalizing = false;
  bool _canceling = false;
  bool _starting = false;
  bool _returningToSearch = false;
  int _voiceSessionEpoch = 0;
  TranscribePrepareProgress? _prepareProgress;
  Timer? _autoStopTimer;
  String? _activeDownloadResourceId;
  String? _activeDownloadTaskId;
  StreamSubscription<DownloadManagerState>? _managerDownloadSub;

  int? _boostedPoemId;
  int _boostedFrontier = 0;
  int? _lastScrolledPoemId;
  int _lastScrolledFrontier = -1;
  int? _lastLoadedLocatedPoemId;
  int _savedCompletedCount = 0;
  int _savedPoemsCount = 0;
  int _pendingSaves = 0;
  Future<void> _saveChain = Future<void>.value();
  RecitationStudySummary? _savedRecitationSummary;
  RecitationTakeSnapshot? _savedRecitationSnapshot;
  fsrs.Rating? _savedOverrideRating;
  _ExpandedQueueUndoSnapshot? _preExpandedQueueSnapshot;

  // Cached normalized text for current chunk/poem rendering.
  String? _cachedNormBody;
  NormalizedText? _cachedNorm;
  String? _cachedTailOriginal;
  int _cachedTailStartToken = -1;
  NormalizedText? _cachedTailNorm;

  StudyChunkItem? get _currentChunk => _chunks.isNotEmpty
      ? _chunks[_chunkIndex.clamp(0, _chunks.length - 1)]
      : null;
  bool get _isListening =>
      !_canceling && (_recitationDriver?.isListening ?? false);
  bool get _isFreeRecitation =>
      _isStandaloneRecitation &&
      widget.recitationTarget == null &&
      _chunks.isEmpty;

  T? _maybeRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  StudyRepository? _maybeReadStudy(BuildContext context) =>
      _maybeRead<StudyRepository>(context);

  PoetryRepository? _maybeReadPoetry(BuildContext context) =>
      _maybeRead<PoetryRepository>(context);

  AppPreferencesCubit? _maybeReadPrefs(BuildContext context) =>
      _maybeRead<AppPreferencesCubit>(context);

  ReaderCubit? _maybeReadReaderCubit(BuildContext context) =>
      _maybeRead<ReaderCubit>(context);

  String? _maybeReadSelectedModel(BuildContext context, String? language) {
    final holder = _maybeRead<SelectedSpeechModel>(context);
    if (holder == null) return null;
    if (language != null && holder.byLanguage.containsKey(language)) {
      return holder.byLanguage[language];
    }
    return holder.value;
  }

  String _resolveModelId(String language, {String? override}) {
    if (override != null) return override;
    final explicit = widget.speechModelId;
    final baseLang = _chunks.isNotEmpty
        ? _chunks.first.language
        : widget.recitationLanguage;
    if (explicit != null && (baseLang == null || language == baseLang)) {
      return explicit;
    }
    return _maybeReadSelectedModel(context, language) ??
        speechModelIdForLanguage(language);
  }

  NormalizedText _normalizedFor(String body) {
    if (_cachedNormBody != body || _cachedNorm == null) {
      _cachedNormBody = body;
      _cachedNorm = normalizeRecitationText(body);
    }
    return _cachedNorm!;
  }

  NormalizedText _normalizedTailFrom(NormalizedText full, int startToken) {
    final clamped = startToken.clamp(0, full.tokens.length);
    if (_cachedTailOriginal == full.original &&
        _cachedTailStartToken == clamped &&
        _cachedTailNorm != null) {
      return _cachedTailNorm!;
    }
    final slice = clamped >= full.tokens.length
        ? ''
        : full.original.substring(full.tokens[clamped].start);
    _cachedTailOriginal = full.original;
    _cachedTailStartToken = clamped;
    _cachedTailNorm = normalizeRecitationText(slice);
    return _cachedTailNorm!;
  }

  (ChunkDisplayMode, double) _defaultChunkDisplayState(StudyChunkItem item) {
    if (item.mistakes.isNotEmpty) {
      return (ChunkDisplayMode.mistakes, 0.0);
    }
    if (item.status == StudyChunkStatus.unlearned) {
      return (ChunkDisplayMode.revealed, 0.0);
    }
    return (ChunkDisplayMode.hidden, 1.0);
  }

  void _applyDefaultDisplayForCurrentChunk({ChunkDisplayMode? explicitMode}) {
    _peekedTokens.clear();
    _peekedListeningLines.clear();
    final item = _currentChunk;
    if (item == null) return;
    if (explicitMode != null) {
      _displayMode = explicitMode;
      _concealment = explicitMode == ChunkDisplayMode.hidden ? 1.0 : 0.0;
      return;
    }
    final (mode, level) = _defaultChunkDisplayState(item);
    _displayMode = mode;
    _concealment = level;
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScrollOffset);
    _searchFocusNode.onKeyEvent = _handleSearchKeyEvent;
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);

    final seed = (widget.initialSearchQuery ?? '').trim();
    if (seed.isNotEmpty) {
      _query = seed;
      _searchController.text = seed;
    }

    _webSession = maybeReadWebSession(context);
    _isStandaloneRecitation = widget.isRecitationMode;
    _recitationLanguage =
        widget.recitationLanguage ?? widget.availableLanguages?.firstOrNull;

    if (widget.chunks.isNotEmpty) {
      _chunks = List<StudyChunkItem>.of(widget.chunks);
      _chunkIndex = widget.initialIndex.clamp(0, _chunks.length - 1);
      _applyDefaultDisplayForCurrentChunk(
        explicitMode: widget.initialDisplayMode,
      );
      _beforeContextCount = widget.initialBeforeContext;
      _afterContextCount = widget.initialAfterContext;
      _initRecitationCubit(target: _targetForChunk(_chunks[_chunkIndex]));
      _player = widget.recordingPlayer ?? createRecordingPlayer();
      unawaited(_loadChunkIntervalPreviews());
    } else if (widget.isRecitationMode) {
      _recitationActive = true;
      final handoff = widget.handoff;
      _player = widget.recordingPlayer ?? createRecordingPlayer();
      if (handoff != null) {
        _recitationCubit = handoff.cubit;
        _bindRecitationCubitStream();
        _recitationDriver = _configureDriver(
          handoff.driver,
          target: widget.recitationTarget,
        );
        _driverLanguage = _recitationLanguage;
        _driverModelId = _resolveModelId(_recitationLanguage ?? '');
        _wireRedecoder();
        _attachSessionController();
        if (_recitationDriver!.isListening) {
          _applyVocabularyForCurrentState();
          _syncSessionBusy(notifyController: false);
        }
      } else {
        _initRecitationCubit(target: widget.recitationTarget);
        _recitationDriver = _buildNewDriver(
          language: _recitationLanguage,
          injectDriver: widget.recitationDriver,
          target: widget.recitationTarget,
        );
        _wireRedecoder();
        _attachSessionController();
        if (widget.autoStartRecitation) {
          _prepareProgress = const TranscribePrepareProgress(
            stage: TranscribePrepareStage.loading,
          );
          _syncSessionBusy(notifyController: false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_startRecitation());
          });
        }
      }
    } else if (widget.reviewMode) {
      _displayMode = ChunkDisplayMode.hidden;
      _concealment = 1.0;
      _player = widget.recordingPlayer ?? createRecordingPlayer();
    } else {
      _displayMode = ChunkDisplayMode.revealed;
      _concealment = 0.0;
      _initVoiceController();
    }
  }

  void _attachSessionController() {
    final controller = widget.sessionController;
    if (controller == null) return;
    _audioLevel.addListener(_mirrorAudioLevel);
    controller.attach(
      onToggle: _handleSessionToggle,
      onCancel: () => unawaited(_cancelRecitation()),
    );
  }

  void _mirrorAudioLevel() {
    widget.sessionController?.audioLevel.value = _audioLevel.value;
  }

  void _handleSessionToggle() {
    if (_finalizing || _starting || _prepareProgress != null) return;
    if (_isListening) {
      unawaited(_stopRecitation());
    } else {
      unawaited(_startRecitation());
    }
  }

  void _initRecitationCubit({RecitationTarget? target}) {
    final poetry = _maybeReadPoetry(context);
    if (poetry == null) return;
    final guard = _maybeRead<AutoDownloadGuard>(context);
    _recitationCubit = RecitationCubit(
      poetryRepository: poetry,
      target: target,
      phonemizer: maybeReadPhonemizer(context),
      numberNormalizer: maybeReadNumberNormalizer(context),
      autoDownloadGuard: guard,
      onCellularAutoDownloadBlocked: (onAllowAlways) {
        if (!mounted) return;
        guard?.maybeNotifyCellularBlocked(
          context,
          onAllowAlways: onAllowAlways,
        );
      },
    );
    _bindRecitationCubitStream();
    _wireRedecoder();
  }

  void _wireRedecoder() {
    final cubit = _recitationCubit;
    if (cubit == null) return;
    cubit.redecodeSpan =
        ({
          required t0Ms,
          required t1Ms,
          required leftContext,
          required expectedSpan,
          required rightContext,
          beamSize = 4,
        }) async => _recitationDriver?.redecodeSpan(
          t0Ms: t0Ms,
          t1Ms: t1Ms,
          leftContext: leftContext,
          expectedSpan: expectedSpan,
          rightContext: rightContext,
          beamSize: beamSize,
        );
  }

  void _bindRecitationCubitStream() {
    unawaited(_recitationSub?.cancel());
    final cubit = _recitationCubit;
    if (cubit == null) return;
    _recitationSub = cubit.stream.listen((state) {
      final located = state.located;
      if (!mounted || !_isFreeRecitation || located == null) return;
      if (located.poemId == _lastLoadedLocatedPoemId) return;
      _lastLoadedLocatedPoemId = located.poemId;
      final readerCubit = _maybeReadReaderCubit(context);
      if (readerCubit != null) {
        unawaited(
          readerCubit.load(
            located.poemId,
            poemKey: located.poemKey,
            language: located.language,
          ),
        );
      }
    });
  }

  RecitationTarget _targetForChunk(StudyChunkItem item) => RecitationTarget(
    poemId: item.poemId,
    poemKey: item.poemKey,
    poemTitle: item.poemTitle,
    poemAuthorNames: item.authorNames,
    language: item.language,
    poemBody: item.poemBody,
    startToken: item.startToken,
  );

  RecitationTarget? _targetForActivePoem() {
    final poem = _activePoem;
    if (poem == null) return null;
    return RecitationTarget(
      poemId: poem.id,
      poemKey: poem.poemKey,
      poemTitle: poem.title,
      poemAuthorNames: poem.authorNames,
      language: poem.language,
      poemBody: poem.body,
    );
  }

  RecitationDriver _buildNewDriver({
    required String? language,
    RecitationDriver? injectDriver,
    RecitationTarget? target,
  }) {
    final modelId = _resolveModelId(language ?? '');
    final vadModel = requiredVadModelFor(modelId);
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
        );
    _driverLanguage = language;
    _driverModelId = modelId;
    return _configureDriver(driver, target: target);
  }

  RecitationDriver _configureDriver(
    RecitationDriver driver, {
    RecitationTarget? target,
  }) {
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
    if (initialVocabulary.isNotEmpty) {
      driver.setVocabulary(initialVocabulary);
    }
    _boostedPoemId = target?.poemId;
    _boostedFrontier = target?.startToken ?? 0;

    driver
      ..onTranscript = _handleDriverTranscript
      ..onError = _handleDriverError
      ..onPrepareProgress = (progress) {
        if (!mounted) return;
        setState(() => _prepareProgress = progress);
        _syncSessionBusy();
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

  Future<void> _handleDriverTranscript(String text) async {
    final cubit = _recitationCubit;
    final driver = _recitationDriver;
    if (cubit == null || driver == null) return;
    await cubit.onTranscript(
      text,
      tokens: driver.lastTokens,
      isFinal: driver.isFinalTranscript,
    );
    if (!mounted) return;

    final chunk = _currentChunk;
    if (chunk != null) {
      if (_finalizing || !driver.isListening) return;
      final feedback = cubit.state.feedback;
      final deferredToken = deferredTrailingErrorToken(
        feedback,
        deferTrailingError: true,
      );
      final wordsPastChunk = feedback
          .where(
            (w) =>
                w.tokenIndex >= chunk.endToken &&
                w.tokenIndex != deferredToken &&
                w.verdict != WordVerdict.pending,
          )
          .length;
      if (wordsPastChunk >= 2 && !_expandedVoicePastChunk) {
        _autoStopTimer?.cancel();
        _autoStopTimer = null;
        setState(() {
          _expandedVoicePastChunk = true;
        });
      }
      if (!_expandedVoicePastChunk) {
        final lastToken = chunk.endToken - 1;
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
            if (mounted && _isListening && !_finalizing) {
              unawaited(_stopRecitation());
            }
          });
        }
      }
      _applyVocabularyForCurrentState();
      if (_expandedVoicePastChunk) {
        _maybeScrollToFrontier(cubit.state);
      }
      return;
    }

    // Whole-poem review mode auto-stop at end of poem.
    if (widget.reviewMode && !_isStandaloneRecitation) {
      final poem = _activePoem;
      if (poem != null && !_finalizing && driver.isListening) {
        final feedback = cubit.state.feedback;
        final deferredToken = deferredTrailingErrorToken(
          feedback,
          deferTrailingError: true,
        );
        final lastToken = _normalizedFor(poem.body).tokens.length - 1;
        final reachedEnd =
            lastToken >= 0 &&
            feedback.any(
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
            if (mounted && _isListening && !_finalizing) {
              unawaited(_stopRecitation());
            }
          });
        }
      }
      _applyVocabularyForCurrentState();
      _maybeScrollToFrontier(cubit.state);
      return;
    }

    // Free or targeted full-poem recitation.
    if (!_returningToSearch &&
        cubit.state.completed.length > _savedCompletedCount) {
      _lastScrolledPoemId = null;
      _lastScrolledFrontier = -1;
      unawaited(_persistCompletedPoems());
    }
    _applyVocabularyForCurrentState();
    _maybeScrollToFrontier(cubit.state);
  }

  void _handleDriverError(Object error) {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _recitationCubit?.stop();
    _audioLevel.value = 0;
    if (mounted) {
      setState(() {
        _recitationError = '$error';
        _prepareProgress = null;
        _finalizing = false;
      });
      _syncSessionBusy();
    }
  }

  void _maybeScrollToFrontier(RecitationState recState) {
    final located = recState.located;
    if (!mounted || located == null) return;
    final frontier = _readingFrontier(
      recState.feedback,
      fallback: -1,
      deferTrailingError: _isListening || _finalizing,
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
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
          );
        }
      });
    }
  }

  void _applyVocabularyForCurrentState() {
    final cubit = _recitationCubit;
    final driver = _recitationDriver;
    if (cubit == null || driver == null) return;
    final chunk = _currentChunk;
    final target = chunk != null
        ? _targetForChunk(chunk)
        : widget.recitationTarget ??
              (_isFreeRecitation ? null : _targetForActivePoem());
    final located = cubit.state.located;
    if (target == null && (located == null || cubit.state.trailingAfterEnd)) {
      _clearDriverBiasing();
      return;
    }
    if (located == null) return;
    final frontier = _readingFrontier(
      cubit.state.feedback,
      fallback: located.startToken,
      deferTrailingError: _isListening || _finalizing,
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
    driver.setVocabulary(
      extractVocabularyFromNormalized(
        located.normalizedText,
        startToken: window.start,
        endToken: window.end,
        nearStartToken: nearWindow.start,
        nearEndToken: nearWindow.end,
      ),
    );
  }

  void _clearDriverBiasing() {
    if (_boostedPoemId == null && _boostedFrontier == 0) return;
    _boostedPoemId = null;
    _boostedFrontier = 0;
    _recitationDriver?.setVocabulary(const []);
  }

  static int _readingFrontier(
    List<WordFeedback> feedback, {
    required int fallback,
    bool deferTrailingError = false,
  }) {
    final deferredToken = deferredTrailingErrorToken(
      feedback,
      deferTrailingError: deferTrailingError,
    );
    for (var i = feedback.length - 1; i >= 0; i--) {
      final item = feedback[i];
      if (item.tokenIndex == deferredToken) continue;
      if (item.verdict != WordVerdict.pending) {
        return item.tokenIndex;
      }
    }
    return fallback;
  }

  RecitationDriver _ensureRecitationDriver({
    required String language,
    RecitationTarget? target,
  }) {
    final modelId = _resolveModelId(language);
    final existing = _recitationDriver;
    if (existing != null &&
        (identical(existing, widget.recitationDriver) ||
            identical(existing, widget.handoff?.driver) ||
            (_driverLanguage == language && _driverModelId == modelId))) {
      return _configureDriver(existing, target: target);
    }
    if (existing != null) {
      existing
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(existing.dispose());
      _recitationDriver = null;
    }
    final created = _buildNewDriver(
      language: language,
      injectDriver: widget.recitationDriver,
      target: target,
    );
    _recitationDriver = created;
    _wireRedecoder();
    return created;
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

  Future<bool> _ensureModelsPresent(String language, int epoch) async {
    if (kIsWeb ||
        widget.recitationDriver != null ||
        widget.handoff != null ||
        (_recitationDriver != null && widget.voiceDriverFactory != null)) {
      return true;
    }
    final resources = _maybeRead<ResourceRepository>(context);
    if (resources == null) return true;
    final modelId = _resolveModelId(language);
    final missing = missingSpeechModelsForLanguage(
      resources,
      language: language,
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
        _recitationError = null;
        _downloadFailed = false;
        _prepareProgress = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          totalBytes: totalAll,
        );
      });
      _syncSessionBusy();
      final future = manager.enqueueSpeechModel(
        language: language,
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
              _downloadFailed = true;
              _recitationError = formatDownloadError(l10n, current.error);
              _prepareProgress = null;
            });
          } else {
            setState(() => _prepareProgress = null);
          }
          _syncSessionBusy();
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
      _recitationError = null;
      _downloadFailed = false;
      _prepareProgress = TranscribePrepareProgress(
        stage: TranscribePrepareStage.downloading,
        totalBytes: totalAll,
      );
    });
    _syncSessionBusy();
    var finished = false;
    final downloadSub = resources.states.listen((update) {
      if (finished ||
          !mounted ||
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
      finished = true;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() => _prepareProgress = null);
        _syncSessionBusy();
      }
      return false;
    } on Object catch (e) {
      finished = true;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _downloadFailed = true;
          _recitationError = formatDownloadError(l10n, e);
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return false;
    } finally {
      finished = true;
      if (_activeDownloadResourceId == activeResourceId) {
        _activeDownloadResourceId = null;
      }
      unawaited(downloadSub.cancel());
    }
    return mounted && epoch == _voiceSessionEpoch;
  }

  Future<void> _startRecitation() async {
    if (_starting || _isListening || _finalizing) return;
    final chunk = _currentChunk;
    final activeLang =
        chunk?.language ??
        _recitationLanguage ??
        _activePoemLanguage ??
        _prefsCubit?.state.lastVoiceLanguage ??
        'en';
    final target = chunk != null
        ? _targetForChunk(chunk)
        : widget.recitationTarget ??
              (_isFreeRecitation ? null : _targetForActivePoem());

    if (_recitationCubit == null) {
      _initRecitationCubit(target: target);
    } else if (target != null && !_isFreeRecitation) {
      _recitationCubit!.setTarget(target);
    }
    final cubit = _recitationCubit;
    if (cubit == null) return;

    final epoch = ++_voiceSessionEpoch;
    final ready = await _ensureModelsPresent(activeLang, epoch);
    if (!ready || !mounted || epoch != _voiceSessionEpoch) {
      _syncSessionBusy();
      return;
    }
    _starting = true;
    _syncSessionBusy();

    unawaited(HapticFeedback.selectionClick());
    final l10n = context.l10n;
    _audioLevel.value = 0;
    _player ??= widget.recordingPlayer ?? createRecordingPlayer();
    await _player!.clear();
    if (!mounted || epoch != _voiceSessionEpoch) {
      _starting = false;
      _syncSessionBusy();
      return;
    }

    _savedCompletedCount = 0;
    _savedPoemsCount = 0;
    _lastScrolledPoemId = null;
    _lastScrolledFrontier = -1;
    if (target == null) _clearDriverBiasing();
    setState(() {
      _resetVoiceTakeState();
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _preExpandedQueueSnapshot = null;
      _hasRecitationResult = false;
      _recitationActive = true;
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
    });
    _syncSessionBusy();

    final RecitationDriver driver;
    try {
      driver = _ensureRecitationDriver(language: activeLang, target: target)
        ..notificationText = l10n.recitationNotificationText;
    } on Object catch (e) {
      _starting = false;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _recitationError = '$e';
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    }

    cubit.start();
    try {
      await driver.start();
    } on RecitationPermissionDenied {
      cubit.stop();
      _starting = false;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _permissionDenied = true;
          _recitationError = l10n.microphonePermissionDeniedHint;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on TranscribeEngineException catch (e) {
      cubit.stop();
      _starting = false;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _recitationError = e.message;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on Object catch (e) {
      cubit.stop();
      _starting = false;
      if (mounted && epoch == _voiceSessionEpoch) {
        setState(() {
          _recitationError = '$e';
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    }
    _starting = false;
    if (mounted && epoch == _voiceSessionEpoch) {
      setState(() => _prepareProgress = null);
      _syncSessionBusy();
    }
  }

  Future<void> _stopRecitation() async {
    if (_finalizing) return;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    final epoch = _voiceSessionEpoch;
    final driver = _recitationDriver;
    final cubit = _recitationCubit;
    if (driver == null || cubit == null) return;

    unawaited(HapticFeedback.lightImpact());
    setState(() => _finalizing = true);
    _syncSessionBusy();
    try {
      await driver.stop();
    } on Object catch (e) {
      if (mounted && epoch == _voiceSessionEpoch) _recitationError = '$e';
    }
    if (!mounted || epoch != _voiceSessionEpoch) return;
    cubit.stop();
    _audioLevel.value = 0;
    setState(() => _finalizing = false);
    _syncSessionBusy();
    final recording = driver.lastRecording;
    if (recording != null) {
      _player ??= widget.recordingPlayer ?? createRecordingPlayer();
      await _player!.load(recording);
    }
    if (!mounted || epoch != _voiceSessionEpoch) return;

    final chunk = _currentChunk;
    if (chunk != null && !_expandedVoicePastChunk) {
      _evaluateSingleChunkTake(chunk, cubit.state);
      _syncSessionViewState();
      return;
    }

    if (widget.reviewMode && !_isStandaloneRecitation && chunk == null) {
      _evaluateWholePoemReviewTake(cubit.state);
      return;
    }

    if (chunk != null && _expandedVoicePastChunk) {
      await _persistExpandedChunkTake(chunk, cubit.state);
      return;
    }

    await _persistCompletedPoems();
    await _saveChain;
    final located = cubit.state.located;
    if (located != null) {
      await _saveRecitationPoem(located, cubit.state.feedback);
    }
    if (mounted) {
      setState(() {
        _hasRecitationResult = true;
        if (!_isFreeRecitation && located != null) {
          _displayMode = ChunkDisplayMode.mistakes;
        }
      });
      _reloadActivePoemMetadata();
    }
  }

  Future<void> _cancelRecitation() async {
    _voiceSessionEpoch++;
    _starting = false;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    final taskId = _activeDownloadTaskId;
    final downloadManager = _downloadManager;
    _detachManagedDownload();
    if (taskId != null) {
      downloadManager?.cancelTask(taskId);
    }
    final downloadId = _activeDownloadResourceId;
    _activeDownloadResourceId = null;
    _audioLevel.value = 0;

    final chunk = _currentChunk;
    final target = chunk != null
        ? _targetForChunk(chunk)
        : widget.recitationTarget ??
              (_isFreeRecitation ? null : _targetForActivePoem());
    final cubit = _recitationCubit;
    if (cubit != null) {
      if (chunk != null || (widget.reviewMode && !_isStandaloneRecitation)) {
        cubit.stop();
        if (target != null) cubit.setTarget(target);
      } else {
        cubit.cancelCurrentAttempt();
      }
    }
    if (mounted) {
      setState(() {
        _canceling = true;
        _prepareProgress = null;
        _finalizing = false;
        _recitationError = null;
        _permissionDenied = false;
        _downloadFailed = false;
        _expandedVoicePastChunk = false;
        _peekedPoemId = null;
        _peekedListeningLines.clear();
      });
      _syncSessionBusy();
    }
    if (downloadId != null && mounted) {
      _maybeRead<ResourceRepository>(context)?.cancel(downloadId);
    }
    final driver = _recitationDriver;
    if (driver != null && driver.isListening) {
      try {
        await driver.stop();
      } on Object catch (_) {}
    }
    if (mounted) {
      setState(() => _canceling = false);
      _syncSessionBusy();
    }
  }

  void _cancelDownload() {
    _voiceSessionEpoch++;
    final taskId = _activeDownloadTaskId;
    final resourceId = _activeDownloadResourceId;
    _activeDownloadTaskId = null;
    _activeDownloadResourceId = null;
    if (taskId != null) {
      _downloadManager?.setForegroundWaiting(taskId, waiting: false);
      _downloadManager?.cancelTask(taskId);
    } else if (resourceId != null && mounted) {
      _maybeRead<ResourceRepository>(context)?.cancel(resourceId);
    }
    _starting = false;
    _recitationCubit?.stop();
    if (mounted) {
      setState(() {
        _prepareProgress = null;
        _downloadFailed = false;
      });
      _syncSessionBusy();
    }
  }

  void _switchLanguage(String language) {
    if (language == _recitationLanguage || _finalizing) return;
    _recitationCubit?.setLanguageFilter(language);
    if (widget.recitationDriver != null) {
      setState(() => _recitationLanguage = language);
      _syncSessionRoute();
      return;
    }
    final shouldRestart = _isListening || _starting;
    final epoch = ++_voiceSessionEpoch;
    final oldDriver = _recitationDriver
      ?..onPrepareProgress = null
      ..onAudioLevel = null;
    final disposeFuture = oldDriver?.dispose();
    _recitationCubit?.stop();
    _audioLevel.value = 0;
    _starting = false;
    setState(() {
      _recitationLanguage = language;
      _recitationError = null;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _prepareProgress = null;
      _recitationDriver = _buildNewDriver(
        language: language,
        target: widget.recitationTarget,
      );
      _wireRedecoder();
    });
    _syncSessionRoute();
    _syncSessionBusy();
    if (shouldRestart && disposeFuture != null) {
      unawaited(_restartAfterDispose(disposeFuture, epoch));
    }
  }

  Future<void> _restartAfterDispose(
    Future<void> disposeFuture,
    int epoch,
  ) async {
    await disposeFuture;
    if (mounted && epoch == _voiceSessionEpoch) {
      await _startRecitation();
    }
  }

  void _nextPoem() {
    final committed = _recitationCubit?.nextPoem();
    if (committed == null) return;
    _clearDriverBiasing();
    _lastScrolledPoemId = null;
    _lastScrolledFrontier = -1;
    _lastLoadedLocatedPoemId = null;
    setState(() {
      _peekedListeningLines.clear();
      _peekedPoemId = null;
    });
    widget.onPoemAdvanced?.call();
    unawaited(_persistCompletedPoems());
  }

  Future<void> _persistCompletedPoems() {
    final completed = _recitationCubit?.state.completed ?? const [];
    if (_savedCompletedCount >= completed.length) return _saveChain;
    final unsaved = completed.sublist(_savedCompletedCount);
    _savedCompletedCount = completed.length;
    for (final entry in unsaved) {
      _saveChain = _saveChain.then(
        (_) => _saveRecitationPoem(entry.passage, entry.feedback),
      );
    }
    return _saveChain;
  }

  Future<void> _saveRecitationPoem(
    LocatedPassage located,
    List<WordFeedback> feedback,
  ) async {
    final study = _maybeReadStudy(context);
    if (study == null || located.poemKey.isEmpty) return;
    _pendingSaves++;
    _syncSessionBusy();
    try {
      final result = await study.recordRecitationWithSnapshot(
        poemKey: located.poemKey,
        normalizedText: located.normalizedText,
        feedback: feedback,
      );
      if (!mounted) return;
      _savedPoemsCount++;
      final existing = _savedRecitationSummary;
      _savedRecitationSummary = existing == null
          ? result.summary
          : RecitationStudySummary(
              addedPoem: existing.addedPoem || result.summary.addedPoem,
              mistakeChunks:
                  existing.mistakeChunks + result.summary.mistakeChunks,
              unlearnedChunks:
                  existing.unlearnedChunks + result.summary.unlearnedChunks,
              masteredChunks:
                  existing.masteredChunks + result.summary.masteredChunks,
            );
      _savedRecitationSnapshot = result.snapshot;
      _savedOverrideRating = null;
      widget.onStudyChanged?.call();
      setState(() {});
    } on Object catch (e) {
      if (mounted) setState(() => _recitationError = '$e');
    } finally {
      _pendingSaves--;
      if (mounted) _syncSessionBusy();
    }
  }

  Future<void> _persistExpandedChunkTake(
    StudyChunkItem activeChunk,
    RecitationState recState,
  ) async {
    final located = recState.located;
    if (located == null) return;
    final study = _maybeReadStudy(context);
    if (study != null) {
      _preExpandedQueueSnapshot = _ExpandedQueueUndoSnapshot(
        chunks: List<StudyChunkItem>.of(_chunks),
        index: _chunkIndex,
        mode: _displayMode,
        concealment: _concealment,
      );
      await _saveRecitationPoem(located, recState.feedback);
      final attemptedSpans = <(int, int)>{
        for (final eval
            in _savedRecitationSnapshot?.attemptedEvaluations ??
                const <ChunkRecitationEvaluation>[])
          (eval.chunk.startToken, eval.chunk.endToken),
      };
      if (mounted) {
        setState(() {
          _hasRecitationResult = true;
          _displayMode = ChunkDisplayMode.mistakes;
          _dirty = true;
          // Remove other covered chunks of this poem from remaining queue,
          // keeping the current chunk pinned until the user taps Next chunk.
          final currentId = activeChunk.chunkId;
          final kept = <StudyChunkItem>[
            for (final c in _chunks)
              if (c.chunkId == currentId ||
                  c.poemKey != activeChunk.poemKey ||
                  !attemptedSpans.contains((c.startToken, c.endToken)))
                c,
          ];
          _chunks = kept;
          final idx = kept.indexWhere((c) => c.chunkId == currentId);
          _chunkIndex = idx < 0 ? 0 : idx;
        });
      }
      widget.onStudyChanged?.call();
    }
  }

  Future<void> _overrideSavedRating(fsrs.Rating rating) async {
    final snapshot = _savedRecitationSnapshot;
    final study = _maybeReadStudy(context);
    if (snapshot == null || study == null) return;
    _pendingSaves++;
    _syncSessionBusy();
    try {
      await study.overrideRecitationRating(snapshot: snapshot, rating: rating);
      if (!mounted) return;
      unawaited(HapticFeedback.lightImpact());
      setState(() => _savedOverrideRating = rating);
      widget.onStudyChanged?.call();
    } finally {
      _pendingSaves--;
      if (mounted) _syncSessionBusy();
    }
  }

  Future<void> _undoSavedRecitation() async {
    final snapshot = _savedRecitationSnapshot;
    final study = _maybeReadStudy(context);
    if (snapshot == null || study == null) return;
    _pendingSaves++;
    _syncSessionBusy();
    try {
      await study.restoreRecitationSnapshot(snapshot);
      if (!mounted) return;
      final queueRestore = _preExpandedQueueSnapshot;
      setState(() {
        _savedRecitationSnapshot = null;
        _savedRecitationSummary = null;
        _savedOverrideRating = null;
        _savedPoemsCount = 0;
        _hasRecitationResult = false;
        _expandedVoicePastChunk = false;
        _preExpandedQueueSnapshot = null;
        if (queueRestore != null) {
          _chunks = queueRestore.chunks;
          _chunkIndex = queueRestore.index.clamp(0, _chunks.length - 1);
          _displayMode = queueRestore.mode;
          _concealment = queueRestore.concealment;
        } else {
          _displayMode = ChunkDisplayMode.revealed;
          _concealment = 0.0;
        }
      });
      await _player?.clear();
      _reloadActivePoemMetadata();
      widget.onStudyChanged?.call();
    } finally {
      _pendingSaves--;
      if (mounted) _syncSessionBusy();
    }
  }

  Future<void> _dismissRecitationResult() async {
    await _player?.clear();
    if (!mounted) return;
    final isChunk = _currentChunk != null;
    if (isChunk) {
      setState(() {
        _resetVoiceTakeState();
        _hasRecitationResult = false;
        _savedRecitationSummary = null;
        _savedRecitationSnapshot = null;
        _savedOverrideRating = null;
        _preExpandedQueueSnapshot = null;
        _applyDefaultDisplayForCurrentChunk();
      });
      _recitationCubit?.setTarget(_targetForChunk(_currentChunk!));
      _syncSessionViewState();
      return;
    }
    if (!_isStandaloneRecitation) {
      final oldDriver = _recitationDriver
        ?..onPrepareProgress = null
        ..onAudioLevel = null;
      final oldSub = _recitationSub;
      final oldCubit = _recitationCubit;
      _recitationDriver = null;
      _recitationSub = null;
      _recitationCubit = null;
      if (oldDriver != null) unawaited(oldDriver.dispose());
      if (oldSub != null) unawaited(oldSub.cancel());
      if (oldCubit != null) unawaited(oldCubit.close());
    }
    setState(() {
      _recitationActive = false;
      _hasRecitationResult = false;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _savedPoemsCount = 0;
      _resetVoiceTakeState();
      _displayMode = widget.reviewMode
          ? ChunkDisplayMode.hidden
          : ChunkDisplayMode.revealed;
      _concealment = widget.reviewMode ? 1.0 : 0.0;
    });
    _syncSessionBusy();
  }

  void _evaluateSingleChunkTake(StudyChunkItem item, RecitationState recState) {
    final located = recState.located;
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
      feedback: recState.feedback,
    );
    final eval = evaluations
        .where(
          (e) =>
              e.chunk.startToken == item.startToken &&
              e.chunk.endToken == item.endToken,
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
      final activeMistakes = _pendingVoiceMistakes ?? item.mistakes;
      if (_displayMode == ChunkDisplayMode.hidden) {
        _displayMode = activeMistakes.isNotEmpty
            ? ChunkDisplayMode.mistakes
            : ChunkDisplayMode.revealed;
      } else if (_displayMode == ChunkDisplayMode.mistakes &&
          activeMistakes.isEmpty) {
        _displayMode = ChunkDisplayMode.revealed;
        _concealment = 0.0;
      }
    });
  }

  void _evaluateWholePoemReviewTake(RecitationState recState) {
    final located = recState.located;
    if (located == null) return;
    final wrong = <SavedWordMistake>[
      for (final word in recState.feedback)
        if (word.verdict == WordVerdict.wrong)
          (tokenIndex: word.tokenIndex, heard: word.heard),
    ];
    final attempted = recState.feedback.any(
      (w) => w.verdict != WordVerdict.pending,
    );
    setState(() {
      _hasPendingVoiceTake = true;
      _hasRecitationResult = true;
      _pendingVoiceScore = recState.score;
      _pendingVoiceMistakes = wrong;
      _suggestedRating = !attempted
          ? null
          : (wrong.isEmpty && recState.score >= 0.95
                ? fsrs.Rating.good
                : fsrs.Rating.again);
      _displayMode = wrong.isNotEmpty
          ? ChunkDisplayMode.mistakes
          : ChunkDisplayMode.revealed;
      if (wrong.isEmpty) _concealment = 0.0;
    });
  }

  Future<void> _discardVoiceTake() async {
    await _player?.clear();
    if (!mounted) return;
    setState(() {
      _resetVoiceTakeState();
      _hasRecitationResult = false;
      if (_currentChunk != null) {
        _applyDefaultDisplayForCurrentChunk();
      } else if (widget.reviewMode) {
        _displayMode = ChunkDisplayMode.hidden;
        _concealment = 1.0;
      }
    });
    final chunk = _currentChunk;
    if (chunk != null) {
      _recitationCubit?.setTarget(_targetForChunk(chunk));
    } else {
      final target = _targetForActivePoem();
      if (target != null) _recitationCubit?.setTarget(target);
    }
    _syncSessionViewState();
  }

  void _resetVoiceTakeState() {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _peekedListeningLines.clear();
    _peekedPoemId = null;
    _recitationError = null;
    _downloadFailed = false;
    _permissionDenied = false;
    _finalizing = false;
    _hasPendingVoiceTake = false;
    _pendingVoiceMistakes = null;
    _pendingVoiceScore = null;
    _suggestedRating = null;
    _expandedVoicePastChunk = false;
  }

  void _reloadActivePoemMetadata() {
    final poem = _activePoem;
    final readerCubit = _maybeReadReaderCubit(context);
    if (poem == null || readerCubit == null) return;
    _prepareReloadRestore();
    unawaited(
      readerCubit.load(
        poem.id,
        poemKey: poem.poemKey,
        language: poem.language,
      ),
    );
  }

  void _syncSessionRoute() {
    final token = widget.routeToken;
    if (token == null || _webSession == null) return;
    if (_chunks.isNotEmpty) {
      _webSession!.updateRoute(
        token,
        SavedChunkReviewRoute(
          chunkIds: [for (final chunk in _chunks) chunk.chunkId],
          index: _chunkIndex.clamp(0, _chunks.length - 1),
          displayMode: _displayMode.name,
          beforeContext: _beforeContextCount,
          afterContext: _afterContextCount,
        ),
      );
    } else if (_isStandaloneRecitation) {
      _webSession!.updateRoute(
        token,
        SavedRecitationRoute(
          language: _recitationLanguage,
          targetPoemId: widget.recitationTarget?.poemId,
          targetPoemKey: widget.recitationTarget?.poemKey,
          targetLanguage: widget.recitationTarget?.language,
          startToken: widget.recitationTarget?.startToken,
          endToken: widget.recitationTarget?.endToken,
        ),
      );
    }
  }

  void _syncSessionViewState() {
    if (widget.embedded) {
      widget.onViewStateChanged?.call(
        _displayMode,
        _beforeContextCount,
        _afterContextCount,
      );
      return;
    }
    _syncSessionRoute();
  }

  void _syncSessionBusy({bool notifyController = true}) {
    final isPreparing = _starting || _prepareProgress != null;
    final busy =
        _submittingGrade ||
        _starting ||
        _finalizing ||
        _isListening ||
        _prepareProgress != null ||
        _pendingSaves > 0;
    _webSession?.setBusy(_busyReason, busy: busy);
    final controller = widget.sessionController;
    if (notifyController && controller != null) {
      controller.update(
        isListening: _isListening,
        isFinalizing: _finalizing,
        isPreparing: isPreparing,
      );
    }
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted || _isStandaloneRecitation || event is! KeyDownEvent) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.keyF &&
        (kb.isControlPressed || kb.isMetaPressed)) {
      _activateSearch();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && _searchFocusNode.hasFocus) {
      _handleEscape();
      return true;
    }
    return false;
  }

  void _initVoiceController() {
    final poetry = _maybeReadPoetry(context);
    if (poetry == null) return;
    _voice = VoiceSearchController(
      poetryRepository: poetry,
      resources: _maybeRead<ResourceRepository>(context),
      downloadManager: maybeReadDownloadManager(context),
      phonemizer: maybeReadPhonemizer(context),
      numberNormalizer: maybeReadNumberNormalizer(context),
      autoDownloadGuard: _maybeRead<AutoDownloadGuard>(context),
      driverFactory: widget.voiceDriverFactory,
      onTranscriptChanged: _setQueryFromVoice,
      onClearQuery: _clearSearchQuery,
      onEscalate: _handleVoiceEscalation,
      onLanguagePersisted: (lang) =>
          unawaited(_prefsCubit?.setLastVoiceLanguage(lang)),
      modelNameResolver: (modelId) =>
          localizedSpeechModelName(context.l10n, modelId),
    );
  }

  void _handleVoiceEscalation(RecitationHandoff handoff) {
    if (!mounted) {
      // coverage:ignore-start
      unawaited(handoff.driver.dispose());
      unawaited(handoff.cubit.close());
      return;
      // coverage:ignore-end
    }
    final lang = _voice?.activeLanguage ?? _activePoemLanguage ?? 'en';
    final oldSub = _recitationSub;
    final oldCubit = _recitationCubit;
    final oldDriver = _recitationDriver;
    if (oldSub != null) unawaited(oldSub.cancel());
    if (oldDriver != null) unawaited(oldDriver.dispose());
    if (oldCubit != null) unawaited(oldCubit.close());

    _player ??= widget.recordingPlayer ?? createRecordingPlayer();
    _recitationLanguage = lang;
    _recitationCubit = handoff.cubit;
    _bindRecitationCubitStream();
    _recitationDriver = _configureDriver(
      handoff.driver,
      target: _targetForActivePoem(),
    );
    _driverLanguage = lang;
    _driverModelId = _resolveModelId(lang);
    _wireRedecoder();
    _savedCompletedCount = 0;
    _savedPoemsCount = 0;
    _lastScrolledPoemId = null;
    _lastScrolledFrontier = -1;
    setState(() {
      _recitationActive = true;
      _hasRecitationResult = false;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _resetVoiceTakeState();
    });
    _applyVocabularyForCurrentState();
    _syncSessionBusy();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefsCubit = _maybeReadPrefs(context);
  }

  @override
  void didUpdateWidget(covariant ReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.embedded &&
        widget.externalSearchQuery != oldWidget.externalSearchQuery) {
      _externalSearchDismissed = false;
      if (_query.trim().isEmpty) {
        final body = _effectivePoemBody;
        final nextQuery = (widget.externalSearchQuery ?? '').trim();
        if (body != null) {
          _syncMatches(body, nextQuery);
          if (_matches.isNotEmpty) {
            _activeMatchIndex = 0;
            _scheduleScrollToMatch(0);
          }
        }
      }
    }
    if (widget.embedded &&
        widget.chunks.isNotEmpty &&
        !_enteredPracticeInPlace) {
      final oldChunkId = oldWidget.chunks.isEmpty
          ? null
          : oldWidget
                .chunks[oldWidget.initialIndex.clamp(
                  0,
                  oldWidget.chunks.length - 1,
                )]
                .chunkId;
      final newChunkId = widget
          .chunks[widget.initialIndex.clamp(0, widget.chunks.length - 1)]
          .chunkId;
      if (oldWidget.initialIndex != widget.initialIndex ||
          oldChunkId != newChunkId ||
          oldWidget.chunks.length != widget.chunks.length) {
        _voiceSessionEpoch++;
        _detachManagedDownload();
        if (_isListening) {
          unawaited(_recitationDriver?.stop());
          _recitationCubit?.stop();
        }
        unawaited(_player?.clear());
        _chunks = List<StudyChunkItem>.of(widget.chunks);
        _chunkIndex = widget.initialIndex.clamp(0, _chunks.length - 1);
        _applyDefaultDisplayForCurrentChunk(
          explicitMode: widget.initialDisplayMode,
        );
        _beforeContextCount = widget.initialBeforeContext;
        _afterContextCount = widget.initialAfterContext;
        _clearSearchState();
        _resetVoiceTakeState();
        _savedRecitationSummary = null;
        _savedRecitationSnapshot = null;
        _savedOverrideRating = null;
        _hasRecitationResult = false;
        _prepareProgress = null;
        final item = _chunks[_chunkIndex];
        _recitationCubit?.setTarget(_targetForChunk(item));
        final readerCubit = _maybeReadReaderCubit(context);
        if (readerCubit != null) {
          unawaited(
            readerCubit.load(
              item.poemId,
              poemKey: item.poemKey,
              language: item.language,
            ),
          );
        }
        unawaited(_loadChunkIntervalPreviews());
      }
    }
  }

  void _handleScrollOffset() {
    if (_scrollController.hasClients) {
      _currentScrollOffset = _scrollController.offset;
    }
  }

  String get _effectiveQuery {
    if (_isStandaloneRecitation) return '';
    if (widget.embedded && _query.trim().isEmpty && _chunks.isEmpty) {
      return _externalSearchDismissed
          ? ''
          : (widget.externalSearchQuery ?? '').trim();
    }
    return _query.trim();
  }

  String? get _effectivePoemBody => _currentChunk?.poemBody ?? _activePoemBody;

  void _syncMatches(String body, String query) {
    if (_cachedMatchBody == body && _cachedMatchQuery == query) return;
    _cachedMatchBody = body;
    _cachedMatchQuery = query;
    _matches = findPoemTextMatches(body, query);
    if (_matches.isEmpty || _activeMatchIndex >= _matches.length) {
      _activeMatchIndex = 0;
    }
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

  void _activateSearch() {
    if (_isStandaloneRecitation) return;
    if (widget.embedded &&
        _query.isEmpty &&
        !_externalSearchDismissed &&
        _chunks.isEmpty) {
      final external = (widget.externalSearchQuery ?? '').trim();
      if (external.isNotEmpty) {
        setState(() {
          _query = external;
          _searchController.value = TextEditingValue(
            text: external,
            selection: TextSelection.collapsed(offset: external.length),
          );
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _handleEscape() {
    if (_searchFocusNode.hasFocus) {
      _searchFocusNode.unfocus();
    }
  }

  void _clearSearchState() {
    _searchController.clear();
    _query = '';
    _externalSearchDismissed = true;
    _activeMatchIndex = 0;
    final body = _effectivePoemBody;
    if (body != null) {
      _syncMatches(body, '');
    }
  }

  void _clearSearchQuery() {
    _voice?.discardPendingFinalTranscript();
    setState(_clearSearchState);
  }

  void _setQueryFromVoice(String value) {
    if (!mounted) return;
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    setState(() {
      _query = value;
      if (value.trim().isNotEmpty) _externalSearchDismissed = false;
      _activeMatchIndex = 0;
    });
    final body = _effectivePoemBody;
    if (body != null) {
      _syncMatches(body, _effectiveQuery);
      if (_matches.isNotEmpty) {
        _scheduleScrollToMatch(0);
      }
    }
  }

  void _onSearchChanged(String value) {
    _stopVoiceIfOpen();
    _voice?.discardPendingFinalTranscript();
    setState(() {
      _query = value;
      if (value.trim().isNotEmpty) _externalSearchDismissed = false;
      _activeMatchIndex = 0;
    });
    final body = _effectivePoemBody;
    if (body != null) {
      _syncMatches(body, _effectiveQuery);
      if (_matches.isNotEmpty) {
        _scheduleScrollToMatch(0);
      }
    }
  }

  void _nextMatch() {
    if (_matches.isEmpty) return;
    final next = (_activeMatchIndex + 1) % _matches.length;
    setState(() => _activeMatchIndex = next);
    _scheduleScrollToMatch(next);
  }

  void _previousMatch() {
    if (_matches.isEmpty) return;
    final prev = (_activeMatchIndex - 1 + _matches.length) % _matches.length;
    setState(() => _activeMatchIndex = prev);
    _scheduleScrollToMatch(prev);
  }

  void _scheduleScrollToMatch(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToMatch(index);
    });
  }

  void _scheduleScrollToActiveChunk() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _activeChunkKey.currentContext;
      if (mounted && ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.25,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _scrollToMatch(int index) {
    final body = _effectivePoemBody;
    if (body == null ||
        index < 0 ||
        index >= _matches.length ||
        !_scrollController.hasClients) {
      return;
    }
    final bodyContext = _bodyKey.currentContext;
    if (bodyContext == null) return;
    final bodyBox = bodyContext.findRenderObject() as RenderBox?;
    if (bodyBox == null || !bodyBox.hasSize) return;

    final match = _matches[index];
    final style = MnemeTypography.poemStyle(bodyContext);
    final painter = TextPainter(
      text: TextSpan(text: body, style: style),
      textDirection: Directionality.of(bodyContext),
      textScaler: MediaQuery.textScalerOf(bodyContext),
    )..layout(maxWidth: bodyBox.size.width);
    final caretOffset = painter.getOffsetForCaret(
      TextPosition(offset: match.start),
      Rect.zero,
    );
    painter.dispose();

    final position = _scrollController.position;
    final viewportHeight = position.viewportDimension;
    final viewportObject = position.context.storageContext.findRenderObject();
    double bodyTopInScroll = 0;
    if (viewportObject is RenderBox) {
      bodyTopInScroll =
          bodyBox.localToGlobal(Offset.zero, ancestor: viewportObject).dy +
          _scrollController.offset;
    }
    final target = (bodyTopInScroll + caretOffset.dy - viewportHeight / 3)
        .clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  void _stopVoiceIfOpen() {
    final voice = _voice;
    if (voice != null && voice.isOpen) {
      unawaited(voice.stopAndKeepQuery());
    }
  }

  Future<bool> _confirmVoiceModelDownload(String modelName, int sizeMb) {
    return confirmSpeechModelDownload(
      context,
      modelName: modelName,
      sizeMb: sizeMb,
    );
  }

  Future<void> _toggleVoiceSearch() async {
    final voice = _voice;
    if (voice == null) return;
    if (voice.phase == VoiceSearchPhase.listening ||
        voice.phase == VoiceSearchPhase.preparing ||
        voice.phase == VoiceSearchPhase.downloading) {
      await voice.stopAndKeepQuery();
      return;
    }
    final l10n = context.l10n;
    final lang =
        _activePoemLanguage ?? _prefsCubit?.state.lastVoiceLanguage ?? 'en';
    final modelId = resolveSpeechModelForVoice(
      context,
      language: lang,
      overrideModelId: widget.speechModelId,
    );
    await voice.start(
      language: lang,
      availableLanguages: [lang],
      modelId: modelId,
      target: _targetForActivePoem(),
      confirmDownload: _confirmVoiceModelDownload,
      notificationText: l10n.recitationNotificationText,
      permissionDeniedMessage: l10n.microphonePermissionDenied,
    );
  }

  void _saveOffsetIfChanged(String? poemKey, double offset) {
    if (poemKey == null || poemKey.isEmpty) return;
    if ((offset - _lastSavedOffset).abs() < 4) return;
    _lastSavedOffset = offset;
    unawaited(_prefsCubit?.saveReaderScrollOffset(poemKey, offset));
  }

  void _prepareReloadRestore() {
    _saveOffsetIfChanged(_activePoemKey, _currentScrollOffset);
    _pendingRestoreOffset = _currentScrollOffset;
    _restoredPoemKey = null;
  }

  void _maybeRestoreScrollOffset(
    String poemKey, {
    required bool hasInitialMatches,
  }) {
    if (_restoredPoemKey == poemKey) return;
    _activePoemKey = poemKey;
    _restoredPoemKey = poemKey;
    final pending = _pendingRestoreOffset;
    _pendingRestoreOffset = null;
    if (pending == null && hasInitialMatches && !_didAutoScrollInitialQuery) {
      _didAutoScrollInitialQuery = true;
      _currentScrollOffset = 0;
      _lastSavedOffset = 0;
      _scheduleScrollToMatch(0);
      return;
    }
    final saved = pending ?? (_prefsCubit?.getReaderScrollOffset(poemKey) ?? 0);
    _currentScrollOffset = saved;
    _lastSavedOffset = saved;
    if (saved <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = saved.clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      if (target > 0) {
        _scrollController.jumpTo(target);
      }
    });
  }

  Future<void> _loadChunkIntervalPreviews() async {
    final item = _currentChunk;
    final study = _maybeReadStudy(context);
    if (item == null || study == null) return;
    try {
      final intervals = await study.previewChunkIntervals(item.chunkId);
      if (!mounted || _currentChunk?.chunkId != item.chunkId) return;
      setState(() => _chunkIntervalDurations = intervals);
    } on Object {
      // Optional UI preview; keep grading functional if preview fails.
    }
  }

  Future<void> _practiceInPlace(ReaderLoaded loaded) async {
    _stopVoiceIfOpen();
    final study = _maybeReadStudy(context);
    if (study == null) {
      await _startRecitation();
      return;
    }
    final poem = loaded.poem;
    final rows = await study.chunksForPoem(poem.poemKey);
    if (!mounted) return;
    if (rows.isEmpty) {
      await _startRecitation();
      return;
    }
    final items = [
      for (final row in rows)
        StudyChunkItem(
          chunkId: row.id,
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
          poemBody: poem.body,
          chunkIndex: row.chunkIndex,
          startToken: row.startToken,
          endToken: row.endToken,
          startLine: row.startLine,
          endLine: row.endLine,
          excerpt: row.excerpt,
          status: StudyChunkStatus.fromValue(row.status),
          wrongWordsCount: row.wrongWordsCount,
          totalWordsCount: row.totalWordsCount,
          lastScore: row.lastScore,
          mistakes: decodeMistakesJson(row.lastMistakesJson),
        ),
    ];
    final firstActionable = items.indexWhere(
      (c) =>
          c.status == StudyChunkStatus.mistake ||
          c.status == StudyChunkStatus.unlearned,
    );
    final startIdx = firstActionable >= 0 ? firstActionable : 0;

    setState(() {
      _chunks = items;
      _chunkIndex = startIdx;
      _enteredPracticeInPlace = true;
      _hasRecitationResult = false;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _resetVoiceTakeState();
      _applyDefaultDisplayForCurrentChunk();
      _beforeContextCount = 0;
      _afterContextCount = 0;
    });
    _player ??= widget.recordingPlayer ?? createRecordingPlayer();
    if (_recitationCubit == null) {
      _initRecitationCubit(target: _targetForChunk(items[startIdx]));
    } else {
      _recitationCubit!.setTarget(_targetForChunk(items[startIdx]));
    }
    unawaited(_loadChunkIntervalPreviews());
  }

  Future<void> _exitInPlacePractice() async {
    _voiceSessionEpoch++;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    if (_isListening) {
      try {
        await _recitationDriver?.stop();
      } on Object catch (_) {}
      _recitationCubit?.stop();
    }
    await _player?.clear();
    if (!mounted) return;
    setState(() {
      _chunks = const <StudyChunkItem>[];
      _chunkIndex = 0;
      _enteredPracticeInPlace = false;
      _submittingGrade = false;
      _lastChunkUndo = null;
      _chunkIntervalDurations = const <fsrs.Rating, Duration>{};
      _resetVoiceTakeState();
      _recitationActive = false;
      _hasRecitationResult = false;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _preExpandedQueueSnapshot = null;
      _displayMode = ChunkDisplayMode.revealed;
      _concealment = 0.0;
    });
    _reloadActivePoemMetadata();
    widget.onStudyChanged?.call();
  }

  void _advanceAfterExpandedRecitation() {
    final current = _currentChunk;
    if (current == null) return;
    final remaining = _chunks
        .where((c) => c.chunkId != current.chunkId)
        .toList();
    if (remaining.isEmpty) return;
    final nextIdx = _chunkIndex.clamp(0, remaining.length - 1);
    _moveToChunk(remaining, nextIdx);
  }

  void _moveToChunk(List<StudyChunkItem> nextChunks, int nextIndex) {
    final next = nextChunks[nextIndex];
    final poemChanged = _currentChunk?.poemKey != next.poemKey;
    setState(() {
      _chunks = nextChunks;
      _chunkIndex = nextIndex;
      _applyDefaultDisplayForCurrentChunk();
      _beforeContextCount = 0;
      _afterContextCount = 0;
      _clearSearchState();
      _resetVoiceTakeState();
      _hasRecitationResult = false;
      _savedRecitationSummary = null;
      _savedRecitationSnapshot = null;
      _savedOverrideRating = null;
      _preExpandedQueueSnapshot = null;
      _submittingGrade = false;
    });
    _recitationCubit?.setTarget(_targetForChunk(next));
    if (poemChanged) {
      final readerCubit = _maybeReadReaderCubit(context);
      if (readerCubit != null) {
        unawaited(
          readerCubit.load(
            next.poemId,
            poemKey: next.poemKey,
            language: next.language,
          ),
        );
      }
    }
    unawaited(_loadChunkIntervalPreviews());
    _syncSessionBusy();
    _syncSessionViewState();
  }

  Future<void> _gradeChunk(fsrs.Rating rating) async {
    final current = _currentChunk;
    final study = _maybeReadStudy(context);
    if (current == null || study == null || _submittingGrade) return;
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    setState(() => _submittingGrade = true);
    _syncSessionBusy();
    await _player?.clear();
    if (_isListening) {
      try {
        await _recitationDriver?.stop();
      } on Object catch (_) {}
      _recitationCubit?.stop();
      if (mounted && _recitationCubit != null) {
        _evaluateSingleChunkTake(current, _recitationCubit!.state);
      }
    }
    try {
      final previousRow = await study.getChunkById(current.chunkId);
      final updated = await study.submitChunkReview(
        chunkId: current.chunkId,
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
              previousIndex: _chunkIndex,
              previousMode: _displayMode,
              previousConcealment: _concealment,
            );
      if (widget.embedded && !_enteredPracticeInPlace) {
        setState(() {
          _lastChunkUndo = undoEntry;
          _submittingGrade = false;
          _resetVoiceTakeState();
        });
        _syncSessionBusy();
        widget.onCompleted?.call();
        return;
      }
      final nextChunks = List<StudyChunkItem>.of(_chunks);
      if (rating == fsrs.Rating.again) {
        nextChunks.add(current.copyFromChunk(updated));
      }
      if (_chunkIndex + 1 < nextChunks.length) {
        _lastChunkUndo = undoEntry;
        _moveToChunk(nextChunks, _chunkIndex + 1);
      } else if (_enteredPracticeInPlace) {
        await _exitInPlacePractice();
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted) {
        setState(() => _submittingGrade = false);
        _syncSessionBusy();
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.reviewSaveFailed)),
        );
      }
    }
  }

  Future<void> _undoLastChunkGrade() async {
    final undo = _lastChunkUndo;
    final study = _maybeReadStudy(context);
    if (undo == null || study == null || _submittingGrade) return;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    setState(() => _submittingGrade = true);
    _syncSessionBusy();
    await _player?.clear();
    if (_isListening) {
      try {
        await _recitationDriver?.stop();
      } on Object catch (_) {}
      _recitationCubit?.stop();
      _audioLevel.value = 0;
    }
    try {
      await study.restoreChunkSnapshot(undo.previousRow);
      if (!mounted) return;
      setState(() {
        _lastChunkUndo = null;
        _chunks = List<StudyChunkItem>.of(undo.previousChunks);
        _chunkIndex = undo.previousIndex.clamp(0, _chunks.length - 1);
        _displayMode = undo.previousMode;
        _concealment = undo.previousConcealment;
        _peekedTokens.clear();
        _clearSearchState();
        _resetVoiceTakeState();
      });
      _recitationCubit?.setTarget(_targetForChunk(_chunks[_chunkIndex]));
      unawaited(_loadChunkIntervalPreviews());
      _syncSessionViewState();
      if (widget.embedded && !_enteredPracticeInPlace) {
        if (widget.onUndone != null) {
          widget.onUndone!(undo.previousRow.id);
        } else {
          widget.onCompleted?.call();
        }
      }
    } finally {
      if (mounted) {
        setState(() => _submittingGrade = false);
        _syncSessionBusy();
      }
    }
  }

  Future<void> _addToStudy(BuildContext context) async {
    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit == null) return;
    final added = await readerCubit.addToStudy();
    if (added && context.mounted) {
      widget.onStudyChanged?.call();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.addedToStudy)));
    }
  }

  void Function(fsrs.Rating) _gradeWholePoem(BuildContext context) {
    return (rating) => unawaited(_submitPoemGrade(context, rating));
  }

  Future<void> _submitPoemGrade(
    BuildContext context,
    fsrs.Rating rating,
  ) async {
    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit == null) return;
    try {
      await readerCubit.grade(rating);
      widget.onStudyChanged?.call();
      if (!context.mounted) return;
      if (widget.onReviewCompleted != null) {
        widget.onReviewCompleted!();
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.reviewSaveFailed)),
        );
      }
    }
  }

  Future<void> _editPoem(BuildContext context, Poem poem) async {
    _stopVoiceIfOpen();
    final result = await Navigator.of(context)
        .push(ImportPoemPage.route(editingPoem: poem));
    if (!context.mounted || result == null) return;
    final updated = result.poem;
    _prepareReloadRestore();
    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit != null) {
      await readerCubit.load(
        updated.id,
        poemKey: updated.poemKey,
        language: updated.language,
      );
    }
    if (!context.mounted) return;
    await _resyncChunksAfterEdit(updated);
    if (!context.mounted) return;
    widget.onPoemChanged?.call();
    widget.onStudyChanged?.call();
  }

  Future<void> _resyncChunksAfterEdit(Poem updatedPoem) async {
    if (_chunks.isEmpty) return;
    final study = _maybeReadStudy(context);
    if (study == null) return;
    await study.syncPoemChunks(
      poemKey: updatedPoem.poemKey,
      poemBody: updatedPoem.body,
    );
    final rows = await study.chunksForPoem(updatedPoem.poemKey);
    if (!mounted) return;
    final current = _currentChunk;
    final refreshedForPoem = [
      for (final row in rows)
        StudyChunkItem(
          chunkId: row.id,
          poemId: updatedPoem.id,
          poemKey: updatedPoem.poemKey,
          poemTitle: updatedPoem.title,
          authorNames: updatedPoem.authorNames,
          language: updatedPoem.language,
          poemBody: updatedPoem.body,
          chunkIndex: row.chunkIndex,
          startToken: row.startToken,
          endToken: row.endToken,
          startLine: row.startLine,
          endLine: row.endLine,
          excerpt: row.excerpt,
          status: StudyChunkStatus.fromValue(row.status),
          wrongWordsCount: row.wrongWordsCount,
          totalWordsCount: row.totalWordsCount,
          lastScore: row.lastScore,
          mistakes: decodeMistakesJson(row.lastMistakesJson),
        ),
    ];
    final byId = {for (final r in refreshedForPoem) r.chunkId: r};
    final byIndex = {for (final r in refreshedForPoem) r.chunkIndex: r};
    final updatedQueue = <StudyChunkItem>[];
    for (final item in _chunks) {
      if (item.poemKey != updatedPoem.poemKey) {
        updatedQueue.add(item);
        continue;
      }
      final match = byId[item.chunkId] ?? byIndex[item.chunkIndex];
      if (match != null) updatedQueue.add(match);
    }
    if (updatedQueue.isEmpty) {
      if (_enteredPracticeInPlace) {
        await _exitInPlacePractice();
      } else if (widget.embedded) {
        widget.onCompleted?.call();
      } else {
        Navigator.of(context).pop(true);
      }
      return;
    }
    final nextIdx = current == null
        ? 0
        : updatedQueue
              .indexWhere(
                (c) =>
                    c.chunkId == current.chunkId ||
                    (c.poemKey == current.poemKey &&
                        c.chunkIndex == current.chunkIndex),
              )
              .clamp(0, updatedQueue.length - 1);
    setState(() {
      _chunks = updatedQueue;
      _chunkIndex = nextIdx;
      _peekedTokens.clear();
      _peekedListeningLines.clear();
    });
    _recitationCubit?.setTarget(_targetForChunk(_chunks[_chunkIndex]));
    unawaited(_loadChunkIntervalPreviews());
  }

  Future<void> _confirmRevertCorpusPoem(
    BuildContext context,
    ReaderLoaded loaded,
  ) async {
    final study = _maybeReadStudy(context);
    final poetry = _maybeReadPoetry(context);
    if (study == null || poetry == null) return;
    final original = await poetry.getOriginalCorpusPoemByKey(
      loaded.poem.poemKey,
      language: loaded.poem.language,
    );
    if (!context.mounted || original == null) return;
    final impact = loaded.isInStudy
        ? await study.previewUserPoemEditImpact(
            poemKey: loaded.poem.poemKey,
            oldBody: loaded.poem.body,
            newBody: original.body,
          )
        : null;
    if (!context.mounted) return;
    final l10n = context.l10n;
    final bodyText = (impact != null && impact.resetStudiedChunks > 0)
        ? l10n.revertProgressWarningBody(
            impact.resetStudiedChunks,
            impact.preservedChunks,
          )
        : l10n.revertWorkBody;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.revertWorkTitle),
        content: Text(bodyText),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('reader-confirm-revert'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.revertToOriginal),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await study.revertCorpusPoemOverride(
      poemKey: loaded.poem.poemKey,
      originalBody: original.body,
      originalTitle: original.title,
      originalAuthorNames: original.authorNames,
      originalLanguage: original.language,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workReverted)));
    _prepareReloadRestore();
    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit != null) {
      await readerCubit.load(
        original.id,
        poemKey: original.poemKey,
        language: original.language,
      );
    }
    if (!context.mounted) return;
    await _resyncChunksAfterEdit(original);
    if (!context.mounted) return;
    widget.onPoemChanged?.call();
    widget.onStudyChanged?.call();
  }

  Future<void> _confirmDeleteCustomPoem(
    BuildContext context,
    Poem poem,
  ) async {
    final study = _maybeReadStudy(context);
    if (study == null) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.deleteWorkTitle),
        content: Text(l10n.deleteWorkBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('reader-confirm-delete'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.deleteWork),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await study.deleteUserPoem(poem.poemKey);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workDeleted)));
    widget.onPoemDeleted?.call();
    widget.onStudyChanged?.call();
    if (!widget.embedded) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _confirmRemoveStudy({required bool entirePoem}) async {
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
    final chunk = _currentChunk;
    if (chunk != null) {
      final study = _maybeReadStudy(context);
      if (study == null) return;
      unawaited(_player?.pause());
      if (_isListening) {
        try {
          await _recitationDriver?.stop();
        } on Object catch (_) {}
        _recitationCubit?.stop();
      }
      if (entirePoem) {
        await study.removePoemFromStudy(chunk.poemKey);
      } else {
        await study.removeChunkFromStudy(chunk.chunkId);
      }
      _dirty = true;
      if (!mounted) return;
      setState(() => _lastChunkUndo = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            entirePoem ? l10n.removedFromStudy : l10n.removedChunkFromStudy,
          ),
        ),
      );
      if (_enteredPracticeInPlace) {
        if (entirePoem) {
          await _exitInPlacePractice();
          return;
        }
        final remaining = _chunks
            .where((c) => c.chunkId != chunk.chunkId)
            .toList();
        if (remaining.isEmpty) {
          await _exitInPlacePractice();
          return;
        }
        _moveToChunk(
          remaining,
          _chunkIndex >= remaining.length ? remaining.length - 1 : _chunkIndex,
        );
        return;
      }
      if (widget.embedded) {
        widget.onCompleted?.call();
        return;
      }
      final remaining = _chunks
          .where(
            (c) => entirePoem
                ? c.poemKey != chunk.poemKey
                : c.chunkId != chunk.chunkId,
          )
          .toList();
      if (remaining.isEmpty) {
        Navigator.of(context).pop(true);
        return;
      }
      _moveToChunk(
        remaining,
        _chunkIndex >= remaining.length ? remaining.length - 1 : _chunkIndex,
      );
      return;
    }

    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit == null) return;
    final removed = await readerCubit.removeFromStudy();
    if (removed && mounted) {
      widget.onStudyChanged?.call();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.removedFromStudy)));
      if (widget.reviewMode) {
        if (widget.onReviewCompleted != null) {
          widget.onReviewCompleted!();
        } else {
          Navigator.of(context).pop(true);
        }
      }
    }
  }

  Future<void> _handleAuthorTap(String authorName, String language) async {
    unawaited(_player?.pause());
    _stopVoiceIfOpen();
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    if (_isListening) {
      try {
        await _recitationDriver?.stop();
      } on Object catch (_) {}
      _recitationCubit?.stop();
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
    final langs = widget.availableLanguages;
    final activeLangs = langs != null && langs.isNotEmpty
        ? langs
        : <String>[language];
    await Navigator.of(context).push(
      AuthorPage.route(
        authorName: authorName,
        activeLanguages: activeLangs,
        speechModelId: widget.speechModelId,
      ),
    );
  }

  Future<void> _returnToSearch() async {
    if (_returningToSearch) return;
    _returningToSearch = true;
    unawaited(_player?.pause());
    if (_isListening) {
      try {
        await _recitationDriver?.stop();
      } on Object catch (_) {}
    }
    final query = (_recitationCubit?.state.hypothesis.isNotEmpty ?? false)
        ? _recitationCubit!.state.hypothesis
        : ((_recitationCubit?.state.completed.isNotEmpty ?? false)
              ? ''
              : (widget.handoff?.initialQuery ?? ''));
    _recitationCubit?.stop();
    _syncSessionBusy();
    if (!mounted) return;
    widget.onBackToSearch?.call(query);
    if (!widget.embedded) {
      Navigator.of(context).pop(false);
    }
  }

  void _togglePeekLine(int poemId, int lineIndex) {
    unawaited(HapticFeedback.selectionClick());
    final next = _peekedPoemId == poemId
        ? Set<int>.of(_peekedListeningLines)
        : <int>{};
    if (!next.add(lineIndex)) {
      next.remove(lineIndex);
    }
    setState(() {
      _peekedPoemId = poemId;
      _peekedListeningLines
        ..clear()
        ..addAll(next);
    });
  }

  @override
  void dispose() {
    _voiceSessionEpoch++;
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _detachManagedDownload();
    final key = _activePoemKey;
    if (key != null && (_currentScrollOffset - _lastSavedOffset).abs() >= 4) {
      unawaited(
        _prefsCubit?.saveReaderScrollOffset(key, _currentScrollOffset),
      );
    }
    _webSession?.setBusy(_busyReason, busy: false);
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    widget.sessionController?.detach();
    _audioLevel.removeListener(_mirrorAudioLevel);
    _audioLevel.dispose();
    _voice?.dispose();
    _searchFocusNode.dispose();
    _searchController.dispose();
    _scrollController
      ..removeListener(_handleScrollOffset)
      ..dispose();
    final driver = _recitationDriver;
    if (driver != null) {
      driver
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(driver.dispose());
    }
    final sub = _recitationSub;
    if (sub != null) unawaited(sub.cancel());
    final cubit = _recitationCubit;
    if (cubit != null) unawaited(cubit.close());
    final player = _player;
    if (player != null) unawaited(player.dispose());
    super.dispose();
  }

  Future<void> _showTypographySheet(BuildContext context) async {
    final prefsCubit = _maybeReadPrefs(context);
    if (prefsCubit == null) return;
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => BlocProvider.value(
        value: prefsCubit,
        child: BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
          builder: (ctx, prefsState) {
            final theme = Theme.of(ctx);
            final scheme = theme.colorScheme;
            return SingleChildScrollView(
              key: const ValueKey('reader-typography-sheet'),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.readingAppearance,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.readingFontSize,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Text(
                        '${prefsState.poemFontSize.round()} pt',
                        style: theme.textTheme.labelLarge,
                      ),
                    ],
                  ),
                  Slider(
                    key: const ValueKey('reader-font-size-slider'),
                    min: MnemeTypography.minPoemFontSize,
                    max: MnemeTypography.maxPoemFontSize,
                    divisions:
                        (MnemeTypography.maxPoemFontSize -
                                MnemeTypography.minPoemFontSize)
                            .round(),
                    value: prefsState.poemFontSize,
                    onChanged: (value) =>
                        unawaited(prefsCubit.setPoemFontSize(value)),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.appearance,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<ThemeMode>(
                    key: const ValueKey('reader-theme-mode'),
                    segments: [
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.system,
                        label: Text(l10n.themeSystem),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.light,
                        label: Text(l10n.themeLight),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.dark,
                        label: Text(l10n.themeDark),
                      ),
                    ],
                    selected: {prefsState.themeMode},
                    onSelectionChanged: (selection) =>
                        unawaited(prefsCubit.setThemeMode(selection.first)),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.themeStyle,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ThemeStylePicker(
                    selected: prefsState.themeStyle,
                    onChanged: (style) =>
                        unawaited(prefsCubit.setThemeStyle(style)),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasQuery = _effectiveQuery.isNotEmpty;
    final countText = _matches.isEmpty
        ? '0/0'
        : '${_activeMatchIndex + 1}/${_matches.length}';
    final isChunkMode = _currentChunk != null;
    final searchKey = ValueKey(
      isChunkMode ? 'chunk-search-input' : 'reader-search-input',
    );
    final voiceKey = ValueKey(
      isChunkMode ? 'chunk-voice-search-button' : 'reader-voice-search-button',
    );
    final countKey = ValueKey(
      isChunkMode ? 'chunk-search-count' : 'reader-search-count',
    );
    final prevKey = ValueKey(
      isChunkMode ? 'chunk-search-prev' : 'reader-search-prev',
    );
    final nextKey = ValueKey(
      isChunkMode ? 'chunk-search-next' : 'reader-search-next',
    );
    final clearKey = ValueKey(
      isChunkMode ? 'chunk-search-clear' : 'reader-search-clear',
    );

    Widget clearButton() => IconButton(
      key: clearKey,
      style: _searchBarActionStyle,
      tooltip: l10n.clearSearch,
      icon: const Icon(Icons.close, size: 20),
      onPressed: () {
        if (_recitationActive && !_isStandaloneRecitation && !isChunkMode) {
          unawaited(_dismissRecitationResult());
          _clearSearchQuery();
          return;
        }
        final voice = _voice;
        if (voice != null && voice.isOpen) {
          unawaited(voice.cancel(clearTranscript: true));
          return;
        }
        _clearSearchQuery();
      },
    );

    List<Widget> queryControls({required bool showClear}) => [
      if (hasQuery) ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            countText,
            key: countKey,
            style: theme.textTheme.labelMedium?.copyWith(
              color: _matches.isEmpty ? scheme.error : scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        IconButton(
          key: prevKey,
          style: _searchBarActionStyle,
          tooltip: l10n.previousMatch,
          icon: const Icon(Icons.keyboard_arrow_up, size: 20),
          onPressed: _matches.length > 1 ? _previousMatch : null,
        ),
        IconButton(
          key: nextKey,
          style: _searchBarActionStyle,
          tooltip: l10n.nextMatch,
          icon: const Icon(Icons.keyboard_arrow_down, size: 20),
          onPressed: _matches.length > 1 ? _nextMatch : null,
        ),
        if (showClear) clearButton(),
      ],
    ];

    void onSubmitted(String _) {
      _nextMatch();
      _searchFocusNode.requestFocus();
    }

    // Direct recitation engine mode (chunk review, whole-poem review, or
    // active recitation escalated from reading).
    if (isChunkMode || widget.reviewMode || _recitationActive) {
      final isBusy = _finalizing || _prepareProgress != null;
      final voiceState = isBusy
          ? VoiceButtonVisualState.busy
          : _isListening
          ? VoiceButtonVisualState.listening
          : VoiceButtonVisualState.idle;
      return VoiceSearchBar(
        key: searchKey,
        controller: _searchController,
        focusNode: _searchFocusNode,
        hintText: l10n.searchOrReciteHint,
        voiceState: voiceState,
        isFinalizing: _finalizing,
        audioLevel: _isListening ? _audioLevel : null,
        voiceButtonKey: voiceKey,
        onVoicePressed: _finalizing
            ? null
            : _isListening
            ? () => unawaited(_stopRecitation())
            : _prepareProgress != null
            ? () => unawaited(_cancelRecitation())
            : () => unawaited(_startRecitation()),
        onVoiceCancel: _isListening
            ? () => unawaited(_cancelRecitation())
            : null,
        onChanged: _onSearchChanged,
        onSubmitted: onSubmitted,
        trailing: queryControls(showClear: !_isListening),
      );
    }

    final voice = _voice;
    if (voice == null) {
      return VoiceSearchBar(
        key: searchKey,
        controller: _searchController,
        focusNode: _searchFocusNode,
        hintText: l10n.searchOrReciteHint,
        showVoiceButton: false,
        onChanged: _onSearchChanged,
        onSubmitted: onSubmitted,
        trailing: queryControls(showClear: true),
      );
    }

    return ListenableBuilder(
      listenable: voice,
      builder: (context, _) {
        final voiceState = switch (voice.phase) {
          VoiceSearchPhase.listening => VoiceButtonVisualState.listening,
          VoiceSearchPhase.preparing ||
          VoiceSearchPhase.downloading => VoiceButtonVisualState.busy,
          VoiceSearchPhase.idle ||
          VoiceSearchPhase.error => VoiceButtonVisualState.idle,
        };
        final isListening = voiceState == VoiceButtonVisualState.listening;
        return VoiceSearchBar(
          key: searchKey,
          controller: _searchController,
          focusNode: _searchFocusNode,
          hintText: l10n.searchOrReciteHint,
          voiceState: voiceState,
          audioLevel: voice.audioLevel,
          silenceProgress: voice.silenceProgress,
          voiceButtonKey: voiceKey,
          onVoicePressed: () => unawaited(_toggleVoiceSearch()),
          onVoiceCancel: isListening
              ? () => unawaited(voice.cancel(clearTranscript: true))
              : null,
          onChanged: _onSearchChanged,
          onSubmitted: onSubmitted,
          trailing: queryControls(showClear: !isListening),
        );
      },
    );
  }

  Widget? _buildVoiceDock(BuildContext context) {
    final l10n = context.l10n;
    if (_currentChunk != null || widget.reviewMode || _recitationActive) {
      if (_isStandaloneRecitation) return null;
      final VoiceSearchPhase dockPhase;
      if (_prepareProgress != null) {
        dockPhase =
            _prepareProgress!.stage == TranscribePrepareStage.downloading
            ? VoiceSearchPhase.downloading
            : VoiceSearchPhase.preparing;
      } else if (_isListening || _finalizing) {
        dockPhase = VoiceSearchPhase.listening;
      } else if (_recitationError != null) {
        dockPhase = VoiceSearchPhase.error;
      } else {
        dockPhase = VoiceSearchPhase.idle;
      }
      final statusLabel = switch (dockPhase) {
        VoiceSearchPhase.listening =>
          _finalizing ? l10n.transcribing : l10n.listening,
        VoiceSearchPhase.error => _recitationError ?? '',
        _ =>
          _prepareProgress != null
              ? formatPrepareLabel(l10n, _prepareProgress!)
              : l10n.preparingSpeechModel,
      };
      return VoiceDockPanel(
        isOpen:
            dockPhase == VoiceSearchPhase.downloading ||
            dockPhase == VoiceSearchPhase.preparing ||
            dockPhase == VoiceSearchPhase.error,
        phase: dockPhase,
        statusLabel: statusLabel,
        prepareProgress: _prepareProgress,
        isPermissionDenied: _permissionDenied,
        platform: widget.platform,
        onCancel: () => unawaited(_cancelRecitation()),
        onRetry: () => unawaited(_startRecitation()),
      );
    }

    final voice = _voice;
    if (voice == null) return null;
    final lang =
        _activePoemLanguage ?? _prefsCubit?.state.lastVoiceLanguage ?? 'en';
    String? resolveModel(String selectedLang) => resolveSpeechModelForVoice(
      context,
      language: selectedLang,
      overrideModelId: selectedLang == lang ? widget.speechModelId : null,
    );
    return VoiceSearchDock(
      controller: voice,
      onCancel: () => unawaited(voice.cancel()),
      onRetry: () => unawaited(
        voice.retry(confirmDownload: _confirmVoiceModelDownload),
      ),
      modelIdResolver: resolveModel,
      onLanguageSelected: (selectedLang) => unawaited(
        voice.switchLanguage(
          selectedLang,
          modelId: resolveModel(selectedLang),
          confirmDownload: _confirmVoiceModelDownload,
        ),
      ),
    );
  }

  double _measureActionWidth(BuildContext context, String label) {
    final style = Theme.of(context).textTheme.labelLarge;
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width + 58;
  }

  Widget _buildStudyAction(
    BuildContext context,
    ReaderLoaded loaded, {
    required bool compact,
  }) {
    final l10n = context.l10n;
    if (loaded.isInStudy) {
      if (compact) {
        return IconButton.filledTonal(
          key: const ValueKey('reader-practice-button'),
          tooltip: l10n.practice,
          onPressed: () => unawaited(_practiceInPlace(loaded)),
          icon: const Icon(Icons.school_outlined, size: 20),
        );
      }
      return FilledButton.tonalIcon(
        key: const ValueKey('reader-practice-button'),
        style: _headerTonalActionStyle,
        onPressed: () => unawaited(_practiceInPlace(loaded)),
        icon: const Icon(Icons.school_outlined, size: 18),
        label: Text(l10n.practice, maxLines: 1, softWrap: false),
      );
    }
    if (compact) {
      return IconButton(
        key: const ValueKey('reader-study-button'),
        tooltip: l10n.addToStudy,
        onPressed: () => unawaited(_addToStudy(context)),
        icon: const Icon(Icons.bookmark_add_outlined),
      );
    }
    return OutlinedButton.icon(
      key: const ValueKey('reader-study-button'),
      style: _headerOutlinedActionStyle,
      onPressed: () => unawaited(_addToStudy(context)),
      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
      label: Text(l10n.addToStudy, maxLines: 1, softWrap: false),
    );
  }

  Widget _buildAppBarStudyAction(
    BuildContext context,
    ReaderLoaded loaded, {
    required double availableWidth,
    required bool hasTypography,
    required bool showOverflow,
  }) {
    final leadingWidth =
        (ModalRoute.of(context)?.impliesAppBarDismissal ?? false) ? 56.0 : 16.0;
    final trailingWidth =
        (hasTypography ? 48.0 : 0.0) + (showOverflow ? 48.0 : 0.0);
    final label = loaded.isInStudy
        ? context.l10n.practice
        : context.l10n.addToStudy;
    final needed = _measureActionWidth(context, label);

    Widget buildFor({required bool hasDownloads}) {
      final budget =
          availableWidth -
          leadingWidth -
          trailingWidth -
          (hasDownloads ? 48.0 : 0.0) -
          24.0;
      final compact = needed > budget;
      return Padding(
        padding: EdgeInsets.only(right: compact ? 0 : 4),
        child: _buildStudyAction(context, loaded, compact: compact),
      );
    }

    final manager = maybeReadDownloadManager(context);
    if (manager == null) return buildFor(hasDownloads: false);
    return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
      bloc: manager,
      buildWhen: (prev, curr) => prev.hasVisibleTasks != curr.hasVisibleTasks,
      builder: (context, state) =>
          buildFor(hasDownloads: state.hasVisibleTasks),
    );
  }

  Widget _buildOverflowMenu(
    BuildContext context, {
    required ReaderLoaded? loaded,
    required StudyChunkItem? chunk,
    required bool hasStudy,
  }) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final poem = loaded?.poem;
    final isCustom = poem != null && isUserPoemKey(poem.poemKey);
    final canEdit = poem != null && (isCustom || hasStudy);
    final canRevert = loaded != null && loaded.isEditedCorpus && hasStudy;
    final canRemoveChunk = chunk != null && hasStudy;
    final canRemovePoem =
        (loaded != null && loaded.isInStudy) || canRemoveChunk;
    final menuKey = chunk != null
        ? const ValueKey('chunk-review-overflow-menu')
        : const ValueKey('reader-overflow-menu');

    return PopupMenuButton<String>(
      key: menuKey,
      tooltip: l10n.moreOptions,
      onSelected: (value) {
        if (value == 'edit' && poem != null) {
          unawaited(_editPoem(context, poem));
        } else if (value == 'revert' && loaded != null) {
          unawaited(_confirmRevertCorpusPoem(context, loaded));
        } else if (value == 'delete' && poem != null) {
          unawaited(_confirmDeleteCustomPoem(context, poem));
        } else if (value == 'remove_chunk') {
          unawaited(_confirmRemoveStudy(entirePoem: false));
        } else if (value == 'remove_poem') {
          unawaited(_confirmRemoveStudy(entirePoem: true));
        }
      },
      itemBuilder: (context) => [
        if (canEdit)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-edit'),
            value: 'edit',
            child: Row(
              children: [
                const Icon(Icons.edit_outlined),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.editWork)),
              ],
            ),
          ),
        if (canRevert)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-revert'),
            value: 'revert',
            child: Row(
              children: [
                const Icon(Icons.restore),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.revertToOriginal)),
              ],
            ),
          ),
        if (canRemoveChunk)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-remove-chunk'),
            value: 'remove_chunk',
            child: Row(
              children: [
                Icon(Icons.delete_outline, color: scheme.error),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.removeChunkFromStudy)),
              ],
            ),
          ),
        if (canRemovePoem)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-remove-study'),
            value: 'remove_poem',
            child: Row(
              children: [
                Icon(Icons.bookmark_remove_outlined, color: scheme.error),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    chunk != null
                        ? l10n.removePoemFromStudy
                        : l10n.removeFromStudy,
                  ),
                ),
              ],
            ),
          ),
        if (isCustom)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-delete'),
            value: 'delete',
            child: Row(
              children: [
                Icon(Icons.delete_outline, color: scheme.error),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.deleteWork)),
              ],
            ),
          ),
      ],
    );
  }

  List<WordFeedback> _localFeedback(
    List<WordFeedback> feedback,
    int startToken,
  ) {
    return [
      for (final word in feedback)
        if (word.tokenIndex >= startToken)
          (
            tokenIndex: word.tokenIndex - startToken,
            verdict: word.verdict,
            heard: word.heard,
          ),
    ];
  }

  List<PoemTextMatch> _sliceMatches(
    List<PoemTextMatch> all,
    int rangeStart,
    int rangeEnd,
  ) {
    return [
      for (final m in all)
        if (m.start >= rangeStart && m.end <= rangeEnd)
          PoemTextMatch(start: m.start - rangeStart, end: m.end - rangeStart),
    ];
  }

  int _activeIndexInSlice(
    List<PoemTextMatch> all,
    int rangeStart,
    int rangeEnd,
  ) {
    if (_matches.isEmpty || _activeMatchIndex >= all.length) return -1;
    final active = all[_activeMatchIndex];
    if (active.start < rangeStart || active.end > rangeEnd) return -1;
    var local = 0;
    for (var i = 0; i < _activeMatchIndex; i++) {
      if (all[i].start >= rangeStart && all[i].end <= rangeEnd) local++;
    }
    return local;
  }

  Widget _buildChunkReviewBody(
    BuildContext context, {
    required StudyChunkItem item,
    required ReaderLoaded? loaded,
    required RecitationState recState,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final fullPoem = loaded?.poem;
    final normalizedPoem = _normalizedFor(item.poemBody);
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
    final query = _effectiveQuery;
    final hasSearch = query.isNotEmpty;
    final showFullPoem =
        _displayMode != ChunkDisplayMode.hidden ||
        hasSearch ||
        _expandedVoicePastChunk;

    final bodyStyle = MnemeTypography.poemStyle(context);
    final seed = chunkConcealmentSeed(item.chunkId, item.startToken);
    final liveFeedback = recState.located == null
        ? null
        : _localFeedback(recState.feedback, item.startToken);
    final chunkStartChar = item.startToken < normalizedPoem.tokens.length
        ? normalizedPoem.tokens[item.startToken].start
        : 0;
    final chunkEndChar = (chunkStartChar + chunkText.length).clamp(
      chunkStartChar,
      item.poemBody.length,
    );
    final beforeFullText = item.poemBody
        .substring(0, chunkStartChar)
        .trimRight();
    final afterFullText = item.poemBody.substring(chunkEndChar).trimLeft();
    final afterStartChar = item.poemBody.length - afterFullText.length;

    final effectiveMode = hasSearch && _displayMode == ChunkDisplayMode.hidden
        ? ChunkDisplayMode.revealed
        : _displayMode;

    final Widget chunkBody;
    if (_expandedVoicePastChunk) {
      final tailNorm = _normalizedTailFrom(normalizedPoem, item.startToken);
      chunkBody = RecitationPoemText(
        normalizedText: tailNorm,
        feedback: liveFeedback ?? const <WordFeedback>[],
        hidePending: _isListening,
        deferTrailingError: _isListening || _finalizing,
        peekedLines: _peekedPoemId == item.poemId
            ? _peekedListeningLines
            : const <int>{},
        onTogglePeekLine: _isListening
            ? (lineIndex) => _togglePeekLine(item.poemId, lineIndex)
            : null,
        frontierKey: _frontierKey,
        searchMatches: _sliceMatches(
          _matches,
          chunkStartChar,
          item.poemBody.length,
        ),
        activeSearchMatchIndex: _activeIndexInSlice(
          _matches,
          chunkStartChar,
          item.poemBody.length,
        ),
      );
    } else if (_isListening && effectiveMode == ChunkDisplayMode.hidden) {
      chunkBody = RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: liveFeedback ?? const <WordFeedback>[],
        hidePending: true,
        deferTrailingError: true,
        peekedLines: _peekedPoemId == item.poemId
            ? _peekedListeningLines
            : const <int>{},
        onTogglePeekLine: (lineIndex) =>
            _togglePeekLine(item.poemId, lineIndex),
        searchMatches: _sliceMatches(_matches, chunkStartChar, chunkEndChar),
        activeSearchMatchIndex: _activeIndexInSlice(
          _matches,
          chunkStartChar,
          chunkEndChar,
        ),
      );
    } else if (_isListening && liveFeedback != null) {
      chunkBody = RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: liveFeedback,
        deferTrailingError: true,
        searchMatches: _sliceMatches(_matches, chunkStartChar, chunkEndChar),
        activeSearchMatchIndex: _activeIndexInSlice(
          _matches,
          chunkStartChar,
          chunkEndChar,
        ),
      );
    } else {
      chunkBody = switch (effectiveMode) {
        ChunkDisplayMode.hidden => ConcealablePoemText(
          normalized: normalizedChunk,
          fraction: _concealment,
          seed: seed,
          peekedTokens: _peekedTokens,
          onTogglePeek: (tokenIndex) {
            setState(() {
              if (!_peekedTokens.add(tokenIndex)) {
                _peekedTokens.remove(tokenIndex);
              }
            });
          },
          style: bodyStyle,
        ),
        ChunkDisplayMode.mistakes => RecitationPoemText(
          normalizedText: normalizedChunk,
          feedback: buildChunkMistakeFeedback(
            startToken: item.startToken,
            endToken: item.endToken,
            mistakes: activeMistakes,
          ),
          searchMatches: _sliceMatches(_matches, chunkStartChar, chunkEndChar),
          activeSearchMatchIndex: _activeIndexInSlice(
            _matches,
            chunkStartChar,
            chunkEndChar,
          ),
        ),
        ChunkDisplayMode.revealed => HighlightedPoemText(
          text: chunkText,
          textKey: const ValueKey('chunk-revealed-text'),
          matches: _sliceMatches(_matches, chunkStartChar, chunkEndChar),
          activeMatchIndex: _activeIndexInSlice(
            _matches,
            chunkStartChar,
            chunkEndChar,
          ),
          style: bodyStyle,
        ),
      };
    }

    final beforeCollapsedText = contextWindow.beforeStanzas.join('\n\n');
    final afterCollapsedText = contextWindow.afterStanzas.join('\n\n');

    final headerBadges = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        Chip(
          visualDensity: VisualDensity.compact,
          label: Text(l10n.linesRange(item.startLine + 1, item.endLine + 1)),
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
              '${l10n.mistakesCount(item.wrongWordsCount)} · '
              '${(item.lastScore * 100).round()}%',
            ),
          )
        else if (item.status == StudyChunkStatus.unlearned)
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
    );

    final showSavedBanner =
        _expandedVoicePastChunk && _savedRecitationSummary != null;
    final hasMoreQueueChunks = _chunks.length > 1;

    return ListView(
      controller: _scrollController,
      padding: const EdgeInsets.all(20),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.embedded || _enteredPracticeInPlace) ...[
                  Text(
                    l10n.chunkReviewTitle(_chunkIndex + 1, _chunks.length),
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
                        unawaited(_handleAuthorTap(author, item.language)),
                    style: theme.textTheme.titleMedium,
                    keyPrefix: 'chunk-author-link',
                  ),
                ],
                const SizedBox(height: 12),
                headerBadges,
                if (showSavedBanner) ...[
                  const SizedBox(height: 12),
                  StudySavedBanner(
                    summary: _savedRecitationSummary!,
                    selectedOverrideRating: _savedOverrideRating,
                    onOverrideRating: _savedRecitationSnapshot != null
                        ? (r) => unawaited(_overrideSavedRating(r))
                        : null,
                    onUndo: _savedRecitationSnapshot != null
                        ? () => unawaited(_undoSavedRecitation())
                        : null,
                    onNextChunk: hasMoreQueueChunks
                        ? _advanceAfterExpandedRecitation
                        : null,
                    onDismiss: () => unawaited(_dismissRecitationResult()),
                  ),
                ] else if (_hasPendingVoiceTake) ...[
                  const SizedBox(height: 12),
                  ChunkVoiceResultBanner(
                    score: _pendingVoiceScore ?? 0,
                    mistakesCount: activeMistakes.length,
                    suggestedRating: _suggestedRating,
                    onDiscard: () => unawaited(_discardVoiceTake()),
                  ),
                ],
                const SizedBox(height: 16),
                PoemDisplayModeBar(
                  mode: _displayMode,
                  showHiddenOption: !_expandedVoicePastChunk,
                  showMarkupOption: hasMistakes || _expandedVoicePastChunk,
                  markupLabel: _expandedVoicePastChunk
                      ? l10n.displayModeMarkup
                      : l10n.showMistakes,
                  cleanLabel: _expandedVoicePastChunk
                      ? l10n.displayModeCleanText
                      : l10n.showText,
                  concealment: _concealment,
                  isListening: _isListening,
                  onModeChanged: (next) {
                    setState(() {
                      _displayMode = next;
                      _peekedTokens.clear();
                      _peekedListeningLines.clear();
                      if (next == ChunkDisplayMode.hidden) {
                        _concealment = 1.0;
                      } else if (next == ChunkDisplayMode.revealed) {
                        _concealment = 0.0;
                      }
                    });
                    if (next != ChunkDisplayMode.hidden) {
                      _scheduleScrollToActiveChunk();
                    }
                    _syncSessionViewState();
                  },
                  onConcealmentChanged: (value) {
                    setState(() {
                      _concealment = value;
                      _peekedTokens.clear();
                      _peekedListeningLines.clear();
                      _displayMode = value == 0
                          ? ChunkDisplayMode.revealed
                          : ChunkDisplayMode.hidden;
                    });
                    _syncSessionViewState();
                  },
                ),
                const SizedBox(height: 12),
                if (showFullPoem) ...[
                  Column(
                    key: _bodyKey,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (beforeFullText.isNotEmpty) ...[
                        HighlightedPoemText(
                          text: beforeFullText,
                          textKey: const ValueKey('chunk-full-before-text'),
                          matches: _sliceMatches(
                            _matches,
                            0,
                            beforeFullText.length,
                          ),
                          activeMatchIndex: _activeIndexInSlice(
                            _matches,
                            0,
                            beforeFullText.length,
                          ),
                          style: bodyStyle.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      Container(
                        key: _activeChunkKey,
                        decoration: BoxDecoration(
                          color: _expandedVoicePastChunk
                              ? Colors.transparent
                              : scheme.surfaceContainerLow,
                          border: _expandedVoicePastChunk
                              ? null
                              : Border(
                                  left: BorderSide(
                                    color: scheme.primary,
                                    width: 3,
                                  ),
                                ),
                        ),
                        padding: _expandedVoicePastChunk
                            ? EdgeInsets.zero
                            : const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: SelectionArea(
                          child:
                              _expandedVoicePastChunk &&
                                  _displayMode == ChunkDisplayMode.revealed
                              ? HighlightedPoemText(
                                  text: item.poemBody.substring(chunkStartChar),
                                  textKey: const ValueKey(
                                    'chunk-revealed-text',
                                  ),
                                  matches: _sliceMatches(
                                    _matches,
                                    chunkStartChar,
                                    item.poemBody.length,
                                  ),
                                  activeMatchIndex: _activeIndexInSlice(
                                    _matches,
                                    chunkStartChar,
                                    item.poemBody.length,
                                  ),
                                  style: bodyStyle,
                                )
                              : chunkBody,
                        ),
                      ),
                      if (!_expandedVoicePastChunk &&
                          afterFullText.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        HighlightedPoemText(
                          text: afterFullText,
                          textKey: const ValueKey('chunk-full-after-text'),
                          matches: _sliceMatches(
                            _matches,
                            afterStartChar,
                            item.poemBody.length,
                          ),
                          activeMatchIndex: _activeIndexInSlice(
                            _matches,
                            afterStartChar,
                            item.poemBody.length,
                          ),
                          style: bodyStyle.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ] else
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (contextWindow.totalBefore > 0) ...[
                          ChunkContextControlBar(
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
                              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                              child: Text(
                                beforeCollapsedText,
                                key: const ValueKey(
                                  'chunk-context-before-text',
                                ),
                                style: bodyStyle.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          Divider(height: 1, color: scheme.outlineVariant),
                        ],
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: chunkBody,
                        ),
                        if (contextWindow.totalAfter > 0) ...[
                          Divider(height: 1, color: scheme.outlineVariant),
                          if (contextWindow.afterStanzas.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                              child: Text(
                                afterCollapsedText,
                                key: const ValueKey('chunk-context-after-text'),
                                style: bodyStyle.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ChunkContextControlBar(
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
                if (_displayMode == ChunkDisplayMode.mistakes ||
                    (_isListening && recState.located != null)) ...[
                  const SizedBox(height: 8),
                  Text(
                    _expandedVoicePastChunk
                        ? l10n.recitationLegend
                        : l10n.studyLegend,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (!_isListening &&
                    _prepareProgress == null &&
                    !_finalizing &&
                    _player != null)
                  ValueListenableBuilder<RecordingPlaybackState>(
                    valueListenable: _player!.state,
                    builder: (context, playbackState, _) {
                      if (!playbackState.hasRecording) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: RecitationPlaybackBar(player: _player!),
                      );
                    },
                  ),
                if (showFullPoem && fullPoem != null)
                  _buildSourceSection(context, fullPoem, loaded?.userSourceUrl),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildReadingOrRecitationBody(
    BuildContext context, {
    required ReaderState? readerState,
    required ReaderLoaded? loaded,
    required RecitationState recState,
    required Widget? typographyButton,
    required bool showOverflow,
    required bool hasStudy,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bodyStyle = MnemeTypography.poemStyle(context);
    final showInlineNextPoem =
        widget.sessionController != null &&
        _isFreeRecitation &&
        recState.located != null &&
        _isListening &&
        !_finalizing &&
        _prepareProgress == null;
    final showBackToSearch =
        _isStandaloneRecitation &&
        widget.escalatedFromSearch &&
        widget.onBackToSearch != null;

    // Free recitation before a poem is located (or standalone target before
    // ReaderCubit finishes).
    if (_isStandaloneRecitation && (loaded == null || _isFreeRecitation)) {
      final located = recState.located;
      final showLocatedActions =
          _isFreeRecitation && located != null && loaded != null;
      return ListView(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(
          widget.embedded ? 16 : 24,
          widget.embedded ? 8 : 24,
          widget.embedded ? 16 : 24,
          24,
        ),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.embedded &&
                      (showBackToSearch ||
                          showInlineNextPoem ||
                          showLocatedActions))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (showBackToSearch)
                                  TextButton.icon(
                                    key: const ValueKey(
                                      'recitation-back-to-search',
                                    ),
                                    onPressed: () =>
                                        unawaited(_returnToSearch()),
                                    icon: const Icon(
                                      Icons.arrow_back,
                                      size: 18,
                                    ),
                                    label: Text(l10n.backToSearchResults),
                                  ),
                                if (showInlineNextPoem)
                                  OutlinedButton.icon(
                                    key: const ValueKey(
                                      'recitation-next-poem',
                                    ),
                                    onPressed: _nextPoem,
                                    icon: const Icon(Icons.skip_next, size: 18),
                                    label: Text(l10n.nextPoem),
                                  ),
                              ],
                            ),
                          ),
                          if (showLocatedActions) ...[
                            _buildStudyAction(context, loaded, compact: true),
                            if (typographyButton != null) ...[
                              const SizedBox(width: 4),
                              typographyButton,
                            ],
                            if (showOverflow)
                              _buildOverflowMenu(
                                context,
                                loaded: loaded,
                                chunk: null,
                                hasStudy: hasStudy,
                              ),
                          ],
                        ],
                      ),
                    ),
                  if (_isFreeRecitation && _recitationLanguage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: VoiceFtsIndexHint(
                        key: ValueKey(
                          'recitation-fts-hint-$_recitationLanguage',
                        ),
                        language: _recitationLanguage!,
                      ),
                    ),
                  if (_savedRecitationSummary != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: StudySavedBanner(
                        summary: _savedRecitationSummary!,
                        savedPoemsCount: _savedPoemsCount,
                        selectedOverrideRating: _savedOverrideRating,
                        onOverrideRating:
                            _savedRecitationSnapshot != null &&
                                _savedPoemsCount <= 1
                            ? (r) => unawaited(_overrideSavedRating(r))
                            : null,
                        onUndo:
                            _savedRecitationSnapshot != null &&
                                _savedPoemsCount <= 1
                            ? () => unawaited(_undoSavedRecitation())
                            : null,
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
                            key: ValueKey(
                              'recitation-located-${located.poemId}',
                            ),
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
                                  onAuthorTap: (author) => unawaited(
                                    _handleAuthorTap(author, located.language),
                                  ),
                                  style: theme.textTheme.titleMedium,
                                  keyPrefix: 'recitation-located-author-link',
                                ),
                              ],
                              const SizedBox(height: 12),
                              RecitationFeedbackSummary(
                                score: recState.score,
                                feedback: recState.feedback,
                                deferTrailingError: _isListening || _finalizing,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                l10n.recitationLegend,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: RecitationPoemText(
                                    normalizedText: located.normalizedText,
                                    feedback: recState.feedback,
                                    hidePending: _isListening,
                                    deferTrailingError:
                                        _isListening || _finalizing,
                                    peekedLines: _peekedPoemId == located.poemId
                                        ? _peekedListeningLines
                                        : const <int>{},
                                    onTogglePeekLine: _isListening
                                        ? (lineIndex) => _togglePeekLine(
                                            located.poemId,
                                            lineIndex,
                                          )
                                        : null,
                                    frontierKey: _frontierKey,
                                  ),
                                ),
                              ),
                              if (loaded != null)
                                _buildSourceSection(
                                  context,
                                  loaded.poem,
                                  loaded.userSourceUrl,
                                ),
                            ],
                          )
                        : recState.hypothesis.isNotEmpty
                        ? Text(
                            recState.hypothesis,
                            key: const ValueKey('recitation-hypothesis'),
                            style: bodyStyle.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        : widget.recitationTarget != null
                        ? Column(
                            key: ValueKey(
                              'recitation-target-'
                              '${widget.recitationTarget!.poemId}',
                            ),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                widget.recitationTarget!.poemTitle,
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (widget
                                  .recitationTarget!
                                  .poemAuthorNames
                                  .isNotEmpty) ...[
                                const SizedBox(height: 4),
                                AuthorLinks(
                                  authorNames:
                                      widget.recitationTarget!.poemAuthorNames,
                                  onAuthorTap: (author) => unawaited(
                                    _handleAuthorTap(
                                      author,
                                      widget.recitationTarget!.language,
                                    ),
                                  ),
                                  style: theme.textTheme.titleMedium,
                                  keyPrefix: 'recitation-target-author-link',
                                ),
                              ],
                            ],
                          )
                        : recState.completed.isNotEmpty
                        ? (_isListening
                              ? const NextPoemListeningPrompt(
                                  key: ValueKey('recitation-next-poem-prompt'),
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey('recitation-empty'),
                                ))
                        : RecitationListeningPrompt(
                            key: const ValueKey('recitation-prompt'),
                            isListening: _isListening,
                          ),
                  ),
                  if (recState.completed.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    CompletedRecitationsSection(
                      completed: recState.completed,
                      expandLatest: located == null && !_isListening,
                      onAuthorTap: (author) => unawaited(
                        _handleAuthorTap(
                          author,
                          _recitationLanguage ?? 'en',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      );
    }

    if (readerState == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return switch (readerState) {
      ReaderInitial() ||
      ReaderLoading() => const Center(child: CircularProgressIndicator()),
      ReaderDownloading(:final poem) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  poem.title,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                _buildAuthorAndYearWrap(
                  context,
                  poem: poem,
                  trailing: const [],
                ),
                if (poem.firstLine != null &&
                    poem.firstLine!.trim().isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text(
                    poem.firstLine!.trim(),
                    style: bodyStyle.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 20),
                DownloadProgressBar(
                  key: const ValueKey('reader-downloading-progress'),
                  label: l10n.downloadingPoemText,
                  compact: true,
                ),
              ],
            ),
          ),
        ),
      ),
      ReaderMissing() => Center(child: Text(l10n.poemNotFound)),
      ReaderError(:final message) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 36, color: scheme.error),
              const SizedBox(height: 12),
              Text(
                formatKnownDownloadError(l10n, message) ?? message,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                key: const ValueKey('reader-retry-button'),
                onPressed: () =>
                    unawaited(_maybeReadReaderCubit(context)?.retry()),
                icon: const Icon(Icons.refresh),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ),
      ),
      ReaderLoaded(
        :final poem,
        :final isEditedCorpus,
        :final userSourceUrl,
      ) =>
        _buildLoadedPoemReadingColumn(
          context,
          poem: poem,
          isEditedCorpus: isEditedCorpus,
          userSourceUrl: userSourceUrl,
          recState: recState,
        ),
    };
  }

  Widget _buildLoadedPoemReadingColumn(
    BuildContext context, {
    required Poem poem,
    required bool isEditedCorpus,
    required String? userSourceUrl,
    required RecitationState recState,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bodyStyle = MnemeTypography.poemStyle(context);
    final normalizedPoem = (_isStandaloneRecitation && recState.located != null)
        ? recState.located!.normalizedText
        : _normalizedFor(poem.body);
    final showModeBar = widget.reviewMode || _hasRecitationResult;
    final showLiveRecitation =
        _recitationActive &&
        (_isListening || _finalizing || _hasRecitationResult) &&
        recState.located != null;
    final query = _effectiveQuery;
    final effectiveMode =
        (widget.reviewMode &&
            query.isNotEmpty &&
            _displayMode == ChunkDisplayMode.hidden)
        ? ChunkDisplayMode.revealed
        : _displayMode;

    Widget contentWidget;
    if (showLiveRecitation &&
        (_isListening ||
            _finalizing ||
            _displayMode != ChunkDisplayMode.revealed)) {
      contentWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RecitationFeedbackSummary(
            score: recState.score,
            feedback: recState.feedback,
            deferTrailingError: _isListening || _finalizing,
          ),
          const SizedBox(height: 8),
          Text(
            l10n.recitationLegend,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          RecitationPoemText(
            normalizedText: normalizedPoem,
            feedback: recState.feedback,
            hidePending: _isListening,
            deferTrailingError: _isListening || _finalizing,
            peekedLines: _peekedPoemId == poem.id
                ? _peekedListeningLines
                : const <int>{},
            onTogglePeekLine: _isListening
                ? (lineIndex) => _togglePeekLine(poem.id, lineIndex)
                : null,
            frontierKey: _frontierKey,
            searchMatches: _matches,
            activeSearchMatchIndex: _activeMatchIndex,
          ),
        ],
      );
    } else if (widget.reviewMode &&
        effectiveMode == ChunkDisplayMode.hidden &&
        !_isListening) {
      contentWidget = ConcealablePoemText(
        normalized: normalizedPoem,
        fraction: _concealment,
        seed: poem.id,
        peekedTokens: _peekedTokens,
        onTogglePeek: (tokenIndex) {
          setState(() {
            if (!_peekedTokens.add(tokenIndex)) {
              _peekedTokens.remove(tokenIndex);
            }
          });
        },
        style: bodyStyle,
      );
    } else if (widget.reviewMode && _isListening) {
      contentWidget = RecitationPoemText(
        normalizedText: normalizedPoem,
        feedback: recState.feedback,
        hidePending: true,
        deferTrailingError: true,
        peekedLines: _peekedPoemId == poem.id
            ? _peekedListeningLines
            : const <int>{},
        onTogglePeekLine: (lineIndex) => _togglePeekLine(poem.id, lineIndex),
        frontierKey: _frontierKey,
        searchMatches: _matches,
        activeSearchMatchIndex: _activeMatchIndex,
      );
    } else {
      contentWidget = SelectionArea(
        child: HighlightedPoemText(
          text: poem.body,
          textKey: _bodyKey,
          matches: _matches,
          activeMatchIndex: _activeMatchIndex,
          style: bodyStyle,
        ),
      );
    }

    return NotificationListener<ScrollEndNotification>(
      onNotification: (notification) {
        _saveOffsetIfChanged(_activePoemKey, notification.metrics.pixels);
        return false;
      },
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  poem.title,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                _buildAuthorAndYearWrap(
                  context,
                  poem: poem,
                  trailing: [
                    if (isUserPoemKey(poem.poemKey))
                      Chip(
                        key: const ValueKey('reader-my-work-chip'),
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.edit_note,
                          size: 16,
                          color: scheme.secondary,
                        ),
                        label: Text(l10n.myWorkBadge),
                      )
                    else if (isEditedCorpus)
                      Chip(
                        key: const ValueKey('reader-edited-chip'),
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.edit_outlined,
                          size: 16,
                          color: scheme.tertiary,
                        ),
                        label: Text(l10n.editedWorkBadge),
                      ),
                  ],
                ),
                if (_savedRecitationSummary != null && !widget.reviewMode) ...[
                  const SizedBox(height: 12),
                  StudySavedBanner(
                    summary: _savedRecitationSummary!,
                    savedPoemsCount: _savedPoemsCount,
                    selectedOverrideRating: _savedOverrideRating,
                    onOverrideRating:
                        _savedRecitationSnapshot != null &&
                            _savedPoemsCount <= 1
                        ? (r) => unawaited(_overrideSavedRating(r))
                        : null,
                    onUndo:
                        _savedRecitationSnapshot != null &&
                            _savedPoemsCount <= 1
                        ? () => unawaited(_undoSavedRecitation())
                        : null,
                    onDismiss: () => unawaited(_dismissRecitationResult()),
                  ),
                ] else if (widget.reviewMode && _hasPendingVoiceTake) ...[
                  const SizedBox(height: 12),
                  ChunkVoiceResultBanner(
                    score: _pendingVoiceScore ?? 0,
                    mistakesCount: (_pendingVoiceMistakes ?? const []).length,
                    suggestedRating: _suggestedRating,
                    onDiscard: () => unawaited(_discardVoiceTake()),
                  ),
                ],
                if (showModeBar) ...[
                  const SizedBox(height: 16),
                  PoemDisplayModeBar(
                    mode: _displayMode,
                    showHiddenOption: widget.reviewMode,
                    showMarkupOption: _hasRecitationResult,
                    markupLabel: l10n.displayModeMarkup,
                    cleanLabel: l10n.displayModeCleanText,
                    concealment: _concealment,
                    isListening: _isListening,
                    onModeChanged: (next) {
                      setState(() {
                        _displayMode = next;
                        _peekedTokens.clear();
                        _peekedListeningLines.clear();
                        if (next == ChunkDisplayMode.hidden) {
                          _concealment = 1.0;
                        } else if (next == ChunkDisplayMode.revealed) {
                          _concealment = 0.0;
                        }
                      });
                    },
                    onConcealmentChanged: widget.reviewMode
                        ? (value) {
                            setState(() {
                              _concealment = value;
                              _peekedTokens.clear();
                              _peekedListeningLines.clear();
                              _displayMode = value == 0
                                  ? ChunkDisplayMode.revealed
                                  : ChunkDisplayMode.hidden;
                            });
                          }
                        : null,
                  ),
                ],
                const SizedBox(height: 20),
                contentWidget,
                if (!_isStandaloneRecitation &&
                    !_isListening &&
                    _prepareProgress == null &&
                    !_finalizing &&
                    _player != null)
                  ValueListenableBuilder<RecordingPlaybackState>(
                    valueListenable: _player!.state,
                    builder: (context, playbackState, _) {
                      if (!playbackState.hasRecording) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: RecitationPlaybackBar(player: _player!),
                      );
                    },
                  ),
                _buildSourceSection(context, poem, userSourceUrl),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuthorAndYearWrap(
    BuildContext context, {
    required Poem poem,
    required List<Widget> trailing,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final authorNames = poem.authorNames;
    final year = poem.year;
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (authorNames.trim().isNotEmpty)
          AuthorLinks(
            authorNames: authorNames,
            onAuthorTap: (author) =>
                unawaited(_handleAuthorTap(author, poem.language)),
            style: theme.textTheme.titleMedium,
            keyPrefix: 'reader-author-link',
          ),
        if (year != null && year.trim().isNotEmpty)
          Text(
            year.trim(),
            style: theme.textTheme.titleMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ...trailing,
      ],
    );
  }

  Widget _buildSourceSection(
    BuildContext context,
    Poem poem,
    String? userSourceUrl,
  ) {
    final l10n = context.l10n;
    final source = poemAttributionFromKey(
      poem.poemKey,
      poetreeId: poem.poetreeId,
    );
    if (source != null) {
      final label = switch (source.kind) {
        PoemSourceKind.poeTree => l10n.sourceAttributionPoeTree,
        PoemSourceKind.russianWikisource =>
          l10n.sourceAttributionRussianWikisource,
        PoemSourceKind.englishWikisource =>
          l10n.sourceAttributionEnglishWikisource,
      };
      return _buildSourceFooter(
        context,
        label: label,
        url: source.sourceUrl,
        poemUrl: source.poemUrl,
      );
    }
    if (userSourceUrl != null) {
      return _buildSourceFooter(
        context,
        label: l10n.sourceAttributionImported,
        url: userSourceUrl,
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildSourceFooter(
    BuildContext context, {
    required String label,
    required String? url,
    String? poemUrl,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final validUrl = url != null ? validateExternalHttpUrl(url) : null;
    final validPoemUrl = poemUrl != null
        ? validateExternalHttpUrl(poemUrl)
        : null;

    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 12),
          Column(
            key: const ValueKey('reader-source-attribution'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectionArea(child: Text(label, style: style)),
              if (validPoemUrl != null) ...[
                const SizedBox(height: 2),
                InkWell(
                  key: const ValueKey('reader-source-poem-url-link'),
                  onTap: () => unawaited(_openOrCopyUrl(context, validPoemUrl)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      poemUrl!,
                      style: style?.copyWith(
                        color: scheme.primary,
                        decoration: TextDecoration.underline,
                        decorationColor: scheme.primary,
                      ),
                    ),
                  ),
                ),
              ],
              if (url != null) ...[
                const SizedBox(height: 2),
                if (validUrl != null)
                  InkWell(
                    key: const ValueKey('reader-source-url-link'),
                    onTap: () => unawaited(_openOrCopyUrl(context, validUrl)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        url,
                        style: style?.copyWith(
                          color: scheme.primary,
                          decoration: TextDecoration.underline,
                          decorationColor: scheme.primary,
                        ),
                      ),
                    ),
                  )
                else
                  SelectionArea(child: Text(url, style: style)),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openOrCopyUrl(BuildContext context, String url) async {
    final opened = await openExternalUrl(url);
    if (opened || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.l10n.linkCopied)));
  }

  @override
  Widget build(BuildContext context) {
    final readerCubit = _maybeReadReaderCubit(context);
    if (readerCubit == null) {
      return _buildWithStates(context, readerState: null);
    }
    return BlocBuilder<ReaderCubit, ReaderState>(
      bloc: readerCubit,
      builder: (context, readerState) =>
          _buildWithStates(context, readerState: readerState),
    );
  }

  Widget _buildWithStates(
    BuildContext context, {
    required ReaderState? readerState,
  }) {
    final recCubit = _recitationCubit;
    if (recCubit == null) {
      return _buildScaffoldOrEmbedded(
        context,
        readerState: readerState,
        recState: const RecitationState.initial(),
      );
    }
    return BlocBuilder<RecitationCubit, RecitationState>(
      bloc: recCubit,
      builder: (context, recState) => _buildScaffoldOrEmbedded(
        context,
        readerState: readerState,
        recState: recState,
      ),
    );
  }

  Widget _buildScaffoldOrEmbedded(
    BuildContext context, {
    required ReaderState? readerState,
    required RecitationState recState,
  }) {
    final l10n = context.l10n;
    final hasStudy = _maybeReadStudy(context) != null;
    final hasPrefs = _maybeReadPrefs(context) != null;
    final loaded = readerState is ReaderLoaded ? readerState : null;
    if (loaded != null) {
      _activePoem = loaded.poem;
      _activePoemLanguage = loaded.poem.language;
      _activePoemBody = loaded.poem.body;
      final matchBody = _currentChunk?.poemBody ?? loaded.poem.body;
      _syncMatches(matchBody, _effectiveQuery);
      if (_currentChunk == null && !_isStandaloneRecitation) {
        _maybeRestoreScrollOffset(
          loaded.poem.poemKey,
          hasInitialMatches: _matches.isNotEmpty,
        );
      }
    } else if (_currentChunk != null) {
      _syncMatches(_currentChunk!.poemBody, _effectiveQuery);
    } else {
      _activePoem = null;
      _activePoemBody = null;
      _matches = const [];
      _cachedMatchBody = null;
      _cachedMatchQuery = null;
    }

    final chunk = _currentChunk;
    final isCustom = loaded != null && isUserPoemKey(loaded.poem.poemKey);
    final showOverflow =
        chunk != null ||
        (loaded != null && (loaded.isInStudy || isCustom || hasStudy));
    final typographyButton = hasPrefs
        ? IconButton(
            key: const ValueKey('reader-typography-button'),
            tooltip: l10n.readingAppearance,
            icon: const Icon(Icons.text_fields),
            onPressed: () => unawaited(_showTypographySheet(context)),
          )
        : null;
    final undoButton = _lastChunkUndo != null
        ? IconButton(
            key: const ValueKey('chunk-undo-grade'),
            tooltip: l10n.undo,
            onPressed: () => unawaited(_undoLastChunkGrade()),
            icon: const Icon(Icons.undo),
          )
        : null;
    final exitPracticeButton = _enteredPracticeInPlace
        ? TextButton.icon(
            key: const ValueKey('reader-exit-practice'),
            onPressed: () => unawaited(_exitInPlacePractice()),
            icon: const Icon(Icons.menu_book_outlined, size: 18),
            label: Text(l10n.exitPractice),
          )
        : null;

    final body = chunk != null
        ? _buildChunkReviewBody(
            context,
            item: chunk,
            loaded: loaded,
            recState: recState,
          )
        : _buildReadingOrRecitationBody(
            context,
            readerState: readerState,
            loaded: loaded,
            recState: recState,
            typographyButton: typographyButton,
            showOverflow: showOverflow,
            hasStudy: hasStudy,
          );

    Widget? bottomBar;
    if (chunk != null && !_expandedVoicePastChunk) {
      final intervalLabels = _chunkIntervalDurations.isEmpty
          ? null
          : <fsrs.Rating, String>{
              for (final entry in _chunkIntervalDurations.entries)
                entry.key: formatFsrsInterval(l10n, entry.value),
            };
      bottomBar = FsrsGradeBar(
        enabled: !_submittingGrade,
        recommendedRating: _suggestedRating,
        intervalLabels: intervalLabels,
        onGrade: (rating) => unawaited(_gradeChunk(rating)),
      );
    } else if (chunk == null && loaded != null && widget.reviewMode) {
      final intervalLabels = loaded.reviewIntervals.isNotEmpty
          ? <fsrs.Rating, String>{
              for (final entry in loaded.reviewIntervals.entries)
                entry.key: formatFsrsInterval(l10n, entry.value),
            }
          : null;
      bottomBar = FsrsGradeBar(
        recommendedRating: _suggestedRating,
        intervalLabels: intervalLabels,
        onGrade: _gradeWholePoem(context),
      );
    } else if (_isStandaloneRecitation) {
      final languages = widget.availableLanguages ?? const <String>[];
      final showLangSwitcher =
          widget.recitationTarget == null &&
          languagesRequireModelSwitcher(
            languages,
            resolveModelId: _resolveModelId,
          );
      bottomBar = RecitationStandaloneControls(
        isListening: _isListening,
        isFinalizing: _finalizing,
        prepareProgress: _prepareProgress,
        audioLevel: _audioLevel,
        player: _player!,
        canAdvancePoem: _isFreeRecitation && recState.located != null,
        error: _recitationError ?? recState.error?.toString(),
        permissionDenied: _permissionDenied,
        downloadFailed: _downloadFailed,
        platform: widget.platform,
        activeLanguage: _recitationLanguage,
        availableLanguages: showLangSwitcher ? languages : const <String>[],
        onLanguageChanged: _switchLanguage,
        onStart: _startRecitation,
        onStop: _stopRecitation,
        onCancel: _cancelRecitation,
        onNextPoem: _nextPoem,
        onCancelDownload: _cancelDownload,
        showControlBar: widget.sessionController == null,
      );
    }

    final voiceDock = _buildVoiceDock(context);
    final queueProgress = chunk != null && _chunks.length > 1
        ? LinearProgressIndicator(value: (_chunkIndex + 1) / _chunks.length)
        : null;

    if (widget.embedded) {
      return Column(
        children: [
          if (!_isStandaloneRecitation)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final paneWidth = constraints.maxWidth + 32;
                  final hasQuery = _effectiveQuery.isNotEmpty;
                  final widthThreshold = hasQuery ? 640.0 : 560.0;
                  var compact = paneWidth < widthThreshold;
                  if (chunk == null &&
                      !widget.reviewMode &&
                      loaded != null &&
                      !compact) {
                    final trailingWidth =
                        (typographyButton != null ? 52.0 : 0.0) +
                        (showOverflow ? 48.0 : 0.0);
                    final neededButtonWidth =
                        _measureActionWidth(
                          context,
                          loaded.isInStudy ? l10n.practice : l10n.addToStudy,
                        ) +
                        8.0;
                    final minSearchWidth = hasQuery ? 300.0 : 220.0;
                    compact =
                        constraints.maxWidth -
                            trailingWidth -
                            neededButtonWidth <
                        minSearchWidth;
                  }
                  return Row(
                    children: [
                      Expanded(child: _buildSearchBar(context)),
                      ?undoButton,
                      ?exitPracticeButton,
                      if (chunk == null &&
                          !widget.reviewMode &&
                          loaded != null) ...[
                        SizedBox(width: compact ? 4 : 8),
                        _buildStudyAction(context, loaded, compact: compact),
                      ],
                      if (typographyButton != null) ...[
                        const SizedBox(width: 4),
                        typographyButton,
                      ],
                      if (showOverflow)
                        _buildOverflowMenu(
                          context,
                          loaded: loaded,
                          chunk: chunk,
                          hasStudy: hasStudy,
                        ),
                    ],
                  );
                },
              ),
            ),
          ?queueProgress,
          Expanded(child: body),
          ?voiceDock,
          ?bottomBar,
        ],
      );
    }

    final showBackToSearch =
        _isStandaloneRecitation &&
        widget.escalatedFromSearch &&
        widget.onBackToSearch != null;
    final scaffold = LayoutBuilder(
      builder: (context, constraints) => Scaffold(
        appBar: AppBar(
          title: chunk != null
              ? Text(l10n.chunkReviewTitle(_chunkIndex + 1, _chunks.length))
              : (_isStandaloneRecitation ? Text(l10n.recite) : null),
          actions: [
            ?exitPracticeButton,
            if (chunk == null &&
                !widget.reviewMode &&
                loaded != null &&
                (!_isStandaloneRecitation || recState.located != null))
              _buildAppBarStudyAction(
                context,
                loaded,
                availableWidth: constraints.maxWidth,
                hasTypography: typographyButton != null,
                showOverflow: showOverflow,
              ),
            const DownloadsActionButton(),
            ?undoButton,
            if (showBackToSearch)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton.icon(
                  key: const ValueKey('recitation-back-to-search'),
                  onPressed: () => unawaited(_returnToSearch()),
                  icon: const Icon(Icons.search, size: 18),
                  label: Text(l10n.backToSearchResults),
                ),
              ),
            ?typographyButton,
            if (showOverflow)
              _buildOverflowMenu(
                context,
                loaded: loaded,
                chunk: chunk,
                hasStudy: hasStudy,
              ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_isStandaloneRecitation)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildSearchBar(context),
              ),
            ?queueProgress,
            Expanded(child: body),
            ?voiceDock,
            if (_isStandaloneRecitation) ?bottomBar,
          ],
        ),
        bottomNavigationBar: _isStandaloneRecitation ? null : bottomBar,
      ),
    );

    if (_enteredPracticeInPlace) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            unawaited(_exitInPlacePractice());
          }
        },
        child: scaffold,
      );
    }

    if (chunk != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            Navigator.of(context).pop(_dirty);
          }
        },
        child: scaffold,
      );
    }

    return scaffold;
  }
}
