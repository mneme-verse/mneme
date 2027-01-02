import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/repository/study_repository.dart';

/// Live / post-recitation accuracy badge and word verdict chips.
class RecitationFeedbackSummary extends StatelessWidget {
  const RecitationFeedbackSummary({
    required this.score,
    required this.feedback,
    this.deferTrailingError = false,
    super.key,
  });

  final double score;
  final List<WordFeedback> feedback;
  final bool deferTrailingError;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final deferredToken = deferredTrailingErrorToken(
      feedback,
      deferTrailingError: deferTrailingError,
    );
    var correct = 0;
    var skipped = 0;
    var substituted = 0;
    for (final word in feedback) {
      if (word.tokenIndex == deferredToken) continue;
      switch (word.verdict) {
        case WordVerdict.correct:
          correct++;
        case WordVerdict.wrong when word.heard != null:
          substituted++;
        case WordVerdict.wrong:
          skipped++;
        case WordVerdict.pending:
          break;
      }
    }
    final evaluated = correct + skipped + substituted;
    final effectiveScore = deferredToken == null
        ? score
        : (evaluated == 0 ? 0.0 : (correct / evaluated).clamp(0.0, 1.0));
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topLeft,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Chip(
            key: const ValueKey('recitation-score'),
            backgroundColor: scheme.secondaryContainer,
            side: BorderSide.none,
            label: Text(
              '${(effectiveScore * 100).round()}%',
              style: TextStyle(
                color: scheme.onSecondaryContainer,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          _VerdictChip(
            key: const ValueKey('tally-correct'),
            icon: Icons.check_circle_outline,
            label: l10n.verdictCorrect(correct),
            background: semantics.successContainer,
            foreground: semantics.onSuccessContainer,
          ),
          if (skipped > 0)
            _VerdictChip(
              key: const ValueKey('tally-skipped'),
              icon: Icons.remove_circle_outline,
              label: l10n.verdictSkipped(skipped),
              background: semantics.warningContainer,
              foreground: semantics.onWarningContainer,
            ),
          if (substituted > 0)
            _VerdictChip(
              key: const ValueKey('tally-substituted'),
              icon: Icons.error_outline,
              label: l10n.verdictSubstituted(substituted),
              background: scheme.errorContainer,
              foreground: scheme.onErrorContainer,
            ),
        ],
      ),
    );
  }
}

class _VerdictChip extends StatelessWidget {
  const _VerdictChip({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
    super.key,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: Icon(icon, size: 16, color: foreground),
      backgroundColor: background,
      side: BorderSide.none,
      label: Text(
        label,
        style: TextStyle(
          color: foreground,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// Banner shown after a recitation take is persisted, optionally offering
/// inline FSRS rating override, single-step undo, next-chunk progression, and
/// result dismissal.
class StudySavedBanner extends StatelessWidget {
  const StudySavedBanner({
    required this.summary,
    this.savedPoemsCount = 1,
    this.selectedOverrideRating,
    this.onOverrideRating,
    this.onUndo,
    this.onNextChunk,
    this.onDismiss,
    super.key,
  });

  final RecitationStudySummary summary;
  final int savedPoemsCount;
  final fsrs.Rating? selectedOverrideRating;
  final ValueChanged<fsrs.Rating>? onOverrideRating;
  final VoidCallback? onUndo;
  final VoidCallback? onNextChunk;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final hasMistakes = summary.mistakeChunks > 0;
    final isMulti = savedPoemsCount > 1;
    final label = hasMistakes
        ? (isMulti
              ? l10n.savedPoemsWithMistakes(
                  savedPoemsCount,
                  summary.mistakeChunks,
                )
              : l10n.savedWithMistakes(summary.mistakeChunks))
        : (summary.masteredChunks > 0
              ? (isMulti
                    ? l10n.savedPoemsMastered(
                        savedPoemsCount,
                        summary.masteredChunks,
                      )
                    : l10n.savedMastered(summary.masteredChunks))
              : l10n.savedPoemsToStudy(savedPoemsCount));
    final background = hasMistakes
        ? scheme.errorContainer
        : semantics.successContainer;
    final foreground = hasMistakes
        ? scheme.onErrorContainer
        : semantics.onSuccessContainer;

    final hasFooterActions =
        onOverrideRating != null || onUndo != null || onNextChunk != null;

    return DecoratedBox(
      key: const ValueKey('recitation-study-saved'),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  hasMistakes
                      ? Icons.warning_amber_rounded
                      : Icons.check_circle,
                  size: 18,
                  color: foreground,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
                if (onDismiss != null)
                  IconButton(
                    key: const ValueKey('recitation-dismiss-result'),
                    tooltip: l10n.dismissVoiceResult,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    color: foreground,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: onDismiss,
                  ),
              ],
            ),
            if (hasFooterActions) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (onOverrideRating != null) ...[
                    Text(
                      l10n.changeFsrsRating,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: foreground.withValues(
                          alpha: foreground.a * 0.85,
                        ),
                      ),
                    ),
                    for (final entry in <(fsrs.Rating, String, String)>[
                      (fsrs.Rating.again, l10n.gradeAgain, 'again'),
                      (fsrs.Rating.hard, l10n.gradeHard, 'hard'),
                      (fsrs.Rating.good, l10n.gradeGood, 'good'),
                      (fsrs.Rating.easy, l10n.gradeEasy, 'easy'),
                    ])
                      ChoiceChip(
                        key: ValueKey('recitation-override-${entry.$3}'),
                        visualDensity: VisualDensity.compact,
                        showCheckmark: false,
                        selected: selectedOverrideRating == entry.$1,
                        label: Text(entry.$2),
                        onSelected: (_) => onOverrideRating!(entry.$1),
                      ),
                  ],
                  if (onUndo != null)
                    TextButton.icon(
                      key: const ValueKey('recitation-undo-saved'),
                      style: TextButton.styleFrom(
                        foregroundColor: foreground,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                      onPressed: onUndo,
                      icon: const Icon(Icons.undo, size: 16),
                      label: Text(l10n.undo),
                    ),
                  if (onNextChunk != null)
                    FilledButton.tonalIcon(
                      key: const ValueKey('recitation-next-chunk'),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: onNextChunk,
                      icon: const Icon(Icons.arrow_forward, size: 16),
                      label: Text(l10n.nextChunk),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Banner shown after a single-chunk or whole-poem review voice take before
/// the learner picks an FSRS grade.
class ChunkVoiceResultBanner extends StatelessWidget {
  const ChunkVoiceResultBanner({
    required this.score,
    required this.mistakesCount,
    required this.suggestedRating,
    required this.onDiscard,
    super.key,
  });

  final double score;
  final int mistakesCount;
  final fsrs.Rating? suggestedRating;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final semantics = MnemeSemanticColors.of(context);
    final noWords = suggestedRating == null;
    final hasMistakes = mistakesCount > 0;
    final isPartial =
        !noWords && !hasMistakes && suggestedRating == fsrs.Rating.again;
    final label = noWords
        ? l10n.voiceCheckNoWords
        : (isPartial
              ? '${(score * 100).round()}%'
              : l10n.voiceCheckScoreMistakes(
                  mistakesCount,
                  (score * 100).round(),
                ));
    final background = noWords
        ? theme.colorScheme.surfaceContainerHighest
        : (hasMistakes
              ? theme.colorScheme.errorContainer
              : (isPartial
                    ? theme.colorScheme.secondaryContainer
                    : semantics.successContainer));
    final foreground = noWords
        ? theme.colorScheme.onSurfaceVariant
        : (hasMistakes
              ? theme.colorScheme.onErrorContainer
              : (isPartial
                    ? theme.colorScheme.onSecondaryContainer
                    : semantics.onSuccessContainer));
    final icon = noWords
        ? Icons.info_outline
        : (hasMistakes
              ? Icons.warning_amber_rounded
              : (isPartial ? Icons.timelapse : Icons.check_circle));
    return DecoratedBox(
      key: const ValueKey('chunk-voice-result'),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: foreground),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
            TextButton(
              key: const ValueKey('chunk-discard-voice'),
              style: TextButton.styleFrom(
                foregroundColor: foreground,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
              onPressed: onDiscard,
              child: Text(l10n.discardAndRetry),
            ),
          ],
        ),
      ),
    );
  }
}

/// Collapsible list of poems completed earlier in a continuous free-recitation
/// session.
class CompletedRecitationsSection extends StatelessWidget {
  const CompletedRecitationsSection({
    required this.completed,
    required this.expandLatest,
    required this.onAuthorTap,
    super.key,
  });

  final List<CompletedRecitation> completed;
  final bool expandLatest;
  final ValueChanged<String> onAuthorTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    return Column(
      key: const ValueKey('recitation-completed-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.completedPoemsHeader(completed.length),
          style: theme.textTheme.titleSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        for (var i = completed.length - 1; i >= 0; i--)
          Builder(
            builder: (context) {
              final item = completed[i];
              final hasMistakes = item.feedback.any(
                (w) => w.verdict == WordVerdict.wrong,
              );
              final chipBg = hasMistakes
                  ? scheme.errorContainer
                  : semantics.successContainer;
              final chipFg = hasMistakes
                  ? scheme.onErrorContainer
                  : semantics.onSuccessContainer;
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    key: ValueKey('completed-recitation-$i'),
                    initiallyExpanded:
                        expandLatest && i == completed.length - 1,
                    title: Text(
                      item.passage.poemTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: item.passage.poemAuthorNames.isNotEmpty
                        ? AuthorLinks(
                            authorNames: item.passage.poemAuthorNames,
                            onAuthorTap: onAuthorTap,
                            style: theme.textTheme.bodySmall,
                            keyPrefix: 'completed-author-link-$i',
                          )
                        : null,
                    trailing: Chip(
                      visualDensity: VisualDensity.compact,
                      backgroundColor: chipBg,
                      side: BorderSide.none,
                      label: Text(
                        '${(item.score * 100).round()}%',
                        style: TextStyle(
                          color: chipFg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RecitationFeedbackSummary(
                        score: item.score,
                        feedback: item.feedback,
                      ),
                      const SizedBox(height: 12),
                      RecitationPoemText(
                        normalizedText: item.passage.normalizedText,
                        feedback: item.feedback,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Prompt shown during free recitation before any poem is located.
class RecitationListeningPrompt extends StatelessWidget {
  const RecitationListeningPrompt({required this.isListening, super.key});

  final bool isListening;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(
              isListening ? Icons.graphic_eq : Icons.mic_none,
              size: 32,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              l10n.recitationListeningPrompt,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact listening cue shown after advancing to the next poem in a
/// continuous free-recitation session.
class NextPoemListeningPrompt extends StatelessWidget {
  const NextPoemListeningPrompt({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Row(
        children: [
          Icon(Icons.mic, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              l10n.listeningForNextPoem,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
