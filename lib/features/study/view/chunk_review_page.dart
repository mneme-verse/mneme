import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart'
    show formatPrepareLabel;
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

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
/// one-tap inline voice checking without navigating to another screen, and
/// FSRS grading that smoothly advances through the queue.
class ChunkReviewPage extends StatefulWidget {
  const ChunkReviewPage({
    required this.chunks,
    this.initialIndex = 0,
    this.speechModelId,
    this.recitationDriver,
    this.recordingPlayer,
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

  /// Optional recording player override for testing playback.
  final RecordingPlayer? recordingPlayer;

  /// Opens a chunk review session. Returns `true` if any chunk was updated.
  static Route<bool> route({
    required List<StudyChunkItem> chunks,
    int initialIndex = 0,
    String? speechModelId,
    RecitationDriver? recitationDriver,
    RecordingPlayer? recordingPlayer,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ChunkReviewPage(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: speechModelId,
        recitationDriver: recitationDriver,
        recordingPlayer: recordingPlayer,
      ),
    );
  }

  @override
  State<ChunkReviewPage> createState() => _ChunkReviewPageState();
}

class _ChunkReviewPageState extends State<ChunkReviewPage> {
  late final List<StudyChunkItem> _chunks;
  late final RecitationCubit _recitationCubit;
  late final RecordingPlayer _player;
  RecitationDriver? _driver;
  late int _index;
  late ChunkDisplayMode _mode;
  bool _submitting = false;
  bool _dirty = false;
  String? _voiceError;
  RecitationStudySummary? _studySummary;
  TranscribePrepareProgress? _prepareProgress;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _chunks = List<StudyChunkItem>.of(widget.chunks);
    _index = widget.initialIndex.clamp(0, _chunks.length - 1);
    _mode = _defaultMode(_chunks[_index]);
    _recitationCubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
      target: _targetFor(_chunks[_index]),
    );
    _player = widget.recordingPlayer ?? createRecordingPlayer();
  }

  @override
  void dispose() {
    final driver = _driver;
    if (driver != null) {
      driver
        ..onPrepareProgress = null
        ..onAudioLevel = null;
      unawaited(driver.dispose());
    }
    _audioLevel.dispose();
    unawaited(_player.dispose());
    unawaited(_recitationCubit.close());
    super.dispose();
  }

  ChunkDisplayMode _defaultMode(StudyChunkItem item) {
    return item.mistakes.isNotEmpty
        ? ChunkDisplayMode.mistakes
        : ChunkDisplayMode.hidden;
  }

  RecitationTarget _targetFor(StudyChunkItem item) => RecitationTarget(
    poemId: item.poemId,
    poemKey: item.poemKey,
    poemTitle: item.poemTitle,
    poemAuthorNames: item.authorNames,
    poemBody: item.poemBody,
    startToken: item.startToken,
    endToken: item.endToken,
  );

  StudyChunkItem get _current => _chunks[_index];

  RecitationDriver _ensureDriver() {
    final existing = _driver;
    if (existing != null) return existing;
    final item = _current;
    final modelId =
        widget.speechModelId ??
        _maybeReadSelectedModel(context) ??
        speechModelIdForLanguage(item.language);
    final vadModel = requiredVadModelFor(modelId);
    final driver =
        (widget.recitationDriver ??
              RecitationDriver(
                modelPath: resolveRecitationModelPath(
                  isWeb: kIsWeb,
                  language: item.language,
                  modelId: modelId,
                  nativeModelPath: () => context
                      .read<ResourceRepository>()
                      .modelFile(modelId)
                      .path,
                ),
                vadModelPath: kIsWeb || vadModel == null
                    ? null
                    : context
                          .read<ResourceRepository>()
                          .modelFile(vadModel.id)
                          .path,
                language: item.language,
              ))
          ..onTranscript = _recitationCubit.onTranscript
          ..onError = (error) {
            _recitationCubit.stop();
            _audioLevel.value = 0;
            if (mounted) {
              setState(() {
                _voiceError = '$error';
                _prepareProgress = null;
              });
            }
          }
          ..onPrepareProgress = (progress) {
            if (mounted) setState(() => _prepareProgress = progress);
          }
          ..onAudioLevel = (level) {
            if (!mounted) return;
            final current = _audioLevel.value;
            if (level == 0 && current == 0) return;
            if (level == 0 || (current - level).abs() >= 0.02) {
              _audioLevel.value = level;
            }
          };
    _driver = driver;
    return driver;
  }

  String? _maybeReadSelectedModel(BuildContext context) {
    try {
      return context.read<SelectedSpeechModel>().value;
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _startVoiceCheck() async {
    if (_prepareProgress != null || (_driver?.isListening ?? false)) return;
    _audioLevel.value = 0;
    await _player.clear();
    if (!mounted) return;
    setState(() {
      _voiceError = null;
      _studySummary = null;
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
    });
    final RecitationDriver driver;
    try {
      driver = _ensureDriver();
    } on Object catch (e) {
      setState(() {
        _voiceError = '$e';
        _prepareProgress = null;
      });
      return;
    }
    final item = _current;
    driver
      ..setVocabulary(
        extractRecitationVocabulary(
          item.poemBody,
          startToken: item.startToken,
          endToken: item.endToken,
        ),
      )
      ..setContext(
        title: item.poemTitle,
        text: extractRecitationContextText(
          item.poemBody,
          startToken: item.startToken,
          endToken: item.endToken,
        ),
      );
    _recitationCubit.start();
    try {
      await driver.start();
    } on RecitationPermissionDenied {
      _recitationCubit.stop();
      if (mounted) {
        setState(() {
          _voiceError = 'Microphone permission denied';
          _prepareProgress = null;
        });
      }
      return;
    } on TranscribeEngineException catch (e) {
      _recitationCubit.stop();
      if (mounted) {
        setState(() {
          _voiceError = e.message;
          _prepareProgress = null;
        });
      }
      return;
    } on Object catch (e) {
      _recitationCubit.stop();
      if (mounted) {
        setState(() {
          _voiceError = '$e';
          _prepareProgress = null;
        });
      }
      return;
    }
    if (mounted) setState(() => _prepareProgress = null);
  }

  Future<void> _stopVoiceCheck() async {
    try {
      await _driver?.stop();
    } on Object catch (e) {
      if (mounted) _voiceError = '$e';
    }
    if (!mounted) return;
    _recitationCubit.stop();
    final recording = _driver?.lastRecording;
    if (recording != null) {
      await _player.load(recording);
    }
    if (!mounted) return;
    await _persistVoiceCheck();
    if (mounted) setState(() {});
  }

  Future<void> _persistVoiceCheck() async {
    final located = _recitationCubit.state.located;
    if (located == null || located.poemKey.isEmpty) return;
    final study = context.read<StudyRepository>();
    try {
      final summary = await study.recordRecitation(
        poemKey: located.poemKey,
        normalizedText: located.normalizedText,
        feedback: _recitationCubit.state.feedback,
      );
      final refreshed = await study.getChunkById(_current.chunkId);
      if (!mounted) return;
      _studySummary = summary;
      _dirty = true;
      if (refreshed != null) {
        _chunks[_index] = _current.copyFromChunk(refreshed);
        _mode = _chunks[_index].mistakes.isNotEmpty
            ? ChunkDisplayMode.mistakes
            : ChunkDisplayMode.revealed;
      }
    } on Object catch (e) {
      if (mounted) _voiceError = '$e';
    }
  }

  Future<void> _grade(fsrs.Rating rating) async {
    if (_submitting) return;
    final study = context.read<StudyRepository>();
    setState(() => _submitting = true);
    await _player.clear();
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
    }
    try {
      await study.submitChunkReview(
        chunkId: _current.chunkId,
        rating: rating,
      );
      _dirty = true;
      if (!mounted) return;
      if (_index + 1 < _chunks.length) {
        setState(() {
          _index++;
          _mode = _defaultMode(_chunks[_index]);
          _voiceError = null;
          _studySummary = null;
          _submitting = false;
        });
        _recitationCubit.setTarget(_targetFor(_chunks[_index]));
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted) setState(() => _submitting = false);
    }
  }

  List<WordFeedback> _localFeedback(
    List<WordFeedback> feedback,
    int startToken,
  ) {
    return [
      for (final word in feedback)
        (
          tokenIndex: word.tokenIndex - startToken,
          verdict: word.verdict,
          heard: word.heard,
        ),
    ];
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
    final isListening = _driver?.isListening ?? false;
    final summary = _studySummary;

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
                unawaited(_player.pause());
                Navigator.of(context).push(
                  ReaderPage.route(poemId: item.poemId),
                );
              },
              icon: const Icon(Icons.menu_book, size: 18),
              label: Text(l10n.openFullPoem),
            ),
          ],
        ),
        body: BlocBuilder<RecitationCubit, RecitationState>(
          bloc: _recitationCubit,
          builder: (context, recitationState) {
            final error = _voiceError ?? recitationState.error?.toString();
            return Column(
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
                              l10n.linesRange(
                                item.startLine + 1,
                                item.endLine + 1,
                              ),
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
                              backgroundColor:
                                  theme.colorScheme.secondaryContainer,
                              labelStyle: TextStyle(
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                              label: Text(l10n.studyTabUnlearned),
                            ),
                        ],
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          error,
                          key: const ValueKey('chunk-voice-error'),
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                      if (summary != null) ...[
                        const SizedBox(height: 12),
                        _ChunkSavedBanner(summary: summary),
                      ],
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
                          child: _ChunkContentBody(
                            mode: _mode,
                            isListening: isListening,
                            chunkText: chunkText,
                            normalizedChunk: normalizedChunk,
                            item: item,
                            hypothesis: recitationState.hypothesis,
                            liveFeedback: recitationState.located == null
                                ? null
                                : _localFeedback(
                                    recitationState.feedback,
                                    item.startToken,
                                  ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (_prepareProgress != null)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            FilledButton.tonalIcon(
                              key: const ValueKey('chunk-preparing-voice'),
                              onPressed: null,
                              icon: const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              label: Text(
                                formatPrepareLabel(l10n, _prepareProgress!),
                              ),
                            ),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              key: const ValueKey('chunk-prepare-progress'),
                              value: _prepareProgress!.fraction,
                            ),
                          ],
                        )
                      else if (isListening)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            FilledButton.icon(
                              key: const ValueKey('chunk-stop-voice'),
                              onPressed: _stopVoiceCheck,
                              style: FilledButton.styleFrom(
                                backgroundColor:
                                    theme.colorScheme.errorContainer,
                                foregroundColor:
                                    theme.colorScheme.onErrorContainer,
                              ),
                              icon: const Icon(Icons.stop),
                              label: Text(l10n.stop),
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: ValueListenableBuilder<double>(
                                valueListenable: _audioLevel,
                                builder: (context, level, _) =>
                                    LinearProgressIndicator(
                                      key: const ValueKey('chunk-audio-level'),
                                      value: level,
                                      minHeight: 6,
                                    ),
                              ),
                            ),
                          ],
                        )
                      else ...[
                        FilledButton.tonalIcon(
                          key: const ValueKey('chunk-check-voice'),
                          onPressed: _startVoiceCheck,
                          icon: const Icon(Icons.mic),
                          label: Text(l10n.checkByVoice),
                        ),
                        ValueListenableBuilder<RecordingPlaybackState>(
                          valueListenable: _player.state,
                          builder: (context, playbackState, _) {
                            if (!playbackState.hasRecording) {
                              return const SizedBox.shrink();
                            }
                            return Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: RecitationPlaybackBar(player: _player),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                _ChunkGradeBar(
                  disabled: _submitting,
                  onGrade: _grade,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ChunkContentBody extends StatelessWidget {
  const _ChunkContentBody({
    required this.mode,
    required this.isListening,
    required this.chunkText,
    required this.normalizedChunk,
    required this.item,
    required this.hypothesis,
    required this.liveFeedback,
  });

  final ChunkDisplayMode mode;
  final bool isListening;
  final String chunkText;
  final NormalizedText normalizedChunk;
  final StudyChunkItem item;
  final String hypothesis;
  final List<WordFeedback>? liveFeedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bodyStyle = theme.textTheme.bodyLarge?.copyWith(height: 1.8);

    if (isListening && mode == ChunkDisplayMode.hidden) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            buildChunkHintText(chunkText),
            key: const ValueKey('chunk-hidden-text'),
            style: bodyStyle,
          ),
          const Divider(height: 24),
          Text(
            hypothesis.isEmpty ? context.l10n.listening : hypothesis,
            key: const ValueKey('chunk-live-hypothesis'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    if (isListening && liveFeedback != null) {
      return RecitationPoemText(
        normalizedText: normalizedChunk,
        feedback: liveFeedback!,
      );
    }

    return switch (mode) {
      ChunkDisplayMode.hidden => Text(
        buildChunkHintText(chunkText),
        key: const ValueKey('chunk-hidden-text'),
        style: bodyStyle,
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
        style: bodyStyle,
      ),
    };
  }
}

class _ChunkSavedBanner extends StatelessWidget {
  const _ChunkSavedBanner({required this.summary});

  final RecitationStudySummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final hasMistakes = summary.mistakeChunks > 0;
    final label = hasMistakes
        ? l10n.savedWithMistakes(summary.mistakeChunks)
        : (summary.masteredChunks > 0
              ? l10n.savedMastered(summary.masteredChunks)
              : l10n.savedToStudy);
    final background = hasMistakes
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.secondaryContainer;
    final foreground = hasMistakes
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSecondaryContainer;
    return DecoratedBox(
      key: const ValueKey('chunk-study-saved'),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              hasMistakes ? Icons.warning_amber_rounded : Icons.check_circle,
              size: 18,
              color: foreground,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(color: foreground),
              ),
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
