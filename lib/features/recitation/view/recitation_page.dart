import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

/// Live recitation page: microphone capture, offline transcription,
/// and word feedback against the corpus.
///
class RecitationPage extends StatefulWidget {
  /// Creates live recitation. [driver] injects a session driver;
  /// production builds one from [modelId] or the installed speech model
  /// for [language] on first build.
  const RecitationPage({this.language, this.modelId, this.driver, super.key});

  /// Active corpus language used to pick the installed speech model when
  /// [modelId] is omitted, and used by web `sherpa-onnx` to pick the
  /// matching streaming model.
  final String? language;

  /// Explicit speech model identifier override matching the installed
  /// model (e.g. flavor or test override).
  final String? modelId;

  /// Prebuilt session driver, null when the page must build its own.
  final RecitationDriver? driver;

  /// Opens live recitation.
  static Route<void> route({
    String? language,
    String? modelId,
    RecitationDriver? driver,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) =>
          RecitationPage(language: language, modelId: modelId, driver: driver),
    );
  }

  @override
  State<RecitationPage> createState() => _RecitationPageState();
}

class _RecitationPageState extends State<RecitationPage> {
  late final RecitationCubit _cubit;
  late final RecitationDriver _driver;
  String? _error;

  @override
  void initState() {
    super.initState();
    // context.read is safe in initState (no subscription); owners are
    // fixed for the page lifetime, so no didChangeDependencies tracking.
    _cubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
    );
    final modelId =
        widget.modelId ?? speechModelIdForLanguage(widget.language ?? '');
    _driver =
        widget.driver ??
        RecitationDriver(
          modelPath: resolveRecitationModelPath(
            isWeb: kIsWeb,
            language: widget.language,
            nativeModelPath: () =>
                context.read<ResourceRepository>().modelFile(modelId).path,
          ),
          vadModelPath: kIsWeb
              ? null
              : context
                    .read<ResourceRepository>()
                    .modelFile(sileroVadModelId)
                    .path,
        );
    _driver.onTranscript = _cubit.onTranscript;
    // Mid-take engine or microphone failures tear the take down inside
    // the driver; render them instead of freezing on Listening.
    _driver.onError = (error) {
      _cubit.stop();
      if (mounted) setState(() => _error = '$error');
    };
  }

  @override
  void dispose() {
    unawaited(_driver.dispose());
    unawaited(_cubit.close());
    super.dispose();
  }

  /// Starts a take; failures render instead of crashing or freezing.
  /// Unexpected driver failures (platform plugin errors, recorder
  /// faults) render like the known permission and engine cases.
  Future<void> _start() async {
    setState(() => _error = null);
    _cubit.start();
    try {
      await _driver.start();
    } on RecitationPermissionDenied {
      _cubit.stop();
      setState(() => _error = 'Microphone permission denied');
      return;
    } on TranscribeEngineException catch (e) {
      _cubit.stop();
      setState(() => _error = e.message);
      return;
    } on Object catch (e) {
      _cubit.stop();
      setState(() => _error = '$e');
      return;
    }
    if (mounted) setState(() {});
  }

  /// Stops the take, keeping the last attempt visible. A failing stop
  /// still idles the cubit and renders instead of crashing.
  Future<void> _stop() async {
    try {
      await _driver.stop();
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
    if (!mounted) return;
    _cubit.stop();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _cubit,
      child: _RecitationView(
        error: _error,
        isListening: _driver.isListening,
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
    required this.onStart,
    required this.onStop,
  });

  /// Engine or permission failure, null while healthy.
  final String? error;

  /// Whether a take is in progress.
  final bool isListening;

  /// Starts a take.
  final Future<void> Function() onStart;

  /// Stops the take.
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                      ),
                  ],
                ),
              ),
              _RecitationControls(
                isListening: isListening,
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

/// Pinned bottom microphone control bar, reachable while reading long poems.
class _RecitationControls extends StatelessWidget {
  const _RecitationControls({
    required this.isListening,
    required this.onStart,
    required this.onStop,
  });

  /// Whether a take is in progress.
  final bool isListening;

  /// Starts a take.
  final Future<void> Function() onStart;

  /// Stops the take.
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isListening)
                    FloatingActionButton(
                      onPressed: onStop,
                      backgroundColor: theme.colorScheme.errorContainer,
                      foregroundColor: theme.colorScheme.onErrorContainer,
                      child: const Icon(Icons.stop),
                    )
                  else
                    FloatingActionButton(
                      onPressed: onStart,
                      child: const Icon(Icons.mic),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    isListening ? context.l10n.listening : context.l10n.recite,
                    style: theme.textTheme.labelLarge,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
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
