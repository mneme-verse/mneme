import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Spaced repetition hub: Due reviews, chunks with mistakes, and unlearned
/// chunks. Uses two-pane master-detail on Desktop (`>= 840dp`) and a clean
/// scrollable list on Mobile.
class StudyPage extends StatelessWidget {
  const StudyPage({
    this.speechModelId,
    this.activeLanguages,
    this.onOpenSettings,
    super.key,
  });

  final String? speechModelId;
  final List<String>? activeLanguages;
  final VoidCallback? onOpenSettings;

  static Route<void> route({
    String? speechModelId,
    List<String>? activeLanguages,
    VoidCallback? onOpenSettings,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => StudyPage(
        speechModelId: speechModelId,
        activeLanguages: activeLanguages,
        onOpenSettings: onOpenSettings,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => StudyCubit(
        context.read<StudyRepository>(),
        context.read<PoetryRepository>(),
        activeLanguages: activeLanguages,
        // ignore: discarded_futures -- fire and forget
      )..load(),
      child: StudyView(
        speechModelId: speechModelId,
        onOpenSettings: onOpenSettings,
      ),
    );
  }
}

/// Active item selected in the Study queue on Desktop master-detail layouts.
sealed class StudySelection {
  const StudySelection();
}

/// Selected chunk item along with its sibling queue list.
class StudyChunkSelection extends StudySelection {
  const StudyChunkSelection({required this.chunks, required this.index});

  final List<StudyChunkItem> chunks;
  final int index;
}

/// Selected whole-poem review item.
class StudyPoemSelection extends StudySelection {
  const StudyPoemSelection(this.review);

  final DueReview review;
}

/// Resolves [current] against [state]'s active tab items, falling back to the
/// first available chunk or poem when [current] is null or stale.
StudySelection? resolveStudySelection(
  StudyLoaded state,
  StudySelection? current,
) {
  final activeChunks = switch (state.activeTab) {
    StudyTab.due => state.dueChunks,
    StudyTab.mistakes => state.mistakeChunks,
    StudyTab.unlearned => state.unlearnedChunks,
  };
  final activePoems = state.activeTab == StudyTab.due
      ? state.due
      : const <DueReview>[];

  if (current is StudyChunkSelection && current.index < current.chunks.length) {
    final targetId = current.chunks[current.index].chunkId;
    final idx = activeChunks.indexWhere((c) => c.chunkId == targetId);
    if (idx != -1) {
      return StudyChunkSelection(chunks: activeChunks, index: idx);
    }
  } else if (current is StudyPoemSelection) {
    final targetKey = current.review.poemKey;
    final idx = activePoems.indexWhere((p) => p.poemKey == targetKey);
    if (idx != -1) {
      return StudyPoemSelection(activePoems[idx]);
    }
  }

  if (activeChunks.isNotEmpty) {
    return StudyChunkSelection(chunks: activeChunks, index: 0);
  }
  if (activePoems.isNotEmpty) {
    return StudyPoemSelection(activePoems.first);
  }
  return null;
}

/// Detail pane rendering the currently selected Study chunk or whole poem.
class StudyDetailPane extends StatelessWidget {
  const StudyDetailPane({
    required this.selection,
    required this.onCompleted,
    this.speechModelId,
    this.onAuthorTap,
    this.initialChunkDisplayMode,
    this.initialChunkBeforeContext = 0,
    this.initialChunkAfterContext = 0,
    this.onChunkViewStateChanged,
    super.key,
  });

  final StudySelection? selection;
  final String? speechModelId;
  final VoidCallback onCompleted;
  final ValueChanged<String>? onAuthorTap;
  final ChunkDisplayMode? initialChunkDisplayMode;
  final int initialChunkBeforeContext;
  final int initialChunkAfterContext;
  final void Function(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  )?
  onChunkViewStateChanged;

  @override
  Widget build(BuildContext context) {
    final current = selection;
    if (current is StudyChunkSelection) {
      final chunk = current.chunks[current.index];
      return ChunkReviewPage(
        key: ValueKey('embedded-chunk-${chunk.chunkId}'),
        chunks: current.chunks,
        initialIndex: current.index,
        speechModelId: speechModelId,
        embedded: true,
        onCompleted: onCompleted,
        initialDisplayMode: initialChunkDisplayMode,
        initialBeforeContext: initialChunkBeforeContext,
        initialAfterContext: initialChunkAfterContext,
        onViewStateChanged: onChunkViewStateChanged,
      );
    }
    if (current is StudyPoemSelection) {
      return _EmbeddedWholePoemReview(
        key: ValueKey('embedded-poem-${current.review.poemKey}'),
        review: current.review,
        onCompleted: onCompleted,
        onAuthorTap: onAuthorTap,
      );
    }
    final theme = Theme.of(context);
    return Center(
      child: Text(
        context.l10n.selectItemToReview,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Study body; separated for testability and embedding inside `HomePage`.
class StudyView extends StatelessWidget {
  const StudyView({
    this.speechModelId,
    this.embedded = false,
    this.desktopMasterOnly = false,
    this.externalSelection,
    this.onSelectionChanged,
    this.onTabChanged,
    this.onOpenSettings,
    this.onDueCountChanged,
    this.onAuthorTap,
    this.onImport,
    this.onOpenMyWorks,
    super.key,
  });

  final String? speechModelId;
  final bool embedded;

  /// When `true`, renders only the queue list and delegates right-pane display
  /// to the host widget using [externalSelection] and [onSelectionChanged].
  final bool desktopMasterOnly;
  final StudySelection? externalSelection;
  final ValueChanged<StudySelection?>? onSelectionChanged;
  final ValueChanged<StudyTab>? onTabChanged;
  final VoidCallback? onOpenSettings;
  final ValueChanged<int>? onDueCountChanged;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onImport;
  final VoidCallback? onOpenMyWorks;

  @override
  Widget build(BuildContext context) {
    final content = BlocConsumer<StudyCubit, StudyState>(
      listener: (context, state) {
        if (state is StudyLoaded) {
          onDueCountChanged?.call(state.totalDueCount);
        }
      },
      builder: (context, state) {
        return switch (state) {
          StudyInitial() || StudyLoading() => const Center(
            child: CircularProgressIndicator(),
          ),
          StudyError(:final message) => Center(child: Text(message)),
          StudyLoaded() => _StudyLoadedBody(
            state: state,
            speechModelId: speechModelId,
            desktopMasterOnly: desktopMasterOnly,
            externalSelection: externalSelection,
            onSelectionChanged: onSelectionChanged,
            onTabChanged: onTabChanged,
            onOpenSettings: onOpenSettings,
            onAuthorTap: onAuthorTap,
            onImport: onImport,
            onOpenMyWorks: onOpenMyWorks,
          ),
        };
      },
    );

    if (embedded) return content;

    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.review)),
      body: content,
    );
  }
}

class _StudyLoadedBody extends StatefulWidget {
  const _StudyLoadedBody({
    required this.state,
    required this.speechModelId,
    required this.desktopMasterOnly,
    required this.externalSelection,
    required this.onSelectionChanged,
    required this.onTabChanged,
    required this.onOpenSettings,
    required this.onAuthorTap,
    required this.onImport,
    required this.onOpenMyWorks,
  });

  final StudyLoaded state;
  final String? speechModelId;
  final bool desktopMasterOnly;
  final StudySelection? externalSelection;
  final ValueChanged<StudySelection?>? onSelectionChanged;
  final ValueChanged<StudyTab>? onTabChanged;
  final VoidCallback? onOpenSettings;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onImport;
  final VoidCallback? onOpenMyWorks;

  @override
  State<_StudyLoadedBody> createState() => _StudyLoadedBodyState();
}

class _StudyLoadedBodyState extends State<_StudyLoadedBody> {
  StudySelection? _selection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = widget.state;
    final dueTotal = state.dueChunks.length + state.due.length;
    final activeChunks = switch (state.activeTab) {
      StudyTab.due => state.dueChunks,
      StudyTab.mistakes => state.mistakeChunks,
      StudyTab.unlearned => state.unlearnedChunks,
    };
    final activePoems = state.activeTab == StudyTab.due
        ? state.due
        : const <DueReview>[];

    final effectiveSelection = resolveStudySelection(
      state,
      widget.desktopMasterOnly ? widget.externalSelection : _selection,
    );
    final selectedChunkId = effectiveSelection is StudyChunkSelection
        ? effectiveSelection.chunks[effectiveSelection.index].chunkId
        : null;
    final selectedPoemKey = effectiveSelection is StudyPoemSelection
        ? effectiveSelection.review.poemKey
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMasterDetail =
            widget.desktopMasterOnly || constraints.maxWidth >= 840;

        final queueList = ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                key: const ValueKey('study-tab-selector'),
                children: [
                  _TabChip(
                    label: '${l10n.studyTabDue} ($dueTotal)',
                    selected: state.activeTab == StudyTab.due,
                    onTap: () => _selectTab(StudyTab.due),
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label:
                        '${l10n.studyTabMistakes} '
                        '(${state.mistakeChunks.length})',
                    selected: state.activeTab == StudyTab.mistakes,
                    onTap: () => _selectTab(StudyTab.mistakes),
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label:
                        '${l10n.studyTabUnlearned} '
                        '(${state.unlearnedChunks.length})',
                    selected: state.activeTab == StudyTab.unlearned,
                    onTap: () => _selectTab(StudyTab.unlearned),
                  ),
                  if (widget.onOpenMyWorks != null) ...[
                    const SizedBox(width: 8),
                    ActionChip(
                      key: const ValueKey('study-filter-my'),
                      avatar: const Icon(Icons.edit_note, size: 18),
                      label: Text(l10n.searchFilterMy),
                      onPressed: widget.onOpenMyWorks,
                    ),
                  ],
                ],
              ),
            ),
            if (state.pausedCount > 0) ...[
              const SizedBox(height: 12),
              Card(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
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
                          l10n.pausedLanguagesNote(state.pausedCount),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (widget.onOpenSettings != null)
                        TextButton(
                          onPressed: widget.onOpenSettings,
                          child: Text(l10n.openSettings),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (activeChunks.isNotEmpty) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('study-practice-all'),
                onPressed: () => _openChunkReview(context, activeChunks, 0),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(l10n.startPractice(activeChunks.length)),
              ),
            ],
            const SizedBox(height: 12),
            if (activeChunks.isEmpty && activePoems.isEmpty)
              _EmptyTabState(tab: state.activeTab, onImport: widget.onImport)
            else ...[
              for (var i = 0; i < activeChunks.length; i++)
                _ChunkCard(
                  item: activeChunks[i],
                  selected:
                      isMasterDetail &&
                      selectedChunkId == activeChunks[i].chunkId,
                  onTap: () {
                    if (isMasterDetail) {
                      final next = StudyChunkSelection(
                        chunks: activeChunks,
                        index: i,
                      );
                      if (widget.desktopMasterOnly) {
                        widget.onSelectionChanged?.call(next);
                      } else {
                        setState(() => _selection = next);
                      }
                    } else {
                      unawaited(_openChunkReview(context, activeChunks, i));
                    }
                  },
                  onRemoveChunk: () =>
                      _confirmRemoveChunk(context, activeChunks[i]),
                  onRemovePoem: () =>
                      _confirmRemovePoem(context, activeChunks[i].poemKey),
                ),
              for (final poem in activePoems)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    color: (isMasterDetail && selectedPoemKey == poem.poemKey)
                        ? scheme.secondaryContainer.withValues(alpha: 0.45)
                        : null,
                    child: ListTile(
                      leading: Icon(
                        Icons.menu_book_outlined,
                        color: scheme.primary,
                      ),
                      title: Text(
                        poem.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          if (isUserPoemKey(poem.poemKey)) l10n.myWorkBadge,
                          if (poem.authorNames.isNotEmpty) poem.authorNames,
                          l10n.wholePoemDue,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: PopupMenuButton<String>(
                        key: ValueKey('poem-card-menu-${poem.poemKey}'),
                        tooltip: l10n.moreOptions,
                        onSelected: (value) {
                          if (value == 'remove_poem') {
                            _confirmRemovePoem(context, poem.poemKey).ignore();
                          }
                        },
                        itemBuilder: (context) => [
                          PopupMenuItem<String>(
                            value: 'remove_poem',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.bookmark_remove_outlined,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 12),
                                Flexible(child: Text(l10n.removeFromStudy)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      onTap: () {
                        if (isMasterDetail) {
                          final next = StudyPoemSelection(poem);
                          if (widget.desktopMasterOnly) {
                            widget.onSelectionChanged?.call(next);
                          } else {
                            setState(() => _selection = next);
                          }
                        } else {
                          unawaited(
                            _openPoemReview(
                              context,
                              poem.poemId,
                              poemKey: poem.poemKey,
                              language: poem.language,
                            ),
                          );
                        }
                      },
                    ),
                  ),
                ),
            ],
          ],
        );

        if (!isMasterDetail || widget.desktopMasterOnly) return queueList;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 380, child: queueList),
            VerticalDivider(width: 1, color: scheme.outlineVariant),
            Expanded(
              child: StudyDetailPane(
                selection: effectiveSelection,
                speechModelId: widget.speechModelId,
                onAuthorTap: widget.onAuthorTap,
                onCompleted: () => unawaited(context.read<StudyCubit>().load()),
              ),
            ),
          ],
        );
      },
    );
  }

  void _selectTab(StudyTab tab) {
    if (widget.desktopMasterOnly) {
      widget.onSelectionChanged?.call(null);
    } else {
      setState(() => _selection = null);
    }
    context.read<StudyCubit>().selectTab(tab);
    widget.onTabChanged?.call(tab);
  }

  Future<void> _openChunkReview(
    BuildContext context,
    List<StudyChunkItem> chunks,
    int initialIndex,
  ) async {
    final updated = await Navigator.of(context).push(
      ChunkReviewPage.route(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: widget.speechModelId,
      ),
    );
    if (updated == true && context.mounted) {
      unawaited(context.read<StudyCubit>().load());
    }
  }

  Future<void> _openPoemReview(
    BuildContext context,
    int poemId, {
    String? poemKey,
    String? language,
  }) async {
    final graded = await Navigator.of(context).push(
      ReaderPage.route(
        poemId: poemId,
        poemKey: poemKey,
        language: language,
        reviewMode: true,
        onAuthorTap: widget.onAuthorTap == null
            ? null
            : (author) {
                Navigator.of(context).pop();
                widget.onAuthorTap!(author);
              },
      ),
    );
    if (graded == true && context.mounted) {
      unawaited(context.read<StudyCubit>().load());
    }
  }

  Future<void> _confirmRemoveChunk(
    BuildContext context,
    StudyChunkItem item,
  ) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.removeChunkFromStudyTitle),
        content: Text(l10n.removeChunkFromStudyBody),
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
    if (confirmed != true || !context.mounted) return;
    final removed = await context.read<StudyCubit>().removeChunk(item.chunkId);
    if (removed && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.removedChunkFromStudy)),
      );
    }
  }

  Future<void> _confirmRemovePoem(BuildContext context, String poemKey) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.removeFromStudyTitle),
        content: Text(l10n.removeFromStudyBody),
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
    if (confirmed != true || !context.mounted) return;
    await context.read<StudyCubit>().removePoem(poemKey);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.removedFromStudy)),
      );
    }
  }
}

class _EmbeddedWholePoemReview extends StatelessWidget {
  const _EmbeddedWholePoemReview({
    required this.review,
    required this.onCompleted,
    this.onAuthorTap,
    super.key,
  });

  final DueReview review;
  final VoidCallback onCompleted;
  final ValueChanged<String>? onAuthorTap;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          ReaderCubit(
            context.read<PoetryRepository>(),
            context.read<StudyRepository>(),
            // ignore: discarded_futures -- fire and forget
          )..load(
            review.poemId,
            poemKey: review.poemKey,
            language: review.language,
          ),
      child: ReaderView(
        reviewMode: true,
        embedded: true,
        onReviewCompleted: onCompleted,
        onAuthorTap: onAuthorTap,
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
    );
  }
}

class _EmptyTabState extends StatelessWidget {
  const _EmptyTabState({required this.tab, this.onImport});

  final StudyTab tab;
  final VoidCallback? onImport;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final (title, subtitle) = switch (tab) {
      StudyTab.due => (l10n.nothingDue, l10n.nothingDueHint),
      StudyTab.mistakes => (l10n.noMistakeChunks, l10n.nothingDueHint),
      StudyTab.unlearned => (l10n.noUnlearnedChunks, l10n.nothingDueHint),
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
            subtitle,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          if (onImport != null) ...[
            const SizedBox(height: 18),
            FilledButton.tonalIcon(
              key: const ValueKey('study-empty-import-button'),
              onPressed: onImport,
              icon: const Icon(Icons.add),
              label: Text(l10n.importYourFirstWork),
            ),
          ],
        ],
      ),
    );
  }
}

class _ChunkCard extends StatelessWidget {
  const _ChunkCard({
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onRemoveChunk,
    required this.onRemovePoem,
  });

  final StudyChunkItem item;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRemoveChunk;
  final VoidCallback onRemovePoem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final l10n = context.l10n;
    final lineLabel = l10n.linesRange(item.startLine + 1, item.endLine + 1);
    final (badgeLabel, badgeBg, badgeFg) = switch (item.status) {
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        clipBehavior: Clip.antiAlias,
        color: selected
            ? scheme.secondaryContainer.withValues(alpha: 0.45)
            : null,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.poemTitle,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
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
                    PopupMenuButton<String>(
                      key: ValueKey('chunk-card-menu-${item.chunkId}'),
                      tooltip: l10n.moreOptions,
                      icon: const Icon(Icons.more_vert, size: 20),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      onSelected: (value) {
                        if (value == 'remove_chunk') {
                          onRemoveChunk();
                        } else if (value == 'remove_poem') {
                          onRemovePoem();
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem<String>(
                          value: 'remove_chunk',
                          child: Row(
                            children: [
                              Icon(
                                Icons.delete_outline,
                                color: scheme.error,
                              ),
                              const SizedBox(width: 12),
                              Flexible(
                                child: Text(l10n.removeChunkFromStudy),
                              ),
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
                              Flexible(
                                child: Text(l10n.removePoemFromStudy),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (isUserPoemKey(item.poemKey)) l10n.myWorkBadge,
                    if (item.authorNames.isNotEmpty) item.authorNames,
                    lineLabel,
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (item.excerpt.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    item.excerpt,
                    style: theme.textTheme.bodyMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
