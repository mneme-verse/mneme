import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/poem_first_line.dart';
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
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Unified top-level screen combining a single fixed inline [SearchBar] with
/// the Study queue and live grouped search results:
/// - Mobile (`< 840dp`): fixed `SearchBar` (clear + import + settings actions),
///   in-place switch between Study queue and Search results, extended FAB
///   `Recite`.
/// - Desktop/Web (`>= 840dp`): full-width 2-pane split with a `396dp` left
///   column (compact header `[Logo + Mneme | Recite | Import | Settings]`,
///   fixed `SearchBar`, filter chips when active, Study queue or Search
///   results) and a full-height right detail/preview pane.
class HomePage extends StatelessWidget {
  const HomePage({
    required this.language,
    this.languages,
    this.corpusLanguages,
    this.speechModelId,
    this.onSpeechModelChanged,
    this.onToggleLanguage,
    this.pendingShare,
    this.onPendingShareConsumed,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final List<String>? corpusLanguages;
  final String? speechModelId;
  final void Function(String modelId)? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final IncomingShare? pendingShare;
  final VoidCallback? onPendingShareConsumed;

  static Route<void> route({
    required String language,
    List<String>? languages,
    List<String>? corpusLanguages,
    String? speechModelId,
    void Function(String modelId)? onSpeechModelChanged,
    Future<void> Function(String language, {required bool enabled})?
    onToggleLanguage,
    IncomingShare? pendingShare,
    VoidCallback? onPendingShareConsumed,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => HomePage(
        language: language,
        languages: languages,
        corpusLanguages: corpusLanguages,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
        pendingShare: pendingShare,
        onPendingShareConsumed: onPendingShareConsumed,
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

  @override
  Widget build(BuildContext context) {
    final activeLangs = (languages != null && languages!.isNotEmpty)
        ? languages!
        : <String>[language];
    return BlocProvider(
      create: (context) => SearchCubit(
        context.read<PoetryRepository>(),
        study: _maybeReadStudy(context),
      ),
      child: HomeView(
        language: language,
        languages: activeLangs,
        corpusLanguages: corpusLanguages,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
        pendingShare: pendingShare,
        onPendingShareConsumed: onPendingShareConsumed,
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
    this.pendingShare,
    this.onPendingShareConsumed,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final List<String>? corpusLanguages;
  final String? speechModelId;
  final void Function(String modelId)? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final IncomingShare? pendingShare;
  final VoidCallback? onPendingShareConsumed;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  final _searchController = TextEditingController();
  WebSessionController? _webSession;
  StudyCubit? _studyCubit;
  String _query = '';
  bool _studyOnly = false;
  bool _customOnly = false;
  String? _authorFilter;
  String? _languageFilter;
  StudyTab _studyTab = StudyTab.due;
  StudySelection? _studySelection;
  Poem? _selectedSearchPoem;
  StudyChunkItem? _selectedSearchChunk;
  String? _pendingSearchPoemKey;
  int? _pendingSearchChunkId;
  int? _pendingStudyChunkId;
  String? _pendingStudyPoemKey;
  ChunkDisplayMode? _embeddedChunkDisplayMode;
  int _embeddedChunkBeforeContext = 0;
  int _embeddedChunkAfterContext = 0;

  bool get _isSearchActive =>
      _query.trim().isNotEmpty || _authorFilter != null || _customOnly;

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

  static StudyTab _parseStudyTab(String raw) => switch (raw) {
    'mistakes' => StudyTab.mistakes,
    'unlearned' => StudyTab.unlearned,
    _ => StudyTab.due,
  };

  static ChunkDisplayMode? _parseChunkDisplayMode(String? raw) => switch (raw) {
    'hidden' => ChunkDisplayMode.hidden,
    'mistakes' => ChunkDisplayMode.mistakes,
    'revealed' => ChunkDisplayMode.revealed,
    _ => null,
  };

  void _syncHomeSession() {
    final session = _webSession;
    if (session == null) return;
    final selectedStudy = _studySelection;
    final int? studyChunkId;
    final String? studyPoemKey;
    if (selectedStudy is StudyChunkSelection) {
      studyChunkId = selectedStudy.chunks[selectedStudy.index].chunkId;
      studyPoemKey = null;
    } else if (selectedStudy is StudyPoemSelection) {
      studyChunkId = null;
      studyPoemKey = selectedStudy.review.poemKey;
    } else {
      studyChunkId = _pendingStudyChunkId;
      studyPoemKey = _pendingStudyPoemKey;
    }

    session.updateHome(
      (_) => HomeSessionState(
        searchQuery: _query,
        studyOnly: _studyOnly,
        customOnly: _customOnly,
        authorFilter: _authorFilter,
        languageFilter: _languageFilter,
        studyTab: _studyTab.name,
        selectedSearchPoemKey:
            _selectedSearchPoem?.poemKey ?? _pendingSearchPoemKey,
        selectedSearchChunkId:
            _selectedSearchChunk?.chunkId ?? _pendingSearchChunkId,
        selectedStudyChunkId: studyChunkId,
        selectedStudyPoemKey: studyPoemKey,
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
                    speechModelId: widget.speechModelId,
                    initialDisplayMode: _parseChunkDisplayMode(
                      saved.displayMode,
                    ),
                    initialBeforeContext: saved.beforeContext,
                    initialAfterContext: saved.afterContext,
                  ),
                )
                .then((_) {
                  if (mounted) _refreshAfterStudyChange();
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
          unawaited(
            Navigator.of(context)
                .push(
                  RecitationPage.route(
                    language: saved.language ?? _activeLanguages.first,
                    availableLanguages: _activeLanguages,
                    modelId: widget.speechModelId,
                    target: target,
                    autoStart: false,
                  ),
                )
                .then((_) {
                  if (mounted) _refreshAfterStudyChange();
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
                  _refreshAfterStudyChange();
                }),
          );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _webSession = maybeReadWebSession(context);
    final pending = _webSession?.peekPendingRestore();
    if (pending != null) {
      _webSession!.beginRestore();
      final home = pending.home;
      _query = home.searchQuery;
      _searchController.text = _query;
      _studyOnly = home.studyOnly;
      _customOnly = home.customOnly;
      _authorFilter = home.authorFilter;
      _languageFilter =
          home.languageFilter != null &&
              _activeLanguages.contains(home.languageFilter)
          ? home.languageFilter
          : null;
      _studyTab = _parseStudyTab(home.studyTab);
      _pendingSearchPoemKey = home.selectedSearchPoemKey;
      _pendingSearchChunkId = home.selectedSearchChunkId;
      _pendingStudyChunkId = home.selectedStudyChunkId;
      _pendingStudyPoemKey = home.selectedStudyPoemKey;
      _embeddedChunkDisplayMode = _parseChunkDisplayMode(
        home.embeddedChunkDisplayMode,
      );
      _embeddedChunkBeforeContext = home.embeddedChunkBeforeContext;
      _embeddedChunkAfterContext = home.embeddedChunkAfterContext;
    }

    final study = _maybeReadStudy();
    if (study != null) {
      _studyCubit = StudyCubit(
        study,
        context.read<PoetryRepository>(),
        activeLanguages: _activeLanguages,
        initialTab: _studyTab,
      );
      unawaited(_refreshStudy());
    }

    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          if (mounted) {
            if (_isSearchActive) {
              _runSearch(immediate: true);
            }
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
      if (_languageFilter != null &&
          !_activeLanguages.contains(_languageFilter)) {
        _languageFilter = null;
        _syncHomeSession();
      }
      unawaited(_refreshStudy());
      if (_isSearchActive) {
        _runSearch(immediate: true);
      }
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
    _searchController.dispose();
    unawaited(_studyCubit?.close() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _refreshStudy() async {
    final cubit = _studyCubit;
    if (cubit == null) return;
    await cubit.load(languages: _activeLanguages);
  }

  void _refreshAfterStudyChange() {
    unawaited(_refreshStudy());
    if (_isSearchActive) {
      _runSearch(immediate: true);
    }
  }

  void _runSearch({bool immediate = false}) {
    context.read<SearchCubit>().query(
      _query,
      _activeLanguages,
      studyOnly: _studyOnly,
      customOnly: _customOnly,
      authorFilter: _authorFilter,
      languageFilter: _languageFilter,
      immediate: immediate,
    );
  }

  void _selectAuthorFilter(String authorName) {
    _searchController.clear();
    setState(() {
      _query = '';
      _authorFilter = authorName;
      _customOnly = false;
      _selectedSearchPoem = null;
      _selectedSearchChunk = null;
      _pendingSearchPoemKey = null;
      _pendingSearchChunkId = null;
    });
    _syncHomeSession();
    _runSearch(immediate: true);
  }

  void _clearAuthorFilter() {
    setState(() {
      _authorFilter = null;
      _selectedSearchPoem = null;
      _selectedSearchChunk = null;
      _pendingSearchPoemKey = null;
      _pendingSearchChunkId = null;
    });
    _syncHomeSession();
    _runSearch(immediate: true);
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _query = '';
      _authorFilter = null;
      _studyOnly = false;
      _customOnly = false;
      _languageFilter = null;
      _selectedSearchPoem = null;
      _selectedSearchChunk = null;
      _pendingSearchPoemKey = null;
      _pendingSearchChunkId = null;
    });
    _syncHomeSession();
    _runSearch(immediate: true);
  }

  void _openMyWorks() {
    setState(() {
      _customOnly = true;
      _selectedSearchPoem = null;
      _selectedSearchChunk = null;
      _pendingSearchPoemKey = null;
      _pendingSearchChunkId = null;
    });
    _syncHomeSession();
    _runSearch(immediate: true);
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

  Future<void> _openImport({
    ImportedWorkDraft? initialDraft,
    String? initialUrl,
  }) async {
    final result = await Navigator.of(context).push(
      ImportPoemPage.route(
        initialDraft: initialDraft,
        initialUrl: initialUrl,
      ),
    );
    if (!mounted || result == null) return;
    _refreshAfterStudyChange();
    final isDesktop = MediaQuery.sizeOf(context).width >= 840;
    final poem = result.poem;
    if (isDesktop) {
      setState(() {
        _customOnly = true;
        _selectedSearchPoem = poem;
        _selectedSearchChunk = null;
      });
      _runSearch(immediate: true);
    } else {
      _openReaderMobile(poem);
    }
  }

  void _openRecite() {
    unawaited(
      Navigator.of(context)
          .push(
            RecitationPage.route(
              language: _activeLanguages.first,
              availableLanguages: _activeLanguages,
              modelId: widget.speechModelId,
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterStudyChange();
          }),
    );
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context)
          .push(
            SettingsPage.route(
              language: widget.language,
              languages: widget.corpusLanguages ?? _activeLanguages,
              initialModelId: widget.speechModelId,
              onModelChanged: widget.onSpeechModelChanged,
              onToggleLanguage: widget.onToggleLanguage,
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterStudyChange();
          }),
    );
  }

  void _openReaderRoute({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
  }) {
    unawaited(
      Navigator.of(context)
          .push(
            ReaderPage.route(
              poemId: poemId,
              poemKey: poemKey,
              language: language,
              reviewMode: reviewMode,
              onAuthorTap: (author) {
                Navigator.of(context).pop();
                _selectAuthorFilter(author);
              },
              onPoemChanged: _refreshAfterStudyChange,
              onPoemDeleted: () {
                if (_selectedSearchPoem?.poemKey == poemKey) {
                  setState(() => _selectedSearchPoem = null);
                  _syncHomeSession();
                }
                _refreshAfterStudyChange();
              },
            ),
          )
          .then((_) {
            if (mounted) _refreshAfterStudyChange();
          }),
    );
  }

  void _openReaderMobile(Poem poem) {
    _openReaderRoute(
      poemId: poem.id,
      poemKey: poem.poemKey,
      language: poem.language,
    );
  }

  void _openChunkMobile(StudyChunkItem chunk) {
    unawaited(
      Navigator.of(context).push(ChunkReviewPage.route(chunks: [chunk])).then((
        _,
      ) {
        if (mounted) _refreshAfterStudyChange();
      }),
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
        final listContent = _isSearchActive
            ? _buildSearchResults(isDesktop: isDesktop)
            : _buildStudyPane(isDesktop: isDesktop);

        if (isDesktop) {
          return Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 396,
                  child: Material(
                    color: scheme.surfaceContainerLow,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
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
                              FilledButton.tonalIcon(
                                key: const ValueKey('home-recite-button'),
                                onPressed: _openRecite,
                                icon: const Icon(Icons.mic, size: 18),
                                label: Text(l10n.recite),
                              ),
                              const SizedBox(width: 4),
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
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                          child: _buildSearchBar(showHeaderActions: false),
                        ),
                        if (_isSearchActive) _buildFilterChips(),
                        Expanded(child: listContent),
                      ],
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: _buildSearchBar(showHeaderActions: true),
                ),
                if (_isSearchActive) _buildFilterChips(),
                Expanded(child: listContent),
              ],
            ),
          ),
          floatingActionButton: FloatingActionButton.extended(
            key: const ValueKey('home-recite-fab'),
            onPressed: _openRecite,
            icon: const Icon(Icons.mic),
            label: Text(l10n.recite),
          ),
        );
      },
    );
  }

  Widget _buildSearchBar({required bool showHeaderActions}) {
    final l10n = context.l10n;
    return SearchBar(
      key: const ValueKey('home-search-input'),
      controller: _searchController,
      elevation: const WidgetStatePropertyAll<double>(0),
      leading: const Icon(Icons.search),
      trailing: [
        if (_isSearchActive)
          IconButton(
            key: const ValueKey('home-search-clear'),
            tooltip: l10n.clearSearch,
            icon: const Icon(Icons.close),
            onPressed: _clearSearch,
          ),
        if (showHeaderActions) ...[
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
      ],
      hintText: _authorFilter != null
          ? l10n.searchInAuthorHint(_authorFilter!)
          : l10n.searchAllLibraryHint,
      onChanged: (value) {
        setState(() {
          _query = value;
          _selectedSearchPoem = null;
          _selectedSearchChunk = null;
          _pendingSearchPoemKey = null;
          _pendingSearchChunkId = null;
        });
        _syncHomeSession();
        _runSearch();
      },
    );
  }

  Widget _buildFilterChips() {
    final l10n = context.l10n;
    final langs = _activeLanguages;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (_authorFilter != null) ...[
              InputChip(
                key: const ValueKey('search-author-chip'),
                avatar: const Icon(Icons.person_outline, size: 18),
                label: Text(_authorFilter!),
                onDeleted: _clearAuthorFilter,
              ),
              const SizedBox(width: 8),
            ],
            FilterChip(
              key: const ValueKey('search-filter-my'),
              label: Text(l10n.searchFilterMy),
              selected: _customOnly,
              onSelected: (selected) {
                setState(() {
                  _customOnly = selected;
                  _selectedSearchPoem = null;
                  _selectedSearchChunk = null;
                  _pendingSearchPoemKey = null;
                  _pendingSearchChunkId = null;
                });
                _syncHomeSession();
                _runSearch(immediate: true);
              },
            ),
            const SizedBox(width: 8),
            if (_studyCubit != null) ...[
              FilterChip(
                key: const ValueKey('search-filter-study'),
                label: Text(l10n.searchScopeStudy),
                selected: _studyOnly,
                onSelected: (selected) {
                  setState(() {
                    _studyOnly = selected;
                    _selectedSearchPoem = null;
                    _selectedSearchChunk = null;
                    _pendingSearchPoemKey = null;
                    _pendingSearchChunkId = null;
                  });
                  _syncHomeSession();
                  _runSearch(immediate: true);
                },
              ),
              if (langs.length > 1) const SizedBox(width: 8),
            ],
            if (langs.length > 1) ...[
              ChoiceChip(
                key: const ValueKey('search-lang-all'),
                label: Text(l10n.allLanguages),
                selected: _languageFilter == null,
                onSelected: (_) {
                  setState(() {
                    _languageFilter = null;
                    _selectedSearchPoem = null;
                    _selectedSearchChunk = null;
                    _pendingSearchPoemKey = null;
                    _pendingSearchChunkId = null;
                  });
                  _syncHomeSession();
                  _runSearch(immediate: true);
                },
              ),
              for (final lang in langs) ...[
                const SizedBox(width: 8),
                ChoiceChip(
                  key: ValueKey('search-lang-$lang'),
                  label: Text(
                    lang == 'ru' ? l10n.languageRussian : l10n.languageEnglish,
                  ),
                  selected: _languageFilter == lang,
                  onSelected: (_) {
                    setState(() {
                      _languageFilter = lang;
                      _selectedSearchPoem = null;
                      _selectedSearchChunk = null;
                      _pendingSearchPoemKey = null;
                      _pendingSearchChunkId = null;
                    });
                    _syncHomeSession();
                    _runSearch(immediate: true);
                  },
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStudyPane({required bool isDesktop}) {
    final cubit = _studyCubit;
    if (cubit == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.l10n.nothingDueHint,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return BlocProvider.value(
      value: cubit,
      child: StudyView(
        embedded: true,
        desktopMasterOnly: isDesktop,
        externalSelection: _resolvePendingStudySelection(cubit.state),
        onSelectionChanged: (selection) {
          setState(() {
            _studySelection = selection;
            _pendingStudyChunkId = null;
            _pendingStudyPoemKey = null;
            _embeddedChunkDisplayMode = null;
            _embeddedChunkBeforeContext = 0;
            _embeddedChunkAfterContext = 0;
          });
          _syncHomeSession();
        },
        onTabChanged: (tab) {
          _studyTab = tab;
          _syncHomeSession();
        },
        speechModelId: widget.speechModelId,
        onOpenSettings: _openSettings,
        onAuthorTap: _selectAuthorFilter,
        onImport: () => unawaited(_openImport()),
        onOpenMyWorks: _openMyWorks,
      ),
    );
  }

  StudySelection? _resolvePendingStudySelection(StudyState state) {
    if (_studySelection != null) return _studySelection;
    if (state is! StudyLoaded) return null;
    final chunkId = _pendingStudyChunkId;
    if (chunkId != null) {
      final activeChunks = switch (state.activeTab) {
        StudyTab.due => state.dueChunks,
        StudyTab.mistakes => state.mistakeChunks,
        StudyTab.unlearned => state.unlearnedChunks,
      };
      final idx = activeChunks.indexWhere((c) => c.chunkId == chunkId);
      if (idx != -1) {
        return StudyChunkSelection(chunks: activeChunks, index: idx);
      }
    }
    final poemKey = _pendingStudyPoemKey;
    if (poemKey != null && state.activeTab == StudyTab.due) {
      final match = state.due.where((p) => p.poemKey == poemKey).firstOrNull;
      if (match != null) return StudyPoemSelection(match);
    }
    return null;
  }

  Widget _buildSearchResults({required bool isDesktop}) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showLangBadge =
        _activeLanguages.length > 1 && _languageFilter == null;

    return BlocBuilder<SearchCubit, SearchState>(
      builder: (context, state) {
        return switch (state) {
          SearchInitial() => const SizedBox.shrink(),
          SearchLoading() => const Center(child: CircularProgressIndicator()),
          SearchError(:final message) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(message, textAlign: TextAlign.center),
            ),
          ),
          SearchLoaded(
            :final poems,
            :final studyPoems,
            :final chunks,
            :final authors,
            :final semanticActive,
          ) =>
            state.isEmpty
                ? _EmptySearchResults(
                    showFallbackToLibrary: _studyOnly,
                    onSearchLibrary: () {
                      setState(() => _studyOnly = false);
                      _runSearch(immediate: true);
                    },
                    onClear: _clearSearch,
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      4,
                      12,
                      isDesktop ? 24 : 92,
                    ),
                    children: [
                      if (chunks.isNotEmpty || studyPoems.isNotEmpty) ...[
                        _SectionHeader(label: l10n.inStudy),
                        for (final chunk in chunks)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Card(
                              clipBehavior: Clip.antiAlias,
                              color:
                                  isDesktop &&
                                      _resolveSearchSelection(
                                            state,
                                          ).$1?.chunkId ==
                                          chunk.chunkId
                                  ? scheme.secondaryContainer.withValues(
                                      alpha: 0.45,
                                    )
                                  : null,
                              child: ListTile(
                                leading: const Icon(Icons.school_outlined),
                                title: Text(
                                  chunk.excerpt,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${chunk.poemTitle} · '
                                  '${l10n.linesRange(
                                    chunk.startLine + 1,
                                    chunk.endLine + 1,
                                  )}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  if (isDesktop) {
                                    setState(() {
                                      _selectedSearchChunk = chunk;
                                      _selectedSearchPoem = null;
                                      _pendingSearchChunkId = null;
                                      _pendingSearchPoemKey = null;
                                      _embeddedChunkDisplayMode = null;
                                      _embeddedChunkBeforeContext = 0;
                                      _embeddedChunkAfterContext = 0;
                                    });
                                    _syncHomeSession();
                                  } else {
                                    _openChunkMobile(chunk);
                                  }
                                },
                              ),
                            ),
                          ),
                        for (final poem in studyPoems)
                          _PoemResultCard(
                            poem: poem,
                            authorLine:
                                _authorFilter == null &&
                                    poem.authorNames.isNotEmpty
                                ? poem.authorNames
                                : null,
                            firstLine: _poemFirstLineOrSnippet(poem),
                            selected:
                                isDesktop &&
                                _resolveSearchSelection(state).$2?.poemKey ==
                                    poem.poemKey,
                            showLangBadge: showLangBadge,
                            leadingIcon: Icons.school_outlined,
                            onTap: () {
                              if (isDesktop) {
                                setState(() {
                                  _selectedSearchPoem = poem;
                                  _selectedSearchChunk = null;
                                  _pendingSearchPoemKey = null;
                                  _pendingSearchChunkId = null;
                                });
                                _syncHomeSession();
                              } else {
                                _openReaderMobile(poem);
                              }
                            },
                          ),
                      ],
                      if (!_studyOnly &&
                          _authorFilter == null &&
                          authors.isNotEmpty) ...[
                        _SectionHeader(label: l10n.authors),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final item in authors)
                                ActionChip(
                                  key: ValueKey(
                                    'search-author-result-${item.author.name}',
                                  ),
                                  avatar: const Icon(
                                    Icons.person_outline,
                                    size: 18,
                                  ),
                                  label: Text(item.author.name),
                                  onPressed: () =>
                                      _selectAuthorFilter(item.author.name),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (!_studyOnly && poems.isNotEmpty) ...[
                        if (semanticActive)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Chip(
                                key: const ValueKey('search-hybrid-chip'),
                                avatar: const Icon(
                                  Icons.auto_awesome_outlined,
                                  size: 16,
                                ),
                                label: Text(l10n.hybridSearchBadge),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        _SectionHeader(label: l10n.searchPoemsHeader),
                        for (final poem in poems)
                          _PoemResultCard(
                            poem: poem,
                            authorLine:
                                _authorFilter == null &&
                                    poem.authorNames.isNotEmpty
                                ? poem.authorNames
                                : null,
                            firstLine: _poemFirstLineOrSnippet(poem),
                            selected:
                                isDesktop &&
                                _resolveSearchSelection(state).$2?.poemKey ==
                                    poem.poemKey,
                            showLangBadge: showLangBadge,
                            onTap: () {
                              if (isDesktop) {
                                setState(() {
                                  _selectedSearchPoem = poem;
                                  _selectedSearchChunk = null;
                                  _pendingSearchPoemKey = null;
                                  _pendingSearchChunkId = null;
                                });
                                _syncHomeSession();
                              } else {
                                _openReaderMobile(poem);
                              }
                            },
                          ),
                      ],
                    ],
                  ),
        };
      },
    );
  }

  String? _poemFirstLineOrSnippet(Poem poem) {
    if (_authorFilter != null) {
      final normalizedQuery = normalizeForSearch(_query.trim());
      if (normalizedQuery.isNotEmpty && poem.body.isNotEmpty) {
        for (final rawLine in poem.body.split('\n')) {
          final line = rawLine.trim();
          if (line.isNotEmpty &&
              normalizeForSearch(line).contains(normalizedQuery)) {
            return line;
          }
        }
      }
    }
    return resolveDisplayFirstLine(
      title: poem.title,
      storedFirstLine: poem.firstLine,
      body: poem.body,
    );
  }

  (StudyChunkItem?, Poem?) _resolveSearchSelection(SearchLoaded state) {
    if (_selectedSearchChunk != null &&
        state.chunks.any((c) => c.chunkId == _selectedSearchChunk!.chunkId)) {
      return (_selectedSearchChunk, null);
    }
    if (_selectedSearchPoem != null) {
      final key = _selectedSearchPoem!.poemKey;
      final inStudy = state.studyPoems
          .where((p) => p.poemKey == key)
          .firstOrNull;
      if (inStudy != null) return (null, inStudy);
      final inCorpus = state.poems.where((p) => p.poemKey == key).firstOrNull;
      if (inCorpus != null) return (null, inCorpus);
    }
    if (_pendingSearchChunkId != null) {
      final pendingChunk = state.chunks
          .where((c) => c.chunkId == _pendingSearchChunkId)
          .firstOrNull;
      if (pendingChunk != null) return (pendingChunk, null);
    }
    if (_pendingSearchPoemKey != null) {
      final key = _pendingSearchPoemKey!;
      final inStudy = state.studyPoems
          .where((p) => p.poemKey == key)
          .firstOrNull;
      if (inStudy != null) return (null, inStudy);
      final inCorpus = state.poems.where((p) => p.poemKey == key).firstOrNull;
      if (inCorpus != null) return (null, inCorpus);
    }
    if (state.studyPoems.isNotEmpty) return (null, state.studyPoems.first);
    if (state.poems.isNotEmpty) return (null, state.poems.first);
    if (state.chunks.isNotEmpty) return (state.chunks.first, null);
    return (null, null);
  }

  void _onEmbeddedChunkViewStateChanged(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  ) {
    _embeddedChunkDisplayMode = mode;
    _embeddedChunkBeforeContext = beforeContext;
    _embeddedChunkAfterContext = afterContext;
    _syncHomeSession();
  }

  Widget _buildDesktopDetailPane() {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_isSearchActive) {
      return BlocBuilder<SearchCubit, SearchState>(
        builder: (context, state) {
          if (state is SearchLoaded) {
            final (chunk, poem) = _resolveSearchSelection(state);
            if (chunk != null) {
              return ChunkReviewPage(
                key: ValueKey('desktop-search-chunk-${chunk.chunkId}'),
                chunks: [chunk],
                speechModelId: widget.speechModelId,
                embedded: true,
                onCompleted: _refreshAfterStudyChange,
                initialDisplayMode: _embeddedChunkDisplayMode,
                initialBeforeContext: _embeddedChunkBeforeContext,
                initialAfterContext: _embeddedChunkAfterContext,
                onViewStateChanged: _onEmbeddedChunkViewStateChanged,
              );
            }
            if (poem != null) {
              return _EmbeddedPoemPreview(
                key: ValueKey('desktop-search-poem-${poem.poemKey}'),
                poem: poem,
                onAuthorTap: _selectAuthorFilter,
                onStudyChanged: _refreshAfterStudyChange,
                onPoemChanged: _refreshAfterStudyChange,
                onPoemDeleted: () {
                  setState(() => _selectedSearchPoem = null);
                  _syncHomeSession();
                  _refreshAfterStudyChange();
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

    final studyCubit = _studyCubit;
    if (studyCubit == null) {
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
    }

    return BlocBuilder<StudyCubit, StudyState>(
      bloc: studyCubit,
      builder: (context, state) {
        final effective = state is StudyLoaded
            ? resolveStudySelection(
                state,
                _resolvePendingStudySelection(state),
              )
            : null;
        return StudyDetailPane(
          selection: effective,
          speechModelId: widget.speechModelId,
          onAuthorTap: _selectAuthorFilter,
          onCompleted: () => unawaited(_refreshStudy()),
          initialChunkDisplayMode: _embeddedChunkDisplayMode,
          initialChunkBeforeContext: _embeddedChunkBeforeContext,
          initialChunkAfterContext: _embeddedChunkAfterContext,
          onChunkViewStateChanged: _onEmbeddedChunkViewStateChanged,
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
      child: Text(
        label,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _PoemResultCard extends StatelessWidget {
  const _PoemResultCard({
    required this.poem,
    required this.selected,
    required this.showLangBadge,
    required this.onTap,
    this.authorLine,
    this.firstLine,
    this.leadingIcon,
  });

  final Poem poem;
  final String? authorLine;
  final String? firstLine;
  final bool selected;
  final bool showLangBadge;
  final VoidCallback onTap;
  final IconData? leadingIcon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasAuthor = authorLine != null && authorLine!.isNotEmpty;
    final hasFirstLine = firstLine != null && firstLine!.isNotEmpty;
    final firstLineStyle = theme.textTheme.bodySmall?.copyWith(
      fontStyle: FontStyle.italic,
      color: scheme.onSurfaceVariant,
    );
    final Widget? subtitleWidget;
    if (hasAuthor && hasFirstLine) {
      subtitleWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            authorLine!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            firstLine!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: firstLineStyle,
          ),
        ],
      );
    } else if (hasAuthor) {
      subtitleWidget = Text(
        authorLine!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    } else if (hasFirstLine) {
      subtitleWidget = Text(
        firstLine!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: firstLineStyle,
      );
    } else {
      subtitleWidget = null;
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        clipBehavior: Clip.antiAlias,
        color: selected
            ? scheme.secondaryContainer.withValues(alpha: 0.45)
            : null,
        child: ListTile(
          leading: leadingIcon != null ? Icon(leadingIcon) : null,
          title: Text(
            poem.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: subtitleWidget,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isUserPoemKey(poem.poemKey))
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Chip(
                    key: ValueKey('poem-my-badge-${poem.poemKey}'),
                    label: Text(context.l10n.myWorkBadge),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              if (!poem.bodyDownloaded)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.cloud_download_outlined,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              if (showLangBadge)
                Chip(
                  label: Text(poem.language.toUpperCase()),
                  visualDensity: VisualDensity.compact,
                )
              else
                Icon(
                  Icons.chevron_right,
                  color: scheme.onSurfaceVariant,
                ),
            ],
          ),
          onTap: onTap,
        ),
      ),
    );
  }
}

class _EmptySearchResults extends StatelessWidget {
  const _EmptySearchResults({
    required this.showFallbackToLibrary,
    required this.onSearchLibrary,
    required this.onClear,
  });

  final bool showFallbackToLibrary;
  final VoidCallback onSearchLibrary;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search_off,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(l10n.noSearchResults, style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            if (showFallbackToLibrary)
              FilledButton.tonalIcon(
                key: const ValueKey('search-fallback-library'),
                onPressed: onSearchLibrary,
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(l10n.searchInLibraryInstead),
              )
            else
              TextButton(
                onPressed: onClear,
                child: Text(l10n.clearSearch),
              ),
          ],
        ),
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
    super.key,
  });

  final Poem poem;
  final ValueChanged<String> onAuthorTap;
  final VoidCallback onStudyChanged;
  final VoidCallback onPoemChanged;
  final VoidCallback onPoemDeleted;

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
        reviewMode: false,
        embedded: true,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
      ),
    );
  }
}
