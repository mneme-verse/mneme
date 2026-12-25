import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_confirm_dialogs.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Dedicated GitHub-profile style page for a single author showing offline
/// download status, inline search, composable filters, and flat poem list.
class AuthorPage extends StatelessWidget {
  const AuthorPage({
    required this.authorName,
    required this.activeLanguages,
    this.speechModelId,
    this.onStudyChanged,
    super.key,
  });

  final String authorName;
  final List<String> activeLanguages;
  final String? speechModelId;
  final VoidCallback? onStudyChanged;

  static Route<void> route({
    required String authorName,
    required List<String> activeLanguages,
    String? speechModelId,
    VoidCallback? onStudyChanged,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => AuthorPage(
        authorName: authorName,
        activeLanguages: activeLanguages,
        speechModelId: speechModelId,
        onStudyChanged: onStudyChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(authorName)),
      body: AuthorView(
        authorName: authorName,
        activeLanguages: activeLanguages,
        speechModelId: speechModelId,
        onStudyChanged: onStudyChanged,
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
    this.speechModelId,
    this.onBack,
    this.onSelectPoem,
    this.onSelectChunks,
    this.onStudyChanged,
    this.selectedPoemKey,
    this.selectedChunkId,
    super.key,
  });

  final String authorName;
  final List<String> activeLanguages;
  final bool embedded;
  final String? speechModelId;
  final VoidCallback? onBack;
  final ValueChanged<Poem>? onSelectPoem;
  final void Function(List<StudyChunkItem> chunks, int index)? onSelectChunks;
  final VoidCallback? onStudyChanged;
  final String? selectedPoemKey;
  final int? selectedChunkId;

  @override
  State<AuthorView> createState() => _AuthorViewState();
}

class _AuthorViewState extends State<AuthorView> {
  final _searchController = TextEditingController();
  late final SearchCubit _cubit;
  late final PoemFilterState _defaultFilters;
  late PoemFilterState _filters;
  String _query = '';
  final Map<String, bool> _expandedGroups = <String, bool>{};
  ({int downloaded, int total})? _stats;
  bool _downloading = false;
  int _downloadDone = 0;
  int _downloadTotal = 0;

  bool get _hasStudy => _maybeReadStudy() != null;

  StudyRepository? _maybeReadStudy() {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _defaultFilters = PoemFilterState(
      status: PoemStatusFilter.all,
      author: widget.authorName,
    );
    _filters = _defaultFilters;
    _cubit = SearchCubit(
      context.read<PoetryRepository>(),
      study: _maybeReadStudy(),
    );
    _load(immediate: true);
    unawaited(_loadStats());
  }

  @override
  void didUpdateWidget(AuthorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authorName != widget.authorName ||
        oldWidget.activeLanguages != widget.activeLanguages) {
      _searchController.clear();
      _query = '';
      _expandedGroups.clear();
      _filters = PoemFilterState(
        status: PoemStatusFilter.all,
        author: widget.authorName,
      );
      _load(immediate: true);
      unawaited(_loadStats());
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    unawaited(_cubit.close());
    super.dispose();
  }

  void _load({bool immediate = false}) {
    _cubit.load(
      query: _query,
      activeLanguages: widget.activeLanguages,
      filters: _filters.copyWith(author: widget.authorName),
      immediate: immediate,
    );
  }

  Future<void> _loadStats() async {
    final poetry = context.read<PoetryRepository>();
    final stats = await poetry.authorDownloadStats(
      widget.authorName,
      language: _filters.language,
    );
    if (mounted) {
      setState(() => _stats = stats);
    }
  }

  Future<void> _downloadAll() async {
    if (_downloading) return;
    final poetry = context.read<PoetryRepository>();
    setState(() {
      _downloading = true;
      _downloadDone = 0;
      _downloadTotal = 0;
    });
    try {
      await poetry.downloadAuthorPoems(
        widget.authorName,
        language: _filters.language,
        onProgress: (completed, total) {
          if (!mounted) return;
          setState(() {
            _downloadDone = completed;
            _downloadTotal = total;
          });
        },
      );
    } finally {
      if (mounted) {
        setState(() => _downloading = false);
        await _loadStats();
        _load(immediate: true);
      }
    }
  }

  Future<void> _openPoem(Poem poem) async {
    final external = widget.onSelectPoem;
    if (external != null) {
      external(poem);
      return;
    }
    await Navigator.of(context).push(
      ReaderPage.route(
        poemId: poem.id,
        poemKey: poem.poemKey,
        language: poem.language,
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
    final external = widget.onSelectChunks;
    if (external != null) {
      external(chunks, index);
      return;
    }
    final updated = await Navigator.of(context).push(
      ChunkReviewPage.route(
        chunks: chunks,
        initialIndex: index,
        speechModelId: widget.speechModelId,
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.embedded)
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: scheme.outlineVariant),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              child: Row(
                children: [
                  TextButton.icon(
                    key: const ValueKey('author-back-button'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: widget.onBack,
                    icon: const Icon(Icons.arrow_back, size: 18),
                    label: Text(l10n.filterAuthor),
                  ),
                ],
              ),
            ),
          ),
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
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 22,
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
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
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
                                                color: scheme.onSurfaceVariant,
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
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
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
                                    LinearProgressIndicator(
                                      value: ratio,
                                      color: missing
                                          ? scheme.primary
                                          : semantics.success,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              if (missing && canDownload)
                                OutlinedButton.icon(
                                  key: const ValueKey('author-download-all'),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 36),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                  onPressed: _downloading
                                      ? null
                                      : () => unawaited(_downloadAll()),
                                  icon: const Icon(Icons.download, size: 16),
                                  label: Text(
                                    _downloading
                                        ? l10n.downloadingProgress(
                                            _downloadDone,
                                            _downloadTotal,
                                          )
                                        : l10n.downloadAll,
                                  ),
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
                                            color: semantics.onSuccessContainer,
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
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: SearchBar(
            key: const ValueKey('author-search-input'),
            controller: _searchController,
            elevation: const WidgetStatePropertyAll<double>(0),
            leading: const Icon(Icons.search),
            trailing: [
              if (_query.isNotEmpty)
                IconButton(
                  tooltip: l10n.clearSearch,
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                    _load(immediate: true);
                  },
                ),
            ],
            hintText: l10n.searchInAuthorHint(widget.authorName),
            onChanged: (value) {
              setState(() => _query = value);
              _load();
            },
          ),
        ),
        GitHubFilterBar(
          filters: _filters,
          defaultFilters: _defaultFilters,
          activeLanguages: widget.activeLanguages,
          showAuthorFilter: false,
          showStudyStatuses: _hasStudy,
          onChanged: (next) {
            setState(() => _filters = next.copyWith(author: widget.authorName));
            _load(immediate: true);
            unawaited(_loadStats());
          },
        ),
        Expanded(
          child: BlocBuilder<SearchCubit, SearchState>(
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
      ],
    );
  }

  Widget _buildList(SearchLoaded state) {
    final l10n = context.l10n;
    final showLangBadge =
        widget.activeLanguages.length > 1 && _filters.language == null;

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
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.noSearchResults),
        ),
      );
    }

    return ListView.builder(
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
  }
}
