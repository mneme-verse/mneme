import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Spaced repetition hub: Due reviews, chunks with mistakes, and unlearned
/// chunks.
class StudyPage extends StatelessWidget {
  const StudyPage({this.speechModelId, super.key});

  /// Optional speech model identifier override forwarded to voice checks.
  final String? speechModelId;

  /// Opens the study queue.
  static Route<void> route({String? speechModelId}) {
    return MaterialPageRoute<void>(
      builder: (_) => StudyPage(speechModelId: speechModelId),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => StudyCubit(
        context.read<StudyRepository>(),
        context.read<PoetryRepository>(),
        // ignore: discarded_futures -- fire and forget
      )..load(),
      child: StudyView(speechModelId: speechModelId),
    );
  }
}

/// Study body; separated for testability.
class StudyView extends StatelessWidget {
  const StudyView({this.speechModelId, super.key});

  /// Optional speech model identifier override forwarded to voice checks.
  final String? speechModelId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.review)),
      body: BlocBuilder<StudyCubit, StudyState>(
        builder: (context, state) {
          return switch (state) {
            StudyInitial() || StudyLoading() => const Center(
              child: CircularProgressIndicator(),
            ),
            StudyError(:final message) => Center(child: Text(message)),
            StudyLoaded() => _StudyLoadedBody(
              state: state,
              speechModelId: speechModelId,
            ),
          };
        },
      ),
    );
  }
}

class _StudyLoadedBody extends StatelessWidget {
  const _StudyLoadedBody({
    required this.state,
    required this.speechModelId,
  });

  final StudyLoaded state;
  final String? speechModelId;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final dueTotal = state.dueChunks.length + state.due.length;
    final activeChunks = switch (state.activeTab) {
      StudyTab.due => state.dueChunks,
      StudyTab.mistakes => state.mistakeChunks,
      StudyTab.unlearned => state.unlearnedChunks,
    };
    final activePoems = state.activeTab == StudyTab.due
        ? state.due
        : const <DueReview>[];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<StudyTab>(
              key: const ValueKey('study-tab-selector'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment<StudyTab>(
                  value: StudyTab.due,
                  label: Text('${l10n.studyTabDue} ($dueTotal)'),
                ),
                ButtonSegment<StudyTab>(
                  value: StudyTab.mistakes,
                  label: Text(
                    '${l10n.studyTabMistakes} (${state.mistakeChunks.length})',
                  ),
                ),
                ButtonSegment<StudyTab>(
                  value: StudyTab.unlearned,
                  label: Text(
                    '${l10n.studyTabUnlearned} '
                    '(${state.unlearnedChunks.length})',
                  ),
                ),
              ],
              selected: {state.activeTab},
              onSelectionChanged: (selection) {
                context.read<StudyCubit>().selectTab(selection.first);
              },
            ),
          ),
        ),
        if (activeChunks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('study-practice-all'),
                onPressed: () => _openChunkReview(context, activeChunks, 0),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(l10n.startPractice(activeChunks.length)),
              ),
            ),
          ),
        Expanded(
          child: _TabListBody(
            tab: state.activeTab,
            chunks: activeChunks,
            poems: activePoems,
            onOpenChunk: (index) =>
                _openChunkReview(context, activeChunks, index),
            onOpenPoem: (poemId) => _openPoemReview(context, poemId),
          ),
        ),
      ],
    );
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
        speechModelId: speechModelId,
      ),
    );
    if (updated == true && context.mounted) {
      unawaited(context.read<StudyCubit>().load());
    }
  }

  Future<void> _openPoemReview(BuildContext context, int poemId) async {
    final graded = await Navigator.of(context).push(
      ReaderPage.route(poemId: poemId, reviewMode: true),
    );
    if (graded == true && context.mounted) {
      unawaited(context.read<StudyCubit>().load());
    }
  }
}

class _TabListBody extends StatelessWidget {
  const _TabListBody({
    required this.tab,
    required this.chunks,
    required this.poems,
    required this.onOpenChunk,
    required this.onOpenPoem,
  });

  final StudyTab tab;
  final List<StudyChunkItem> chunks;
  final List<DueReview> poems;
  final void Function(int index) onOpenChunk;
  final void Function(int poemId) onOpenPoem;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (chunks.isEmpty && poems.isEmpty) {
      final (title, subtitle) = switch (tab) {
        StudyTab.due => (l10n.nothingDue, l10n.nothingDueHint),
        StudyTab.mistakes => (l10n.noMistakeChunks, l10n.nothingDueHint),
        StudyTab.unlearned => (l10n.noUnlearnedChunks, l10n.nothingDueHint),
      };
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final totalCount = chunks.length + poems.length;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index < chunks.length) {
          return _ChunkCard(
            item: chunks[index],
            onTap: () => onOpenChunk(index),
          );
        }
        final poem = poems[index - chunks.length];
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            title: Text(poem.title),
            subtitle: Text(poem.authorNames),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => onOpenPoem(poem.poemId),
          ),
        );
      },
    );
  }
}

class _ChunkCard extends StatelessWidget {
  const _ChunkCard({required this.item, required this.onTap});

  final StudyChunkItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final lineLabel = l10n.linesRange(item.startLine + 1, item.endLine + 1);
    final (badgeLabel, badgeBg, badgeFg) = switch (item.status) {
      StudyChunkStatus.mistake => (
        '${l10n.mistakesCount(item.wrongWordsCount)} · '
            '${(item.lastScore * 100).round()}%',
        theme.colorScheme.errorContainer,
        theme.colorScheme.onErrorContainer,
      ),
      StudyChunkStatus.unlearned => (
        l10n.studyTabUnlearned,
        theme.colorScheme.secondaryContainer,
        theme.colorScheme.onSecondaryContainer,
      ),
      StudyChunkStatus.mastered => (
        l10n.studyTabDue,
        theme.colorScheme.primaryContainer,
        theme.colorScheme.onPrimaryContainer,
      ),
    };

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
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
                      style: theme.textTheme.titleMedium,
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
                ],
              ),
              const SizedBox(height: 4),
              Text(
                item.authorNames.isNotEmpty
                    ? '${item.authorNames} · $lineLabel'
                    : lineLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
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
    );
  }
}
