import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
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
/// and accessible word-level feedback against the corpus.
class RecitationPage extends StatefulWidget {
  const RecitationPage({
    this.language,
    this.availableLanguages,
    this.modelId,
    this.driver,
    this.target,
    this.player,
    super.key,
  });

  final String? language;
  final List<String>? availableLanguages;
  final String? modelId;
  final RecitationDriver? driver;
  final RecitationTarget? target;
  final RecordingPlayer? player;

  static Route<bool> route({
    String? language,
    List<String>? availableLanguages,
    String? modelId,
    RecitationDriver? driver,
    RecitationTarget? target,
    RecordingPlayer? player,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => RecitationPage(
        language: language,
        availableLanguages: availableLanguages,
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
  late RecitationDriver _driver;
  late final RecordingPlayer _player;
  late String? _activeLanguage;
  StudyRepository? _study;
  String? _error;
  RecitationStudySummary? _studySummary;
  TranscribePrepareProgress? _prepareProgress;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _activeLanguage = widget.language ?? widget.availableLanguages?.firstOrNull;
    _cubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
      target: widget.target,
    );
    _player = widget.player ?? createRecordingPlayer();
    _study = _maybeReadStudy(context);
    _driver = _buildDriver(
      language: _activeLanguage,
      injectDriver: widget.driver,
    );
  }

  RecitationDriver _buildDriver({
    required String? language,
    RecitationDriver? injectDriver,
  }) {
    final modelId =
        widget.modelId ??
        _maybeReadSelectedModel(context, language) ??
        speechModelIdForLanguage(language ?? '');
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
    final driver =
        injectDriver ??
        RecitationDriver(
          modelPath: resolveRecitationModelPath(
            isWeb: kIsWeb,
            language: language,
            modelId: modelId,
            nativeModelPath: () =>
                context.read<ResourceRepository>().modelFile(modelId).path,
          ),
          vadModelPath: kIsWeb || vadModel == null
              ? null
              : context.read<ResourceRepository>().modelFile(vadModel.id).path,
          language: language,
          vocabulary: initialVocabulary,
          contextTitle: initialContextTitle,
          contextText: initialContextText,
        );
    if (injectDriver != null && initialVocabulary.isNotEmpty) {
      driver.setVocabulary(initialVocabulary);
    }
    if (injectDriver != null &&
        (initialContextTitle != null || initialContextText != null)) {
      driver.setContext(
        title: initialContextTitle,
        text: initialContextText,
      );
    }
    var boostedPoemId = target?.poemId;
    var boostedFrontier = target?.startToken ?? 0;
    driver
      ..onTranscript = (text) async {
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
        driver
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
      }
      ..onError = (error) {
        _cubit.stop();
        _audioLevel.value = 0;
        if (mounted) {
          setState(() {
            _error = '$error';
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
    return driver;
  }

  void _switchLanguage(String language) {
    if (language == _activeLanguage || _driver.isListening) return;
    if (widget.driver != null) {
      setState(() => _activeLanguage = language);
      return;
    }
    final oldDriver = _driver
      ..onPrepareProgress = null
      ..onAudioLevel = null;
    unawaited(oldDriver.dispose());
    setState(() {
      _activeLanguage = language;
      _error = null;
      _driver = _buildDriver(language: language);
    });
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

  String? _maybeReadSelectedModel(BuildContext context, String? language) {
    try {
      final holder = context.read<SelectedSpeechModel>();
      if (language != null && holder.byLanguage.containsKey(language)) {
        return holder.byLanguage[language];
      }
      return holder.value;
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
    final languages = widget.availableLanguages ?? const <String>[];
    final showLangSwitcher = widget.target == null && languages.length > 1;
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
        activeLanguage: _activeLanguage,
        availableLanguages: showLangSwitcher ? languages : const <String>[],
        onLanguageChanged: _switchLanguage,
        onStart: _start,
        onStop: _stop,
      ),
    );
  }
}

class _RecitationView extends StatelessWidget {
  const _RecitationView({
    required this.error,
    required this.isListening,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.studySummary,
    required this.target,
    required this.activeLanguage,
    required this.availableLanguages,
    required this.onLanguageChanged,
    required this.onStart,
    required this.onStop,
  });

  final String? error;
  final bool isListening;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double> audioLevel;
  final RecordingPlayer player;
  final RecitationStudySummary? studySummary;
  final RecitationTarget? target;
  final String? activeLanguage;
  final List<String> availableLanguages;
  final ValueChanged<String> onLanguageChanged;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.recite)),
      body: BlocBuilder<RecitationCubit, RecitationState>(
        builder: (context, state) {
          final resolvedError = error ?? state.error?.toString();
          final located = state.located;

          final mainContent = ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (target != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.menu_book_outlined, color: scheme.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.recitingPoem,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                ),
                              ),
                              Text(
                                target!.poemTitle,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (activeLanguage != null)
                          Chip(
                            label: Text(activeLanguage!.toUpperCase()),
                            visualDensity: VisualDensity.compact,
                          ),
                      ],
                    ),
                  ),
                ),
              if (availableLanguages.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final lang in availableLanguages)
                        ChoiceChip(
                          key: ValueKey('recitation-lang-$lang'),
                          label: Text(lang.toUpperCase()),
                          selected: lang == activeLanguage,
                          onSelected: isListening
                              ? null
                              : (_) => onLanguageChanged(lang),
                        ),
                    ],
                  ),
                ),
              if (resolvedError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(
                    resolvedError,
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              if (studySummary != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: _StudySavedBanner(summary: studySummary!),
                ),
              if (located != null) ...[
                Text(
                  located.poemTitle,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (located.poemAuthorNames.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    located.poemAuthorNames,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _FeedbackSummary(
                  score: state.score,
                  feedback: state.feedback,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.recitationLegend,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                RecitationPoemText(
                  normalizedText: located.normalizedText,
                  feedback: state.feedback,
                ),
              ] else if (state.hypothesis.isNotEmpty)
                Text(
                  state.hypothesis,
                  style: MnemeTypography.poemStyle(context).copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else if (target != null) ...[
                Text(
                  target!.poemTitle,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (target!.poemAuthorNames.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    target!.poemAuthorNames,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ] else
                _RecitationWelcomeState(
                  onBrowseLibrary: () => Navigator.of(context).maybePop(),
                ),
            ],
          );

          final controls = _RecitationControls(
            isListening: isListening,
            prepareProgress: prepareProgress,
            audioLevel: audioLevel,
            player: player,
            onStart: onStart,
            onStop: onStop,
          );

          return LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 840) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: mainContent,
                        ),
                      ),
                    ),
                    VerticalDivider(width: 1, color: scheme.outlineVariant),
                    SizedBox(
                      width: 340,
                      child: ColoredBox(
                        color: scheme.surfaceContainerLow,
                        child: controls,
                      ),
                    ),
                  ],
                );
              }
              return Column(
                children: [
                  Expanded(child: mainContent),
                  controls,
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _RecitationWelcomeState extends StatelessWidget {
  const _RecitationWelcomeState({required this.onBrowseLibrary});

  final VoidCallback onBrowseLibrary;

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
            child: Icon(Icons.mic_none, size: 32, color: scheme.primary),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.recitationEmptyTitle,
            style: theme.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              l10n.recitationEmptySubtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: onBrowseLibrary,
            icon: const Icon(Icons.menu_book_outlined),
            label: Text(l10n.browseLibrary),
          ),
        ],
      ),
    );
  }
}

class _StudySavedBanner extends StatelessWidget {
  const _StudySavedBanner({required this.summary});

  final RecitationStudySummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final semantics = MnemeSemanticColors.of(context);
    final hasMistakes = summary.mistakeChunks > 0;
    final label = hasMistakes
        ? l10n.savedWithMistakes(summary.mistakeChunks)
        : (summary.masteredChunks > 0
              ? l10n.savedMastered(summary.masteredChunks)
              : l10n.savedToStudy);
    final background = hasMistakes
        ? theme.colorScheme.errorContainer
        : semantics.successContainer;
    final foreground = hasMistakes
        ? theme.colorScheme.onErrorContainer
        : semantics.onSuccessContainer;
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

class _RecitationControls extends StatelessWidget {
  const _RecitationControls({
    required this.isListening,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.onStart,
    required this.onStop,
  });

  final bool isListening;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double> audioLevel;
  final RecordingPlayer player;
  final Future<void> Function() onStart;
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
        color: theme.colorScheme.surfaceContainerLow,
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
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: RecitationPlaybackBar(player: player),
                  );
                },
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (progress != null)
                    FloatingActionButton.large(
                      onPressed: null,
                      tooltip: prepareLabel,
                      child: const SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    )
                  else if (isListening)
                    FloatingActionButton.large(
                      onPressed: onStop,
                      tooltip: l10n.stop,
                      backgroundColor: theme.colorScheme.errorContainer,
                      foregroundColor: theme.colorScheme.onErrorContainer,
                      child: const Icon(Icons.stop),
                    )
                  else
                    FloatingActionButton.large(
                      onPressed: onStart,
                      tooltip: l10n.recite,
                      child: const Icon(Icons.mic),
                    ),
                  const SizedBox(height: 10),
                  Text(
                    prepareLabel ??
                        (isListening ? l10n.listening : l10n.recite),
                    style: theme.textTheme.labelLarge,
                    textAlign: TextAlign.center,
                  ),
                  if (isListening && progress == null) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: 180,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: ValueListenableBuilder<double>(
                          valueListenable: audioLevel,
                          builder: (context, level, _) =>
                              LinearProgressIndicator(
                                key: const ValueKey('recitation-audio-level'),
                                value: level,
                                minHeight: 6,
                              ),
                        ),
                      ),
                    ),
                  ],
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

class _FeedbackSummary extends StatelessWidget {
  const _FeedbackSummary({required this.score, required this.feedback});

  final double score;
  final List<WordFeedback> feedback;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    var correct = 0;
    var skipped = 0;
    var substituted = 0;
    var pending = 0;
    for (final word in feedback) {
      switch (word.verdict) {
        case WordVerdict.correct:
          correct++;
        case WordVerdict.wrong when word.heard != null:
          substituted++;
        case WordVerdict.wrong:
          skipped++;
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
        if (pending > 0)
          _VerdictChip(
            key: const ValueKey('tally-pending'),
            icon: Icons.more_horiz,
            label: '$pending',
            background: scheme.surfaceContainerHighest,
            foreground: scheme.onSurfaceVariant,
          ),
      ],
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
        style: TextStyle(color: foreground, fontWeight: FontWeight.w600),
      ),
    );
  }
}
