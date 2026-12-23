import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Contextual scoped search across either enrolled study items or the entire
/// active library.
class SearchPage extends StatelessWidget {
  const SearchPage({
    required this.activeLanguages,
    this.initialScope = SearchScope.library,
    super.key,
  });

  /// Language codes constraining the search.
  final List<String> activeLanguages;

  /// Initial search scope (`study` when launched from Study tab).
  final SearchScope initialScope;

  /// Opens search over [activeLanguages].
  static Route<void> route({
    required List<String> activeLanguages,
    SearchScope initialScope = SearchScope.library,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => SearchPage(
        activeLanguages: activeLanguages,
        initialScope: initialScope,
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
    return BlocProvider(
      create: (context) => SearchCubit(
        context.read<PoetryRepository>(),
        study: _maybeReadStudy(context),
      ),
      child: SearchView(
        activeLanguages: activeLanguages,
        initialScope: initialScope,
      ),
    );
  }
}

/// Search body; separated for testability.
class SearchView extends StatefulWidget {
  const SearchView({
    required this.activeLanguages,
    this.initialScope = SearchScope.library,
    super.key,
  });

  final List<String> activeLanguages;
  final SearchScope initialScope;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _controller = TextEditingController();
  late SearchScope _scope;

  @override
  void initState() {
    super.initState();
    _scope = widget.initialScope;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _runQuery([String? value]) {
    context.read<SearchCubit>().query(
      value ?? _controller.text,
      widget.activeLanguages,
      scope: _scope,
    );
  }

  void _switchScope(SearchScope scope) {
    if (_scope == scope) return;
    setState(() => _scope = scope);
    if (_controller.text.trim().isNotEmpty) {
      _runQuery();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasStudyScope = _maybeHasStudy(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.search)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: SearchBar(
                  key: const ValueKey('search-bar-input'),
                  controller: _controller,
                  autoFocus: true,
                  leading: const Icon(Icons.search),
                  trailing: [
                    if (_controller.text.isNotEmpty)
                      IconButton(
                        tooltip: l10n.cancel,
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _controller.clear();
                          setState(() {});
                          _runQuery('');
                        },
                      ),
                  ],
                  hintText: _scope == SearchScope.study
                      ? l10n.searchInStudyHint
                      : l10n.searchAllLibraryHint,
                  onChanged: (value) {
                    setState(() {});
                    _runQuery(value);
                  },
                ),
              ),
              if (hasStudyScope)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          key: const ValueKey('search-scope-study'),
                          label: Text(l10n.searchScopeStudy),
                          selected: _scope == SearchScope.study,
                          onSelected: (_) => _switchScope(SearchScope.study),
                        ),
                        ChoiceChip(
                          key: const ValueKey('search-scope-library'),
                          label: Text(l10n.searchScopeLibrary),
                          selected: _scope == SearchScope.library,
                          onSelected: (_) => _switchScope(SearchScope.library),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: BlocBuilder<SearchCubit, SearchState>(
                  builder: (context, state) {
                    return switch (state) {
                      SearchInitial() => Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            l10n.searchEmptyPrompt,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      SearchLoading() => const Center(
                        child: CircularProgressIndicator(),
                      ),
                      SearchError(:final message) => Center(
                        child: Text(message),
                      ),
                      SearchLoaded(
                        :final poems,
                        :final chunks,
                        :final scope,
                        :final semanticActive,
                      ) =>
                        poems.isEmpty && chunks.isEmpty
                            ? _EmptySearchResults(
                                showFallbackToLibrary:
                                    scope == SearchScope.study,
                                onSearchLibrary: () =>
                                    _switchScope(SearchScope.library),
                              )
                            : Column(
                                children: [
                                  if (semanticActive)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        4,
                                      ),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Chip(
                                          key: const ValueKey(
                                            'search-hybrid-chip',
                                          ),
                                          avatar: const Icon(
                                            Icons.auto_awesome_outlined,
                                            size: 16,
                                          ),
                                          label: Text(l10n.hybridSearchBadge),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                      ),
                                    ),
                                  Expanded(
                                    child: _SearchResultsList(
                                      poems: poems,
                                      chunks: chunks,
                                      activeLanguages: widget.activeLanguages,
                                    ),
                                  ),
                                ],
                              ),
                    };
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _maybeHasStudy(BuildContext context) {
    try {
      context.read<StudyRepository>();
      return true;
    } on ProviderNotFoundException {
      return false;
    }
  }
}

class _EmptySearchResults extends StatelessWidget {
  const _EmptySearchResults({
    required this.showFallbackToLibrary,
    required this.onSearchLibrary,
  });

  final bool showFallbackToLibrary;
  final VoidCallback onSearchLibrary;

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
            if (showFallbackToLibrary) ...[
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                key: const ValueKey('search-fallback-library'),
                onPressed: onSearchLibrary,
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(l10n.searchInLibraryInstead),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SearchResultsList extends StatelessWidget {
  const _SearchResultsList({
    required this.poems,
    required this.chunks,
    required this.activeLanguages,
  });

  final List<Poem> poems;
  final List<StudyChunkItem> chunks;
  final List<String> activeLanguages;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showLangBadge = activeLanguages.length > 1;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        if (chunks.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l10n.searchChunksHeader,
              style: theme.textTheme.labelLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          for (final chunk in chunks)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                clipBehavior: Clip.antiAlias,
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
                  onTap: () => Navigator.of(context).push(
                    ChunkReviewPage.route(chunks: [chunk]),
                  ),
                ),
              ),
            ),
        ],
        if (poems.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l10n.searchPoemsHeader,
              style: theme.textTheme.labelLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          for (final poem in poems)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  title: Text(
                    poem.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    poem.authorNames,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: showLangBadge
                      ? Chip(
                          label: Text(poem.language.toUpperCase()),
                          visualDensity: VisualDensity.compact,
                        )
                      : Icon(
                          Icons.chevron_right,
                          color: scheme.onSurfaceVariant,
                        ),
                  onTap: () => Navigator.of(context).push(
                    ReaderPage.route(
                      poemId: poem.id,
                      poemKey: poem.poemKey,
                      language: poem.language,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
