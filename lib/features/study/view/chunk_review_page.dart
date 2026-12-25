import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart'
    show formatPrepareLabel, maybeReadPhonemizer;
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
/// unlearned, or due). Can be pushed full-screen or embedded inside the
/// Desktop Study detail pane.
class ChunkReviewPage extends StatefulWidget {
  const ChunkReviewPage({
    required this.chunks,
    this.initialIndex = 0,
    this.speechModelId,
    this.recitationDriver,
    this.recordingPlayer,
    this.embedded = false,
    this.onCompleted,
    this.onAuthorTap,
    this.initialDisplayMode,
    this.initialBeforeContext = 0,
    this.initialAfterContext = 0,
    this.onViewStateChanged,
    super.key,
  });

  final List<StudyChunkItem> chunks;
  final int initialIndex;
  final String? speechModelId;
  final RecitationDriver? recitationDriver;
  final RecordingPlayer? recordingPlayer;

  /// When true, renders without its own [Scaffold] AppBar so it fits inside
  /// the Desktop two-pane Study detail panel.
  final bool embedded;

  /// Called when a review completes or updates in [embedded] mode.
  final VoidCallback? onCompleted;

  /// Optional callback invoked when the learner taps an author name.
  final ValueChanged<String>? onAuthorTap;

  /// Optional restored display mode.
  final ChunkDisplayMode? initialDisplayMode;

  /// Optional restored number of context stanzas shown above the chunk.
  final int initialBeforeContext;

  /// Optional restored number of context stanzas shown below the chunk.
  final int initialAfterContext;

  /// Notifies the host (used in [embedded] mode) when display mode or context
  /// expansion changes.
  final void Function(
    ChunkDisplayMode mode,
    int beforeContext,
    int afterContext,
  )?
  onViewStateChanged;

  static Route<bool> route({
    required List<StudyChunkItem> chunks,
    int initialIndex = 0,
    String? speechModelId,
    RecitationDriver? recitationDriver,
    RecordingPlayer? recordingPlayer,
    ValueChanged<String>? onAuthorTap,
    ChunkDisplayMode? initialDisplayMode,
    int initialBeforeContext = 0,
    int initialAfterContext = 0,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ChunkReviewPage(
        chunks: chunks,
        initialIndex: initialIndex,
        speechModelId: speechModelId,
        recitationDriver: recitationDriver,
        recordingPlayer: recordingPlayer,
        onAuthorTap: onAuthorTap,
        initialDisplayMode: initialDisplayMode,
        initialBeforeContext: initialBeforeContext,
        initialAfterContext: initialAfterContext,
      ),
    );
  }

  @override
  State<ChunkReviewPage> createState() => _ChunkReviewPageState();
}

class _ChunkReviewPageState extends State<ChunkReviewPage> {
  static const _busyReason = 'chunk_review_voice';

  late List<StudyChunkItem> _chunks;
  late final RecitationCubit _recitationCubit;
  late final RecordingPlayer _player;
  WebSessionController? _webSession;
  Object? _routeToken;
  RecitationDriver? _driver;
  late int _index;
  late ChunkDisplayMode _mode;
  int _beforeContextCount = 0;
  int _afterContextCount = 0;
  bool _submitting = false;
  bool _dirty = false;
  String? _voiceError;
  RecitationStudySummary? _studySummary;
  TranscribePrepareProgress? _prepareProgress;
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0);

  SavedChunkReviewRoute get _savedRoute => SavedChunkReviewRoute(
    chunkIds: [for (final chunk in _chunks) chunk.chunkId],
    index: _index,
    displayMode: _mode.name,
    beforeContext: _beforeContextCount,
    afterContext: _afterContextCount,
  );

  void _syncSessionViewState() {
    if (widget.embedded) {
      widget.onViewStateChanged?.call(
        _mode,
        _beforeContextCount,
        _afterContextCount,
      );
      return;
    }
    final token = _routeToken;
    if (token != null) {
      _webSession?.updateRoute(token, _savedRoute);
    }
  }

  void _syncSessionBusy() {
    final busy =
        _submitting ||
        _prepareProgress != null ||
        (_driver?.isListening ?? false);
    _webSession?.setBusy(_busyReason, busy: busy);
  }

  @override
  void initState() {
    super.initState();
    _chunks = List<StudyChunkItem>.of(widget.chunks);
    _index = widget.initialIndex.clamp(0, _chunks.length - 1);
    _mode = widget.initialDisplayMode ?? _defaultMode(_chunks[_index]);
    _beforeContextCount = widget.initialBeforeContext;
    _afterContextCount = widget.initialAfterContext;
    _recitationCubit = RecitationCubit(
      poetryRepository: context.read<PoetryRepository>(),
      target: _targetFor(_chunks[_index]),
      phonemizer: maybeReadPhonemizer(context),
    );
    _player = widget.recordingPlayer ?? createRecordingPlayer();
    _webSession = maybeReadWebSession(context);
    if (!widget.embedded) {
      _routeToken = _webSession?.registerRoute(_savedRoute);
    }
  }

  @override
  void didUpdateWidget(ChunkReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.embedded &&
        (oldWidget.initialIndex != widget.initialIndex ||
            oldWidget.chunks.firstOrNull?.chunkId !=
                widget.chunks.firstOrNull?.chunkId)) {
      _chunks = List<StudyChunkItem>.of(widget.chunks);
      _index = widget.initialIndex.clamp(0, _chunks.length - 1);
      _mode = widget.initialDisplayMode ?? _defaultMode(_chunks[_index]);
      _beforeContextCount = widget.initialBeforeContext;
      _afterContextCount = widget.initialAfterContext;
      _voiceError = null;
      _studySummary = null;
      _recitationCubit.setTarget(_targetFor(_chunks[_index]));
    }
  }

  @override
  void dispose() {
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    _webSession?.setBusy(_busyReason, busy: false);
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
        _maybeReadSelectedModel(context, item.language) ??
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
              _syncSessionBusy();
            }
          }
          ..onPrepareProgress = (progress) {
            if (mounted) {
              setState(() => _prepareProgress = progress);
              _syncSessionBusy();
            }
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

  String? _maybeReadSelectedModel(BuildContext context, String language) {
    try {
      final holder = context.read<SelectedSpeechModel>();
      if (holder.byLanguage.containsKey(language)) {
        return holder.byLanguage[language];
      }
      return holder.value;
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _startVoiceCheck() async {
    if (_prepareProgress != null || (_driver?.isListening ?? false)) return;
    final l10n = context.l10n;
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
    _syncSessionBusy();
    final RecitationDriver driver;
    try {
      driver = _ensureDriver()
        ..notificationText = l10n.recitationNotificationText;
    } on Object catch (e) {
      setState(() {
        _voiceError = '$e';
        _prepareProgress = null;
      });
      _syncSessionBusy();
      return;
    }
    final item = _current;
    driver.setVocabulary(
      extractRecitationVocabulary(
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
          _voiceError = l10n.microphonePermissionDenied;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on TranscribeEngineException catch (e) {
      _recitationCubit.stop();
      if (mounted) {
        setState(() {
          _voiceError = e.message;
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    } on Object catch (e) {
      _recitationCubit.stop();
      if (mounted) {
        setState(() {
          _voiceError = '$e';
          _prepareProgress = null;
        });
        _syncSessionBusy();
      }
      return;
    }
    if (mounted) {
      setState(() => _prepareProgress = null);
      _syncSessionBusy();
    }
  }

  Future<void> _stopVoiceCheck() async {
    try {
      await _driver?.stop();
    } on Object catch (e) {
      if (mounted) _voiceError = '$e';
    }
    if (!mounted) return;
    _recitationCubit.stop();
    _syncSessionBusy();
    final recording = _driver?.lastRecording;
    if (recording != null) {
      await _player.load(recording);
    }
    if (!mounted) return;
    await _persistVoiceCheck();
    if (mounted) {
      setState(() {
        // Reveal text or mistakes automatically once a voice check completes.
        if (_mode == ChunkDisplayMode.hidden) {
          _mode = _chunks[_index].mistakes.isNotEmpty
              ? ChunkDisplayMode.mistakes
              : ChunkDisplayMode.revealed;
        }
      });
      _syncSessionViewState();
    }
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
    _syncSessionBusy();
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
      if (widget.embedded) {
        setState(() => _submitting = false);
        _syncSessionBusy();
        widget.onCompleted?.call();
        return;
      }
      if (_index + 1 < _chunks.length) {
        setState(() {
          _index++;
          _mode = _defaultMode(_chunks[_index]);
          _beforeContextCount = 0;
          _afterContextCount = 0;
          _voiceError = null;
          _studySummary = null;
          _submitting = false;
        });
        _recitationCubit.setTarget(_targetFor(_chunks[_index]));
        _syncSessionBusy();
        _syncSessionViewState();
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted) {
        setState(() => _submitting = false);
        _syncSessionBusy();
      }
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

  void _openFullPoem() {
    unawaited(_player.pause());
    final item = _current;
    Navigator.of(context).push(
      ReaderPage.route(
        poemId: item.poemId,
        poemKey: item.poemKey,
        language: item.language,
        onAuthorTap: widget.onAuthorTap,
      ),
    );
  }

  Future<void> _handleAuthorTap(String authorName) async {
    unawaited(_player.pause());
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
    }
    if (!mounted) return;
    final callback = widget.onAuthorTap;
    if (callback != null) {
      callback(authorName);
      return;
    }
    await Navigator.of(context).push(
      AuthorPage.route(
        authorName: authorName,
        activeLanguages: [_current.language],
        speechModelId: widget.speechModelId,
      ),
    );
  }

  Widget _buildOverflowMenu(BuildContext context) {
    final l10n = context.l10n;
    final errorColor = Theme.of(context).colorScheme.error;
    return PopupMenuButton<String>(
      key: const ValueKey('chunk-review-overflow-menu'),
      tooltip: l10n.moreOptions,
      onSelected: (value) {
        if (value == 'remove_chunk') {
          _confirmRemove(entirePoem: false).ignore();
        } else if (value == 'remove_poem') {
          _confirmRemove(entirePoem: true).ignore();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'remove_chunk',
          child: Row(
            children: [
              Icon(Icons.delete_outline, color: errorColor),
              const SizedBox(width: 12),
              Flexible(child: Text(l10n.removeChunkFromStudy)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'remove_poem',
          child: Row(
            children: [
              Icon(Icons.bookmark_remove_outlined, color: errorColor),
              const SizedBox(width: 12),
              Flexible(child: Text(l10n.removePoemFromStudy)),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _confirmRemove({required bool entirePoem}) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          entirePoem
              ? l10n.removeFromStudyTitle
              : l10n.removeChunkFromStudyTitle,
        ),
        content: Text(
          entirePoem ? l10n.removeFromStudyBody : l10n.removeChunkFromStudyBody,
        ),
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
    if (confirmed != true || !mounted) return;
    final study = context.read<StudyRepository>();
    final item = _current;
    unawaited(_player.pause());
    if (_driver?.isListening ?? false) {
      try {
        await _driver?.stop();
      } on Object catch (_) {}
      _recitationCubit.stop();
    }
    if (entirePoem) {
      await study.removePoemFromStudy(item.poemKey);
    } else {
      await study.removeChunkFromStudy(item.chunkId);
    }
    _dirty = true;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          entirePoem ? l10n.removedFromStudy : l10n.removedChunkFromStudy,
        ),
      ),
    );
    if (widget.embedded) {
      widget.onCompleted?.call();
      return;
    }
    final remaining = _chunks
        .where(
          (chunk) => entirePoem
              ? chunk.poemKey != item.poemKey
              : chunk.chunkId != item.chunkId,
        )
        .toList();
    if (remaining.isEmpty) {
      Navigator.of(context).pop(true);
      return;
    }
    final nextIndex = _index >= remaining.length
        ? remaining.length - 1
        : _index;
    setState(() {
      _chunks = remaining;
      _index = nextIndex;
      _mode = _defaultMode(_chunks[_index]);
      _beforeContextCount = 0;
      _afterContextCount = 0;
      _voiceError = null;
      _studySummary = null;
    });
    _recitationCubit.setTarget(_targetFor(_chunks[_index]));
    _syncSessionViewState();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final l10n = context.l10n;
    final item = _current;
    final normalizedPoem = normalizeRecitationText(item.poemBody);
    final chunkText = extractChunkText(
      normalizedPoem,
      startToken: item.startToken,
      endToken: item.endToken,
    );
    final normalizedChunk = normalizeRecitationText(chunkText);
    final contextWindow = extractChunkContext(
      normalizedPoem,
      startToken: item.startToken,
      endToken: item.endToken,
      beforeCount: _beforeContextCount,
      afterCount: _afterContextCount,
    );
    final hasMistakes = item.mistakes.isNotEmpty;
    final isListening = _driver?.isListening ?? false;
    final summary = _studySummary;

    final content = BlocBuilder<RecitationCubit, RecitationState>(
      bloc: _recitationCubit,
      builder: (context, recitationState) {
        final error = _voiceError ?? recitationState.error?.toString();
        return Column(
          children: [
            if (widget.embedded)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.chunkReviewTitle(_index + 1, _chunks.length),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('chunk-open-full-poem'),
                      tooltip: l10n.openFullPoem,
                      onPressed: _openFullPoem,
                      icon: const Icon(Icons.menu_book_outlined),
                    ),
                    _buildOverflowMenu(context),
                  ],
                ),
              ),
            if (_chunks.length > 1)
              LinearProgressIndicator(value: (_index + 1) / _chunks.length),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            item.poemTitle,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (item.authorNames.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            AuthorLinks(
                              authorNames: item.authorNames,
                              onAuthorTap: (author) =>
                                  unawaited(_handleAuthorTap(author)),
                              style: theme.textTheme.titleMedium,
                              keyPrefix: 'chunk-author-link',
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Chip(
                                visualDensity: VisualDensity.compact,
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
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: scheme.errorContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: scheme.onErrorContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(
                                    '${l10n.mistakesCount(
                                      item.wrongWordsCount,
                                    )} · ${(item.lastScore * 100).round()}%',
                                  ),
                                )
                              else if (item.status ==
                                  StudyChunkStatus.unlearned)
                                Chip(
                                  key: const ValueKey('chunk-unlearned-badge'),
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: scheme.secondaryContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: scheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(l10n.studyTabUnlearned),
                                )
                              else
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: semantics.successContainer,
                                  side: BorderSide.none,
                                  labelStyle: TextStyle(
                                    color: semantics.onSuccessContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  label: Text(l10n.studyTabDue),
                                ),
                            ],
                          ),
                          if (error != null) ...[
                            const SizedBox(height: 12),
                            Text(
                              error,
                              key: const ValueKey('chunk-voice-error'),
                              style: TextStyle(color: scheme.error),
                            ),
                          ],
                          if (summary != null) ...[
                            const SizedBox(height: 12),
                            _ChunkSavedBanner(summary: summary),
                          ],
                          const SizedBox(height: 16),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final useChips =
                                  constraints.maxWidth < 380 ||
                                  MediaQuery.textScalerOf(context).scale(14) >=
                                      19;
                              if (useChips) {
                                return Wrap(
                                  key: const ValueKey('chunk-display-mode'),
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    ChoiceChip(
                                      showCheckmark: false,
                                      avatar: const Icon(
                                        Icons.visibility_off_outlined,
                                        size: 18,
                                      ),
                                      label: Text(l10n.hideText),
                                      selected:
                                          _mode == ChunkDisplayMode.hidden,
                                      onSelected: (_) => setState(
                                        () => _mode = ChunkDisplayMode.hidden,
                                      ),
                                    ),
                                    if (hasMistakes)
                                      ChoiceChip(
                                        showCheckmark: false,
                                        avatar: const Icon(
                                          Icons.error_outline,
                                          size: 18,
                                        ),
                                        label: Text(l10n.showMistakes),
                                        selected:
                                            _mode == ChunkDisplayMode.mistakes,
                                        onSelected: (_) => setState(
                                          () =>
                                              _mode = ChunkDisplayMode.mistakes,
                                        ),
                                      ),
                                    ChoiceChip(
                                      showCheckmark: false,
                                      avatar: const Icon(
                                        Icons.visibility_outlined,
                                        size: 18,
                                      ),
                                      label: Text(l10n.showText),
                                      selected:
                                          _mode == ChunkDisplayMode.revealed,
                                      onSelected: (_) => setState(
                                        () => _mode = ChunkDisplayMode.revealed,
                                      ),
                                    ),
                                  ],
                                );
                              }
                              return SegmentedButton<ChunkDisplayMode>(
                                key: const ValueKey('chunk-display-mode'),
                                showSelectedIcon: false,
                                style: const ButtonStyle(
                                  padding: WidgetStatePropertyAll<EdgeInsets>(
                                    EdgeInsets.symmetric(horizontal: 8),
                                  ),
                                ),
                                segments: [
                                  ButtonSegment<ChunkDisplayMode>(
                                    value: ChunkDisplayMode.hidden,
                                    label: Text(
                                      l10n.hideText,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    icon: const Icon(
                                      Icons.visibility_off_outlined,
                                    ),
                                  ),
                                  if (hasMistakes)
                                    ButtonSegment<ChunkDisplayMode>(
                                      value: ChunkDisplayMode.mistakes,
                                      label: Text(
                                        l10n.showMistakes,
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      icon: const Icon(Icons.error_outline),
                                    ),
                                  ButtonSegment<ChunkDisplayMode>(
                                    value: ChunkDisplayMode.revealed,
                                    label: Text(
                                      l10n.showText,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    icon: const Icon(Icons.visibility_outlined),
                                  ),
                                ],
                                selected: {_mode},
                                onSelectionChanged: (selection) {
                                  setState(() => _mode = selection.first);
                                  _syncSessionViewState();
                                },
                              );
                            },
                          ),
                          const SizedBox(height: 20),
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (contextWindow.totalBefore > 0) ...[
                                  _ChunkContextControlBar(
                                    isBefore: true,
                                    isExpanded: _beforeContextCount > 0,
                                    hasMore: contextWindow.hasMoreBefore,
                                    onExpand: () {
                                      setState(() => _beforeContextCount++);
                                      _syncSessionViewState();
                                    },
                                    onHide: () {
                                      setState(() => _beforeContextCount = 0);
                                      _syncSessionViewState();
                                    },
                                  ),
                                  if (contextWindow.beforeStanzas.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        4,
                                        20,
                                        16,
                                      ),
                                      child: Text(
                                        contextWindow.beforeStanzas.join(
                                          '\n\n',
                                        ),
                                        key: const ValueKey(
                                          'chunk-context-before-text',
                                        ),
                                        style:
                                            MnemeTypography.poemStyle(
                                              context,
                                            ).copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  Divider(
                                    height: 1,
                                    color: scheme.outlineVariant,
                                  ),
                                ],
                                Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: _ChunkContentBody(
                                    mode: _mode,
                                    isListening: isListening,
                                    chunkText: chunkText,
                                    normalizedChunk: normalizedChunk,
                                    item: item,
                                    hypothesis: recitationState.hypothesis,
                                    liveFeedback:
                                        recitationState.located == null
                                        ? null
                                        : _localFeedback(
                                            recitationState.feedback,
                                            item.startToken,
                                          ),
                                  ),
                                ),
                                if (contextWindow.totalAfter > 0) ...[
                                  Divider(
                                    height: 1,
                                    color: scheme.outlineVariant,
                                  ),
                                  if (contextWindow.afterStanzas.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        16,
                                        20,
                                        4,
                                      ),
                                      child: Text(
                                        contextWindow.afterStanzas.join('\n\n'),
                                        key: const ValueKey(
                                          'chunk-context-after-text',
                                        ),
                                        style:
                                            MnemeTypography.poemStyle(
                                              context,
                                            ).copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  _ChunkContextControlBar(
                                    isBefore: false,
                                    isExpanded: _afterContextCount > 0,
                                    hasMore: contextWindow.hasMoreAfter,
                                    onExpand: () {
                                      setState(() => _afterContextCount++);
                                      _syncSessionViewState();
                                    },
                                    onHide: () {
                                      setState(() => _afterContextCount = 0);
                                      _syncSessionViewState();
                                    },
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (_mode == ChunkDisplayMode.mistakes ||
                              (isListening &&
                                  recitationState.located != null)) ...[
                            const SizedBox(height: 8),
                            Text(
                              l10n.studyLegend,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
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
                                    backgroundColor: scheme.errorContainer,
                                    foregroundColor: scheme.onErrorContainer,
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
                                          key: const ValueKey(
                                            'chunk-audio-level',
                                          ),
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
                  ),
                ],
              ),
            ),
            FsrsGradeBar(enabled: !_submitting, onGrade: _grade),
          ],
        );
      },
    );

    if (widget.embedded) return content;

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
            IconButton(
              key: const ValueKey('chunk-open-full-poem'),
              tooltip: l10n.openFullPoem,
              onPressed: _openFullPoem,
              icon: const Icon(Icons.menu_book_outlined),
            ),
            _buildOverflowMenu(context),
          ],
        ),
        body: content,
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
    final bodyStyle = MnemeTypography.poemStyle(context);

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

class _ChunkContextControlBar extends StatelessWidget {
  const _ChunkContextControlBar({
    required this.isBefore,
    required this.isExpanded,
    required this.hasMore,
    required this.onExpand,
    required this.onHide,
  });

  final bool isBefore;
  final bool isExpanded;
  final bool hasMore;
  final VoidCallback onExpand;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: mutedColor,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    );

    final expandKey = ValueKey(
      isBefore ? 'chunk-context-before-expand' : 'chunk-context-after-expand',
    );
    final hideKey = ValueKey(
      isBefore ? 'chunk-context-before-hide' : 'chunk-context-after-hide',
    );
    final boundaryKey = ValueKey(
      isBefore ? 'chunk-context-start-label' : 'chunk-context-end-label',
    );

    final Widget leading;
    if (!isExpanded || hasMore) {
      final label = isBefore
          ? (isExpanded ? l10n.contextShowEarlier : l10n.contextShowPrevious)
          : (isExpanded ? l10n.contextShowMore : l10n.contextShowNext);
      leading = TextButton.icon(
        key: expandKey,
        style: buttonStyle,
        onPressed: onExpand,
        icon: Icon(
          isBefore ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          size: 18,
        ),
        label: Text(label),
      );
    } else {
      leading = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text(
          isBefore ? l10n.contextStartOfPoem : l10n.contextEndOfPoem,
          key: boundaryKey,
          style: theme.textTheme.labelMedium?.copyWith(color: mutedColor),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          leading,
          if (isExpanded)
            TextButton(
              key: hideKey,
              style: buttonStyle,
              onPressed: onHide,
              child: Text(l10n.contextHide),
            ),
        ],
      ),
    );
  }
}
