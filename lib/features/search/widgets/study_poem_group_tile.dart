import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';

/// Collapsible flat GitHub-style group row showing study chunks (or a
/// whole-poem due item) grouped under one parent poem.
class StudyPoemGroupTile extends StatelessWidget {
  const StudyPoemGroupTile({
    required this.group,
    required this.statusFilter,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onChunkTap,
    required this.onPoemTap,
    required this.onPracticePoem,
    required this.onRemovePoem,
    this.onRemoveChunk,
    this.onAuthorTap,
    this.selectedChunkId,
    this.selectedWholePoemKey,
    this.showLangBadge = false,
    super.key,
  });

  final StudyPoemGroup group;
  final PoemStatusFilter statusFilter;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final void Function(List<StudyChunkItem> chunks, int index) onChunkTap;
  final VoidCallback onPoemTap;
  final VoidCallback onPracticePoem;
  final VoidCallback onRemovePoem;
  final ValueChanged<StudyChunkItem>? onRemoveChunk;
  final ValueChanged<String>? onAuthorTap;
  final int? selectedChunkId;
  final String? selectedWholePoemKey;
  final bool showLangBadge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final l10n = context.l10n;
    final hasChunks = group.chunks.isNotEmpty;

    final (badgeLabel, badgeBg, badgeFg) = !hasChunks
        ? (
            l10n.wholePoemDue,
            scheme.primaryContainer,
            scheme.onPrimaryContainer,
          )
        : switch (statusFilter) {
            PoemStatusFilter.mistakes => (
              l10n.groupMistakesCount(
                group.chunks.length,
                group.totalWrongWords,
              ),
              scheme.errorContainer,
              scheme.onErrorContainer,
            ),
            PoemStatusFilter.unlearned => (
              l10n.groupUnlearnedCount(group.chunks.length),
              scheme.secondaryContainer,
              scheme.onSecondaryContainer,
            ),
            _ => (
              l10n.groupDueCount(group.chunks.length),
              group.chunks.length > 3
                  ? scheme.primaryContainer
                  : semantics.successContainer,
              group.chunks.length > 3
                  ? scheme.onPrimaryContainer
                  : semantics.onSuccessContainer,
            ),
          };

    final wholeSelected = !hasChunks && selectedWholePoemKey == group.poemKey;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: wholeSelected
              ? scheme.secondaryContainer.withValues(alpha: 0.45)
              : Colors.transparent,
          child: InkWell(
            key: ValueKey('study-group-${group.poemKey}'),
            onTap: hasChunks ? onToggleExpanded : onPoemTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: hasChunks
                        ? Icon(
                            expanded
                                ? Icons.keyboard_arrow_down
                                : Icons.chevron_right,
                            size: 20,
                            color: scheme.onSurfaceVariant,
                          )
                        : Icon(
                            Icons.menu_book_outlined,
                            size: 20,
                            color: scheme.primary,
                          ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                group.title,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: badgeBg,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Text(
                                  badgeLabel,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: badgeFg,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (group.authorNames.trim().isNotEmpty)
                              AuthorLinks(
                                authorNames: group.authorNames,
                                onAuthorTap: onAuthorTap,
                                keyPrefix: 'group-author-link-${group.poemKey}',
                              ),
                            if (group.isCustom)
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: scheme.secondaryContainer,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  child: Text(
                                    l10n.myWorkBadge,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSecondaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              )
                            else if (group.isEdited)
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: scheme.tertiaryContainer,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  child: Text(
                                    l10n.editedWorkBadge,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onTertiaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            if (showLangBadge)
                              Text(
                                group.language.toUpperCase(),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (hasChunks)
                    IconButton(
                      key: ValueKey('group-practice-${group.poemKey}'),
                      tooltip: l10n.groupPracticeTooltip,
                      icon: Icon(
                        Icons.play_arrow_rounded,
                        size: 20,
                        color: scheme.primary,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: onPracticePoem,
                    ),
                  PopupMenuButton<String>(
                    key: ValueKey('poem-card-menu-${group.poemKey}'),
                    tooltip: l10n.moreOptions,
                    icon: Icon(
                      Icons.more_vert,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onSelected: (value) {
                      if (value == 'open_poem') {
                        onPoemTap();
                      } else if (value == 'remove_poem') {
                        onRemovePoem();
                      }
                    },
                    itemBuilder: (context) => [
                      PopupMenuItem<String>(
                        value: 'open_poem',
                        child: Row(
                          children: [
                            const Icon(Icons.menu_book_outlined),
                            const SizedBox(width: 12),
                            Flexible(child: Text(l10n.openFullPoem)),
                          ],
                        ),
                      ),
                      PopupMenuItem<String>(
                        value: 'remove_poem',
                        child: Row(
                          children: [
                            Icon(
                              Icons.bookmark_remove_outlined,
                              color: scheme.error,
                            ),
                            const SizedBox(width: 12),
                            Flexible(child: Text(l10n.removeFromStudy)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        if (hasChunks && expanded)
          for (var i = 0; i < group.chunks.length; i++)
            _ChunkChildRow(
              item: group.chunks[i],
              selected: selectedChunkId == group.chunks[i].chunkId,
              onTap: () => onChunkTap(group.chunks, i),
              onRemoveChunk: onRemoveChunk == null
                  ? null
                  : () => onRemoveChunk!(group.chunks[i]),
              onRemovePoem: onRemovePoem,
            ),
      ],
    );
  }
}

class _ChunkChildRow extends StatelessWidget {
  const _ChunkChildRow({
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onRemovePoem,
    this.onRemoveChunk,
  });

  final StudyChunkItem item;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onRemoveChunk;
  final VoidCallback onRemovePoem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final l10n = context.l10n;
    final lineLabel = l10n.linesRange(item.startLine + 1, item.endLine + 1);

    final (statusLabel, badgeBg, badgeFg) = switch (item.status) {
      StudyChunkStatus.mistake => (
        '${l10n.mistakesCount(item.wrongWordsCount)} · '
            '${(item.lastScore * 100).round()}%',
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      StudyChunkStatus.unlearned => (
        l10n.studyTabUnlearned,
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      StudyChunkStatus.mastered => (
        l10n.studyTabDue,
        semantics.successContainer,
        semantics.onSuccessContainer,
      ),
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: selected
              ? scheme.secondaryContainer.withValues(alpha: 0.45)
              : scheme.surfaceContainerLowest,
          child: InkWell(
            key: ValueKey('study-chunk-row-${item.chunkId}'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(38, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.excerpt,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              lineLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: badgeBg,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                child: Text(
                                  statusLabel,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: badgeFg,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    key: ValueKey('chunk-card-menu-${item.chunkId}'),
                    tooltip: l10n.moreOptions,
                    icon: Icon(
                      Icons.more_vert,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onSelected: (value) {
                      if (value == 'remove_chunk') {
                        onRemoveChunk?.call();
                      } else if (value == 'remove_poem') {
                        onRemovePoem();
                      }
                    },
                    itemBuilder: (context) => [
                      if (onRemoveChunk != null)
                        PopupMenuItem<String>(
                          value: 'remove_chunk',
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline, color: scheme.error),
                              const SizedBox(width: 12),
                              Flexible(child: Text(l10n.removeChunkFromStudy)),
                            ],
                          ),
                        ),
                      PopupMenuItem<String>(
                        value: 'remove_poem',
                        child: Row(
                          children: [
                            Icon(
                              Icons.bookmark_remove_outlined,
                              color: scheme.error,
                            ),
                            const SizedBox(width: 12),
                            Flexible(child: Text(l10n.removePoemFromStudy)),
                          ],
                        ),
                      ),
                    ],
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
