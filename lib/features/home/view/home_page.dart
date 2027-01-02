import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/view/app.dart' show StudyReminderSyncTrigger;
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/app/widgets/resizable_two_pane.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/import/share_intent_service.dart';
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/features/reminders/widgets/reminder_opt_in_card.dart';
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
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';

/// Picks the corpus language that the inline search-index prompt targets.
String resolveSearchPromptLanguage({
  required List<String> activeLanguages,
  required String queryText,
  String? languageFilter,
  String? localeLanguageCode,
}) {
  if (languageFilter != null) return languageFilter;
  if (activeLanguages.length > 1) {
    if (activeLanguages.contains('ru') &&
        RegExp(r'[\u0400-\u04FF]').hasMatch(queryText)) {
      return 'ru';
    }
    if (activeLanguages.contains('en') &&
        RegExp('[A-Za-z]').hasMatch(queryText)) {
      return 'en';
    }
    if (localeLanguageCode != null &&
        activeLanguages.contains(localeLanguageCode)) {
      return localeLanguageCode;
    }
  }
  return activeLanguages.first;
}

/// Unified top-level screen combining a fixed [SearchBar] with integrated voice
/// search, an always-visible GitHub-for-Android style filter bar, search
/// category tabs, flat poem rows, collapsible study groups, and ubiquitous
/// clickable author navigation:
/// - Mobile (`< 840dp`): single column with bottom-sheet pickers and a
///   non-modal bottom voice search dock; tapping an author pushes [AuthorPage].
/// - Desktop/Web (`>= 840dp`): 2-pane split with a resizable left column
///   (`396dp` default, which swaps in `AuthorView` with a back button) and
///   a live right preview pane.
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
    this.pendingOpenDue = false,
    this.onPendingOpenDueConsumed,
    this.voiceDriverFactory,
    this.platform,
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
  final bool pendingOpenDue;
  final VoidCallback? onPendingOpenDueConsumed;
  final VoiceDriverFactory? voiceDriverFactory;
  final TargetPlatform? platform;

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
    bool pendingOpenDue = false,
    VoidCallback? onPendingOpenDueConsumed,
    VoiceDriverFactory? voiceDriverFactory,
    TargetPlatform? platform,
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
        pendingOpenDue: pendingOpenDue,
        onPendingOpenDueConsumed: onPendingOpenDueConsumed,
        voiceDriverFactory: voiceDriverFactory,
        platform: platform,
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
        pendingOpenDue: pendingOpenDue,
        onPendingOpenDueConsumed: onPendingOpenDueConsumed,
        voiceDriverFactory: voiceDriverFactory,
        platform: platform,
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
    this.pendingOpenDue = false,
    this.onPendingOpenDueConsumed,
    this.voiceDriverFactory,
    this.platform,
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
  final bool pendingOpenDue;
  final VoidCallback? onPendingOpenDueConsumed;
  final VoiceDriverFactory? voiceDriverFactory;
  final TargetPlatform? platform;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  final _searchController = TextEditingController();
  final Map<String, bool> _expandedGroups = <String, bool>{};
  final List<({String author, String initialQuery})> _desktopAuthorStack =
      <({String author, String initialQuery})>[];
  String _desktopAuthorQuery = '';
  VoiceSearchController? _voice;
  RecitationHandoff? _activeRecitation;
  String? _recitationLanguage;
  String? _recitationModelId;
  final RecitationSessionController _recitationController =
      RecitationSessionController();
  bool _localSearchHintDismissed = false;
  bool _localSearchIndexPromptDismissed = false;
  bool _enablingReminders = false;
  bool _autoLandedSection = false;
  bool _pendingRestore = false;
  bool _explicitStartupUsed = false;
  String? _lastAppliedPresetId;
  List<PoemFilterPreset> _localPresets = kDefaultFilterPresets;
  String? _localStartupPresetId;
  double _localLeftPaneWidth = AppPreferencesCubit.defaultLeftPaneWidth;
  CorpusManifest? _indexManifest;
  bool _indexManifestAttempted = false;
  bool _indexInstalling = false;
  bool _indexInstallCanceled = false;
  ResourcePhase _indexPhase = ResourcePhase.downloading;
  int _indexReceivedBytes = 0;
  int _indexTotalBytes = 0;
  List<String> _indexActiveResourceIds = const <String>[];
  StreamSubscription<ResourceState>? _indexProgressSub;
  Object? _indexInstallError;
  String? _indexLastKind;
  String? _indexLastLang;

  static const PoemFilterState _defaultFilters = PoemFilterState();
  late PoemFilterState _filters;
  String _query = '';
  bool _authorsExpanded = false;
  bool _passagesExpanded = false;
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
    final activePreset = _resolveActivePreset();
    session.updateHome(
      (_) => HomeSessionState(
        searchQuery: _query,
        studyOnly: _filters.status == PoemStatusFilter.inStudy,
        customOnly: _filters.source == PoemSourceFilter.my,
        authorFilter: _filters.author,
        languageFilter: _filters.language,
        studyTab: _studyTabName,
        statusFilter: _filters.status.name,
        sourceFilter: _filters.source.name,
        lengthFilter: _filters.length.name,
        sortOrder: _filters.sort.name,
        offlineOnly: _filters.offlineOnly,
        activePresetId: activePreset?.id,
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
                language: resolvedPoem.language,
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

  CorpusManifestClient? _maybeReadManifest() {
    try {
      return context.read<CorpusManifestClient>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  SemanticSearchService? _maybeReadSemanticSearch() {
    try {
      return context.read<SemanticSearchService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  List<PoemFilterPreset> _currentPresets() =>
      _maybeReadPrefs()?.state.filterPresets ?? _localPresets;

  String? _currentStartupPresetId() =>
      _maybeReadPrefs()?.state.startupPresetId ?? _localStartupPresetId;

  List<PoemFilterPreset> _visiblePresets([List<PoemFilterPreset>? all]) {
    final source = all ?? _currentPresets();
    return [
      for (final preset in source)
        if (preset.isVisibleOnHome(hasStudy: _hasStudy)) preset,
    ];
  }

  PoemFilterPreset? _resolveActivePreset([List<PoemFilterPreset>? all]) {
    return resolveActiveFilterPreset(
      presets: _visiblePresets(all),
      currentFilters: _filters,
      currentQuery: _query,
      activeLanguages: _activeLanguages,
      preferredId: _lastAppliedPresetId,
    );
  }

  void _applyPreset(PoemFilterPreset preset) {
    _stopVoiceIfOpen();
    _autoLandedSection = true;
    final nextFilters = preset.filters.sanitizeLanguages(_activeLanguages);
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
      _authorsExpanded = false;
      _passagesExpanded = false;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    if (preset.hasQuery) {
      _maybeLoadIndexManifest();
    }
    _syncHomeSession();
    _load(immediate: true);
  }

  Future<void> _savePreset(
    PoemFilterPreset preset, {
    bool? setAsStartup,
  }) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.saveFilterPreset(preset, setAsStartup: setAsStartup);
      return;
    }
    setState(() {
      final updated = List<PoemFilterPreset>.of(_localPresets);
      final idx = updated.indexWhere((p) => p.id == preset.id);
      if (idx >= 0) {
        updated[idx] = preset;
      } else {
        updated.add(preset);
      }
      _localPresets = List<PoemFilterPreset>.unmodifiable(updated);
      if (setAsStartup == true && !preset.hidden) {
        _localStartupPresetId = preset.id;
      } else if ((setAsStartup == false || preset.hidden) &&
          _localStartupPresetId == preset.id) {
        _localStartupPresetId = null;
      }
    });
  }

  Future<void> _deleteOrHidePreset(String id) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.deleteFilterPreset(id);
      return;
    }
    setState(() {
      final updated = List<PoemFilterPreset>.of(_localPresets);
      final idx = updated.indexWhere((p) => p.id == id);
      if (idx >= 0) {
        if (updated[idx].isBuiltIn) {
          updated[idx] = updated[idx].copyWith(hidden: true);
        } else {
          updated.removeAt(idx);
        }
        _localPresets = List<PoemFilterPreset>.unmodifiable(updated);
        if (_localStartupPresetId == id) _localStartupPresetId = null;
      }
    });
  }

  Future<void> _setPresetHidden(String id, {required bool hidden}) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.setFilterPresetHidden(id, hidden: hidden);
      return;
    }
    setState(() {
      final updated = List<PoemFilterPreset>.of(_localPresets);
      final idx = updated.indexWhere((p) => p.id == id);
      if (idx >= 0) {
        updated[idx] = updated[idx].copyWith(hidden: hidden);
        _localPresets = List<PoemFilterPreset>.unmodifiable(updated);
        if (hidden && _localStartupPresetId == id) _localStartupPresetId = null;
      }
    });
  }

  Future<void> _reorderPresets(int oldIndex, int newIndex) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.reorderFilterPresets(oldIndex, newIndex);
      return;
    }
    setState(() {
      final list = List<PoemFilterPreset>.of(_localPresets);
      if (oldIndex < 0 || oldIndex >= list.length) return;
      if (newIndex < 0 || newIndex >= list.length || newIndex == oldIndex) {
        return;
      }
      final moved = list.removeAt(oldIndex);
      list.insert(newIndex, moved);
      _localPresets = List<PoemFilterPreset>.unmodifiable(list);
    });
  }

  Future<void> _setStartupPreset(String? id) async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.setStartupPresetId(id);
      return;
    }
    setState(() {
      _localStartupPresetId = id;
    });
  }

  Future<void> _restoreDefaultPresets() async {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      await prefs.restoreDefaultFilterPresets();
      return;
    }
    setState(() {
      final custom = _localPresets.where((p) => !p.isBuiltIn).toList();
      _localPresets = List<PoemFilterPreset>.unmodifiable([
        ...kDefaultFilterPresets,
        ...custom,
      ]);
      _localStartupPresetId = null;
    });
  }

  Future<void> _toggleStartupPreset(PoemFilterPreset preset) async {
    final current = _currentStartupPresetId();
    await _setStartupPreset(current == preset.id ? null : preset.id);
  }

  Future<void> _handleSavePresetPressed() async {
    _stopVoiceIfOpen();
    final l10n = context.l10n;
    final presets = _currentPresets();
    final activePreset = _resolveActivePreset(presets);
    final lastId = _lastAppliedPresetId;
    final lastPreset = lastId == null
        ? null
        : presets.where((p) => p.id == lastId && !p.hidden).firstOrNull;

    if (activePreset == null && lastPreset != null) {
      final choice = await showSaveFilterChoiceSheet(
        context: context,
        existingPresetName: lastPreset.resolveLabel(l10n),
      );
      if (choice == null || !mounted) return;
      if (choice == SaveFilterChoice.updateExisting) {
        final nextQuery = lastPreset.hasQuery
            ? (_query.trim().isEmpty ? null : _query.trim())
            : null;
        final updated = lastPreset.copyWith(
          filters: _filters,
          query: nextQuery,
          clearQuery: nextQuery == null,
        );
        await _savePreset(updated);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.filterPresetUpdated)),
        );
        return;
      }
    }

    final result = await showFilterPresetEditor(
      context: context,
      activeLanguages: _activeLanguages,
      existingIds: {for (final p in presets) p.id},
      initialFilters: _filters,
      initialQuery: _query,
      showStudyStatuses: _hasStudy,
      showOfflineFilter: _hasCloudPoems(),
      loadAuthors: () =>
          context.read<PoetryRepository>().getAllAuthorItems(_activeLanguages),
      studiedCountByAuthor: context.read<SearchCubit>().state is SearchLoaded
          ? (context.read<SearchCubit>().state as SearchLoaded)
                .studiedCountByAuthor
          : const <String, int>{},
    );
    if (result == null || !mounted) return;
    await _savePreset(result.preset, setAsStartup: result.setAsStartup);
    if (!mounted) return;
    setState(() => _lastAppliedPresetId = result.preset.id);
    _syncHomeSession();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.filterPresetSaved)),
    );
  }

  bool _hasCloudPoems() {
    final state = context.read<SearchCubit>().state;
    return state is SearchLoaded && state.hasCloudPoems;
  }

  Future<void> _openEditPreset(PoemFilterPreset preset) async {
    _stopVoiceIfOpen();
    final l10n = context.l10n;
    final presets = _currentPresets();
    final startupId = _currentStartupPresetId();
    final searchState = context.read<SearchCubit>().state;
    final result = await showFilterPresetEditor(
      context: context,
      activeLanguages: _activeLanguages,
      existingIds: {for (final p in presets) p.id},
      existing: preset,
      isStartup: startupId == preset.id,
      showStudyStatuses: _hasStudy,
      showOfflineFilter: _hasCloudPoems(),
      loadAuthors: () =>
          context.read<PoetryRepository>().getAllAuthorItems(_activeLanguages),
      studiedCountByAuthor: searchState is SearchLoaded
          ? searchState.studiedCountByAuthor
          : const <String, int>{},
    );
    if (result == null || !mounted) return;
    await _savePreset(result.preset, setAsStartup: result.setAsStartup);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.filterPresetUpdated)),
    );
  }

  Future<void> _openManagePresets() async {
    _stopVoiceIfOpen();
    final searchState = context.read<SearchCubit>().state;
    await showManageFilterPresetsDialog(
      context: context,
      activeLanguages: _activeLanguages,
      showStudyStatuses: _hasStudy,
      showOfflineFilter: _hasCloudPoems(),
      initialPresets: _currentPresets(),
      initialStartupPresetId: _currentStartupPresetId(),
      prefsCubit: _maybeReadPrefs(),
      loadAuthors: () =>
          context.read<PoetryRepository>().getAllAuthorItems(_activeLanguages),
      studiedCountByAuthor: searchState is SearchLoaded
          ? searchState.studiedCountByAuthor
          : const <String, int>{},
      callbacks: FilterPresetManagerCallbacks(
        onSave: _savePreset,
        onDelete: _deleteOrHidePreset,
        onSetHidden: _setPresetHidden,
        onReorder: _reorderPresets,
        onSetStartup: _setStartupPreset,
        onRestoreDefaults: _restoreDefaultPresets,
      ),
    );
  }

  void _dismissSearchIndexPrompt() {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      unawaited(prefs.dismissSearchIndexPrompt());
    } else {
      setState(() => _localSearchIndexPromptDismissed = true);
    }
  }

  bool _isSearchIndexPromptDismissed() {
    final prefs = _maybeReadPrefs();
    return prefs?.state.searchIndexPromptDismissed ??
        _localSearchIndexPromptDismissed;
  }

  void _maybeLoadIndexManifest() {
    if (_indexManifestAttempted || _indexManifest != null) return;
    final client = _maybeReadManifest();
    final resources = _maybeReadResources();
    if (client == null || resources == null) return;
    if (_isSearchIndexPromptDismissed()) return;
    _indexManifestAttempted = true;
    unawaited(
      client
          .fetchManifest(retry: false)
          .then((manifest) {
            if (mounted) {
              setState(() => _indexManifest = manifest);
            }
          })
          .catchError((Object _) {}),
    );
  }

  void _cancelIndexInstall() {
    final manager = maybeReadDownloadManager(context);
    if (manager != null) {
      final lang =
          _indexLastLang ??
          resolveSearchPromptLanguage(
            activeLanguages: _activeLanguages,
            queryText: _query,
            languageFilter: _filters.language,
            localeLanguageCode: Localizations.localeOf(context).languageCode,
          );
      final ftsId = DownloadManagerCubit.ftsTaskId(lang);
      final semId = DownloadManagerCubit.semanticTaskId(lang);
      if (manager.state.taskFor(ftsId)?.isActive ?? false) {
        manager.cancelTask(ftsId);
      }
      if (manager.state.taskFor(semId)?.isActive ?? false) {
        manager.cancelTask(semId);
      }
      return;
    }
    final resources = _maybeReadResources();
    if (resources == null) return;
    _indexInstallCanceled = true;
    _indexActiveResourceIds.forEach(resources.cancel);
  }

  Future<void> _installIndexBatch({
    required List<({String id, String sha256, int sizeBytes, bool isModel})>
    items,
    required Future<void> Function() afterInstalled,
  }) async {
    final resources = _maybeReadResources();
    final client = _maybeReadManifest();
    if (resources == null || client == null || items.isEmpty) return;
    resources.backgroundExtractionNotificationText =
        context.l10n.extractingArchive;

    final totalBytes = items.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    var completedBytes = 0;
    var activeItemId = items.first.id;
    _indexInstallCanceled = false;
    _indexActiveResourceIds = [for (final item in items) item.id];

    final prevSub = _indexProgressSub;
    _indexProgressSub = null;
    if (prevSub != null) unawaited(prevSub.cancel());
    _indexProgressSub = resources.states.listen((update) {
      if (!mounted || !_indexInstalling || update.id != activeItemId) {
        return;
      }
      if (update.phase == ResourcePhase.extracting) {
        setState(() {
          _indexPhase = ResourcePhase.extracting;
          _indexReceivedBytes = update.receivedBytes;
          _indexTotalBytes = update.totalBytes;
        });
        return;
      }
      if (update.phase == ResourcePhase.preparing) {
        setState(() {
          _indexPhase = ResourcePhase.preparing;
          _indexReceivedBytes = 0;
          _indexTotalBytes = 0;
        });
        return;
      }
      if (update.phase != ResourcePhase.downloading) return;
      setState(() {
        _indexPhase = ResourcePhase.downloading;
        _indexReceivedBytes = completedBytes + update.receivedBytes;
        _indexTotalBytes = totalBytes;
      });
    });

    setState(() {
      _indexInstalling = true;
      _indexPhase = ResourcePhase.downloading;
      _indexReceivedBytes = 0;
      _indexTotalBytes = totalBytes;
      _indexInstallError = null;
    });

    try {
      for (final item in items) {
        activeItemId = item.id;
        await resources.installModule(
          item.id,
          client.resourceUrl(item.id).toString(),
          item.sha256,
          sizeBytes: item.sizeBytes,
          isModel: item.isModel,
          fallbackUrl: client.fallbackResourceUrl(item.id)?.toString(),
        );
        if (_indexInstallCanceled) throw InstallCanceledException(item.id);
        completedBytes += item.sizeBytes;
      }
      await afterInstalled();
      if (mounted) {
        setState(() {
          _indexInstalling = false;
          _indexPhase = ResourcePhase.downloading;
          _indexReceivedBytes = 0;
          _indexTotalBytes = 0;
        });
        _load(immediate: true);
      }
    } on InstallCanceledException {
      if (mounted) {
        setState(() {
          _indexInstalling = false;
          _indexPhase = ResourcePhase.downloading;
          _indexReceivedBytes = 0;
          _indexTotalBytes = 0;
          _indexInstallError = null;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _indexInstalling = false;
          _indexPhase = ResourcePhase.downloading;
          _indexReceivedBytes = 0;
          _indexTotalBytes = 0;
          _indexInstallError = error;
        });
      }
    } finally {
      _indexActiveResourceIds = const <String>[];
      await _indexProgressSub?.cancel();
      _indexProgressSub = null;
    }
  }

  Future<void> _installFtsFromPrompt(String lang) async {
    _indexLastKind = 'fts';
    _indexLastLang = lang;
    final resources = _maybeReadResources();
    if (resources != null) {
      resources.backgroundExtractionNotificationText =
          context.l10n.extractingArchive;
    }
    final manager = maybeReadDownloadManager(context);
    if (manager != null) {
      final ok = await manager.enqueueFts(lang);
      if (ok && mounted) _load(immediate: true);
      return;
    }
    final info = _indexManifest?.packs[lang]?.modules?.fts;
    if (info == null) return;
    await _installIndexBatch(
      items: [
        (
          id: info.file,
          sha256: info.sha256,
          sizeBytes: info.sizeBytes,
          isModel: false,
        ),
      ],
      afterInstalled: () async => widget.onFtsModuleChanged?.call(lang),
    );
  }

  Future<void> _onVoiceFtsInstalled(String lang) async {
    await widget.onFtsModuleChanged?.call(lang);
    if (mounted) _load(immediate: true);
  }

  Future<void> _installSemanticFromPrompt(String lang) async {
    _indexLastKind = 'semantic';
    _indexLastLang = lang;
    final manager = maybeReadDownloadManager(context);
    if (manager != null) {
      final ok = await manager.enqueueSemantic(lang);
      if (ok && mounted) _load(immediate: true);
      return;
    }
    final resources = _maybeReadResources();
    final manifest = _indexManifest;
    final embInfo = manifest?.embeddingModel;
    final vecInfo = manifest?.packs[lang]?.modules?.vectors;
    if (resources == null || vecInfo == null) return;
    final embId = embInfo?.file ?? defaultEmbeddingModelId;
    final needModel = !resources.isModulePresent(embId, isModel: true);
    if (needModel && embInfo == null) return;
    final vecId = vectorIndexFileFor(lang);
    final needVectors = needModel || !resources.isModulePresent(vecId);
    await _installIndexBatch(
      items: [
        if (needModel && embInfo != null)
          (
            id: embInfo.file,
            sha256: embInfo.sha256,
            sizeBytes: embInfo.sizeBytes,
            isModel: true,
          ),
        if (needVectors)
          (
            id: vecInfo.file,
            sha256: vecInfo.sha256,
            sizeBytes: vecInfo.sizeBytes,
            isModel: false,
          ),
      ],
      afterInstalled: () async {
        final semantic = _maybeReadSemanticSearch();
        semantic?.invalidate();
        unawaited(semantic?.warmUp([lang]));
      },
    );
  }

  Future<void> _editPoemFromList(Poem poem) async {
    _stopVoiceIfOpen();
    final result = await Navigator.of(context).push(
      ImportPoemPage.route(editingPoem: poem),
    );
    if (!mounted || result == null) return;
    if (_selectedPoem?.poemKey == poem.poemKey) {
      setState(() => _selectedPoem = result.poem);
    }
    _refreshAfterChange();
  }

  Future<void> _deletePoemFromList(Poem poem) async {
    final study = _maybeReadStudy();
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
            key: const ValueKey('home-confirm-delete-poem'),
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
    if (confirmed != true || !mounted) return;
    await study.deleteUserPoem(poem.poemKey);
    if (!mounted) return;
    if (_selectedPoem?.poemKey == poem.poemKey) {
      setState(() => _selectedPoem = null);
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workDeleted)));
    _refreshAfterChange();
  }

  Future<void> _revertPoemFromList(Poem poem) async {
    final study = _maybeReadStudy();
    final poetry = _maybeReadPoetry();
    if (study == null || poetry == null) return;
    final original = await poetry.getOriginalCorpusPoemByKey(
      poem.poemKey,
      language: poem.language,
    );
    if (!mounted || original == null) return;
    final inStudy = await study.isStudyingPoem(poem.poemKey);
    final impact = inStudy
        ? await study.previewUserPoemEditImpact(
            poemKey: poem.poemKey,
            oldBody: poem.body,
            newBody: original.body,
          )
        : null;
    if (!mounted) return;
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
            key: const ValueKey('home-confirm-revert-poem'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.revertToOriginal),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await study.revertCorpusPoemOverride(
      poemKey: poem.poemKey,
      originalBody: original.body,
      originalTitle: original.title,
      originalAuthorNames: original.authorNames,
      originalLanguage: original.language,
    );
    if (!mounted) return;
    if (_selectedPoem?.poemKey == poem.poemKey) {
      setState(() => _selectedPoem = original);
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workReverted)));
    _refreshAfterChange();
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
    if (voice.phase == VoiceSearchPhase.listening ||
        voice.phase == VoiceSearchPhase.preparing ||
        voice.phase == VoiceSearchPhase.downloading) {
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
    if (_activeRecitation != null) {
      setState(_closeInlineRecitation);
    }
    final voice = _voice;
    if (voice != null && voice.isOpen) {
      unawaited(voice.stopAndKeepQuery());
    }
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
    final lang = _voice?.activeLanguage ?? _resolveVoiceLanguage();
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
      _authorsExpanded = false;
      _passagesExpanded = false;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    if (value.trim().isNotEmpty) {
      _maybeLoadIndexManifest();
    }
    _syncHomeSession();
    _load(preserveState: true);
  }

  @override
  void initState() {
    super.initState();
    _filters = _defaultFilters;
    final visible = _visiblePresets();
    final startupId = _currentStartupPresetId();
    final explicitStartup = startupId == null
        ? null
        : visible.where((p) => p.id == startupId).firstOrNull;
    if (explicitStartup != null) {
      _filters = explicitStartup.filters.sanitizeLanguages(_activeLanguages);
      _lastAppliedPresetId = explicitStartup.id;
      _explicitStartupUsed = true;
      if (explicitStartup.hasQuery) {
        _query = explicitStartup.query!.trim();
        _searchController.text = _query;
      }
    } else if (_hasStudy) {
      final smartDefault =
          visible
              .where((p) => p.id == BuiltInFilterPreset.due.id)
              .firstOrNull ??
          visible.firstOrNull;
      if (smartDefault != null) {
        _filters = smartDefault.filters.sanitizeLanguages(_activeLanguages);
        _lastAppliedPresetId = smartDefault.id;
        if (smartDefault.hasQuery) {
          _query = smartDefault.query!.trim();
          _searchController.text = _query;
        }
      }
    }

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
        downloadManager: maybeReadDownloadManager(context),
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
      _pendingRestore = true;
      _explicitStartupUsed = false;
      _webSession!.beginRestore();
      final home = pending.home;
      _query = home.searchQuery;
      _searchController.text = _query;
      final PoemStatusFilter status;
      if (home.statusFilter != null) {
        status =
            PoemStatusFilter.values
                .where((e) => e.name == home.statusFilter)
                .firstOrNull ??
            PoemStatusFilter.all;
      } else if (home.studyOnly) {
        status = PoemStatusFilter.inStudy;
      } else if (home.studyTab == 'mistakes') {
        status = PoemStatusFilter.mistakes;
      } else if (home.studyTab == 'unlearned') {
        status = PoemStatusFilter.unlearned;
      } else if (_hasStudy) {
        status = PoemStatusFilter.due;
      } else {
        status = PoemStatusFilter.all;
      }
      final source = home.sourceFilter != null
          ? (PoemSourceFilter.values
                    .where((e) => e.name == home.sourceFilter)
                    .firstOrNull ??
                PoemSourceFilter.all)
          : (home.customOnly ? PoemSourceFilter.my : PoemSourceFilter.all);
      final length = home.lengthFilter != null
          ? (PoemLengthFilter.values
                    .where((e) => e.name == home.lengthFilter)
                    .firstOrNull ??
                PoemLengthFilter.all)
          : PoemLengthFilter.all;
      final sort = home.sortOrder != null
          ? (PoemSortOrder.values
                    .where((e) => e.name == home.sortOrder)
                    .firstOrNull ??
                PoemSortOrder.defaultOrder)
          : PoemSortOrder.defaultOrder;
      final validLang =
          home.languageFilter != null &&
              _activeLanguages.contains(home.languageFilter)
          ? home.languageFilter
          : null;
      _filters = PoemFilterState(
        status: status,
        source: source,
        author: home.authorFilter,
        language: validLang,
        length: length,
        sort: sort,
        offlineOnly: home.offlineOnly,
      );
      _lastAppliedPresetId = home.activePresetId;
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
    if (widget.pendingOpenDue) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _consumePendingOpenDue();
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
    if (widget.pendingOpenDue && !oldWidget.pendingOpenDue) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _consumePendingOpenDue();
      });
    }
  }

  StudyReminderService? _maybeReadReminderService() {
    try {
      return context.read<StudyReminderService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  StudyReminderSyncTrigger? _maybeReadReminderSync() {
    try {
      return context.read<StudyReminderSyncTrigger>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  void _consumePendingOpenDue() {
    if (!widget.pendingOpenDue) return;
    widget.onPendingOpenDueConsumed?.call();
    final duePreset = _visiblePresets()
        .where((p) => p.id == BuiltInFilterPreset.due.id)
        .firstOrNull;
    if (duePreset != null) {
      _applyPreset(duePreset);
    } else {
      _updateFilters(_filters.copyWith(status: PoemStatusFilter.due));
    }
  }

  @override
  void dispose() {
    unawaited(_indexProgressSub?.cancel());
    _recitationController.dispose();
    _voice?.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _load({bool immediate = false, bool preserveState = false}) {
    context.read<SearchCubit>().load(
      query: _query,
      activeLanguages: _activeLanguages,
      filters: _filters,
      immediate: immediate,
      preserveState: preserveState,
    );
  }

  void _refreshAfterChange() {
    _load(immediate: true);
    _maybeReadReminderSync()?.sync();
  }

  void _clearQueryState() {
    if (!mounted) return;
    _voice?.discardPendingFinalTranscript();
    _searchController.clear();
    setState(() {
      _query = '';
      _authorsExpanded = false;
      _passagesExpanded = false;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load(immediate: true, preserveState: true);
  }

  void _clearQuery() {
    if (_activeRecitation != null) {
      setState(_closeInlineRecitation);
      _clearQueryState();
      return;
    }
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
      _authorsExpanded = false;
      _passagesExpanded = false;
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
        length: PoemLengthFilter.all,
        offlineOnly: false,
      );
      _authorsExpanded = false;
      _passagesExpanded = false;
      _selectedPoem = null;
      _selectedChunks = null;
      _pendingPoemKey = null;
      _pendingChunkId = null;
    });
    _syncHomeSession();
    _load(immediate: true);
  }

  void _openAuthor(
    String authorName, {
    required bool isDesktop,
    bool carrySearchQuery = true,
  }) {
    _stopVoiceIfOpen();
    final carried = carrySearchQuery
        ? stripAuthorFromQuery(_query, authorName)
        : '';
    if (isDesktop) {
      setState(() {
        if (_desktopAuthorStack.isEmpty ||
            _desktopAuthorStack.last.author != authorName) {
          _desktopAuthorStack.add((author: authorName, initialQuery: carried));
          _desktopAuthorQuery = carried;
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
              initialQuery: carried.isEmpty ? null : carried,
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
        _pendingPoemKey = null;
        _pendingChunkId = null;
      }
      _authorsExpanded = false;
      _passagesExpanded = false;
      _filters = _filters.copyWith(
        status: PoemStatusFilter.all,
        source: isMyWork ? PoemSourceFilter.my : PoemSourceFilter.all,
        clearAuthor: clearAuthor,
      );
      _lastAppliedPresetId = isMyWork
          ? BuiltInFilterPreset.my.id
          : BuiltInFilterPreset.all.id;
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
            if (mounted) {
              setState(() {});
              _refreshAfterChange();
            }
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
    final carriedQuery = _query.trim().isEmpty ? null : _query.trim();
    unawaited(
      Navigator.of(context)
          .push(
            ReaderPage.route(
              poemId: poemId,
              poemKey: poemKey,
              language: language,
              reviewMode: reviewMode,
              initialSearchQuery: carriedQuery,
              speechModelId: language == null
                  ? null
                  : _resolveSpeechModelId(language),
              voiceDriverFactory: widget.voiceDriverFactory,
              onAuthorTap: (author) {
                _openAuthor(
                  author,
                  isDesktop: false,
                  carrySearchQuery: false,
                );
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
      if (_desktopAuthorStack.isNotEmpty || liveById.isEmpty) {
        return (target, selChunks, safeIdx, null);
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

  void _saveLeftPaneWidth(double width) {
    final prefs = _maybeReadPrefs();
    if (prefs != null) {
      unawaited(prefs.setLeftPaneWidth(width));
    } else {
      setState(() => _localLeftPaneWidth = width);
    }
  }

  Widget _buildResizableDesktopSplit({
    required Widget left,
    required Widget right,
  }) {
    Widget buildSplit(double width) => ResizableTwoPane(
      leftPaneKey: const ValueKey('home-left-pane'),
      handleKey: const ValueKey('home-pane-resize-handle'),
      width: width,
      onWidthChangeEnd: _saveLeftPaneWidth,
      left: left,
      right: right,
    );

    if (_maybeReadPrefs() == null) {
      return buildSplit(_localLeftPaneWidth);
    }
    return BlocSelector<AppPreferencesCubit, AppPreferencesState, double>(
      selector: (state) => state.leftPaneWidth,
      builder: (context, width) => buildSplit(width),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;

        if (isDesktop) {
          final currentEntry = _desktopAuthorStack.lastOrNull;
          final currentAuthor = currentEntry?.author;
          return Scaffold(
            body: _buildResizableDesktopSplit(
              left: Material(
                color: scheme.surfaceContainerLow,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildDesktopTopBar(
                      context,
                      currentAuthor: currentAuthor,
                      theme: theme,
                      l10n: l10n,
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: currentEntry != null
                          ? AuthorView(
                              key: ValueKey(
                                'desktop-author-${currentEntry.author}',
                              ),
                              authorName: currentEntry.author,
                              activeLanguages: _activeLanguages,
                              embedded: true,
                              initialQuery: currentEntry.initialQuery,
                              onQueryChanged: (q) {
                                if (_desktopAuthorQuery != q) {
                                  setState(() => _desktopAuthorQuery = q);
                                }
                              },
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
                              onSelectPoem: (poem) {
                                setState(() {
                                  _closeInlineRecitation();
                                  _selectedPoem = poem;
                                  _selectedPoemReviewMode = false;
                                  _selectedChunks = null;
                                });
                                _syncHomeSession();
                              },
                              onSelectChunks: (chunks, idx) {
                                setState(() {
                                  _closeInlineRecitation();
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
                  ],
                ),
              ),
              right: _buildDesktopDetailPane(),
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                const MnemeLogo(size: 24),
                const SizedBox(width: 8),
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
              ],
            ),
            actions: [
              const DownloadsActionButton(),
              IconButton(
                key: const ValueKey('home-import-button'),
                tooltip: l10n.importWork,
                icon: const Icon(Icons.add),
                onPressed: () => unawaited(_openImport()),
              ),
              IconButton(
                key: const ValueKey('home-settings-button'),
                tooltip: l10n.settings,
                icon: const Icon(Icons.settings_outlined),
                onPressed: _openSettings,
              ),
            ],
          ),
          body: SafeArea(
            top: false,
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

  void _maybeAutoLandEmptyStudy(SearchState state) {
    if (_autoLandedSection || state is! SearchLoaded) return;
    if (_pendingRestore ||
        _explicitStartupUsed ||
        !_hasStudy ||
        _query.trim().isNotEmpty ||
        _filters != const PoemFilterState(status: PoemStatusFilter.due)) {
      _autoLandedSection = true;
      return;
    }
    _autoLandedSection = true;
    if (state.studyGroups.isEmpty && state.studiedPoemKeys.isEmpty) {
      setState(() {
        _filters = _defaultFilters;
        _lastAppliedPresetId = BuiltInFilterPreset.all.id;
      });
      _syncHomeSession();
      _load(immediate: true);
    }
  }

  Widget _buildDesktopTopBar(
    BuildContext context, {
    required String? currentAuthor,
    required ThemeData theme,
    required AppLocalizations l10n,
  }) {
    return SizedBox(
      height: kToolbarHeight,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          currentAuthor != null ? 4 : 16,
          0,
          8,
          0,
        ),
        child: Row(
          children: [
            if (currentAuthor != null) ...[
              IconButton(
                key: const ValueKey('author-back-button'),
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                icon: const Icon(Icons.arrow_back),
                onPressed: () {
                  setState(() {
                    _desktopAuthorStack.removeLast();
                    _desktopAuthorQuery = _desktopAuthorStack.isEmpty
                        ? ''
                        : _desktopAuthorStack.last.initialQuery;
                  });
                  _refreshAfterChange();
                },
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  currentAuthor,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ] else ...[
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
            ],
            const DownloadsActionButton(),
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
    );
  }

  Widget _buildFilterPresetAndBar({required bool isDesktop}) {
    Widget buildBars(
      List<PoemFilterPreset> allPresets,
      String? startupPresetId,
    ) {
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
            startupPresetId: startupPresetId,
            padding: EdgeInsets.fromLTRB(
              isDesktop ? 12 : 16,
              0,
              isDesktop ? 8 : 12,
              8,
            ),
            onSelect: _applyPreset,
            onEdit: (preset) => unawaited(_openEditPreset(preset)),
            onToggleStartup: (preset) =>
                unawaited(_toggleStartupPreset(preset)),
            onDeleteOrHide: (preset) =>
                unawaited(_deleteOrHidePreset(preset.id)),
            onManage: () => unawaited(_openManagePresets()),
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
                showOfflineFilter: state is SearchLoaded && state.hasCloudPoems,
                studiedCountByAuthor: studiedByAuthor,
                loadAuthors: () => context
                    .read<PoetryRepository>()
                    .getAllAuthorItems(_activeLanguages),
                onChanged: _updateFilters,
                onSavePreset: canSave
                    ? () => unawaited(_handleSavePresetPressed())
                    : null,
              );
            },
          ),
        ],
      );
    }

    final prefs = _maybeReadPrefs();
    if (prefs == null) {
      return buildBars(_localPresets, _localStartupPresetId);
    }
    return BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      buildWhen: (prev, next) =>
          prev.filterPresets != next.filterPresets ||
          prev.startupPresetId != next.startupPresetId,
      builder: (context, prefsState) =>
          buildBars(prefsState.filterPresets, prefsState.startupPresetId),
    );
  }

  Widget _buildHomeColumn({
    required bool isDesktop,
    required ThemeData theme,
    required AppLocalizations l10n,
  }) {
    return BlocListener<SearchCubit, SearchState>(
      listener: (_, state) => _maybeAutoLandEmptyStudy(state),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              isDesktop ? 12 : 16,
              8,
              isDesktop ? 12 : 16,
              8,
            ),
            child: _buildSearchBar(),
          ),
          if (_activeRecitation == null || isDesktop)
            _buildFilterPresetAndBar(isDesktop: isDesktop),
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
              child: !isDesktop && _activeRecitation != null
                  ? _buildInlineRecitation(isDesktop: false)
                  : BlocBuilder<SearchCubit, SearchState>(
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
          ),
          if (_activeRecitation == null)
            if (_voice case final voice?)
              VoiceSearchDock(
                controller: voice,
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
                modelIdResolver: _resolveSpeechModelId,
                footerBuilder: (context, lang, shellBuilder) =>
                    VoiceFtsIndexHint(
                      key: ValueKey('voice-fts-index-$lang'),
                      language: lang,
                      onInstalled: _onVoiceFtsInstalled,
                      shellBuilder: shellBuilder,
                    ),
              ),
        ],
      ),
    );
  }

  Widget _buildInlineRecitation({required bool isDesktop}) {
    final recitation = RecitationPage(
      key: ObjectKey(_activeRecitation),
      embedded: true,
      sessionController: _recitationController,
      handoff: _activeRecitation,
      language: _recitationLanguage,
      availableLanguages: _activeLanguages,
      modelId: _recitationModelId,
      escalatedFromSearch: !isDesktop,
      onStudyChanged: () {
        if (mounted) _refreshAfterChange();
      },
      onPoemAdvanced: _clearQueryState,
      onBackToSearch: isDesktop
          ? null
          : (query) {
              if (!mounted) return;
              setState(_closeInlineRecitation);
              _applyReturnedSearchQuery(query);
            },
      onAuthorTap: isDesktop
          ? (author) {
              setState(_closeInlineRecitation);
              _openAuthor(author, isDesktop: true);
            }
          : null,
    );
    if (!isDesktop) return recitation;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: recitation,
        ),
      ),
    );
  }

  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(36, 48),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );

  VoiceButtonVisualState _voiceButtonState(VoiceSearchPhase phase) =>
      switch (phase) {
        VoiceSearchPhase.listening => VoiceButtonVisualState.listening,
        VoiceSearchPhase.preparing ||
        VoiceSearchPhase.downloading => VoiceButtonVisualState.busy,
        VoiceSearchPhase.idle ||
        VoiceSearchPhase.error => VoiceButtonVisualState.idle,
      };

  Widget _buildSearchBar() {
    final l10n = context.l10n;
    final voice = _voice;

    void onChanged(String value) {
      _stopVoiceIfOpen();
      _voice?.discardPendingFinalTranscript();
      setState(() {
        _query = value;
        _authorsExpanded = false;
        _passagesExpanded = false;
        _selectedPoem = null;
        _selectedChunks = null;
        _pendingPoemKey = null;
        _pendingChunkId = null;
      });
      if (value.trim().isNotEmpty) {
        _maybeLoadIndexManifest();
      }
      _syncHomeSession();
      _load();
    }

    if (voice == null) {
      return VoiceSearchBar(
        key: const ValueKey('home-search-input'),
        controller: _searchController,
        hintText: l10n.searchOrReciteHint,
        showVoiceButton: false,
        trailing: [
          if (_query.isNotEmpty)
            IconButton(
              key: const ValueKey('home-search-clear'),
              style: _searchBarActionStyle,
              tooltip: l10n.clearSearch,
              icon: const Icon(Icons.close, size: 20),
              onPressed: _clearQuery,
            ),
        ],
        onChanged: onChanged,
      );
    }

    return ListenableBuilder(
      listenable: Listenable.merge([voice, _recitationController]),
      builder: (context, _) {
        final isReciting = _activeRecitation != null;
        final voiceState = isReciting
            ? _recitationController.voiceState
            : _voiceButtonState(voice.phase);
        final isListening = voiceState == VoiceButtonVisualState.listening;
        return VoiceSearchBar(
          key: const ValueKey('home-search-input'),
          controller: _searchController,
          hintText: l10n.searchOrReciteHint,
          voiceState: voiceState,
          isFinalizing: isReciting && _recitationController.isFinalizing,
          audioLevel: isReciting
              ? _recitationController.audioLevel
              : voice.audioLevel,
          silenceProgress: isReciting ? null : voice.silenceProgress,
          voiceButtonKey: const ValueKey('home-voice-search-button'),
          onVoicePressed: isReciting
              ? _recitationController.toggle
              : () => unawaited(_toggleVoiceSearch()),
          onVoiceCancel: isListening
              ? (isReciting
                    ? _recitationController.cancel
                    : () => unawaited(voice.cancel(clearTranscript: true)))
              : null,
          trailing: [
            if (_query.isNotEmpty && !isListening)
              IconButton(
                key: const ValueKey('home-search-clear'),
                style: _searchBarActionStyle,
                tooltip: l10n.clearSearch,
                icon: const Icon(Icons.close, size: 20),
                onPressed: _clearQuery,
              ),
          ],
          onChanged: onChanged,
        );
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
    final showLangBadge =
        _activeLanguages.length > 1 && _filters.language == null;
    const bottomPad = 24.0;
    final counts = state.wholeLibraryCounts;
    final hasRestrictedLibraryMatches =
        state.filters.restrictsLibrary &&
        counts != null &&
        (counts.authors > 0 || counts.poems > 0);
    final supportsCopyrightHint = hasQuery && !hasRestrictedLibraryMatches;
    final hasPoemsOrAuthors =
        state.poems.isNotEmpty || state.authors.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: hasQuery
              ? _buildUnifiedSearchBody(
                  state,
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
        if (supportsCopyrightHint && hasPoemsOrAuthors)
          _buildSearchCopyrightFooter(),
      ],
    );
  }

  Widget _buildSearchIndexPrompt(String queryText) {
    final resources = _maybeReadResources();
    final manifest = _indexManifest;
    if (resources == null || manifest == null) return const SizedBox.shrink();
    final lang = resolveSearchPromptLanguage(
      activeLanguages: _activeLanguages,
      queryText: queryText,
      languageFilter: _filters.language,
      localeLanguageCode: Localizations.localeOf(context).languageCode,
    );
    final pack = manifest.packs[lang];
    final ftsInfo = pack?.modules?.fts;
    final vecInfo = pack?.modules?.vectors;
    final embInfo = manifest.embeddingModel;
    final embId = embInfo?.file ?? defaultEmbeddingModelId;
    final hasLegacyFull = fullPackCandidates(lang).any(
      resources.isModulePresent,
    );
    final ftsMissing =
        !hasLegacyFull &&
        ftsInfo != null &&
        !ftsPackCandidates(lang).any(resources.isModulePresent);
    final embMissing = !resources.isModulePresent(embId, isModel: true);
    final vecMissing = !resources.isModulePresent(vectorIndexFileFor(lang));
    final semanticMissing =
        vecInfo != null &&
        (embInfo != null || !embMissing) &&
        (embMissing || vecMissing);
    if (!ftsMissing && !semanticMissing) return const SizedBox.shrink();

    Widget buildCard(DownloadManagerState? dlState) {
      final l10n = context.l10n;
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final ftsTask = dlState?.taskFor(DownloadManagerCubit.ftsTaskId(lang));
      final semTask = dlState?.taskFor(
        DownloadManagerCubit.semanticTaskId(lang),
      );
      final activeTask = (ftsTask?.isActive ?? false)
          ? ftsTask
          : ((semTask?.isActive ?? false) ? semTask : null);
      final failedTask = (ftsTask?.isFailed ?? false)
          ? ftsTask
          : ((semTask?.isFailed ?? false) ? semTask : null);
      final isInstalling = activeTask != null || _indexInstalling;
      final isExtracting =
          activeTask?.isExtracting ??
          (_indexInstalling && _indexPhase == ResourcePhase.extracting);
      final isPreparing =
          activeTask?.isPreparing ??
          (_indexInstalling && _indexPhase == ResourcePhase.preparing);
      final receivedBytes = activeTask?.receivedBytes ?? _indexReceivedBytes;
      final totalBytes = activeTask?.totalBytes ?? _indexTotalBytes;
      final errorObj = failedTask?.error ?? _indexInstallError;
      final retryAction = failedTask != null
          ? () {
              final manager = maybeReadDownloadManager(context);
              if (manager != null) {
                unawaited(
                  manager.retryTask(failedTask.id).then((ok) {
                    if (ok && mounted) _load(immediate: true);
                  }),
                );
              }
            }
          : (_indexLastKind == 'semantic'
                ? () => unawaited(_installSemanticFromPrompt(lang))
                : () => unawaited(_installFtsFromPrompt(lang)));
      final bodyText = ftsMissing && semanticMissing
          ? l10n.searchIndexPromptBody
          : (ftsMissing ? l10n.ftsSearchDesc : l10n.semanticSearchDesc);
      final ftsMb = ftsInfo == null
          ? 0
          : roundedDownloadMb(ftsInfo.sizeBytes).clamp(1, 9999);
      final semBytes =
          (embMissing ? (embInfo?.sizeBytes ?? 0) : 0) +
          (embMissing || vecMissing ? (vecInfo?.sizeBytes ?? 0) : 0);
      final semMb = roundedDownloadMb(semBytes).clamp(1, 9999);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Card(
          key: const ValueKey('home-search-index-prompt'),
          margin: EdgeInsets.zero,
          color: scheme.secondaryContainer.withValues(alpha: 0.45),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.manage_search, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.searchIndexPromptTitle,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('search-index-prompt-dismiss'),
                      tooltip: l10n.dismissHintTooltip,
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      onPressed: _dismissSearchIndexPrompt,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    bodyText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (isInstalling)
                  DownloadProgressBar(
                    key: const ValueKey('search-index-install-progress'),
                    label: (isExtracting || isPreparing)
                        ? null
                        : l10n.installingSearchIndex,
                    receivedBytes: receivedBytes,
                    totalBytes: totalBytes,
                    isQueued: activeTask?.isQueued ?? false,
                    isExtracting: isExtracting,
                    isPreparing: isPreparing,
                    onCancel: _cancelIndexInstall,
                    cancelKey: const ValueKey('search-index-install-cancel'),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (ftsMissing)
                        FilledButton.tonal(
                          key: const ValueKey('search-index-install-fts'),
                          onPressed: () =>
                              unawaited(_installFtsFromPrompt(lang)),
                          child: Text(l10n.installFtsWithSize(ftsMb)),
                        ),
                      if (semanticMissing)
                        OutlinedButton(
                          key: const ValueKey('search-index-install-semantic'),
                          onPressed: () =>
                              unawaited(_installSemanticFromPrompt(lang)),
                          child: Text(l10n.installSemanticWithSize(semMb)),
                        ),
                    ],
                  ),
                if (errorObj != null && !isInstalling) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          formatDownloadError(l10n, errorObj),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('search-index-install-retry'),
                        onPressed: retryAction,
                        icon: const Icon(Icons.refresh, size: 16),
                        label: Text(l10n.retry),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    Widget wrapWithManager() {
      final manager = maybeReadDownloadManager(context);
      if (manager == null) return buildCard(null);
      return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
        bloc: manager,
        builder: (context, dlState) => buildCard(dlState),
      );
    }

    if (_maybeReadPrefs() == null) {
      return _localSearchIndexPromptDismissed
          ? const SizedBox.shrink()
          : wrapWithManager();
    }
    return BlocSelector<AppPreferencesCubit, AppPreferencesState, bool>(
      selector: (state) => state.searchIndexPromptDismissed,
      builder: (context, dismissed) =>
          dismissed ? const SizedBox.shrink() : wrapWithManager(),
    );
  }

  Widget _buildPoemTile(
    Poem poem,
    SearchLoaded state, {
    required bool isDesktop,
    required bool showLangBadge,
  }) {
    final isCustom = isUserPoemKey(poem.poemKey);
    final isEdited = state.editedCorpusPoemKeys.contains(poem.poemKey);
    final showActions = _hasStudy && (isCustom || isEdited);
    final resolvedPoemKey = isDesktop
        ? _resolveDesktopDetail(state).$4?.poemKey
        : null;
    return PoemListTile(
      poem: poem,
      inStudy: state.studiedPoemKeys.contains(poem.poemKey),
      showLangBadge: showLangBadge,
      selected: isDesktop && resolvedPoemKey == poem.poemKey,
      onAuthorTap: (author) => _openAuthor(author, isDesktop: isDesktop),
      onEdit: showActions ? () => unawaited(_editPoemFromList(poem)) : null,
      onDelete: (_hasStudy && isCustom)
          ? () => unawaited(_deletePoemFromList(poem))
          : null,
      onRevert: (_hasStudy && !isCustom && isEdited)
          ? () => unawaited(_revertPoemFromList(poem))
          : null,
      onTap: () {
        _stopVoiceIfOpen();
        if (isDesktop) {
          setState(() {
            _selectedPoem = poem;
            _selectedPoemReviewMode = false;
            _selectedChunks = null;
          });
          _syncHomeSession();
        } else {
          _openReaderMobile(poem);
        }
      },
    );
  }

  Widget _buildUnifiedSearchBody(
    SearchLoaded state, {
    required bool isDesktop,
    required bool showLangBadge,
    required double bottomPad,
    required bool showCopyrightHint,
  }) {
    final l10n = context.l10n;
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
    final indexPrompt = _buildSearchIndexPrompt(state.queryText);

    final isChunkQueue = state.filters.status.isChunkQueue;
    final visiblePoems = isChunkQueue ? const <Poem>[] : state.poems;
    final hasAuthors = state.authors.isNotEmpty;
    final hasPassages = state.studyGroups.isNotEmpty;
    final hasPoems = visiblePoems.isNotEmpty;
    final nonEmptyCount =
        (hasAuthors ? 1 : 0) + (hasPassages ? 1 : 0) + (hasPoems ? 1 : 0);

    if (nonEmptyCount == 0) {
      return ListView(
        padding: EdgeInsets.only(bottom: bottomPad),
        children: [
          indexPrompt,
          ?banner,
          _buildEmptySearch(
            showClear: banner == null,
            showCopyrightHint: showCopyrightHint,
          ),
        ],
      );
    }

    final showSectionHeaders = nonEmptyCount >= 2;
    const previewCount = 3;
    final prefixWidgets = <Widget>[indexPrompt, ?banner];

    void appendAuthors() {
      if (!hasAuthors) return;
      if (showSectionHeaders) {
        prefixWidgets.add(
          _SearchSectionHeader(
            key: const ValueKey('search-section-authors'),
            title: l10n.searchTabAuthors,
            count: state.authors.length,
          ),
        );
      }
      final visibleAuthors = _authorsExpanded || !showSectionHeaders
          ? state.authors
          : state.authors.take(previewCount).toList();
      for (final item in visibleAuthors) {
        prefixWidgets.add(
          AuthorListTile(
            item: item,
            studiedCount: state.studiedCountByAuthor[item.author.name] ?? 0,
            onTap: () => _openAuthor(
              item.author.name,
              isDesktop: isDesktop,
            ),
          ),
        );
      }
      if (showSectionHeaders &&
          !_authorsExpanded &&
          state.authors.length > previewCount) {
        prefixWidgets.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('search-section-authors-show-all'),
                onPressed: () => setState(() => _authorsExpanded = true),
                child: Text(l10n.showAllCount(state.authors.length)),
              ),
            ),
          ),
        );
      }
    }

    void appendPassages() {
      if (!hasPassages) return;
      if (showSectionHeaders) {
        prefixWidgets.add(
          _SearchSectionHeader(
            key: const ValueKey('search-section-passages'),
            title: l10n.searchTabPassages,
            count: state.totalStudyItems,
          ),
        );
      }
      final visibleGroups = _passagesExpanded || !showSectionHeaders
          ? state.studyGroups
          : state.studyGroups.take(previewCount).toList();
      prefixWidgets.addAll(
        _buildStudyGroupWidgets(
          state,
          groups: visibleGroups,
          isDesktop: isDesktop,
          showLangBadge: showLangBadge,
        ),
      );
      if (showSectionHeaders &&
          !_passagesExpanded &&
          state.studyGroups.length > previewCount) {
        prefixWidgets.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('search-section-passages-show-all'),
                onPressed: () => setState(() => _passagesExpanded = true),
                child: Text(l10n.showAllCount(state.studyGroups.length)),
              ),
            ),
          ),
        );
      }
    }

    if (isChunkQueue) {
      appendPassages();
      appendAuthors();
    } else {
      appendAuthors();
      appendPassages();
    }

    if (hasPoems && showSectionHeaders) {
      prefixWidgets.add(
        _SearchSectionHeader(
          key: const ValueKey('search-section-poems'),
          title: l10n.searchTabPoems,
          count: visiblePoems.length,
          hasMore: state.hasMorePoems,
        ),
      );
    }

    final footerCount = hasPoems && state.hasMorePoems ? 1 : 0;
    return ListView.builder(
      key: ValueKey(
        'home-search-unified-${state.queryText}-${state.filters.hashCode}',
      ),
      padding: EdgeInsets.only(bottom: bottomPad),
      itemCount: prefixWidgets.length + visiblePoems.length + footerCount,
      itemBuilder: (context, index) {
        if (index < prefixWidgets.length) return prefixWidgets[index];
        final poemIndex = index - prefixWidgets.length;
        if (poemIndex >= visiblePoems.length) {
          return AutoLoadMoreTrigger(
            key: ValueKey('home-auto-load-${visiblePoems.length}'),
            onLoadMore: context.read<SearchCubit>().loadMore,
          );
        }
        return _buildPoemTile(
          visiblePoems[poemIndex],
          state,
          isDesktop: isDesktop,
          showLangBadge: showLangBadge,
        );
      },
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
          if (_filters.status == PoemStatusFilter.due)
            _buildReminderOptInSlot(),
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
      if (_filters.status == PoemStatusFilter.recent) {
        return ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPad),
          children: [
            _EmptyStudyState(
              status: PoemStatusFilter.recent,
              onShowAll: () => _updateFilters(
                _filters.copyWith(status: PoemStatusFilter.all),
              ),
              onImport: () => unawaited(_openImport()),
            ),
          ],
        );
      }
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

    final includeOptInHeader = _filters.status == PoemStatusFilter.inStudy;
    final headerOffset = includeOptInHeader ? 1 : 0;
    return ListView.builder(
      key: ValueKey('home-browse-poems-${state.filters.hashCode}'),
      padding: EdgeInsets.only(bottom: bottomPad),
      itemCount:
          headerOffset + state.poems.length + (state.hasMorePoems ? 1 : 0),
      itemBuilder: (context, index) {
        if (includeOptInHeader && index == 0) {
          return _buildReminderOptInSlot();
        }
        final poemIndex = index - headerOffset;
        if (poemIndex >= state.poems.length) {
          return AutoLoadMoreTrigger(
            key: ValueKey('home-auto-load-${state.poems.length}'),
            onLoadMore: context.read<SearchCubit>().loadMore,
          );
        }
        return _buildPoemTile(
          state.poems[poemIndex],
          state,
          isDesktop: isDesktop,
          showLangBadge: showLangBadge,
        );
      },
    );
  }

  Widget _buildReminderOptInSlot() {
    if (!canUseStudyReminders(platform: widget.platform)) {
      return const SizedBox.shrink();
    }
    final prefsCubit = _maybeReadPrefs();
    final reminderService = _maybeReadReminderService();
    if (prefsCubit == null || reminderService == null) {
      return const SizedBox.shrink();
    }
    return BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      bloc: prefsCubit,
      buildWhen: (prev, next) => prev.studyReminders != next.studyReminders,
      builder: (context, prefsState) {
        final cfg = prefsState.studyReminders;
        if (cfg.enabled || cfg.promptDismissed) {
          return const SizedBox.shrink();
        }
        final l10n = context.l10n;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: ReminderOptInCard(
            title: l10n.reminderOptInTitle,
            body: l10n.reminderOptInBody,
            enableLabel: l10n.reminderOptInEnable,
            dismissLabel: l10n.reminderOptInDismiss,
            enabled: !_enablingReminders,
            onEnable: () => unawaited(
              _enableRemindersFromOptIn(prefsCubit, reminderService),
            ),
            onDismiss: () => unawaited(prefsCubit.dismissReminderPrompt()),
          ),
        );
      },
    );
  }

  Future<void> _enableRemindersFromOptIn(
    AppPreferencesCubit prefsCubit,
    StudyReminderService reminderService,
  ) async {
    if (_enablingReminders) return;
    setState(() => _enablingReminders = true);
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final granted = await reminderService.requestPermission();
      if (!mounted) return;
      if (!granted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(l10n.studyRemindersPermissionDenied),
            action: canOpenAppSettings(platform: widget.platform)
                ? SnackBarAction(
                    label: l10n.openAppSettings,
                    onPressed: () => unawaited(
                      openSystemAppSettings(platform: widget.platform),
                    ),
                  )
                : null,
          ),
        );
        return;
      }
      await prefsCubit.setStudyReminders(
        prefsCubit.state.studyReminders.copyWith(
          enabled: true,
          promptDismissed: true,
        ),
      );
      _maybeReadReminderSync()?.sync();
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.studyRemindersEnabledSnack)),
      );
    } finally {
      if (mounted) {
        setState(() => _enablingReminders = false);
      }
    }
  }

  List<Widget> _buildStudyGroupWidgets(
    SearchLoaded state, {
    required bool isDesktop,
    required bool showLangBadge,
    List<StudyPoemGroup>? groups,
  }) {
    final l10n = context.l10n;
    final effectiveGroups = groups ?? state.studyGroups;
    final allChunks = [for (final g in effectiveGroups) ...g.chunks];
    final resolved = isDesktop ? _resolveDesktopDetail(state) : null;
    final selectedChunkId = resolved?.$1?.chunkId;
    final selectedWholePoemKey = resolved?.$4?.poemKey;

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
      for (final group in effectiveGroups)
        StudyPoemGroupTile(
          group: group,
          statusFilter: _filters.status,
          expanded: _expandedGroups[group.poemKey] ?? group.defaultExpanded,
          selectedChunkId: selectedChunkId,
          selectedWholePoemKey: selectedWholePoemKey,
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
    final oldIdx = currentList.indexWhere((c) => c.chunkId == chunkId);
    final remaining = currentList.where((c) => c.chunkId != chunkId).toList();
    if (remaining.isNotEmpty) {
      final nextIdx = oldIdx < 0 ? 0 : oldIdx.clamp(0, remaining.length - 1);
      setState(() {
        _selectedChunks = remaining;
        _selectedChunkIndex = nextIdx;
        _pendingChunkId = remaining[nextIdx].chunkId;
      });
      _syncHomeSession();
    }
    _refreshAfterChange();
  }

  Widget _buildDesktopDetailPane() {
    if (_activeRecitation != null) {
      return _buildInlineRecitation(isDesktop: true);
    }
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return BlocBuilder<SearchCubit, SearchState>(
      buildWhen: (_, next) => next is SearchLoaded,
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
              key: const ValueKey('desktop-chunk-review'),
              chunks: chunkList,
              initialIndex: chunkIdx,
              speechModelId: _resolveSpeechModelId(chunk.language),
              embedded: true,
              onAuthorTap: (author) => _openAuthor(author, isDesktop: true),
              onCompleted: () =>
                  _handleDesktopChunkCompleted(chunk.chunkId, chunkList),
              onUndone: (restoredId) {
                setState(() {
                  _pendingChunkId = restoredId;
                  _selectedChunks = null;
                });
                _refreshAfterChange();
              },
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
            final activeSearch = _desktopAuthorStack.isNotEmpty
                ? _desktopAuthorQuery
                : _query;
            return _EmbeddedPoemPreview(
              key: ValueKey('desktop-poem-${poem.poemKey}-$isReview'),
              poem: poem,
              reviewMode: isReview,
              externalSearchQuery: activeSearch,
              speechModelId: _resolveSpeechModelId(poem.language),
              voiceDriverFactory: widget.voiceDriverFactory,
              onAuthorTap: (author) => _openAuthor(
                author,
                isDesktop: true,
                carrySearchQuery: false,
              ),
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

class _SearchSectionHeader extends StatelessWidget {
  const _SearchSectionHeader({
    required this.title,
    required this.count,
    this.hasMore = false,
    super.key,
  });

  final String title;
  final int count;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final countLabel = hasMore ? '$count+' : '$count';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        children: [
          Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 6),
          DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              child: Text(
                countLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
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
    final isRecent = status == PoemStatusFilter.recent;
    final title = switch (status) {
      PoemStatusFilter.recent => l10n.noRecentPoemsTitle,
      PoemStatusFilter.mistakes => l10n.noMistakeChunks,
      PoemStatusFilter.unlearned => l10n.noUnlearnedChunks,
      _ => l10n.nothingDue,
    };
    final hint = isRecent ? l10n.noRecentPoemsHint : l10n.nothingDueHint;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isRecent ? Icons.history : Icons.done_all_outlined,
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
            hint,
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
    this.externalSearchQuery,
    this.speechModelId,
    this.voiceDriverFactory,
    this.reviewMode = false,
    this.onReviewCompleted,
    super.key,
  });

  final Poem poem;
  final ValueChanged<String> onAuthorTap;
  final VoidCallback onStudyChanged;
  final VoidCallback onPoemChanged;
  final VoidCallback onPoemDeleted;
  final String? externalSearchQuery;
  final String? speechModelId;
  final VoiceDriverFactory? voiceDriverFactory;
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
        externalSearchQuery: externalSearchQuery,
        speechModelId: speechModelId,
        voiceDriverFactory: voiceDriverFactory,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
        onReviewCompleted: onReviewCompleted,
      ),
    );
  }
}
