import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/poem_first_line.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Compact flat GitHub-style row representing a poem in Home, Search, and
/// Author lists.
class PoemListTile extends StatelessWidget {
  const PoemListTile({
    required this.poem,
    required this.onTap,
    this.showAuthor = true,
    this.inStudy = false,
    this.isEdited = false,
    this.showLangBadge = false,
    this.selected = false,
    this.onAuthorTap,
    this.onEdit,
    this.onDelete,
    this.onRevert,
    super.key,
  });

  final Poem poem;
  final VoidCallback onTap;
  final bool showAuthor;
  final bool inStudy;
  final bool isEdited;
  final bool showLangBadge;
  final bool selected;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onRevert;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final isCustom = isUserPoemKey(poem.poemKey);
    final year = poem.year?.trim();
    final firstLine = resolveDisplayFirstLine(
      title: poem.title,
      body: poem.body,
      storedFirstLine: poem.firstLine,
    );
    final lineCount = resolvePoemLineCount(
      body: poem.body,
      storedLineCount: poem.lineCount,
      bodyDownloaded: poem.bodyDownloaded,
    );
    final hasActions = onEdit != null || onDelete != null || onRevert != null;

    final leadingIcon = inStudy
        ? Icon(Icons.school_outlined, size: 20, color: scheme.primary)
        : isCustom
        ? Icon(Icons.edit_note, size: 20, color: scheme.secondary)
        : !poem.bodyDownloaded
        ? Tooltip(
            message: l10n.settingsLangNotDownloaded,
            child: Icon(
              Icons.cloud_download_outlined,
              size: 20,
              color: scheme.outline,
            ),
          )
        : Icon(
            Icons.menu_book_outlined,
            size: 20,
            color: scheme.onSurfaceVariant,
          );

    final inStudyBadge = inStudy
        ? _CompactBadge(
            label: l10n.inStudy,
            background: scheme.primaryContainer,
            foreground: scheme.onPrimaryContainer,
          )
        : null;
    final sourceBadge = isCustom
        ? _CompactBadge(
            key: ValueKey('poem-my-badge-${poem.poemKey}'),
            label: l10n.myWorkBadge,
            background: scheme.secondaryContainer,
            foreground: scheme.onSecondaryContainer,
          )
        : isEdited
        ? _CompactBadge(
            key: ValueKey('poem-edited-badge-${poem.poemKey}'),
            label: l10n.editedWorkBadge,
            background: scheme.tertiaryContainer,
            foreground: scheme.onTertiaryContainer,
          )
        : null;
    final primaryStatusBadge = inStudyBadge ?? sourceBadge;
    final secondaryStatusBadge = inStudyBadge != null ? sourceBadge : null;

    final titleText = Text(
      poem.title,
      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final hasYear = year != null && year.isNotEmpty;
    final hasLineCount = lineCount > 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: selected
              ? scheme.secondaryContainer.withValues(alpha: 0.45)
              : Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: leadingIcon,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (primaryStatusBadge != null)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: titleText),
                              const SizedBox(width: 6),
                              primaryStatusBadge,
                            ],
                          )
                        else
                          titleText,
                        if (firstLine != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              firstLine,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontStyle: FontStyle.italic,
                                color: scheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (showAuthor &&
                                poem.authorNames.trim().isNotEmpty)
                              AuthorLinks(
                                authorNames: poem.authorNames,
                                onAuthorTap: onAuthorTap,
                                keyPrefix: 'poem-author-link-${poem.poemKey}',
                              ),
                            if (hasYear || hasLineCount)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (hasYear) Text(year, style: metaStyle),
                                  if (hasYear && hasLineCount)
                                    Text(' · ', style: metaStyle),
                                  if (hasLineCount)
                                    Text(
                                      l10n.poemLinesShort(lineCount),
                                      key: ValueKey(
                                        'poem-length-badge-${poem.poemKey}',
                                      ),
                                      style: metaStyle,
                                    ),
                                ],
                              ),
                            ?secondaryStatusBadge,
                            if (showLangBadge)
                              Text(
                                poem.language.toUpperCase(),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (hasActions)
                    PopupMenuButton<String>(
                      key: ValueKey('poem-tile-menu-${poem.poemKey}'),
                      tooltip: l10n.moreOptions,
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      onSelected: (value) {
                        if (value == 'edit') {
                          onEdit?.call();
                        } else if (value == 'revert') {
                          onRevert?.call();
                        } else if (value == 'delete') {
                          onDelete?.call();
                        }
                      },
                      itemBuilder: (_) => [
                        if (onEdit != null)
                          PopupMenuItem<String>(
                            key: ValueKey('poem-tile-edit-${poem.poemKey}'),
                            value: 'edit',
                            child: Text(l10n.editWork),
                          ),
                        if (onRevert != null)
                          PopupMenuItem<String>(
                            key: ValueKey('poem-tile-revert-${poem.poemKey}'),
                            value: 'revert',
                            child: Text(l10n.revertToOriginal),
                          ),
                        if (onDelete != null)
                          PopupMenuItem<String>(
                            key: ValueKey('poem-tile-delete-${poem.poemKey}'),
                            value: 'delete',
                            child: Text(l10n.deleteWork),
                          ),
                      ],
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(top: 2, left: 4),
                      child: Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

/// Compact flat GitHub-style row representing an author in search results.
class AuthorListTile extends StatelessWidget {
  const AuthorListTile({
    required this.item,
    required this.onTap,
    this.studiedCount = 0,
    super.key,
  });

  final AuthorListItem item;
  final int studiedCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final name = item.author.name;
    final parts = name
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();
    final subtitle = studiedCount > 0
        ? '${l10n.poemsCount(item.author.poemCount)} · '
              '${l10n.authorStudiedCount(studiedCount)}'
        : l10n.poemsCount(item.author.poemCount);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: ValueKey('search-author-result-$name'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: scheme.primaryContainer,
                  foregroundColor: scheme.onPrimaryContainer,
                  child: Text(
                    parts,
                    style: theme.textTheme.labelMedium?.copyWith(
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
                        name,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class AutoLoadMoreTrigger extends StatefulWidget {
  const AutoLoadMoreTrigger({required this.onLoadMore, super.key});

  final VoidCallback onLoadMore;

  @override
  State<AutoLoadMoreTrigger> createState() => _AutoLoadMoreTriggerState();
}

class _AutoLoadMoreTriggerState extends State<AutoLoadMoreTrigger> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onLoadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }
}

class _CompactBadge extends StatelessWidget {
  const _CompactBadge({
    required this.label,
    required this.background,
    required this.foreground,
    super.key,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: foreground, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
