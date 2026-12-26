import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/import/share_intent_service.dart';
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/missing_poem_hint.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_confirm_dialogs.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Unified top-level screen combining a fixed [SearchBar] with integrated voice
/// search, an always-visible GitHub-for-Android style filter bar, search
/// category tabs, flat poem rows, collapsible study groups, and ubiquitous
/// clickable author navigation:
/// - Mobile (`< 840dp`): single column with bottom-sheet pickers and a
///   non-modal bottom voice search dock; tapping an author pushes [AuthorPage].
/// - Desktop/Web (`>= 840dp`): 2-pane split with a `396dp` left column (which
///   swaps in `AuthorView` with a back button) and a live right preview pane.
class HomePage extends StatelessWidget {
  const HomePage({
    required this.language,
    this.languages,
    this.corpusLanguages,
    this.speechModelId,
    this.onSpeechModelChanged,
    this.onToggleLanguage,
    this.onFtsModuleChanged,
    this.pendingShare,
    this.onPendingShareConsumed,
    this.voiceDriverFactory,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final List<String>? corpusLanguages;
  final String? speechModelId;
  final void Function(String modelId, {String? language})? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final Future<void> Function(String language)? onFtsModuleChanged;
  final IncomingShare? pendingShare;
  final VoidCallback? onPendingShareConsumed;
  final VoiceDriverFactory? voiceDriverFactory;

  static Route<void> route({
    required String language,
    List<String>? languages,
    List<String>? corpusLanguages,
    String? speechModelId,
    void Function(String modelId, {String? language})? onSpeechModelChanged,
    Future<void> Function(String language, {required bool enabled})?
    onToggleLanguage,
    Future<void> Function(String language)? onFtsModuleChanged,
    IncomingShare? pendingShare,
    VoidCallback? onPendingShareConsumed,
    VoiceDriverFactory? voiceDriverFactory,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => HomePage(
        language: language,
        languages: languages,
        corpusLanguages: corpusLanguages,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
        onFtsModuleChanged: onFtsModuleChanged,
        pendingShare: pendingShare,
        onPendingShareConsumed: onPendingShareConsumed,
        voiceDriverFactory: voiceDriverFactory,
      ),
    );
  }

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  AutoDownloadGuard? _maybeReadAutoDownloadGuard(BuildContext context) {
    try {
      return context.read<AutoDownloadGuard>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeLangs = (languages != null && languages!.isNotEmpty)
        ? languages!
        : <String>[language];
    final guard = _maybeReadAutoDownloadGuard(context);
    return BlocProvider(
      create: (context) => SearchCubit(
        context.read<PoetryRepository>(),
        study: _maybeReadStudy(context),
        autoDownloadGuard: guard,
        onCellularAutoDownloadBlocked: (onAllowAlways) {
          guard?.maybeNotifyCellularBlocked(
            context,
            onAllowAlways: onAllowAlways,
          );
        },
      ),
      child: HomeView(
        language: language,
        languages: activeLangs,
        corpusLanguages: corpusLanguages,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
        onFtsModuleChanged: onFtsModuleChanged,
        pendingShare: pendingShare,
        onPendingShareConsumed: onPendingShareConsumed,
        voiceDriverFactory: voiceDriverFactory,
      ),
    );
  }
}

/// Home view body; separated for testability with injected cubits.
class HomeView extends StatefulWidget {
  const HomeView({
    required this.language,
    this.languages,
    this.corpusLanguages,
    this.speechModelId,
    this.onSpeechModelChanged,
    this.onToggleLanguage,
    this.onFtsModuleChanged,
    this.pendingShare,
    this.onPendingShareConsumed,
    this.voiceDriverFactory,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final List<String>? corpusLanguages;
  final String? speechModelId;
  final void Function(String modelId, {String? language})? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final Future<void> Function(String language)? onFtsModuleChanged;
  final IncomingShare? pendingShare;
  final VoidCallback? onPendingShareConsumed;
  final VoiceDriverFactory? voiceDriverFactory;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  final _searchController = TextEditingController();
  final Map<String, bool> _expandedGroups = <String, bool>{};
  final List<String> _desktopAuthorStack = <String>[];
  VoiceSearchController? _voice;
  bool _isDesktop = false;
  bool _localSearchHintDismissed = false;

  late PoemFilterState _defaultFilters;
  late PoemFilterState _filters;
  String _query = '';
  SearchResultCategory? _manualCategory;
  WebSessionController? _webSession;
  Poem? _selectedPoem;
  bool _selectedPoemReviewMode = false;
  List<StudyChunkItem>? _selectedChunks;
  int _selectedChunkIndex = 0;
  int? _lastDesktopChunkId;
  String? _pendingPoemKey;
  int? _pendingChunkId;
  ChunkDisplayMode? _embeddedChunkDisplayMode;
  int _embeddedChunkBeforeContext = 0;
  int _embeddedChunkAfterContext = 0;

  static ChunkDisplayMode? _parseChunkDisplayMode(String? raw) => switch (raw) {
    'hidden' => ChunkDisplayMode.hidden,
    'mistakes' => ChunkDisplayMode.mistakes,
    'revealed' => ChunkDisplayMode.revealed,
    _ => null,
  };

  String get _studyTabName => switch (_filters.status) {
    PoemStatusFilter.mistakes => 'mistakes',
    PoemStatusFilter.unlearned => 'unlearned',
    _ => 'due',
  };

  void _syncHomeSession() {
    final session = _webSession;
    if (session == null) return;
    final selChunks = _selectedChunks;
    final chunkId = selChunks != null && selChunks.isNotEmpty
        ? selChunks[_selectedChunkIndex.clamp(0, selChunks.length - 1)].chunkId
        : _pendingChunkId;
    final poemKey = _selectedPoem?.poemKey ?? _pendingPoemKey;
    session.updateHome(
      (_) => HomeSessionState(
        searchQuery: _query,
        studyOnly: _filters.status == PoemStatusFilter.inStudy,
        customOnly: _filters.source == PoemSourceFilter.my,
        authorFilter: _filters.author,
        languageFilter: _filters.language,
        studyTab: _studyTabName,
        selectedSearchPoemKey: poemKey,
        selectedSearchChunkId: chunkId,
        selectedStudyChunkId: chunkId,
        selectedStudyPoemKey: poemKey,
        embeddedChunkDisplayMode: _embeddedChunkDisplayMode?.name,
        embeddedChunkBeforeContext: _embeddedChunkBeforeContext,
        embeddedChunkAfterContext: _embeddedChunkAfterContext,
      ),
    );
  }

  Future<void> _restoreSavedRoutes(List<SavedRouteState> routes) async {
    if (routes.isEmpty) return;
    final poetry = context.read<PoetryRepository>();
    final study = _maybeReadStudy();
    for (final saved in routes) {
      if (!mounted) return;
      switch (saved) {
        case SavedSettingsRoute():
          _openSettings();
        case SavedReaderRoute():
          _openReaderRoute(
            poemId: saved.poemId,
            poemKey: saved.poemKey,
            language: saved.language,
            reviewMode: saved.reviewMode,
          );
        case SavedChunkReviewRoute():
          if (study == null) continue;
          final items = <StudyChunkItem>[];
          for (final id in saved.chunkIds) {
            final row = await study.getChunkById(id);
            if (row == null) continue;
            final poem = await poetry.getPoemByKey(row.poemKey);
            if (poem == null) continue;
            items.add(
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
            );
          }
          if (!mounted || items.isEmpty) continue;
          final clampedIndex = saved.index.clamp(0, items.length - 1);
          unawaited(
            Navigator.of(context)
                .push(
                  ChunkReviewPage.route(
                    chunks: items,
                    initialIndex: clampedIndex,
                    speechModelId: _resolveSpeechModelId(
                      items[clampedIndex].language,
                    ),
                    onAuthorTap: (author) =>
                        _openAuthor(author, isDesktop: false),
                    initialDisplayMode: _parseChunkDisplayMode(
                      saved.displayMode,
                    ),
                    initialBeforeContext: saved.beforeContext,
                    initialAfterContext: saved.afterContext,
                  ),
                )
                .then((_) {
                  if (mounted) _refreshAfterChange();
                }),
          );
        case SavedRecitationRoute():
          RecitationTarget? target;
          if (saved.targetPoemKey != null || saved.targetPoemId != null) {
            final poem = saved.targetPoemKey != null
                ? await poetry.getPoemByKey(
                    saved.targetPoemKey!,
                    language: saved.targetLanguage,
                  )
                : await poetry.getPoemById(
                    saved.targetPoemId!,
                    language: saved.targetLanguage,
                  );
            if (!mounted) return;
            if (poem != null) {
              final resolvedPoem = poem.bodyDownloaded
                  ? poem
                  : (await poetry.ensurePoemBodyLoaded(
                          poem,
                          language: saved.targetLanguage,
                        ) ??
                        poem);
              if (!mounted) return;
              target = RecitationTarget(
                poemId: resolvedPoem.id,
                poemKey: resolvedPoem.poemKey,
                poemTitle: resolvedPoem.title,
                poemAuthorNames: resolvedPoem.authorNames,
                poemBody: resolvedPoem.body,
                startToken: saved.startToken,
                endToken: saved.endToken,
              );
            }
          }
          final recitationLang = saved.language ?? _activeLanguages.first;
          unawaited(
            Navigator.of(context)
                .push(
                  RecitationPage.route(
                    language: recitationLang,
                    availableLanguages: _activeLanguages,
                    modelId: _resolveSpeechModelId(recitationLang),
                    target: target,
                    autoStart: false,
                  ),
                )
                .then((_) {
                  if (mounted) _refreshAfterChange();
                }),
          );
        case SavedImportPoemRoute():
          Poem? editingPoem;
          if (saved.editingPoemKey != null) {
            editingPoem = await poetry.getPoemByKey(
              saved.editingPoemKey!,
              language: saved.editingPoemLanguage,
            );
            if (!mounted) return;
          }
          unawaited(
            Navigator.of(context)
                .push(
                  ImportPoemPage.route(
                    editingPoem: editingPoem,
                    restoredState: saved,
                  ),
                )
                .then((result) {
                  if (!mounted || result == null) return;
                  _refreshAfterChange();
                }),
          );
      }
    }
  }

  bool get _hasStudy => _maybeReadStudy() != null;

  List<String> get _activeLanguages =>
      (widget.languages != null && widget.languages!.isNotEmpty)
      ? widget.languages!
      : <String>[widget.language];

  StudyRepository? _maybeReadStudy() {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  PoetryRepository? _maybeReadPoetry() {
    try {
      return context.read<PoetryRepository>();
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

  String _resolveVoiceLanguage() => resolveVoiceLanguage(
    activeLanguages: _activeLanguages,
    filterLanguage: _filters.language,
    savedLanguage: _maybeReadPrefs()?.state.lastVoiceLanguage,
  );

  String? _resolveSpeechModelId(String language) => resolveSpeechModelForVoice(
    context,
    language: language,
    overrideModelId: language == widget.language ? widget.speechModelId : null,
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
    final voice = _voice;
    if (voice == null) return;
    if (voice.isOpen) {
      await voice.stopAndKeepQuery();
      return;
    }
    final l10n = context.l10n;
    final lang = _resolveVoiceLanguage();
    await voice.start(
      language: lang,
      availableLanguages: _activeLanguages,
      modelId: _resolveSpeechModelId(lang),
      languageFilter: _filters.language,
      preferredAuthor: _filters.author,
      confirmDownload: _confirmVoiceModelDownload,
      notificationText: l10n.recitationNotificationText,
      permissionDeniedMessage: l10n.microphonePermissionDenied,
    );
  }

  void _stopVoiceIfOpen() {
    final voice = _voice;
    if (voice != null && voice.isOpen) {
      unawaited(voice.stopAndKeepQuery());
    }
  }

  void _handleVoiceEscalation(RecitationHandoff handoff) {
    if (!mounted) {
      // coverage:ignore-start
      unawaited(handoff.driver.dispose());
      unawaited(handoff.cubit.close());
      return;
      // coverage:ignore-end
    }
    final isDesktop = _isDesktop;
    final lang = _voice?.activeLanguage ?? _resolveVoiceLanguage();
    unawaited(
      Navigator.of(context)
          .push(
            RecitationPage.route(
              handoff: handoff,
              language: lang,
              availableLanguages: _activeLanguages,
              modelId: _resolveSpeechModelId(lang),
              escalatedFromSearch: true,
              onBackToSearch: _applyReturnedSearchQuery,
              onAuthorTap: isDesktop
                  ? (author) {
                      Navigator.of(context).pop();
                      _openAuthor(author, isDesktop: true);
                    }
                  : null,
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterChange();
          }),
    );
  }

  void _applyReturnedSearchQuery(String query) {
    if (!mounted) return;
    _setQueryFromVoice(query);
    _load(immediate: true);
  }

  void _setQueryFromVoice(String value) {
    if (!mounted) return;
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    setState(() {
      _query = value;
      _manualCategory = null;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load();
  }

  @override
  void initState() {
    super.initState();
    _defaultFilters = PoemFilterState(
      status: _hasStudy ? PoemStatusFilter.due : PoemStatusFilter.all,
    );
    _filters = _defaultFilters;
    final poetry = _maybeReadPoetry();
    if (poetry != null) {
      AutoDownloadGuard? guard;
      try {
        guard = context.read<AutoDownloadGuard>();
      } on ProviderNotFoundException {
        guard = null;
      }
      _voice = VoiceSearchController(
        poetryRepository: poetry,
        resources: _maybeReadResources(),
        phonemizer: maybeReadPhonemizer(context),
        autoDownloadGuard: guard,
        onCellularAutoDownloadBlocked: (onAllowAlways) {
          if (!mounted) return;
          guard?.maybeNotifyCellularBlocked(
            context,
            onAllowAlways: onAllowAlways,
          );
        },
        driverFactory: widget.voiceDriverFactory,
        onTranscriptChanged: _setQueryFromVoice,
        onClearQuery: _clearQueryState,
        onEscalate: _handleVoiceEscalation,
        onLanguagePersisted: (lang) =>
            unawaited(_maybeReadPrefs()?.setLastVoiceLanguage(lang)),
        modelNameResolver: (modelId) =>
            localizedSpeechModelName(context.l10n, modelId),
      );
    }
    _webSession = maybeReadWebSession(context);
    final pending = _webSession?.peekPendingRestore();
    if (pending != null) {
      _webSession!.beginRestore();
      final home = pending.home;
      _query = home.searchQuery;
      _searchController.text = _query;
      var status = _defaultFilters.status;
      if (home.studyOnly) {
        status = PoemStatusFilter.inStudy;
      } else if (home.studyTab == 'mistakes') {
        status = PoemStatusFilter.mistakes;
      } else if (home.studyTab == 'unlearned') {
        status = PoemStatusFilter.unlearned;
      }
      final validLang =
          home.languageFilter != null &&
              _activeLanguages.contains(home.languageFilter)
          ? home.languageFilter
          : null;
      _filters = _defaultFilters.copyWith(
        status: status,
        source: home.customOnly ? PoemSourceFilter.my : PoemSourceFilter.all,
        author: home.authorFilter,
        clearAuthor: home.authorFilter == null,
        language: validLang,
        clearLanguage: validLang == null,
      );
      _pendingPoemKey = home.selectedSearchPoemKey ?? home.selectedStudyPoemKey;
      _pendingChunkId = home.selectedSearchChunkId ?? home.selectedStudyChunkId;
      _embeddedChunkDisplayMode = _parseChunkDisplayMode(
        home.embeddedChunkDisplayMode,
      );
      _embeddedChunkBeforeContext = home.embeddedChunkBeforeContext;
      _embeddedChunkAfterContext = home.embeddedChunkAfterContext;
    }
    _load(immediate: true);
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          if (mounted) {
            await _restoreSavedRoutes(pending.routes);
          }
        } finally {
          _webSession?.finishRestore();
        }
      });
    }
    if (widget.pendingShare != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _consumePendingShare();
      });
    }
  }

  @override
  void didUpdateWidget(HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.languages != widget.languages ||
        oldWidget.language != widget.language) {
      if (_filters.language != null &&
          !_activeLanguages.contains(_filters.language)) {
        _filters = _filters.copyWith(clearLanguage: true);
        _syncHomeSession();
      }
      _load(immediate: true);
    }
    if (widget.pendingShare != null &&
        !identical(widget.pendingShare, oldWidget.pendingShare)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _consumePendingShare();
      });
    }
  }

  @override
  void dispose() {
    _voice?.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _load({bool immediate = false}) {
    context.read<SearchCubit>().load(
      query: _query,
      activeLanguages: _activeLanguages,
      filters: _filters,
      immediate: immediate,
    );
  }

  void _refreshAfterChange() {
    _load(immediate: true);
  }

  void _clearQueryState() {
    if (!mounted) return;
    _searchController.clear();
    setState(() {
      _query = '';
      _manualCategory = null;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load(immediate: true);
  }

  void _clearQuery() {
    final voice = _voice;
    if (voice != null && voice.isOpen) {
      unawaited(voice.cancel(clearTranscript: true));
      return;
    }
    _clearQueryState();
  }

  void _updateFilters(PoemFilterState next) {
    _stopVoiceIfOpen();
    setState(() {
      _filters = next;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load(immediate: true);
  }

  void _searchEverywhere() {
    _stopVoiceIfOpen();
    setState(() {
      _filters = _filters.copyWith(
        status: PoemStatusFilter.all,
        source: PoemSourceFilter.all,
      );
      _manualCategory = null;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load(immediate: true);
  }

  void _openAuthor(String authorName, {required bool isDesktop}) {
    _stopVoiceIfOpen();
    if (isDesktop) {
      setState(() {
        if (_desktopAuthorStack.isEmpty ||
            _desktopAuthorStack.last != authorName) {
          _desktopAuthorStack.add(authorName);
        }
      });
      return;
    }
    unawaited(
      Navigator.of(context)
          .push(
            AuthorPage.route(
              authorName: authorName,
              activeLanguages: _activeLanguages,
              speechModelId: widget.speechModelId,
              onStudyChanged: _refreshAfterChange,
              voiceDriverFactory: widget.voiceDriverFactory,
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterChange();
          }),
    );
  }

  void _consumePendingShare() {
    final share = widget.pendingShare;
    if (share == null) return;
    widget.onPendingShareConsumed?.call();
    switch (share) {
      case SharedText(:final text, :final subject):
        final trimmed = text.trim();
        if (looksLikeHttpUrl(trimmed)) {
          unawaited(_openImport(initialUrl: trimmed));
        } else {
          final body = normalizeImportedBody(text);
          final title = subject?.trim() ?? '';
          final cleaned = cleanImportedMetadata(
            ImportedWorkDraft(
              title: title,
              body: body,
            ),
          );
          unawaited(
            _openImport(
              initialDraft: cleaned.copyWith(
                language: detectPoemLanguage(
                  '${cleaned.title}\n${cleaned.body}',
                ),
              ),
            ),
          );
        }
      case SharedFile(:final fileName, :final bytes):
        final draft = parseImportedTextFile(fileName: fileName, bytes: bytes);
        unawaited(_openImport(initialDraft: draft));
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

  Future<void> _openImportFromSearch() {
    final draft = buildSearchImportDraft(
      author: _filters.author,
      filterLanguage: _filters.language,
      activeLanguages: _activeLanguages,
    );
    return _openImport(initialDraft: draft, clearQueryOnSave: true);
  }

  SelectedSpeechModel? _maybeReadSelectedSpeechModel(BuildContext context) {
    try {
      return context.read<SelectedSpeechModel>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _openImport({
    ImportedWorkDraft? initialDraft,
    String? initialUrl,
    bool clearQueryOnSave = false,
  }) async {
    _stopVoiceIfOpen();
    final result = await Navigator.of(context).push(
      ImportPoemPage.route(
        initialDraft: initialDraft,
        initialUrl: initialUrl,
      ),
    );
    if (!mounted || result == null) return;
    final isDesktop = MediaQuery.sizeOf(context).width >= 840;
    final poem = result.poem;
    final clearAuthor =
        clearQueryOnSave &&
        _filters.author != null &&
        normalizeForSearch(poem.authorNames) !=
            normalizeForSearch(_filters.author!);
    final isMyWork = result is ImportPoemSaved || isUserPoemKey(poem.poemKey);
    setState(() {
      if (clearQueryOnSave) {
        _searchController.clear();
        _query = '';
        _manualCategory = null;
        _pendingPoemKey = null;
        _pendingChunkId = null;
      }
      _filters = _filters.copyWith(
        status: PoemStatusFilter.all,
        source: isMyWork ? PoemSourceFilter.my : PoemSourceFilter.all,
        clearAuthor: clearAuthor,
      );
      _selectedPoem = poem;
      _selectedPoemReviewMode = false;
      _selectedChunks = null;
    });
    _syncHomeSession();
    _load(immediate: true);
    if (!isDesktop) {
      _openReaderMobile(poem);
    }
  }

  void _openSettings() {
    _stopVoiceIfOpen();
    final selectedModel = _maybeReadSelectedSpeechModel(context);
    unawaited(
      Navigator.of(context)
          .push(
            SettingsPage.route(
              language: widget.language,
              languages: widget.corpusLanguages ?? _activeLanguages,
              initialModelId: widget.speechModelId,
              initialModelsByLanguage: selectedModel?.byLanguage,
              onModelChanged: widget.onSpeechModelChanged,
              onLanguageModelChanged: (lang, id) =>
                  widget.onSpeechModelChanged?.call(id, language: lang),
              onToggleLanguage: widget.onToggleLanguage,
              onFtsModuleChanged: widget.onFtsModuleChanged,
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterChange();
          }),
    );
  }

  void _openReaderRoute({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
  }) {
    _stopVoiceIfOpen();
    unawaited(
      Navigator.of(context)
          .push(
            ReaderPage.route(
              poemId: poemId,
              poemKey: poemKey,
              language: language,
              reviewMode: reviewMode,
              onAuthorTap: (author) {
                _openAuthor(author, isDesktop: false);
              },
              onPoemChanged: _refreshAfterChange,
              onPoemDeleted: () {
                if (_selectedPoem?.poemKey == poemKey) {
                  setState(() {
                    _selectedPoem = null;
                    _selectedPoemReviewMode = false;
                  });
                  _syncHomeSession();
                }
                _refreshAfterChange();
              },
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterChange();
          }),
    );
  }

  void _openReaderMobile(Poem poem, {bool reviewMode = false}) {
    _openReaderRoute(
      poemId: poem.id,
      poemKey: poem.poemKey,
      language: poem.language,
      reviewMode: reviewMode,
    );
  }

  Future<void> _openPoemByKey(
    String poemKey,
    String lang, {
    required bool isDesktop,
    bool reviewMode = false,
  }) async {
    _stopVoiceIfOpen();
    final poetry = context.read<PoetryRepository>();
    final poem = await poetry.getPoemByKey(poemKey, language: lang);
    if (!mounted || poem == null) return;
    if (isDesktop) {
      setState(() {
        _selectedPoem = poem;
        _selectedPoemReviewMode = reviewMode;
        _selectedChunks = null;
        _pendingPoemKey = null;
        _pendingChunkId = null;
      });
      _syncHomeSession();
    } else {
      _openReaderMobile(poem, reviewMode: reviewMode);
    }
  }

  void _openChunks(
    List<StudyChunkItem> chunks,
    int index, {
    required bool isDesktop,
  }) {
    if (chunks.isEmpty) return;
    _stopVoiceIfOpen();
    if (isDesktop) {
      setState(() {
        _selectedChunks = chunks;
        _selectedChunkIndex = index;
        _selectedPoem = null;
        _selectedPoemReviewMode = false;
        _pendingPoemKey = null;
        _pendingChunkId = null;
      });
      _syncHomeSession();
      return;
    }
    unawaited(
      Navigator.of(context)
          .push(
            ChunkReviewPage.route(
              chunks: chunks,
              initialIndex: index,
              speechModelId: _resolveSpeechModelId(chunks[index].language),
              onAuthorTap: (author) => _openAuthor(author, isDesktop: false),
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterChange();
          }),
    );
  }

  Future<void> _removeChunk(StudyChunkItem item) async {
    final confirmed = await confirmRemoveChunkFromStudy(context);
    if (!confirmed || !mounted) return;
    final removed = await context.read<SearchCubit>().removeChunk(item.chunkId);
    if (removed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.removedChunkFromStudy)),
      );
    }
  }

  Future<void> _removePoem(String poemKey) async {
    final confirmed = await confirmRemovePoemFromStudy(context);
    if (!confirmed || !mounted) return;
    await context.read<SearchCubit>().removePoem(poemKey);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.removedFromStudy)),
      );
    }
  }

  SearchResultCategory _resolveCategory(SearchLoaded state) {
    final manual = _manualCategory;
    if (manual != null) return manual;
    if (isStrongAuthorQuery(state.queryText, state.authors)) {
      return SearchResultCategory.authors;
    }
    if (state.poems.isNotEmpty) return SearchResultCategory.poems;
    if (state.authors.isNotEmpty) return SearchResultCategory.authors;
    if (state.studyGroups.isNotEmpty) return SearchResultCategory.passages;
    return SearchResultCategory.poems;
  }

  (StudyChunkItem?, List<StudyChunkItem>, int, Poem?) _resolveDesktopDetail(
    SearchLoaded state,
  ) {
    final selChunks = _selectedChunks;
    if (selChunks != null && selChunks.isNotEmpty) {
      final safeIdx = _selectedChunkIndex.clamp(0, selChunks.length - 1);
      final target = selChunks[safeIdx];
      final liveById = <int, StudyChunkItem>{
        for (final c in state.chunks) c.chunkId: c,
      };
      final live = liveById[target.chunkId];
      if (live != null) {
        final refreshed = <StudyChunkItem>[
          for (final item in selChunks) liveById[item.chunkId] ?? item,
        ];
        return (live, refreshed, safeIdx, null);
      }
    }
    if (_pendingChunkId != null) {
      final idx = state.chunks.indexWhere((c) => c.chunkId == _pendingChunkId);
      if (idx >= 0) {
        return (state.chunks[idx], state.chunks, idx, null);
      }
    }
    final selPoem = _selectedPoem;
    if (selPoem != null) {
      return (null, const <StudyChunkItem>[], 0, selPoem);
    }
    if (_pendingPoemKey != null) {
      final pending = state.poems
          .where((p) => p.poemKey == _pendingPoemKey)
          .firstOrNull;
      if (pending != null) {
        return (null, const <StudyChunkItem>[], 0, pending);
      }
    }
    if (_query.trim().isEmpty && _filters.status.isChunkQueue) {
      if (state.chunks.isNotEmpty) {
        return (state.chunks.first, state.chunks, 0, null);
      }
    }
    if (state.poems.isNotEmpty) {
      return (null, const <StudyChunkItem>[], 0, state.poems.first);
    }
    return (null, const <StudyChunkItem>[], 0, null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        _isDesktop = isDesktop;

        if (isDesktop) {
          final currentAuthor = _desktopAuthorStack.lastOrNull;
          return Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 396,
                  child: Material(
                    color: scheme.surfaceContainerLow,
                    child: currentAuthor != null
                        ? AuthorView(
                            key: ValueKey('desktop-author-$currentAuthor'),
                            authorName: currentAuthor,
                            activeLanguages: _activeLanguages,
                            embedded: true,
                            speechModelId: widget.speechModelId,
                            voiceDriverFactory: widget.voiceDriverFactory,
                            selectedPoemKey: _selectedPoem?.poemKey,
                            selectedChunkId:
                                _selectedChunks != null &&
                                    _selectedChunks!.isNotEmpty
                                ? _selectedChunks![_selectedChunkIndex.clamp(
                                        0,
                                        _selectedChunks!.length - 1,
                                      )]
                                      .chunkId
                                : null,
                            onBack: () {
                              setState(_desktopAuthorStack.removeLast);
                              _refreshAfterChange();
                            },
                            onSelectPoem: (poem) {
                              setState(() {
                                _selectedPoem = poem;
                                _selectedChunks = null;
                              });
                            },
                            onSelectChunks: (chunks, idx) {
                              setState(() {
                                _selectedChunks = chunks;
                                _selectedChunkIndex = idx;
                                _selectedPoem = null;
                              });
                            },
                            onStudyChanged: _refreshAfterChange,
                          )
                        : _buildHomeColumn(
                            isDesktop: true,
                            theme: theme,
                            l10n: l10n,
                          ),
                  ),
                ),
                VerticalDivider(width: 1, color: scheme.outlineVariant),
                Expanded(child: _buildDesktopDetailPane()),
              ],
            ),
          );
        }

        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: _buildHomeColumn(
              isDesktop: false,
              theme: theme,
              l10n: l10n,
            ),
          ),
        );
      },
    );
  }

  Widget _buildHomeColumn({
    required bool isDesktop,
    required ThemeData theme,
    required AppLocalizations l10n,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isDesktop)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
            child: Row(
              children: [
                const MnemeLogo(size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.appTitle,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  key: const ValueKey('home-import-button'),
                  tooltip: l10n.importWork,
                  icon: const Icon(Icons.add),
                  onPressed: _openImport,
                ),
                IconButton(
                  key: const ValueKey('home-settings-button'),
                  tooltip: l10n.settings,
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: _openSettings,
                ),
              ],
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            isDesktop ? 12 : 16,
            isDesktop ? 0 : 10,
            isDesktop ? 12 : 16,
            8,
          ),
          child: _buildSearchBar(showHeaderActions: !isDesktop),
        ),
        BlocBuilder<SearchCubit, SearchState>(
          builder: (context, state) {
            final studiedByAuthor = state is SearchLoaded
                ? state.studiedCountByAuthor
                : const <String, int>{};
            return GitHubFilterBar(
              filters: _filters,
              defaultFilters: _defaultFilters,
              activeLanguages: _activeLanguages,
              showStudyStatuses: _hasStudy,
              studiedCountByAuthor: studiedByAuthor,
              loadAuthors: () => context
                  .read<PoetryRepository>()
                  .getAllAuthorItems(_activeLanguages),
              onChanged: _updateFilters,
            );
          },
        ),
        Expanded(
          child: BlocBuilder<SearchCubit, SearchState>(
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
                SearchLoaded() => _buildLoadedContent(
                  state,
                  isDesktop: isDesktop,
                ),
              };
            },
          ),
        ),
        if (_voice case final voice?)
          VoiceSearchDock(
            controller: voice,
            onStop: () => unawaited(voice.stopAndKeepQuery()),
            onCancel: () => unawaited(voice.cancel()),
            onRetry: () => unawaited(
              voice.retry(confirmDownload: _confirmVoiceModelDownload),
            ),
            onLanguageSelected: (lang) => unawaited(
              voice.switchLanguage(
                lang,
                modelId: _resolveSpeechModelId(lang),
                confirmDownload: _confirmVoiceModelDownload,
              ),
            ),
          ),
      ],
    );
  }

  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(36, 48),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );

  Widget _buildSearchBar({required bool showHeaderActions}) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final voice = _voice;
    return SearchBar(
      key: const ValueKey('home-search-input'),
      controller: _searchController,
      elevation: const WidgetStatePropertyAll<double>(0),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsetsDirectional.only(start: 12, end: 8),
      ),
      leading: const Icon(Icons.search),
      trailing: [
        if (_query.isNotEmpty)
          IconButton(
            key: const ValueKey('home-search-clear'),
            style: _searchBarActionStyle,
            tooltip: l10n.clearSearch,
            icon: const Icon(Icons.close),
            onPressed: _clearQuery,
          ),
        if (voice != null)
          ListenableBuilder(
            listenable: voice,
            builder: (context, _) {
              final active = voice.isOpen;
              return IconButton(
                key: const ValueKey('home-voice-search-button'),
                style: _searchBarActionStyle,
                tooltip: active ? l10n.stop : l10n.voiceSearchTooltip,
                color: active ? scheme.primary : null,
                icon: Icon(active ? Icons.stop_circle_outlined : Icons.mic),
                onPressed: () => unawaited(_toggleVoiceSearch()),
              );
            },
          ),
        if (showHeaderActions) ...[
          IconButton(
            key: const ValueKey('home-import-button'),
            style: _searchBarActionStyle,
            tooltip: l10n.importWork,
            icon: const Icon(Icons.add),
            onPressed: () => unawaited(_openImport()),
          ),
          IconButton(
            key: const ValueKey('home-settings-button'),
            style: _searchBarActionStyle,
            tooltip: l10n.settings,
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ],
      hintText: _filters.author != null
          ? l10n.searchInAuthorHint(_filters.author!)
          : l10n.searchAllLibraryHint,
      onChanged: (value) {
        _stopVoiceIfOpen();
        setState(() {
          _query = value;
          _manualCategory = null;
          _selectedPoem = null;
          _selectedChunks = null;
          _pendingPoemKey = null;
          _pendingChunkId = null;
        });
        _syncHomeSession();
        _load();
      },
    );
  }

  Widget _buildSearchCopyrightFooter() {
    Widget buildBar() {
      final voice = _voice;
      final bar = MissingPoemFooterBar(
        onAdd: () => unawaited(_openImportFromSearch()),
        onDismiss: _dismissSearchCopyrightHint,
      );
      if (voice == null) return bar;
      return ListenableBuilder(
        listenable: voice,
        builder: (context, _) => voice.isOpen ? const SizedBox.shrink() : bar,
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

  Widget _buildLoadedContent(
    SearchLoaded state, {
    required bool isDesktop,
  }) {
    final hasQuery = state.queryText.isNotEmpty;
    final category = hasQuery ? _resolveCategory(state) : null;
    final showLangBadge =
        _activeLanguages.length > 1 && _filters.language == null;
    const bottomPad = 24.0;
    final counts = state.wholeLibraryCounts;
    final hasRestrictedLibraryMatches =
        state.filters.restrictsLibrary &&
        counts != null &&
        (counts.authors > 0 || counts.poems > 0);
    final supportsCopyrightHint =
        hasQuery &&
        (category == SearchResultCategory.poems ||
            category == SearchResultCategory.authors) &&
        !hasRestrictedLibraryMatches;
    final categoryHasResults = switch (category) {
      SearchResultCategory.poems => state.poems.isNotEmpty,
      SearchResultCategory.authors => state.authors.isNotEmpty,
      SearchResultCategory.passages => state.studyGroups.isNotEmpty,
      null => false,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasQuery && category != null)
          _SearchCategoryTabs(
            selected: category,
            authorsCount: state.authors.length,
            poemsCount: state.poems.length,
            passagesCount: state.totalStudyItems,
            onSelected: (next) => setState(() => _manualCategory = next),
          ),
        Expanded(
          child: hasQuery && category != null
              ? _buildSearchCategoryBody(
                  state,
                  category: category,
                  isDesktop: isDesktop,
                  showLangBadge: showLangBadge,
                  bottomPad: bottomPad,
                  showCopyrightHint: supportsCopyrightHint,
                )
              : _buildBrowseBody(
                  state,
                  isDesktop: isDesktop,
                  showLangBadge: showLangBadge,
                  bottomPad: bottomPad,
                ),
        ),
        if (supportsCopyrightHint && categoryHasResults)
          _buildSearchCopyrightFooter(),
      ],
    );
  }

  Widget _buildSearchCategoryBody(
    SearchLoaded state, {
    required SearchResultCategory category,
    required bool isDesktop,
    required bool showLangBadge,
    required double bottomPad,
    required bool showCopyrightHint,
  }) {
    final counts = state.wholeLibraryCounts;
    final banner =
        state.filters.restrictsLibrary &&
            counts != null &&
            (counts.authors > 0 || counts.poems > 0)
        ? _SearchEverywhereBanner(
            authors: counts.authors,
            poems: counts.poems,
            onSearchEverywhere: _searchEverywhere,
          )
        : null;

    if (category == SearchResultCategory.poems && state.poems.isNotEmpty) {
      final headerItems = <Widget>[
        ?banner,
        if (state.semanticActive)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Chip(
                key: const ValueKey('search-hybrid-chip'),
                avatar: const Icon(Icons.auto_awesome_outlined, size: 16),
                label: Text(context.l10n.hybridSearchBadge),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
      ];
      final footerCount = state.hasMorePoems ? 1 : 0;
      return ListView.builder(
        key: ValueKey(
          'home-search-poems-${state.queryText}-${state.filters.hashCode}',
        ),
        padding: EdgeInsets.only(bottom: bottomPad),
        itemCount: headerItems.length + state.poems.length + footerCount,
        itemBuilder: (context, index) {
          if (index < headerItems.length) return headerItems[index];
          final poemIndex = index - headerItems.length;
          if (poemIndex >= state.poems.length) {
            return AutoLoadMoreTrigger(
              key: ValueKey('home-auto-load-${state.poems.length}'),
              onLoadMore: context.read<SearchCubit>().loadMore,
            );
          }
          final poem = state.poems[poemIndex];
          return PoemListTile(
            poem: poem,
            inStudy: state.studiedPoemKeys.contains(poem.poemKey),
            isEdited: state.editedCorpusPoemKeys.contains(poem.poemKey),
            showLangBadge: showLangBadge,
            selected: isDesktop && _selectedPoem?.poemKey == poem.poemKey,
            onAuthorTap: (author) => _openAuthor(author, isDesktop: isDesktop),
            onTap: () {
              _stopVoiceIfOpen();
              if (isDesktop) {
                setState(() {
                  _selectedPoem = poem;
                  _selectedChunks = null;
                });
              } else {
                _openReaderMobile(poem);
              }
            },
          );
        },
      );
    }

    final items = switch (category) {
      SearchResultCategory.authors =>
        state.authors.isEmpty
            ? <Widget>[
                _buildEmptySearch(
                  showClear: banner == null,
                  showCopyrightHint: showCopyrightHint,
                ),
              ]
            : <Widget>[
                for (final item in state.authors)
                  AuthorListTile(
                    item: item,
                    studiedCount:
                        state.studiedCountByAuthor[item.author.name] ?? 0,
                    onTap: () => _openAuthor(
                      item.author.name,
                      isDesktop: isDesktop,
                    ),
                  ),
              ],
      SearchResultCategory.poems => <Widget>[
        _buildEmptySearch(
          showClear: banner == null,
          showCopyrightHint: showCopyrightHint,
        ),
      ],
      SearchResultCategory.passages =>
        state.studyGroups.isEmpty
            ? <Widget>[
                _buildEmptySearch(
                  showClear: banner == null,
                  showCopyrightHint: showCopyrightHint,
                ),
              ]
            : _buildStudyGroupWidgets(
                state,
                isDesktop: isDesktop,
                showLangBadge: showLangBadge,
              ),
    };

    return ListView(
      padding: EdgeInsets.only(bottom: bottomPad),
      children: [?banner, ...items],
    );
  }

  Widget _buildBrowseBody(
    SearchLoaded state, {
    required bool isDesktop,
    required bool showLangBadge,
    required double bottomPad,
  }) {
    final l10n = context.l10n;
    if (_filters.status.isChunkQueue) {
      if (state.studyGroups.isEmpty) {
        return ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPad),
          children: [
            if (state.pausedCount > 0) _buildPausedBanner(state.pausedCount),
            _EmptyStudyState(
              status: _filters.status,
              onShowAll: () => _updateFilters(
                _filters.copyWith(status: PoemStatusFilter.all),
              ),
              onImport: () => unawaited(_openImport()),
            ),
          ],
        );
      }
      return ListView(
        padding: EdgeInsets.only(bottom: bottomPad),
        children: [
          if (state.pausedCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _buildPausedBanner(state.pausedCount),
            ),
          ..._buildStudyGroupWidgets(
            state,
            isDesktop: isDesktop,
            showLangBadge: showLangBadge,
          ),
        ],
      );
    }

    if (state.poems.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.noSearchResults),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey('study-empty-import-button'),
                onPressed: () => unawaited(_openImport()),
                icon: const Icon(Icons.add),
                label: Text(l10n.importYourFirstWork),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      key: ValueKey('home-browse-poems-${state.filters.hashCode}'),
      padding: EdgeInsets.only(bottom: bottomPad),
      itemCount: state.poems.length + (state.hasMorePoems ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= state.poems.length) {
          return AutoLoadMoreTrigger(
            key: ValueKey('home-auto-load-${state.poems.length}'),
            onLoadMore: context.read<SearchCubit>().loadMore,
          );
        }
        final poem = state.poems[index];
        return PoemListTile(
          poem: poem,
          inStudy: state.studiedPoemKeys.contains(poem.poemKey),
          isEdited: state.editedCorpusPoemKeys.contains(poem.poemKey),
          showLangBadge: showLangBadge,
          selected: isDesktop && _selectedPoem?.poemKey == poem.poemKey,
          onAuthorTap: (author) => _openAuthor(author, isDesktop: isDesktop),
          onTap: () {
            _stopVoiceIfOpen();
            if (isDesktop) {
              setState(() {
                _selectedPoem = poem;
                _selectedChunks = null;
              });
            } else {
              _openReaderMobile(poem);
            }
          },
        );
      },
    );
  }

  List<Widget> _buildStudyGroupWidgets(
    SearchLoaded state, {
    required bool isDesktop,
    required bool showLangBadge,
  }) {
    final l10n = context.l10n;
    final allChunks = [for (final g in state.studyGroups) ...g.chunks];
    final selectedChunkId =
        isDesktop && _selectedChunks != null && _selectedChunks!.isNotEmpty
        ? _selectedChunks![_selectedChunkIndex.clamp(
                0,
                _selectedChunks!.length - 1,
              )]
              .chunkId
        : null;

    return [
      if (allChunks.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: FilledButton.icon(
            key: const ValueKey('study-practice-all'),
            onPressed: () => _openChunks(allChunks, 0, isDesktop: isDesktop),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(l10n.startPractice(allChunks.length)),
          ),
        ),
      for (final group in state.studyGroups)
        StudyPoemGroupTile(
          group: group,
          statusFilter: _filters.status,
          expanded: _expandedGroups[group.poemKey] ?? group.defaultExpanded,
          selectedChunkId: selectedChunkId,
          selectedWholePoemKey: isDesktop ? _selectedPoem?.poemKey : null,
          showLangBadge: showLangBadge,
          onToggleExpanded: () {
            setState(() {
              final current =
                  _expandedGroups[group.poemKey] ?? group.defaultExpanded;
              _expandedGroups[group.poemKey] = !current;
            });
          },
          onAuthorTap: (author) => _openAuthor(author, isDesktop: isDesktop),
          onChunkTap: (chunks, idx) =>
              _openChunks(chunks, idx, isDesktop: isDesktop),
          onPoemTap: () => unawaited(
            _openPoemByKey(
              group.poemKey,
              group.language,
              isDesktop: isDesktop,
              reviewMode:
                  group.wholePoemDue != null && _filters.status.isChunkQueue,
            ),
          ),
          onPracticePoem: () =>
              _openChunks(group.chunks, 0, isDesktop: isDesktop),
          onRemoveChunk: (item) => unawaited(_removeChunk(item)),
          onRemovePoem: () => unawaited(_removePoem(group.poemKey)),
        ),
    ];
  }

  Widget _buildPausedBanner(int pausedCount) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return Card(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.pause_circle_outline,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.pausedLanguagesNote(pausedCount),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              onPressed: _openSettings,
              child: Text(l10n.openSettings),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptySearch({
    required bool showClear,
    required bool showCopyrightHint,
  }) {
    return MissingPoemEmptyState(
      showCopyrightHint: showCopyrightHint,
      onAdd: () => unawaited(_openImportFromSearch()),
      onClear: showClear ? _clearQuery : null,
    );
  }

  void _handleDesktopChunkCompleted(
    int chunkId,
    List<StudyChunkItem> currentList,
  ) {
    final remaining = currentList.where((c) => c.chunkId != chunkId).toList();
    if (remaining.isNotEmpty) {
      setState(() {
        _selectedChunks = remaining;
        _selectedChunkIndex = 0;
        _pendingChunkId = remaining.first.chunkId;
      });
      _syncHomeSession();
    }
    _refreshAfterChange();
  }

  Widget _buildDesktopDetailPane() {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return BlocBuilder<SearchCubit, SearchState>(
      builder: (context, state) {
        if (state is SearchLoaded) {
          final (chunk, chunkList, chunkIdx, poem) = _resolveDesktopDetail(
            state,
          );
          if (chunk != null) {
            if (chunk.chunkId != _lastDesktopChunkId) {
              if (_lastDesktopChunkId != null) {
                _embeddedChunkDisplayMode = null;
                _embeddedChunkBeforeContext = 0;
                _embeddedChunkAfterContext = 0;
              }
              _lastDesktopChunkId = chunk.chunkId;
            }
            return ChunkReviewPage(
              key: ValueKey('desktop-chunk-${chunk.chunkId}'),
              chunks: chunkList,
              initialIndex: chunkIdx,
              speechModelId: _resolveSpeechModelId(chunk.language),
              embedded: true,
              onAuthorTap: (author) => _openAuthor(author, isDesktop: true),
              onCompleted: () =>
                  _handleDesktopChunkCompleted(chunk.chunkId, chunkList),
              initialDisplayMode: _embeddedChunkDisplayMode,
              initialBeforeContext: _embeddedChunkBeforeContext,
              initialAfterContext: _embeddedChunkAfterContext,
              onViewStateChanged: (mode, before, after) {
                _embeddedChunkDisplayMode = mode;
                _embeddedChunkBeforeContext = before;
                _embeddedChunkAfterContext = after;
                _syncHomeSession();
              },
            );
          }
          if (poem != null) {
            final isReview =
                _selectedPoemReviewMode &&
                _selectedPoem?.poemKey == poem.poemKey;
            return _EmbeddedPoemPreview(
              key: ValueKey('desktop-poem-${poem.poemKey}-$isReview'),
              poem: poem,
              reviewMode: isReview,
              onAuthorTap: (author) => _openAuthor(author, isDesktop: true),
              onStudyChanged: _refreshAfterChange,
              onPoemChanged: _refreshAfterChange,
              onReviewCompleted: () {
                setState(() {
                  _selectedPoem = null;
                  _selectedPoemReviewMode = false;
                });
                _refreshAfterChange();
              },
              onPoemDeleted: () {
                setState(() {
                  _selectedPoem = null;
                  _selectedPoemReviewMode = false;
                });
                _refreshAfterChange();
              },
            );
          }
        }
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              l10n.searchEmptyPrompt,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        );
      },
    );
  }
}

class _SearchCategoryTabs extends StatelessWidget {
  const _SearchCategoryTabs({
    required this.selected,
    required this.authorsCount,
    required this.poemsCount,
    required this.passagesCount,
    required this.onSelected,
  });

  final SearchResultCategory selected;
  final int authorsCount;
  final int poemsCount;
  final int passagesCount;
  final ValueChanged<SearchResultCategory> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final tabs = [
      (
        category: SearchResultCategory.authors,
        label: l10n.searchTabAuthors,
        count: authorsCount,
        key: const ValueKey('search-tab-authors'),
      ),
      (
        category: SearchResultCategory.poems,
        label: l10n.searchTabPoems,
        count: poemsCount,
        key: const ValueKey('search-tab-poems'),
      ),
      (
        category: SearchResultCategory.passages,
        label: l10n.searchTabPassages,
        count: passagesCount,
        key: const ValueKey('search-tab-passages'),
      ),
    ];

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          for (final tab in tabs)
            Expanded(
              child: InkWell(
                key: tab.key,
                onTap: () => onSelected(tab.category),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 6,
                  ),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        width: 2,
                        color: selected == tab.category
                            ? scheme.primary
                            : Colors.transparent,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          tab.label,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: selected == tab.category
                                    ? scheme.onSurface
                                    : scheme.onSurfaceVariant,
                                fontWeight: selected == tab.category
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: selected == tab.category
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          child: Text(
                            '${tab.count}',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: selected == tab.category
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SearchEverywhereBanner extends StatelessWidget {
  const _SearchEverywhereBanner({
    required this.authors,
    required this.poems,
    required this.onSearchEverywhere,
  });

  final int authors;
  final int poems;
  final VoidCallback onSearchEverywhere;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Card(
        color: scheme.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.searchFilterRestrictedBanner,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.searchWholeLibraryCounts(authors, poems),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                key: const ValueKey('search-fallback-library'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: onSearchEverywhere,
                child: Text(l10n.searchEverywhere),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyStudyState extends StatelessWidget {
  const _EmptyStudyState({
    required this.status,
    required this.onShowAll,
    required this.onImport,
  });

  final PoemStatusFilter status;
  final VoidCallback onShowAll;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final title = switch (status) {
      PoemStatusFilter.mistakes => l10n.noMistakeChunks,
      PoemStatusFilter.unlearned => l10n.noUnlearnedChunks,
      _ => l10n.nothingDue,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.done_all_outlined,
            size: 40,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            l10n.nothingDueHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('home-empty-show-all'),
                onPressed: onShowAll,
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(l10n.showAllLibrary),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('study-empty-import-button'),
                onPressed: onImport,
                icon: const Icon(Icons.add),
                label: Text(l10n.importYourFirstWork),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmbeddedPoemPreview extends StatelessWidget {
  const _EmbeddedPoemPreview({
    required this.poem,
    required this.onAuthorTap,
    required this.onStudyChanged,
    required this.onPoemChanged,
    required this.onPoemDeleted,
    this.reviewMode = false,
    this.onReviewCompleted,
    super.key,
  });

  final Poem poem;
  final ValueChanged<String> onAuthorTap;
  final VoidCallback onStudyChanged;
  final VoidCallback onPoemChanged;
  final VoidCallback onPoemDeleted;
  final bool reviewMode;
  final VoidCallback? onReviewCompleted;

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          ReaderCubit(
            context.read<PoetryRepository>(),
            _maybeReadStudy(context),
            // ignore: discarded_futures -- fire and forget
          )..load(
            poem.id,
            poemKey: poem.poemKey,
            language: poem.language,
          ),
      child: ReaderView(
        reviewMode: reviewMode,
        embedded: true,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
        onReviewCompleted: onReviewCompleted,
      ),
    );
  }
}
