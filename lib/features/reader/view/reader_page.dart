import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Distraction-free poem reader. Centered serif reading column with clean
/// action row (`Recite` + `Add to study` or `Practice` + `In study` badge),
/// overflow `Remove from study` confirmation, and pinned `FsrsGradeBar` when
/// embedded or opened in review mode.
class ReaderPage extends StatelessWidget {
  const ReaderPage({
    required this.poemId,
    this.poemKey,
    this.language,
    this.reviewMode = false,
    this.onAuthorTap,
    this.onStudyChanged,
    super.key,
  });

  final int poemId;
  final String? poemKey;
  final String? language;
  final bool reviewMode;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;

  static Route<bool> route({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
    ValueChanged<String>? onAuthorTap,
    VoidCallback? onStudyChanged,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ReaderPage(
        poemId: poemId,
        poemKey: poemKey,
        language: language,
        reviewMode: reviewMode,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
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
      create: (context) => ReaderCubit(
        context.read<PoetryRepository>(),
        reviewMode ? context.read<StudyRepository>() : _maybeReadStudy(context),
        // ignore: discarded_futures -- fire and forget
      )..load(poemId, language: language, poemKey: poemKey),
      child: ReaderView(
        reviewMode: reviewMode,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
      ),
    );
  }
}

/// Reader body; separated for testability and Desktop embedded review.
class ReaderView extends StatelessWidget {
  const ReaderView({
    required this.reviewMode,
    this.embedded = false,
    this.onReviewCompleted,
    this.onAuthorTap,
    this.onStudyChanged,
    super.key,
  });

  final bool reviewMode;
  final bool embedded;
  final VoidCallback? onReviewCompleted;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ReaderCubit, ReaderState>(
      builder: (context, state) {
        final loaded = state is ReaderLoaded ? state : null;
        final body = _ReaderBody(
          state: state,
          reviewMode: reviewMode,
          onAddToStudy: () => _addToStudy(context),
          onPractice: loaded == null ? null : () => _practice(context, loaded),
          onRecite: loaded == null ? null : () => _recite(context, loaded),
          onAuthorTap: onAuthorTap,
        );

        final bottomBar = (loaded != null && reviewMode)
            ? FsrsGradeBar(onGrade: _grade(context))
            : null;

        final showOverflow = loaded != null && loaded.isInStudy;
        if (embedded) {
          return Column(
            children: [
              if (showOverflow)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _buildOverflowMenu(context),
                  ),
                ),
              Expanded(child: body),
              ?bottomBar,
            ],
          );
        }

        return Scaffold(
          appBar: AppBar(
            actions: [if (showOverflow) _buildOverflowMenu(context)],
          ),
          body: body,
          bottomNavigationBar: bottomBar,
        );
      },
    );
  }

  Widget _buildOverflowMenu(BuildContext context) {
    return PopupMenuButton<String>(
      key: const ValueKey('reader-overflow-menu'),
      tooltip: context.l10n.moreOptions,
      onSelected: (value) {
        if (value == 'remove') {
          _confirmRemoveFromStudy(context).ignore();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'remove',
          child: Row(
            children: [
              Icon(
                Icons.bookmark_remove_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(context.l10n.removeFromStudy)),
            ],
          ),
        ),
      ],
    );
  }

  void _recite(BuildContext context, ReaderLoaded loaded) {
    final poem = loaded.poem;
    Navigator.of(context).push(
      RecitationPage.route(
        language: poem.language,
        target: RecitationTarget(
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          poemAuthorNames: poem.authorNames,
          poemBody: poem.body,
        ),
      ),
    );
  }

  Future<void> _practice(BuildContext context, ReaderLoaded loaded) async {
    StudyRepository? study;
    try {
      study = context.read<StudyRepository>();
    } on ProviderNotFoundException {
      study = null;
    }
    if (study == null) {
      _recite(context, loaded);
      return;
    }
    final poem = loaded.poem;
    final rows = await study.chunksForPoem(poem.poemKey);
    if (!context.mounted) return;
    if (rows.isEmpty) {
      _recite(context, loaded);
      return;
    }
    final items = [
      for (final row in rows)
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
    ];
    await Navigator.of(context).push(ChunkReviewPage.route(chunks: items));
  }

  Future<void> _addToStudy(BuildContext context) async {
    final added = await context.read<ReaderCubit>().addToStudy();
    if (added && context.mounted) {
      onStudyChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.addedToStudy)),
      );
    }
  }

  Future<void> _confirmRemoveFromStudy(BuildContext context) async {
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
    final removed = await context.read<ReaderCubit>().removeFromStudy();
    if (removed && context.mounted) {
      onStudyChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.removedFromStudy)),
      );
      if (reviewMode) {
        if (onReviewCompleted != null) {
          onReviewCompleted!();
        } else {
          Navigator.of(context).pop(true);
        }
      }
    }
  }

  void Function(fsrs.Rating) _grade(BuildContext context) {
    return (rating) {
      // ignore: discarded_futures -- the page closes or advances regardless
      context.read<ReaderCubit>().grade(rating).whenComplete(() {
        if (!context.mounted) return;
        if (onReviewCompleted != null) {
          onReviewCompleted!();
        } else {
          Navigator.of(context).pop(true);
        }
      });
    };
  }
}

class _ReaderBody extends StatelessWidget {
  const _ReaderBody({
    required this.state,
    required this.reviewMode,
    required this.onAddToStudy,
    required this.onPractice,
    required this.onRecite,
    this.onAuthorTap,
  });

  final ReaderState state;
  final bool reviewMode;
  final VoidCallback onAddToStudy;
  final VoidCallback? onPractice;
  final VoidCallback? onRecite;
  final ValueChanged<String>? onAuthorTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return switch (state) {
      ReaderInitial() || ReaderLoading() => const Center(
        child: CircularProgressIndicator(),
      ),
      ReaderDownloading(:final poem) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                poem.title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.downloadingPoemText,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      ReaderMissing() => Center(child: Text(l10n.poemNotFound)),
      ReaderError(:final message) => Center(child: Text(message)),
      ReaderLoaded(:final poem, :final isInStudy) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  poem.title,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (onAuthorTap != null &&
                        poem.authorNames.trim().isNotEmpty)
                      ..._buildAuthorLinks(
                        context,
                        poem.authorNames,
                        onAuthorTap!,
                      )
                    else
                      Text(
                        poem.authorNames,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    if (isInStudy && !reviewMode)
                      Chip(
                        key: const ValueKey('reader-in-study-chip'),
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.school_outlined,
                          size: 16,
                          color: scheme.primary,
                        ),
                        label: Text(l10n.inStudy),
                      ),
                  ],
                ),
                if (!reviewMode) ...[
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('reader-recite-button'),
                        onPressed: onRecite,
                        icon: const Icon(Icons.mic),
                        label: Text(l10n.recite),
                      ),
                      if (isInStudy)
                        FilledButton.tonalIcon(
                          key: const ValueKey('reader-practice-button'),
                          onPressed: onPractice,
                          icon: const Icon(Icons.school_outlined),
                          label: Text(l10n.practice),
                        )
                      else
                        OutlinedButton.icon(
                          key: const ValueKey('reader-study-button'),
                          onPressed: onAddToStudy,
                          icon: const Icon(Icons.bookmark_add_outlined),
                          label: Text(l10n.addToStudy),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 28),
                SelectionArea(
                  child: Text(
                    poem.body,
                    style: MnemeTypography.poemStyle(context),
                  ),
                ),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    };
  }

  List<Widget> _buildAuthorLinks(
    BuildContext context,
    String authorNames,
    ValueChanged<String> onTap,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final authors = authorNames
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    return [
      for (var i = 0; i < authors.length; i++)
        Semantics(
          button: true,
          label: authors[i],
          child: InkWell(
            key: ValueKey(
              i == 0 ? 'reader-author-link' : 'reader-author-link-$i',
            ),
            borderRadius: BorderRadius.circular(8),
            onTap: () => onTap(authors[i]),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              child: Text(
                authors[i],
                style: theme.textTheme.titleMedium?.copyWith(
                  color: scheme.primary,
                  decoration: TextDecoration.underline,
                  decorationColor: scheme.primary.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
        ),
    ];
  }
}
