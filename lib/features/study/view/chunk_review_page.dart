import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/study_repository.dart';

/// How the chunk text is presented during active-recall review.
enum ChunkDisplayMode {
  /// First-word cues with remaining words masked for self-testing.
  hidden,

  /// Previous recitation mistakes highlighted inline.
  mistakes,

  /// Clean full chunk text revealed.
  revealed,
}

/// Interactive review session over one or more poem chunks (mistakes,
/// unlearned, or due).
///
/// Supports active-recall hiding, inline previous-mistake highlighting,
/// voice checking via [RecitationPage] in targeted chunk mode, and FSRS
/// grading that smoothly advances through the queue.
class ChunkReviewPage extends StatefulWidget {
  const ChunkReviewPage({
    required this.chunks,
    this.initialIndex = 0,
    this.speechModelId,
    this.recitationDriver,
    super.key,
  });

  /// Ordered chunks in this review session.
  final List<StudyChunkItem> chunks;

  /// Starting index within [chunks].
  final int initialIndex;

  /// Optional speech model identifier override for voice checking.
  final String? speechModelId;

  /// Optional recitation driver override for testing voice checks.
  final RecitationDriver? recitationDriver;

  /// Opens a chunk review session. Returns `true` if any chunk was updated.
  static Route<bool> route({
    required List<StudyChunkItem> chunks,
    int initialIndex = 0,
    String? speechModelId,
    RecitationDriver? recitationDriver,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ChunkReviewPage(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: speechModelId,
        recitationDriver: recitationDriver,
      ),
    );
  }

  @override
  State<ChunkReviewPage> createState() => _ChunkReviewPageState();
}

class _ChunkReviewPageState extends State<ChunkReviewPage> {
  late final List<StudyChunkItem> _chunks;
  late int _index;
  late ChunkDisplayMode _mode;
  bool _submitting = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _chunks = List<StudyChunkItem>.of(widget.chunks);
    _index = widget.initialIndex.clamp(0, _chunks.length - 1);
    _mode = _defaultMode(_chunks[_index]);
  }

  ChunkDisplayMode _defaultMode(StudyChunkItem item) {
    return item.mistakes.isNotEmpty
        ? ChunkDisplayMode.mistakes
        : ChunkDisplayMode.hidden;
  }

  StudyChunkItem get _current => _chunks[_index];

  Future<void> _grade(fsrs.Rating rating) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await context.read<StudyRepository>().submitChunkReview(
        chunkId: _current.chunkId,
        rating: rating,
      );
      _dirty = true;
      if (!mounted) return;
      if (_index + 1 < _chunks.length) {
        setState(() {
          _index++;
          _mode = _defaultMode(_chunks[_index]);
          _submitting = false;
        });
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _checkByVoice() async {
    final item = _current;
    await Navigator.of(context).push(
      RecitationPage.route(
        language: item.language,
        modelId: widget.speechModelId,
        driver: widget.recitationDriver,
        target: RecitationTarget(
          poemId: item.poemId,
          poemKey: item.poemKey,
          poemTitle: item.poemTitle,
          poemAuthorNames: item.authorNames,
          poemBody: item.poemBody,
          startToken: item.startToken,
          endToken: item.endToken,
        ),
      ),
    );
    if (!mounted) return;
    final refreshed = await context.read<StudyRepository>().getChunkById(
      item.chunkId,
    );
    if (!mounted || refreshed == null) return;
    _dirty = true;
    setState(() {
      _chunks[_index] = item.copyFromChunk(refreshed);
      _mode = _chunks[_index].mistakes.isNotEmpty
          ? ChunkDisplayMode.mistakes
          : ChunkDisplayMode.revealed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final item = _current;
    final normalizedPoem = normalizeRecitationText(item.poemBody);
    final chunkText = extractChunkText(
      normalizedPoem,
      startToken: item.startToken,
      endToken: item.endToken,
    );
    final normalizedChunk = normalizeRecitationText(chunkText);
    final hasMistakes = item.mistakes.isNotEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_dirty);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.chunkReviewTitle(_index + 1, _chunks.length)),
          actions: [
            TextButton.icon(
              key: const ValueKey('chunk-open-full-poem'),
              onPressed: () {
                Navigator.of(context).push(
                  ReaderPage.route(poemId: item.poemId),
                );
              },
              icon: const Icon(Icons.menu_book, size: 18),
              label: Text(l10n.openFullPoem),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_chunks.length > 1)
              LinearProgressIndicator(
                value: (_index + 1) / _chunks.length,
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    item.poemTitle,
                    style: theme.textTheme.headlineSmall,
                  ),
                  if (item.authorNames.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      item.authorNames,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Chip(
                        label: Text(
                          l10n.linesRange(item.startLine + 1, item.endLine + 1),
                        ),
                      ),
                      if (item.status == StudyChunkStatus.mistake)
                        Chip(
                          key: const ValueKey('chunk-mistake-badge'),
                          backgroundColor: theme.colorScheme.errorContainer,
                          labelStyle: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                          label: Text(
                            '${l10n.mistakesCount(item.wrongWordsCount)} · '
                            '${(item.lastScore * 100).round()}%',
                          ),
                        )
                      else if (item.status == StudyChunkStatus.unlearned)
                        Chip(
                          key: const ValueKey('chunk-unlearned-badge'),
                          backgroundColor: theme.colorScheme.secondaryContainer,
                          labelStyle: TextStyle(
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                          label: Text(l10n.studyTabUnlearned),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SegmentedButton<ChunkDisplayMode>(
                    key: const ValueKey('chunk-display-mode'),
                    segments: [
                      ButtonSegment<ChunkDisplayMode>(
                        value: ChunkDisplayMode.hidden,
                        label: Text(l10n.hideText),
                        icon: const Icon(Icons.visibility_off_outlined),
                      ),
                      if (hasMistakes)
                        ButtonSegment<ChunkDisplayMode>(
                          value: ChunkDisplayMode.mistakes,
                          label: Text(l10n.showMistakes),
                          icon: const Icon(Icons.error_outline),
                        ),
                      ButtonSegment<ChunkDisplayMode>(
                        value: ChunkDisplayMode.revealed,
                        label: Text(l10n.showText),
                        icon: const Icon(Icons.visibility_outlined),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (selection) {
                      setState(() => _mode = selection.first);
                    },
                  ),
                  const SizedBox(height: 20),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: switch (_mode) {
                        ChunkDisplayMode.hidden => Text(
                          buildChunkHintText(chunkText),
                          key: const ValueKey('chunk-hidden-text'),
                          style: theme.textTheme.bodyLarge?.copyWith(
                            height: 1.8,
                          ),
                        ),
                        ChunkDisplayMode.mistakes => RecitationPoemText(
                          normalizedText: normalizedChunk,
                          feedback: buildChunkMistakeFeedback(
                            startToken: item.startToken,
                            endToken: item.endToken,
                            mistakes: item.mistakes,
                          ),
                        ),
                        ChunkDisplayMode.revealed => Text(
                          chunkText,
                          key: const ValueKey('chunk-revealed-text'),
                          style: theme.textTheme.bodyLarge?.copyWith(
                            height: 1.8,
                          ),
                        ),
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonalIcon(
                    key: const ValueKey('chunk-check-voice'),
                    onPressed: _checkByVoice,
                    icon: const Icon(Icons.mic),
                    label: Text(l10n.checkByVoice),
                  ),
                ],
              ),
            ),
            _ChunkGradeBar(
              disabled: _submitting,
              onGrade: _grade,
            ),
          ],
        ),
      ),
    );
  }
}

/// Pinned bottom FSRS rating bar for chunk review.
class _ChunkGradeBar extends StatelessWidget {
  const _ChunkGradeBar({required this.disabled, required this.onGrade});

  final bool disabled;
  final void Function(fsrs.Rating) onGrade;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final grades = [
      (fsrs.Rating.again, l10n.gradeAgain),
      (fsrs.Rating.hard, l10n.gradeHard),
      (fsrs.Rating.good, l10n.gradeGood),
      (fsrs.Rating.easy, l10n.gradeEasy),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              for (final (rating, label) in grades)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FilledButton.tonal(
                      onPressed: disabled ? null : () => onGrade(rating),
                      child: Text(label),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
