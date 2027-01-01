import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/filter_preset_bar.dart';
import 'package:mneme/features/search/widgets/filter_preset_dialogs.dart';
import 'package:mneme/features/search/widgets/missing_poem_hint.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_confirm_dialogs.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Dedicated GitHub-profile style page for a single author showing offline
/// download status, inline search with voice input, composable filters, and
/// flat poem list.
class AuthorPage extends StatelessWidget {
  const AuthorPage({
    required this.authorName,
    required this.activeLanguages,
    this.initialQuery,
    this.speechModelId,
    this.onStudyChanged,
    this.voiceDriverFactory,
    super.key,
  });

  final String authorName;
  final List<String> activeLanguages;
  final String? initialQuery;
  final String? speechModelId;
  final VoidCallback? onStudyChanged;
  final VoiceDriverFactory? voiceDriverFactory;

  static Route<void> route({
    required String authorName,
    required List<String> activeLanguages,
    String? initialQuery,
    String? speechModelId,
    VoidCallback? onStudyChanged,
    VoiceDriverFactory? voiceDriverFactory,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => AuthorPage(
        authorName: authorName,
        activeLanguages: activeLanguages,
        initialQuery: initialQuery,
        speechModelId: speechModelId,
        onStudyChanged: onStudyChanged,
        voiceDriverFactory: voiceDriverFactory,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(authorName),
        actions: const [DownloadsActionButton()],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: AuthorView(
          authorName: authorName,
          activeLanguages: activeLanguages,
          initialQuery: initialQuery,
          speechModelId: speechModelId,
          onStudyChanged: onStudyChanged,
          voiceDriverFactory: voiceDriverFactory,
        ),
      ),
    );
  }
}

/// Author profile body. Set [embedded] to `true` when mounted inside the
/// Desktop left column so it renders a compact back header while keeping the
/// right preview pane live.
class AuthorView extends StatefulWidget {
  const AuthorView({
    required this.authorName,
    required this.activeLanguages,
    this.embedded = false,
    this.initialQuery,
    this.onQueryChanged,
    this.speechModelId,
    this.onBack,
    this.onSelectPoem,
    this.onSelectChunks,
    this.onStudyChanged,
    this.selectedPoemKey,
    this.selectedChunkId,
    this.voiceDriverFactory,
    super.key,
  });

  final String authorName;
  final List<String> activeLanguages;
  final bool embedded;
  final String? initialQuery;
  final ValueChanged<String>? onQueryChanged;
  final String? speechModelId;
  final VoidCallback? onBack;
  final ValueChanged<Poem>? onSelectPoem;
  final void Function(List<StudyChunkItem> chunks, int index)? onSelectChunks;
  final VoidCallback? onStudyChanged;
  final String? selectedPoemKey;
  final int? selectedChunkId;
  final VoiceDriverFactory? voiceDriverFactory;

  @override
  State<AuthorView> createState() => _AuthorViewState();
}

class _AuthorViewState extends State<AuthorView> {
  final _searchController = TextEditingController();
  late final SearchCubit _cubit;
  late final VoiceSearchController _voice;
  late final PoemFilterState _defaultFilters;
  late PoemFilterState _filters;
  String _query = '';
  final Map<String, bool> _expandedGroups = <String, bool>{};
  ({int downloaded, int total})? _stats;
  bool _downloading = false;
  bool _downloadQueued = false;
  bool _userCanceledDownload = false;
  int _downloadDone = 0;
  int _downloadTotal = 0;
  int _autoDownloadEpoch = 0;
  bool _autoDownloadTriggered = false;
  String? _authorTaskId;
  StreamSubscription<DownloadManagerState>? _authorDownloadSub;
  bool _localSearchHintDismissed = false;
  String? _lastAppliedPresetId;
  List<PoemFilterPreset> _localPresets = kDefaultFilterPresets;
  RecitationHandoff? _activeRecitation;
  String? _recitationLanguage;
  String? _recitationModelId;
  final RecitationSessionController _recitationController =
      RecitationSessionController();

  bool get _hasStudy => _maybeReadStudy() != null;

  bool get _hasCloudPoems =>
      _stats != null && _stats!.downloaded < _stats!.total;

  List<PoemFilterPreset> _currentPresets() =>
      _maybeReadPrefs()?.state.filterPresets ?? _localPresets;

  List<PoemFilterPreset> _visiblePresets(List<PoemFilterPreset> all) => [
    for (final preset in all)
      if (preset.isVisibleOnAuthorPage(hasStudy: _hasStudy)) preset,
  ];

  PoemFilterPreset? _resolveActivePreset(List<PoemFilterPreset> all) {
    return resolveActiveFilterPreset(
      presets: _visiblePresets(all),
      currentFilters: _filters,
      currentQuery: _query,
      activeLanguages: widget.activeLanguages,
      preferredId: _lastAppliedPresetId,
      lockedAuthor: widget.authorName,
    );
  }

  void _applyPreset(PoemFilterPreset preset) {
    _stopVoiceIfOpen();
    final nextFilters = preset.filters
        .sanitizeLanguages(widget.activeLanguages)
        .copyWith(author: widget.authorName);
    final languageChanged = nextFilters.language != _filters.language;
    setState(() {
      _filters = nextFilters;
      _lastAppliedPresetId = preset.id;
      if (preset.hasQuery) {
        final nextQuery = preset.query!.trim();
        _query = nextQuery;
        _searchController.value = TextEditingValue(
          text: nextQuery,
          selection: TextSelection.collapsed(offset: nextQuery.length),
        );
      }
      if (languageChanged) {
        _autoDownloadEpoch++;
        _autoDownloadTriggered = false;
        _downloading = false;
        _downloadDone = 0;
        _downloadTotal = 0;
      }
    });
    if (preset.hasQuery) {
      widget.onQueryChanged?.call(_query);
    }
    _load(immediate: true);
    unawaited(_loadStats());
  }

  Future<void> _savePreset(PoemFilterPreset preset) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.saveFilterPreset(preset);
      return;
    }
    setState(() {
      _localPresets = List<PoemFilterPreset>.unmodifiable([
        ..._localPresets,
        preset,
      ]);
    });
  }

  Future<void> _handleSavePresetPressed() async {
    _stopVoiceIfOpen();
    final l10n = context.l10n;
    final presets = _currentPresets();
    final result = await showFilterPresetEditor(
      context: context,
      activeLanguages: widget.activeLanguages,
      existingIds: {for (final p in presets) p.id},
      initialFilters: _filters.copyWith(clearAuthor: true),
      initialQuery: _query,
      showStudyStatuses: _hasStudy,
      showOfflineFilter: _hasCloudPoems,
      allowStartupToggle: false,
      lockedAuthor: widget.authorName,
    );
    if (result == null || !mounted) return;
    await _savePreset(result.preset);
    if (!mounted) return;
    if (result.preset.filters.author == null) {
      setState(() => _lastAppliedPresetId = result.preset.id);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.filterPresetSaved)),
    );
  }

  Widget _buildFilterPresetAndBar({required double horizontalPad}) {
    Widget buildBars(List<PoemFilterPreset> allPresets) {
      final visible = _visiblePresets(allPresets);
      final activePreset = _resolveActivePreset(allPresets);
      final hasQuery = _query.trim().isNotEmpty;
      final canSave =
          (activePreset == null &&
              (_filters.isModifiedFrom(_defaultFilters) || hasQuery)) ||
          (hasQuery && activePreset != null && !activePreset.hasQuery);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilterPresetBar(
            presets: visible,
            activePresetId: activePreset?.id,
            padding: EdgeInsets.fromLTRB(horizontalPad, 0, horizontalPad, 8),
            onSelect: _applyPreset,
          ),
          GitHubFilterBar(
            filters: _filters,
            defaultFilters: _defaultFilters,
            activeLanguages: widget.activeLanguages,
            showAuthorFilter: false,
            showStudyStatuses: _hasStudy,
            showOfflineFilter: _hasCloudPoems,
            onChanged: (next) {
              _stopVoiceIfOpen();
              final languageChanged = next.language != _filters.language;
              setState(() {
                _filters = next.copyWith(author: widget.authorName);
                if (languageChanged) {
                  _autoDownloadEpoch++;
                  _autoDownloadTriggered = false;
                  _downloading = false;
                  _downloadDone = 0;
                  _downloadTotal = 0;
                }
              });
              _load(immediate: true);
              unawaited(_loadStats());
            },
            onSavePreset: canSave
                ? () => unawaited(_handleSavePresetPressed())
                : null,
          ),
        ],
      );
    }

    final prefs = _maybeReadPrefs();
    if (prefs == null) {
      return buildBars(_localPresets);
    }
    return BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      buildWhen: (prev, next) => prev.filterPresets != next.filterPresets,
      builder: (context, prefsState) => buildBars(prefsState.filterPresets),
    );
  }

  StudyRepository? _maybeReadStudy() {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  ResourceRepository? _maybeReadResources() {
    try {
      return context.read<ResourceRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  AppPreferencesCubit? _maybeReadPrefs() {
    try {
      return context.read<AppPreferencesCubit>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  AutoDownloadGuard? _maybeReadAutoDownloadGuard() {
    try {
      return context.read<AutoDownloadGuard>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  void _onCellularAutoDownloadBlocked(VoidCallback onAllowAlways) {
    if (!mounted) return;
    _maybeReadAutoDownloadGuard()?.maybeNotifyCellularBlocked(
      context,
      onAllowAlways: onAllowAlways,
    );
  }

  String _resolveVoiceLanguage() => resolveVoiceLanguage(
    activeLanguages: widget.activeLanguages,
    filterLanguage: _filters.language,
    savedLanguage: _maybeReadPrefs()?.state.lastVoiceLanguage,
  );

  String? _resolveSpeechModelId(String language) => resolveSpeechModelForVoice(
    context,
    language: language,
    overrideModelId: language == widget.activeLanguages.firstOrNull
        ? widget.speechModelId
        : null,
  );

  Future<bool> _confirmVoiceModelDownload(String modelName, int sizeMb) {
    if (!mounted) return Future<bool>.value(false);
    return confirmSpeechModelDownload(
      context,
      modelName: modelName,
      sizeMb: sizeMb,
    );
  }

  Future<void> _toggleVoiceSearch() async {
    if (_voice.phase == VoiceSearchPhase.listening ||
        _voice.phase == VoiceSearchPhase.preparing ||
        _voice.phase == VoiceSearchPhase.downloading) {
      await _voice.stopAndKeepQuery();
      return;
    }
    final l10n = context.l10n;
    final lang = _resolveVoiceLanguage();
    await _voice.start(
      language: lang,
      availableLanguages: widget.activeLanguages,
      modelId: _resolveSpeechModelId(lang),
      languageFilter: _filters.language,
      preferredAuthor: widget.authorName,
      confirmDownload: _confirmVoiceModelDownload,
      notificationText: l10n.recitationNotificationText,
      permissionDeniedMessage: l10n.microphonePermissionDenied,
    );
  }

  void _stopVoiceIfOpen() {
    if (_voice.isOpen) {
      unawaited(_voice.stopAndKeepQuery());
    }
  }

  void _dismissSearchCopyrightHint() {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      unawaited(prefs.dismissSearchCopyrightHint());
    } else {
      setState(() => _localSearchHintDismissed = true);
    }
  }

  Future<void> _openImportFromSearch() async {
    _stopVoiceIfOpen();
    final draft = buildSearchImportDraft(
      author: widget.authorName,
      filterLanguage: _filters.language,
      activeLanguages: widget.activeLanguages,
    );
    final result = await Navigator.of(context).push(
      ImportPoemPage.route(initialDraft: draft),
    );
    if (!mounted || result == null) return;
    _searchController.clear();
    setState(() => _query = '');
    widget.onQueryChanged?.call('');
    widget.onStudyChanged?.call();
    _load(immediate: true);
    unawaited(_loadStats());
    unawaited(_openPoem(result.poem));
  }

  void _clearQueryState() {
    if (!mounted) return;
    _voice.discardPendingFinalTranscript();
    _searchController.clear();
    setState(() => _query = '');
    widget.onQueryChanged?.call('');
    _load(immediate: true, preserveState: true);
  }

  void _setQueryFromVoice(String value) {
    if (!mounted) return;
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    setState(() => _query = value);
    widget.onQueryChanged?.call(value);
    _load(preserveState: true);
  }

  void _closeInlineRecitation() {
    _recitationController.reset();
    _activeRecitation = null;
    _recitationLanguage = null;
    _recitationModelId = null;
  }

  void _handleVoiceEscalation(RecitationHandoff handoff) {
    if (!mounted) {
      // coverage:ignore-start
      unawaited(handoff.driver.dispose());
      unawaited(handoff.cubit.close());
      return;
      // coverage:ignore-end
    }
    final lang = _voice.activeLanguage ?? _resolveVoiceLanguage();
    final modelId = _resolveSpeechModelId(lang);
    _recitationController.prepareForHandoff(
      isListening: handoff.driver.isListening,
    );
    setState(() {
      _activeRecitation = handoff;
      _recitationLanguage = lang;
      _recitationModelId = modelId;
    });
  }

  @override
  void initState() {
    super.initState();
    final seed = (widget.initialQuery ?? '').trim();
    if (seed.isNotEmpty) {
      _query = seed;
      _searchController.text = seed;
    }
    _defaultFilters = PoemFilterState(
      author: widget.authorName,
    );
    _filters = _defaultFilters;
    final guard = _maybeReadAutoDownloadGuard();
    _cubit = SearchCubit(
      context.read<PoetryRepository>(),
      study: _maybeReadStudy(),
      autoDownloadGuard: guard,
      onCellularAutoDownloadBlocked: _onCellularAutoDownloadBlocked,
    );
    _voice = VoiceSearchController(
      poetryRepository: context.read<PoetryRepository>(),
      resources: _maybeReadResources(),
      downloadManager: maybeReadDownloadManager(context),
      phonemizer: maybeReadPhonemizer(context),
      numberNormalizer: maybeReadNumberNormalizer(context),
      autoDownloadGuard: guard,
      onCellularAutoDownloadBlocked: _onCellularAutoDownloadBlocked,
      driverFactory: widget.voiceDriverFactory,
      onTranscriptChanged: _setQueryFromVoice,
      onClearQuery: _clearQueryState,
      onEscalate: _handleVoiceEscalation,
      onLanguagePersisted: (lang) =>
          unawaited(_maybeReadPrefs()?.setLastVoiceLanguage(lang)),
      modelNameResolver: (modelId) =>
          localizedSpeechModelName(context.l10n, modelId),
    );
    _load(immediate: true);
    unawaited(_loadStats());
  }

  @override
  void didUpdateWidget(AuthorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authorName != widget.authorName ||
        oldWidget.activeLanguages != widget.activeLanguages) {
      if (_voice.isOpen) {
        unawaited(_voice.cancel());
      }
      _autoDownloadEpoch++;
      _autoDownloadTriggered = false;
      _downloading = false;
      _downloadQueued = false;
      _userCanceledDownload = false;
      _authorTaskId = null;
      unawaited(_authorDownloadSub?.cancel());
      _authorDownloadSub = null;
      _downloadDone = 0;
      _downloadTotal = 0;
      _closeInlineRecitation();
      _searchController.clear();
      _query = '';
      _expandedGroups.clear();
      _filters = PoemFilterState(
        author: widget.authorName,
      );
      _load(immediate: true);
      unawaited(_loadStats());
    }
  }

  @override
  void dispose() {
    _autoDownloadEpoch++;
    unawaited(_authorDownloadSub?.cancel());
    _authorDownloadSub = null;
    _recitationController.dispose();
    _voice.dispose();
    _searchController.dispose();
    unawaited(_cubit.close());
    super.dispose();
  }

  void _load({bool immediate = false, bool preserveState = false}) {
    _cubit.load(
      query: _query,
      activeLanguages: widget.activeLanguages,
      filters: _filters.copyWith(author: widget.authorName),
      immediate: immediate,
      preserveState: preserveState,
    );
  }

  Future<void> _loadStats({int? epoch}) async {
    final activeEpoch = epoch ?? _autoDownloadEpoch;
    final poetry = context.read<PoetryRepository>();
    final stats = await poetry.authorDownloadStats(
      widget.authorName,
      language: _filters.language,
    );
    if (!mounted || activeEpoch != _autoDownloadEpoch) return;
    setState(() => _stats = stats);
    if (!_downloading &&
        !_autoDownloadTriggered &&
        stats.total > 0 &&
        stats.downloaded < stats.total &&
        poetry.shardLoader != null) {
      _autoDownloadTriggered = true;
      unawaited(_maybeStartAutoDownload(activeEpoch));
    }
  }

  Future<void> _maybeStartAutoDownload(int epoch) async {
    final guard = _maybeReadAutoDownloadGuard();
    final AutoDownloadCheckResult result;
    if (guard != null) {
      result = await guard.checkPermission();
    } else {
      final policy =
          _maybeReadPrefs()?.state.autoDownloadPolicy ??
          defaultAutoDownloadPolicy();
      result = policy == AutoDownloadPolicy.off
          ? AutoDownloadCheckResult.blockedOff
          : AutoDownloadCheckResult.allowed;
    }
    if (!mounted || epoch != _autoDownloadEpoch) return;
    if (result == AutoDownloadCheckResult.blockedCellular) {
      guard?.maybeNotifyCellularBlocked(
        context,
        onAllowAlways: () {
          if (mounted && epoch == _autoDownloadEpoch) {
            unawaited(_downloadAll(auto: true, epoch: epoch));
          }
        },
      );
      return;
    }
    if (result != AutoDownloadCheckResult.allowed) return;
    await _downloadAll(auto: true, epoch: epoch);
  }

  void _cancelDownload() {
    final taskId = _authorTaskId;
    final manager = maybeReadDownloadManager(context);
    if (taskId != null && manager != null) {
      manager.cancelTask(taskId);
      setState(() {
        _downloading = false;
        _downloadQueued = false;
      });
      return;
    }
    _userCanceledDownload = true;
    if (mounted) {
      setState(() {
        _downloading = false;
        _downloadQueued = false;
      });
    }
  }

  Future<void> _downloadAll({bool auto = false, int? epoch}) async {
    if (_downloading) return;
    final activeEpoch = epoch ?? _autoDownloadEpoch;
    final poetry = context.read<PoetryRepository>();
    final manager = maybeReadDownloadManager(context);
    _userCanceledDownload = false;
    if (manager != null) {
      final taskId = DownloadManagerCubit.authorTaskId(
        widget.authorName,
        language: _filters.language,
      );
      _authorTaskId = taskId;
      void syncFromTask(DownloadTask? task) {
        if (!mounted || activeEpoch != _autoDownloadEpoch) return;
        if (task == null || !task.isActive) return;
        setState(() {
          _downloading = true;
          _downloadQueued = task.isQueued;
          _downloadDone = task.completedCount;
          _downloadTotal = task.totalCount;
        });
      }

      setState(() {
        _downloading = true;
        _downloadQueued = false;
        _downloadDone = 0;
        _downloadTotal = 0;
      });
      final future = manager.enqueueAuthorPoems(
        authorName: widget.authorName,
        poetry: poetry,
        language: _filters.language,
        languages: _filters.language == null ? widget.activeLanguages : null,
      );
      syncFromTask(manager.state.taskFor(taskId));
      unawaited(_authorDownloadSub?.cancel());
      _authorDownloadSub = manager.stream.listen(
        (s) => syncFromTask(s.taskFor(taskId)),
      );
      final ok = await future;
      await _authorDownloadSub?.cancel();
      _authorDownloadSub = null;
      if (!mounted || activeEpoch != _autoDownloadEpoch) return;
      if (!ok) {
        final failedTask = manager.state.taskFor(taskId);
        if (!auto && failedTask != null && failedTask.isFailed) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                formatDownloadError(context.l10n, failedTask.error),
              ),
            ),
          );
        }
      }
      setState(() {
        _downloading = false;
        _downloadQueued = false;
      });
      await _loadStats(epoch: activeEpoch);
      _cubit.reload();
      return;
    }

    setState(() {
      _downloading = true;
      _downloadQueued = false;
      _downloadDone = 0;
      _downloadTotal = 0;
    });
    try {
      await poetry.downloadAuthorPoems(
        widget.authorName,
        language: _filters.language,
        languages: _filters.language == null ? widget.activeLanguages : null,
        isCancelled: () =>
            _userCanceledDownload ||
            !mounted ||
            activeEpoch != _autoDownloadEpoch,
        onProgress: (completed, total) {
          if (!mounted ||
              _userCanceledDownload ||
              activeEpoch != _autoDownloadEpoch) {
            return;
          }
          setState(() {
            _downloadDone = completed;
            _downloadTotal = total;
          });
        },
      );
    } on Object catch (error) {
      if (!auto &&
          !_userCanceledDownload &&
          mounted &&
          activeEpoch == _autoDownloadEpoch) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(formatDownloadError(context.l10n, error))),
        );
      }
    } finally {
      if (mounted && activeEpoch == _autoDownloadEpoch) {
        setState(() {
          _downloading = false;
          _downloadQueued = false;
        });
        await _loadStats(epoch: activeEpoch);
        _cubit.reload();
      }
    }
  }

  Future<void> _openPoem(Poem poem) async {
    _stopVoiceIfOpen();
    final external = widget.onSelectPoem;
    if (external != null) {
      external(poem);
      return;
    }
    final carriedQuery = _query.trim().isEmpty ? null : _query.trim();
    await Navigator.of(context).push(
      ReaderPage.route(
        poemId: poem.id,
        poemKey: poem.poemKey,
        language: poem.language,
        initialSearchQuery: carriedQuery,
        speechModelId: _resolveSpeechModelId(poem.language),
        voiceDriverFactory: widget.voiceDriverFactory,
        onAuthorTap: (author) {
          if (normalizeForSearch(author) ==
              normalizeForSearch(widget.authorName)) {
            Navigator.of(context).pop();
            return;
          }
          Navigator.of(context).push(
            AuthorPage.route(
              authorName: author,
              activeLanguages: widget.activeLanguages,
              speechModelId: widget.speechModelId,
              onStudyChanged: widget.onStudyChanged,
              voiceDriverFactory: widget.voiceDriverFactory,
            ),
          );
        },
        onStudyChanged: () {
          widget.onStudyChanged?.call();
          _load(immediate: true);
        },
        onPoemChanged: () {
          widget.onStudyChanged?.call();
          _load(immediate: true);
        },
        onPoemDeleted: () {
          widget.onStudyChanged?.call();
          _load(immediate: true);
          unawaited(_loadStats());
        },
      ),
    );
    if (mounted) _load(immediate: true);
  }

  Future<void> _openPoemByKey(String poemKey, int poemId, String lang) async {
    final poetry = context.read<PoetryRepository>();
    final poem = await poetry.getPoemByKey(poemKey, language: lang);
    if (!mounted) return;
    if (poem != null) {
      await _openPoem(poem);
    }
  }

  Future<void> _openChunks(List<StudyChunkItem> chunks, int index) async {
    _stopVoiceIfOpen();
    final external = widget.onSelectChunks;
    if (external != null) {
      external(chunks, index);
      return;
    }
    final updated = await Navigator.of(context).push(
      ChunkReviewPage.route(
        chunks: chunks,
        initialIndex: index,
        speechModelId: _resolveSpeechModelId(chunks[index].language),
      ),
    );
    if (updated == true && mounted) {
      widget.onStudyChanged?.call();
      _load(immediate: true);
    }
  }

  Future<void> _removeChunk(StudyChunkItem item) async {
    final confirmed = await confirmRemoveChunkFromStudy(context);
    if (!confirmed || !mounted) return;
    final removed = await _cubit.removeChunk(item.chunkId);
    if (removed && mounted) {
      widget.onStudyChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.removedChunkFromStudy)),
      );
    }
  }

  Future<void> _removePoem(String poemKey) async {
    final confirmed = await confirmRemovePoemFromStudy(context);
    if (!confirmed || !mounted) return;
    await _cubit.removePoem(poemKey);
    if (mounted) {
      widget.onStudyChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.removedFromStudy)),
      );
    }
  }

  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(36, 48),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final poetry = context.read<PoetryRepository>();
    final canDownload = poetry.shardLoader != null;
    final initials = widget.authorName
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();
    final horizontalPad = widget.embedded ? 12.0 : 16.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.embedded && widget.onBack != null) ...[
          SizedBox(
            height: kToolbarHeight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('author-back-button'),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).backButtonTooltip,
                    icon: const Icon(Icons.arrow_back),
                    onPressed: widget.onBack,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      widget.authorName,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
        ],
        Padding(
          padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 8),
          child: ListenableBuilder(
            listenable: Listenable.merge([_voice, _recitationController]),
            builder: (context, _) {
              final recitation = _activeRecitation;
              final isReciting = recitation != null;
              final voiceState = isReciting
                  ? _recitationController.voiceState
                  : switch (_voice.phase) {
                      VoiceSearchPhase.listening =>
                        VoiceButtonVisualState.listening,
                      VoiceSearchPhase.preparing ||
                      VoiceSearchPhase.downloading =>
                        VoiceButtonVisualState.busy,
                      VoiceSearchPhase.idle ||
                      VoiceSearchPhase.error => VoiceButtonVisualState.idle,
                    };
              final isListening =
                  voiceState == VoiceButtonVisualState.listening;
              return VoiceSearchBar(
                key: const ValueKey('author-search-input'),
                controller: _searchController,
                hintText: l10n.searchOrReciteHint,
                voiceState: voiceState,
                isFinalizing: isReciting && _recitationController.isFinalizing,
                audioLevel: isReciting
                    ? _recitationController.audioLevel
                    : _voice.audioLevel,
                silenceProgress: isReciting ? null : _voice.silenceProgress,
                voiceButtonKey: const ValueKey('author-voice-search-button'),
                onVoicePressed: isReciting
                    ? _recitationController.toggle
                    : () => unawaited(_toggleVoiceSearch()),
                onVoiceCancel: isListening
                    ? (isReciting
                          ? _recitationController.cancel
                          : () =>
                                unawaited(_voice.cancel(clearTranscript: true)))
                    : null,
                trailing: [
                  if (_query.isNotEmpty && !isListening)
                    IconButton(
                      key: const ValueKey('author-search-clear'),
                      style: _searchBarActionStyle,
                      tooltip: l10n.clearSearch,
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () {
                        if (_activeRecitation != null) {
                          setState(_closeInlineRecitation);
                          _clearQueryState();
                          return;
                        }
                        if (_voice.isOpen) {
                          unawaited(_voice.cancel(clearTranscript: true));
                          return;
                        }
                        _clearQueryState();
                      },
                    ),
                ],
                onChanged: (value) {
                  _stopVoiceIfOpen();
                  _voice.discardPendingFinalTranscript();
                  setState(() {
                    _closeInlineRecitation();
                    _query = value;
                  });
                  widget.onQueryChanged?.call(value);
                  _load();
                },
              );
            },
          ),
        ),
        if (_activeRecitation == null) ...[
          _buildFilterPresetAndBar(horizontalPad: horizontalPad),
          BlocBuilder<SearchCubit, SearchState>(
            bloc: _cubit,
            builder: (context, state) {
              final studiedCount = state is SearchLoaded
                  ? (state.studiedCountByAuthor[widget.authorName] ?? 0)
                  : 0;
              final stats = _stats;
              final total = stats?.total ?? 0;
              final downloaded = stats?.downloaded ?? 0;
              final missing = total > 0 && downloaded < total;
              final ratio = total > 0 ? downloaded / total : 1.0;

              return ColoredBox(
                color: scheme.surfaceContainerLow,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        10,
                        horizontalPad,
                        10,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 20,
                                backgroundColor: scheme.primaryContainer,
                                foregroundColor: scheme.onPrimaryContainer,
                                child: Text(
                                  initials,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.authorName,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Wrap(
                                      spacing: 6,
                                      children: [
                                        if (stats != null)
                                          Text(
                                            l10n.poemsCount(total),
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                ),
                                          ),
                                        if (studiedCount > 0)
                                          Text(
                                            '· ${l10n.authorStudiedCount(
                                              studiedCount,
                                            )}',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: semantics.success,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (stats != null && total > 0) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (!_downloading) ...[
                                        Text(
                                          l10n.offlineDownloadStatus(
                                            downloaded,
                                            total,
                                          ),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                        const SizedBox(height: 4),
                                      ],
                                      DownloadProgressBar(
                                        key: _downloading
                                            ? const ValueKey(
                                                'author-download-progress',
                                              )
                                            : null,
                                        progress:
                                            _downloading && _downloadTotal > 0
                                            ? _downloadDone / _downloadTotal
                                            : ratio,
                                        detailText: _downloading
                                            ? l10n.downloadingProgress(
                                                _downloadDone,
                                                _downloadTotal,
                                              )
                                            : null,
                                        isQueued:
                                            _downloading && _downloadQueued,
                                        color: missing
                                            ? scheme.primary
                                            : semantics.success,
                                        onCancel: _downloading
                                            ? _cancelDownload
                                            : null,
                                        cancelKey: const ValueKey(
                                          'author-download-cancel',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                if (_downloading)
                                  const SizedBox.shrink()
                                else if (missing && canDownload)
                                  OutlinedButton.icon(
                                    key: const ValueKey('author-download-all'),
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(0, 36),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                    ),
                                    onPressed: () => unawaited(_downloadAll()),
                                    icon: const Icon(Icons.download, size: 16),
                                    label: Text(l10n.downloadAll),
                                  )
                                else if (!missing)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: semantics.successContainer,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      child: Text(
                                        l10n.offlineReady,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color:
                                                  semantics.onSuccessContainer,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                ),
              );
            },
          ),
        ],
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            layoutBuilder: (currentChild, previousChildren) => Stack(
              fit: StackFit.expand,
              alignment: Alignment.topCenter,
              children: [
                ...previousChildren,
                ?currentChild,
              ],
            ),
            child: _activeRecitation != null
                ? RecitationPage(
                    key: ObjectKey(_activeRecitation),
                    embedded: true,
                    sessionController: _recitationController,
                    handoff: _activeRecitation,
                    language: _recitationLanguage,
                    availableLanguages: widget.activeLanguages,
                    modelId: _recitationModelId,
                    escalatedFromSearch: true,
                    onStudyChanged: () {
                      if (mounted) {
                        widget.onStudyChanged?.call();
                        _load(immediate: true);
                      }
                    },
                    onPoemAdvanced: _clearQueryState,
                    onBackToSearch: (query) {
                      if (!mounted) return;
                      setState(_closeInlineRecitation);
                      _setQueryFromVoice(query);
                      widget.onStudyChanged?.call();
                      _load(immediate: true);
                    },
                  )
                : BlocBuilder<SearchCubit, SearchState>(
                    bloc: _cubit,
                    builder: (context, state) {
                      return switch (state) {
                        SearchInitial() || SearchLoading() => const Center(
                          child: CircularProgressIndicator(),
                        ),
                        SearchError(:final message) => Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(message, textAlign: TextAlign.center),
                          ),
                        ),
                        SearchLoaded() => _buildList(state),
                      };
                    },
                  ),
          ),
        ),
        if (_activeRecitation == null)
          VoiceSearchDock(
            controller: _voice,
            onCancel: () => unawaited(_voice.cancel()),
            onRetry: () => unawaited(
              _voice.retry(confirmDownload: _confirmVoiceModelDownload),
            ),
            modelIdResolver: _resolveSpeechModelId,
            onLanguageSelected: (lang) => unawaited(
              _voice.switchLanguage(
                lang,
                modelId: _resolveSpeechModelId(lang),
                confirmDownload: _confirmVoiceModelDownload,
              ),
            ),
            footerBuilder: (context, lang, shellBuilder) => VoiceFtsIndexHint(
              key: ValueKey('voice-fts-index-$lang'),
              language: lang,
              shellBuilder: shellBuilder,
            ),
          ),
      ],
    );
  }

  Widget _buildSearchCopyrightFooter() {
    Widget buildBar() {
      final bar = MissingPoemFooterBar(
        onAdd: () => unawaited(_openImportFromSearch()),
        onDismiss: _dismissSearchCopyrightHint,
      );
      return ListenableBuilder(
        listenable: _voice,
        builder: (context, _) => _voice.isOpen ? const SizedBox.shrink() : bar,
      );
    }

    if (_maybeReadPrefs() == null) {
      return _localSearchHintDismissed ? const SizedBox.shrink() : buildBar();
    }
    return BlocSelector<AppPreferencesCubit, AppPreferencesState, bool>(
      selector: (state) => state.searchCopyrightHintDismissed,
      builder: (context, dismissed) =>
          dismissed ? const SizedBox.shrink() : buildBar(),
    );
  }

  Widget _buildList(SearchLoaded state) {
    final l10n = context.l10n;
    final showLangBadge =
        widget.activeLanguages.length > 1 && _filters.language == null;
    final hasQuery = state.queryText.isNotEmpty;
    final showCopyrightHint = hasQuery && !state.filters.restrictsLibrary;

    if (_filters.status.isChunkQueue) {
      if (state.studyGroups.isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.noSearchResults),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () {
                    setState(() => _filters = _defaultFilters);
                    _load(immediate: true);
                  },
                  child: Text(l10n.filterReset),
                ),
              ],
            ),
          ),
        );
      }
      return ListView(
        children: [
          for (final group in state.studyGroups)
            StudyPoemGroupTile(
              group: group,
              statusFilter: _filters.status,
              expanded: _expandedGroups[group.poemKey] ?? group.defaultExpanded,
              selectedChunkId: widget.selectedChunkId,
              selectedWholePoemKey: widget.selectedPoemKey,
              showLangBadge: showLangBadge,
              onToggleExpanded: () {
                setState(() {
                  final current =
                      _expandedGroups[group.poemKey] ?? group.defaultExpanded;
                  _expandedGroups[group.poemKey] = !current;
                });
              },
              onChunkTap: (chunks, idx) => unawaited(_openChunks(chunks, idx)),
              onPoemTap: () => unawaited(
                _openPoemByKey(group.poemKey, group.poemId, group.language),
              ),
              onPracticePoem: () => unawaited(_openChunks(group.chunks, 0)),
              onRemoveChunk: (item) => unawaited(_removeChunk(item)),
              onRemovePoem: () => unawaited(_removePoem(group.poemKey)),
            ),
        ],
      );
    }

    if (state.poems.isEmpty) {
      if (showCopyrightHint) {
        return Center(
          child: SingleChildScrollView(
            child: MissingPoemEmptyState(
              onAdd: () => unawaited(_openImportFromSearch()),
              onClear: _clearQueryState,
            ),
          ),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.noSearchResults),
        ),
      );
    }

    final listView = ListView.builder(
      itemCount: state.poems.length + (state.hasMorePoems ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= state.poems.length) {
          return AutoLoadMoreTrigger(
            key: ValueKey('author-auto-load-${state.poems.length}'),
            onLoadMore: _cubit.loadMore,
          );
        }
        final poem = state.poems[index];
        return PoemListTile(
          poem: poem,
          showAuthor: false,
          inStudy: state.studiedPoemKeys.contains(poem.poemKey),
          showLangBadge: showLangBadge,
          selected: widget.selectedPoemKey == poem.poemKey,
          onTap: () => unawaited(_openPoem(poem)),
        );
      },
    );

    if (!showCopyrightHint) return listView;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: listView),
        _buildSearchCopyrightFooter(),
      ],
    );
  }
}
