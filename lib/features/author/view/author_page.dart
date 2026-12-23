import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/author/cubit/author_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Standalone screen showing one author's poems.
class AuthorPage extends StatelessWidget {
  const AuthorPage({required this.authorName, this.language, super.key});

  /// Display name of the author.
  final String authorName;

  /// Optional corpus language filter.
  final String? language;

  /// Opens the poems of [authorName].
  static Route<void> route({required String authorName, String? language}) {
    return MaterialPageRoute<void>(
      builder: (_) => AuthorPage(authorName: authorName, language: language),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => AuthorCubit(context.read<PoetryRepository>())
        // ignore: discarded_futures -- fire and forget
        ..load(authorName),
      child: AuthorView(authorName: authorName, language: language),
    );
  }
}

/// Author body; separated for testability.
class AuthorView extends StatelessWidget {
  const AuthorView({required this.authorName, this.language, super.key});

  final String authorName;
  final String? language;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(authorName)),
      body: AuthorPoemsBody(authorName: authorName),
    );
  }
}

/// Reusable poems list with in-author search used by both [AuthorView] and
/// the Desktop Library detail pane.
class AuthorPoemsBody extends StatefulWidget {
  const AuthorPoemsBody({
    this.authorName,
    this.header,
    this.onPoemSelected,
    super.key,
  });

  /// Name of the currently open author, used for the search hint.
  final String? authorName;

  /// Optional author title header shown in two-pane mode.
  final Widget? header;

  /// Optional callback invoked when a poem is tapped.
  final void Function(int poemId, String poemKey, String language)?
  onPoemSelected;

  @override
  State<AuthorPoemsBody> createState() => _AuthorPoemsBodyState();
}

class _AuthorPoemsBodyState extends State<AuthorPoemsBody> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  static String _normalizeForSearch(String value) =>
      value.toLowerCase().replaceAll('ё', 'е');

  static bool _matchesPoem(Poem poem, String normalizedQuery) {
    if (_normalizeForSearch(poem.title).contains(normalizedQuery)) return true;
    final alt = poem.altTitles;
    if (alt != null && _normalizeForSearch(alt).contains(normalizedQuery)) {
      return true;
    }
    return _normalizeForSearch(poem.body).contains(normalizedQuery);
  }

  static String _subtitleForPoem(Poem poem, String normalizedQuery) {
    if (poem.body.isEmpty) return '';
    final lines = poem.body
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) return '';
    if (normalizedQuery.isNotEmpty) {
      for (final line in lines) {
        if (_normalizeForSearch(line).contains(normalizedQuery)) {
          return line;
        }
      }
    }
    return lines.first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final normalizedQuery = _normalizeForSearch(_query.trim());

    return BlocBuilder<AuthorCubit, AuthorState>(
      builder: (context, state) {
        return switch (state) {
          AuthorInitial() || AuthorLoading() => const Center(
            child: CircularProgressIndicator(),
          ),
          AuthorError(:final message) => Center(child: Text(message)),
          final AuthorLoaded loaded => () {
            final poems = loaded.poems;
            final filtered = normalizedQuery.isEmpty
                ? poems
                : poems
                      .where((poem) => _matchesPoem(poem, normalizedQuery))
                      .toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.header != null) widget.header!,
                      if (loaded.hasUndownloadedPoems ||
                          loaded.isDownloading) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.offlineAvailableCount(
                                    loaded.downloadedCount,
                                    poems.length,
                                  ),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              OutlinedButton.icon(
                                key: const ValueKey('author-download-offline'),
                                onPressed: loaded.isDownloading
                                    ? null
                                    : () => context
                                          .read<AuthorCubit>()
                                          .downloadAllPoems(widget.authorName)
                                          .ignore(),
                                icon: loaded.isDownloading
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.cloud_download_outlined,
                                        size: 18,
                                      ),
                                label: Text(
                                  loaded.isDownloading
                                      ? l10n.downloadingOffline
                                      : l10n.downloadOffline,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (loaded.downloadError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            loaded.downloadError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.error,
                            ),
                          ),
                        ),
                      SearchBar(
                        key: const ValueKey('author-search-input'),
                        controller: _searchController,
                        elevation: const WidgetStatePropertyAll<double>(0),
                        leading: const Icon(Icons.search),
                        trailing: [
                          if (_query.isNotEmpty)
                            IconButton(
                              key: const ValueKey('author-search-clear'),
                              tooltip: l10n.clearSearch,
                              icon: const Icon(Icons.close),
                              onPressed: _clearQuery,
                            ),
                        ],
                        hintText: widget.authorName != null
                            ? l10n.searchInAuthorHint(widget.authorName!)
                            : l10n.searchAllLibraryHint,
                        onChanged: (value) => setState(() => _query = value),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty && normalizedQuery.isNotEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.search_off,
                                  size: 40,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  l10n.noSearchResults,
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(height: 8),
                                TextButton(
                                  onPressed: _clearQuery,
                                  child: Text(l10n.clearSearch),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (context, index) {
                            final poem = filtered[index];
                            final subtitle = _subtitleForPoem(
                              poem,
                              normalizedQuery,
                            );
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              child: ListTile(
                                minVerticalPadding: 12,
                                title: Text(
                                  poem.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: subtitle.isEmpty
                                    ? null
                                    : Text(
                                        subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (!poem.bodyDownloaded)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          right: 4,
                                        ),
                                        child: Icon(
                                          Icons.cloud_download_outlined,
                                          size: 18,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    Icon(
                                      Icons.chevron_right,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ],
                                ),
                                onTap: () {
                                  if (widget.onPoemSelected != null) {
                                    widget.onPoemSelected!(
                                      poem.id,
                                      poem.poemKey,
                                      poem.language,
                                    );
                                  } else {
                                    Navigator.of(context).push(
                                      ReaderPage.route(
                                        poemId: poem.id,
                                        poemKey: poem.poemKey,
                                        language: poem.language,
                                      ),
                                    );
                                  }
                                },
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          }(),
        };
      },
    );
  }
}
