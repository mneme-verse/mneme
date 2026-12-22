import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

/// Live recitation page: microphone capture, offline transcription,
/// and word feedback against the corpus.
///
/// When a [StudyRepository] is available in the widget tree, stopping a
/// located take automatically records the poem and chunk outcomes into
/// spaced repetition.
class RecitationPage extends StatefulWidget {
  /// Creates live recitation. [driver] injects a session driver;
  /// production builds one from [modelId] or the installed speech model
  /// for [language] on first build.
  const RecitationPage({
    this.language,
    this.modelId,
    this.driver,
    this.target,
    this.player,
    super.key,
  });

  /// Active corpus language used to pick the installed speech model when
  /// [modelId] is omitted, and used by web `sherpa-onnx` to pick the
  /// matching streaming model.
  final String? language;

  /// Explicit speech model identifier override matching the installed
  /// model (e.g. flavor or test override).
  final String? modelId;

  /// Prebuilt session driver, null when the page must build its own.
  final RecitationDriver? driver;

  /// Optional target poem or chunk for focused checking without FTS search.
  final RecitationTarget? target;

  /// Optional recording player override for testing playback.
  final RecordingPlayer? player;

  /// Opens live recitation.
  static Route<bool> route({
    String? language,
    String? modelId,
    RecitationDriver? driver,
    RecitationTarget? target,
    RecordingPlayer? player,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => RecitationPage(
        language: language,
        modelId: modelId,
        driver: driver,
        target: target,
        player: player,
      ),
    );
  }

  @override
  State<RecitationPage> createState() => _RecitationPageState();
}

class _RecitationPageState extends State<RecitationPage> {
  late final RecitationCubit _cubit;
  late final RecitationDriver _driver;
  late final RecordingPlayer _player;
  StudyRepository? _study;
  String? _error;
  RecitationStudySummary? _studySummary;
  TranscribePrepareProgress? _prepareProgress;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    // context.read is safe in initState (no subscription); owners are
    // fixed for the page lifetime, so no didChangeDependencies tracking.
    _cubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
      target: widget.target,
    );
    _player = widget.player ?? createRecordingPlayer();
    _study = _maybeReadStudy(context);
    final modelId =
        widget.modelId ??
        _maybeReadSelectedModel(context) ??
        speechModelIdForLanguage(widget.language ?? '');
    final vadModel = requiredVadModelFor(modelId);
    final target = widget.target;
    final targetNormalized = target == null
        ? null
        : normalizeRecitationText(target.poemBody);
    final initialWindow = targetNormalized == null
        ? null
        : recitationVocabularyWindow(
            targetNormalized,
            frontierToken: target!.startToken ?? 0,
            rangeStart: target.startToken,
            rangeEnd: target.endToken,
          );
    final initialNearWindow = targetNormalized == null
        ? null
        : recitationVocabularyWindow(
            targetNormalized,
            frontierToken: target!.startToken ?? 0,
            rangeStart: target.startToken,
            rangeEnd: target.endToken,
            lookbehind: 8,
            lookahead: 44,
          );
    final initialVocabulary = targetNormalized == null
        ? const <String>[]
        : extractVocabularyFromNormalized(
            targetNormalized,
            startToken: initialWindow!.start,
            endToken: initialWindow.end,
            nearStartToken: initialNearWindow!.start,
            nearEndToken: initialNearWindow.end,
          );
    final initialContextTitle = target?.poemTitle;
    final initialContextText = targetNormalized == null
        ? null
        : extractContextTextFromNormalized(
            targetNormalized,
            startToken: initialWindow!.start,
            endToken: initialWindow.end,
          );
    _driver =
        widget.driver ??
        RecitationDriver(
          modelPath: resolveRecitationModelPath(
            isWeb: kIsWeb,
            language: widget.language,
            modelId: modelId,
            nativeModelPath: () =>
                context.read<ResourceRepository>().modelFile(modelId).path,
          ),
          vadModelPath: kIsWeb || vadModel == null
              ? null
              : context.read<ResourceRepository>().modelFile(vadModel.id).path,
          language: widget.language,
          vocabulary: initialVocabulary,
          contextTitle: initialContextTitle,
          contextText: initialContextText,
        );
    if (widget.driver != null && initialVocabulary.isNotEmpty) {
      _driver.setVocabulary(initialVocabulary);
    }
    if (widget.driver != null &&
        (initialContextTitle != null || initialContextText != null)) {
      _driver.setContext(
        title: initialContextTitle,
        text: initialContextText,
      );
    }
    var boostedPoemId = target?.poemId;
    var boostedFrontier = target?.startToken ?? 0;
    _driver.onTranscript = (text) async {
      await _cubit.onTranscript(text);
      final located = _cubit.state.located;
      if (located == null) return;
      final frontier = _readingFrontier(
        _cubit.state.feedback,
        fallback: located.startToken,
      );
      final poemChanged = located.poemId != boostedPoemId;
      final frontierMoved = (frontier - boostedFrontier).abs() >= 20;
      if (!poemChanged && !frontierMoved) return;
      boostedPoemId = located.poemId;
      boostedFrontier = frontier;
      final window = recitationVocabularyWindow(
        located.normalizedText,
        frontierToken: frontier,
        rangeStart: target?.startToken,
        rangeEnd: target?.endToken,
      );
      final nearWindow = recitationVocabularyWindow(
        located.normalizedText,
        frontierToken: frontier,
        rangeStart: target?.startToken,
        rangeEnd: target?.endToken,
        lookbehind: 8,
        lookahead: 44,
      );
      _driver
        ..setVocabulary(
          extractVocabularyFromNormalized(
            located.normalizedText,
            startToken: window.start,
            endToken: window.end,
            nearStartToken: nearWindow.start,
            nearEndToken: nearWindow.end,
          ),
        )
        ..setContext(
          title: located.poemTitle,
          text: extractContextTextFromNormalized(
            located.normalizedText,
            startToken: window.start,
            endToken: window.end,
          ),
        );
    };
    // Mid-take engine or microphone failures tear the take down inside
    // the driver; render them instead of freezing on Listening.
    _driver.onError = (error) {
      _cubit.stop();
      _audioLevel.value = 0;
      if (mounted) {
        setState(() {
          _error = '$error';
          _prepareProgress = null;
        });
      }
    };
    _driver.onPrepareProgress = (progress) {
      if (mounted) setState(() => _prepareProgress = progress);
    };
    _driver.onAudioLevel = (level) {
      if (!mounted) return;
      final current = _audioLevel.value;
      if (level == 0 && current == 0) return;
      if (level == 0 || (current - level).abs() >= 0.02) {
        _audioLevel.value = level;
      }
    };
  }

  static int _readingFrontier(
    List<WordFeedback> feedback, {
    required int fallback,
  }) {
    for (var i = feedback.length - 1; i >= 0; i--) {
      if (feedback[i].verdict != WordVerdict.pending) {
        return feedback[i].tokenIndex;
      }
    }
    return fallback;
  }

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  String? _maybeReadSelectedModel(BuildContext context) {
    try {
      return context.read<SelectedSpeechModel>().value;
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void dispose() {
    _driver
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    _audioLevel.dispose();
    unawaited(_player.dispose());
    unawaited(_driver.dispose());
    unawaited(_cubit.close());
    super.dispose();
  }

  /// Starts a take; failures render instead of crashing or freezing.
  /// Unexpected driver failures (platform plugin errors, recorder
  /// faults) render like the known permission and engine cases.
  Future<void> _start() async {
    if (_prepareProgress != null || _driver.isListening) return;
    _audioLevel.value = 0;
    await _player.clear();
    if (!mounted) return;
    setState(() {
      _error = null;
      _studySummary = null;
      _prepareProgress = const TranscribePrepareProgress(
        stage: TranscribePrepareStage.loading,
      );
    });
    _cubit.start();
    try {
      await _driver.start();
    } on RecitationPermissionDenied {
      _cubit.stop();
      setState(() {
        _error = 'Microphone permission denied';
        _prepareProgress = null;
      });
      return;
    } on TranscribeEngineException catch (e) {
      _cubit.stop();
      setState(() {
        _error = e.message;
        _prepareProgress = null;
      });
      return;
    } on Object catch (e) {
      _cubit.stop();
      setState(() {
        _error = '$e';
        _prepareProgress = null;
      });
      return;
    }
    if (mounted) setState(() => _prepareProgress = null);
  }

  /// Stops the take, keeping the last attempt visible, and persists the
  /// located recitation into spaced repetition when available.
  Future<void> _stop() async {
    try {
      await _driver.stop();
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
    if (!mounted) return;
    _cubit.stop();
    final recording = _driver.lastRecording;
    if (recording != null) {
      await _player.load(recording);
    }
    if (!mounted) return;
    await _recordToStudy();
    if (mounted) setState(() {});
  }

  Future<void> _recordToStudy() async {
    final study = _study;
    final located = _cubit.state.located;
    if (study == null || located == null || located.poemKey.isEmpty) return;
    try {
      final summary = await study.recordRecitation(
        poemKey: located.poemKey,
        normalizedText: located.normalizedText,
        feedback: _cubit.state.feedback,
      );
      if (mounted) {
        _studySummary = summary;
      }
    } on Object catch (e) {
      if (mounted) _error = '$e';
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _cubit,
      child: _RecitationView(
        error: _error,
        isListening: _driver.isListening,
        prepareProgress: _prepareProgress,
        audioLevel: _audioLevel,
        player: _player,
        studySummary: _studySummary,
        target: widget.target,
        onStart: _start,
        onStop: _stop,
      ),
    );
  }
}

/// Recitation body; separated for testability.
class _RecitationView extends StatelessWidget {
  const _RecitationView({
    required this.error,
    required this.isListening,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.studySummary,
    required this.target,
    required this.onStart,
    required this.onStop,
  });

  /// Engine or permission failure, null while healthy.
  final String? error;

  /// Whether a take is in progress.
  final bool isListening;

  /// Engine preparation progress while loading/downloading, null when idle.
  final TranscribePrepareProgress? prepareProgress;

  /// Live RMS microphone level in `0.0..1.0` while listening.
  final ValueListenable<double> audioLevel;

  /// Player for the most recent completed recording.
  final RecordingPlayer player;

  /// Outcome of saving the completed take into spaced repetition, if any.
  final RecitationStudySummary? studySummary;

  /// Target poem/chunk when practicing a specific passage.
  final RecitationTarget? target;

  /// Starts a take.
  final Future<void> Function() onStart;

  /// Stops the take.
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summary = studySummary;
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.recite)),
      body: BlocBuilder<RecitationCubit, RecitationState>(
        builder: (context, state) {
          final error = this.error ?? state.error?.toString();
          final located = state.located;
          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          error,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    if (summary != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: _StudySavedBanner(summary: summary),
                      ),
                    if (located != null) ...[
                      Text(
                        located.poemTitle,
                        style: theme.textTheme.headlineSmall,
                      ),
                      if (located.poemAuthorNames.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          located.poemAuthorNames,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      _FeedbackSummary(
                        score: state.score,
                        feedback: state.feedback,
                      ),
                      const SizedBox(height: 24),
                      RecitationPoemText(
                        normalizedText: located.normalizedText,
                        feedback: state.feedback,
                      ),
                    ] else if (state.hypothesis.isNotEmpty)
                      Text(
                        state.hypothesis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.6,
                        ),
                      )
                    else if (target != null) ...[
                      Text(
                        target!.poemTitle,
                        style: theme.textTheme.headlineSmall,
                      ),
                      if (target!.poemAuthorNames.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          target!.poemAuthorNames,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              _RecitationControls(
                isListening: isListening,
                prepareProgress: prepareProgress,
                audioLevel: audioLevel,
                player: player,
                onStart: onStart,
                onStop: onStop,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Banner confirming that the finished take was saved to spaced repetition.
class _StudySavedBanner extends StatelessWidget {
  const _StudySavedBanner({required this.summary});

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
      key: const ValueKey('recitation-study-saved'),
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

/// Pinned bottom microphone control bar, reachable while reading long poems.
class _RecitationControls extends StatelessWidget {
  const _RecitationControls({
    required this.isListening,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.onStart,
    required this.onStop,
  });

  /// Whether a take is in progress.
  final bool isListening;

  /// Engine preparation progress while loading/downloading, null when idle.
  final TranscribePrepareProgress? prepareProgress;

  /// Live RMS microphone level in `0.0..1.0` while listening.
  final ValueListenable<double> audioLevel;

  /// Player for the most recent completed recording.
  final RecordingPlayer player;

  /// Starts a take.
  final Future<void> Function() onStart;

  /// Stops the take.
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final progress = prepareProgress;
    final prepareLabel = progress == null
        ? null
        : formatPrepareLabel(l10n, progress);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (progress != null)
              LinearProgressIndicator(
                key: const ValueKey('recitation-prepare-progress'),
                value: progress.fraction,
              ),
            if (!isListening && progress == null)
              ValueListenableBuilder<RecordingPlaybackState>(
                valueListenable: player.state,
                builder: (context, playbackState, _) {
                  if (!playbackState.hasRecording) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: RecitationPlaybackBar(player: player),
                  );
                },
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (progress != null)
                        FloatingActionButton(
                          onPressed: null,
                          tooltip: prepareLabel,
                          child: const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        )
                      else if (isListening)
                        FloatingActionButton(
                          onPressed: onStop,
                          tooltip: l10n.stop,
                          backgroundColor: theme.colorScheme.errorContainer,
                          foregroundColor: theme.colorScheme.onErrorContainer,
                          child: const Icon(Icons.stop),
                        )
                      else
                        FloatingActionButton(
                          onPressed: onStart,
                          tooltip: l10n.recite,
                          child: const Icon(Icons.mic),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        prepareLabel ??
                            (isListening ? l10n.listening : l10n.recite),
                        style: theme.textTheme.labelLarge,
                      ),
                      if (isListening && progress == null) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          width: 140,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: ValueListenableBuilder<double>(
                              valueListenable: audioLevel,
                              builder: (context, level, _) =>
                                  LinearProgressIndicator(
                                    key: const ValueKey(
                                      'recitation-audio-level',
                                    ),
                                    value: level,
                                    minHeight: 6,
                                  ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Formats a user-facing label for an active [TranscribePrepareProgress].
String formatPrepareLabel(
  AppLocalizations l10n,
  TranscribePrepareProgress progress,
) {
  if (progress.stage == TranscribePrepareStage.downloading) {
    if (progress.totalBytes > 0) {
      const bytesPerMb = 1024 * 1024;
      final totalMb = (progress.totalBytes / bytesPerMb).ceil().clamp(
        1,
        1 << 30,
      );
      final receivedMb = (progress.receivedBytes / bytesPerMb).round().clamp(
        0,
        totalMb,
      );
      return l10n.downloadingSpeechModelProgress(receivedMb, totalMb);
    }
    return l10n.downloadingSpeechModel;
  }
  return l10n.preparingSpeechModel;
}

/// Score and correct/wrong/pending tallies over the located window.
class _FeedbackSummary extends StatelessWidget {
  const _FeedbackSummary({required this.score, required this.feedback});

  /// Match precision of the located window.
  final double score;

  /// Per-word feedback in poem-token order.
  final List<WordFeedback> feedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var correct = 0;
    var wrong = 0;
    var pending = 0;
    for (final word in feedback) {
      switch (word.verdict) {
        case WordVerdict.correct:
          correct++;
        case WordVerdict.wrong:
          wrong++;
        case WordVerdict.pending:
          pending++;
      }
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Chip(
          key: const ValueKey('recitation-score'),
          label: Text('${(score * 100).round()}%'),
        ),
        _Tally(
          count: correct,
          color: recitationCorrectColor(theme.brightness),
          semantics: 'correct',
        ),
        _Tally(
          count: wrong,
          color: theme.colorScheme.error,
          semantics: 'wrong',
        ),
        _Tally(
          count: pending,
          color: theme.colorScheme.outline,
          semantics: 'pending',
        ),
      ],
    );
  }
}

/// One colored tally chip.
class _Tally extends StatelessWidget {
  const _Tally({
    required this.count,
    required this.color,
    required this.semantics,
  });

  /// Words with this verdict.
  final int count;

  /// Chip color.
  final Color color;

  /// Accessibility label.
  final String semantics;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semantics,
      child: Chip(
        key: ValueKey('tally-$semantics'),
        avatar: CircleAvatar(backgroundColor: color),
        label: Text('$count'),
      ),
    );
  }
}
