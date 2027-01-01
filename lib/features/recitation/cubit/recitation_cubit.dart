import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';

/// Minimum correctly matched words required to auto-escalate voice search
/// into recitation checking.
///
/// Matches [minLocatedWords] so escalation happens as soon as a poem is
/// confidently located, while the user is still reciting (before a pause
/// could auto-stop the search session).
const int voiceSearchAutoEscalateMinWords = minLocatedWords;

/// Returns `true` when [state] represents a confident recitation match that
/// should automatically escalate from voice search into `RecitationPage`.
bool shouldAutoEscalateRecitation(RecitationState state) {
  if (state.located == null || state.score < minLocatedScore) return false;
  final matchedWords = state.feedback
      .where((word) => word.verdict == WordVerdict.correct)
      .length;
  return matchedWords >= voiceSearchAutoEscalateMinWords;
}

/// Phases of a recitation attempt.
enum RecitationPhase {
  /// No recitation in progress; transcripts are ignored.
  idle,

  /// Accepting transcripts and reporting word feedback.
  listening,
}

/// The located poem position. Token bounds index the normalized poem, so the
/// UI can highlight source words through their stored offsets.
class LocatedPassage {
  const LocatedPassage({
    required this.poemId,
    required this.poemTitle,
    required this.normalizedText,
    required this.startToken,
    required this.endToken,
    this.poemKey = '',
    this.poemAuthorNames = '',
    this.language = '',
  });

  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
  final String language;
  final NormalizedText normalizedText;
  final int startToken;
  final int endToken;
}

/// Optional target poem or chunk for focused recitation practice.
///
/// When supplied to [RecitationCubit], transcripts align directly against
/// `[startToken, endToken)` (or the whole poem when bounds are omitted)
/// instead of searching the corpus via FTS.
class RecitationTarget {
  const RecitationTarget({
    required this.poemId,
    required this.poemKey,
    required this.poemTitle,
    required this.poemBody,
    this.poemAuthorNames = '',
    this.language = '',
    this.startToken,
    this.endToken,
  });

  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
  final String language;
  final String poemBody;
  final int? startToken;
  final int? endToken;
}

/// A completed poem recitation retained during a continuous free session.
class CompletedRecitation {
  const CompletedRecitation({
    required this.passage,
    required this.feedback,
    required this.extraWords,
    required this.score,
  });

  final LocatedPassage passage;
  final List<WordFeedback> feedback;
  final int extraWords;
  final double score;
}

/// Typed recitation state.
class RecitationState {
  const RecitationState({
    required this.phase,
    this.hypothesis = '',
    this.located,
    this.feedback = const [],
    this.extraWords = 0,
    this.score = 0,
    this.error,
    this.completed = const [],
    this.trailingAfterEnd = false,
  });

  const RecitationState.initial() : this(phase: RecitationPhase.idle);

  final RecitationPhase phase;

  /// The latest transcript text, as produced by the recognizer.
  final String hypothesis;

  /// The identified poem position, null while unlocated or uncertain.
  final LocatedPassage? located;

  /// Per-word feedback over the located window, in poem-token order.
  final List<WordFeedback> feedback;

  /// Hypothesis words matching no expected word (repetitions, restarts).
  final int extraWords;

  /// Match precision of the located window, zero while unlocated.
  final double score;

  /// The last retrieval failure, if any. Location and hypothesis are kept.
  final Object? error;

  /// Previously completed poems in the current continuous free session.
  final List<CompletedRecitation> completed;

  /// Whether unmatched words have started arriving after the end of [located].
  final bool trailingAfterEnd;

  RecitationState copyWith({
    RecitationPhase? phase,
    String? hypothesis,
    LocatedPassage? located,
    bool clearLocated = false,
    List<WordFeedback>? feedback,
    int? extraWords,
    double? score,
    Object? error,
    List<CompletedRecitation>? completed,
    bool? trailingAfterEnd,
  }) {
    return RecitationState(
      phase: phase ?? this.phase,
      hypothesis: hypothesis ?? this.hypothesis,
      located: clearLocated ? null : (located ?? this.located),
      feedback: feedback ?? this.feedback,
      extraWords: extraWords ?? this.extraWords,
      score: score ?? this.score,
      error: error,
      completed: completed ?? this.completed,
      trailingAfterEnd: trailingAfterEnd ?? this.trailingAfterEnd,
    );
  }
}

/// Optional callback invoked to verify disputed word spans against cached
/// acoustic encoder frames.
typedef AcousticSpanRescorer = Future<AcousticRescoreResult?> Function({
  required int t0Ms,
  required int t1Ms,
  required String leftContext,
  required String expectedSpan,
  required String rightContext,
  String? heardSpan,
  double ilmWeight,
});

/// Callback that re-decodes a disputed span locally using cached encoder
/// frames and returns the trimmed transcript, or `null` when unavailable.
typedef AcousticSpanRedecoder = Future<String?> Function({
  required int t0Ms,
  required int t1Ms,
  required String leftContext,
  required String expectedSpan,
  required String rightContext,
  int beamSize,
});

/// Scores live transcripts against the corpus and reports word feedback.
///
/// The cubit never invents transcript words: [onTranscript] takes recognizer
/// output, retrieves candidate passages with FTS, and aligns the hypothesis
/// against the best candidate window. A null [RecitationState.located] is an
/// honest uncertainty signal, not a failure.
class RecitationCubit extends Cubit<RecitationState> {
  RecitationCubit({
    required this._poetryRepository,
    this._target,
    this._phonemizer,
    this._numberNormalizer,
    this.autoDownloadGuard,
    this.onCellularAutoDownloadBlocked,
    this.rescoreSpan,
    this.redecodeSpan,
    String? languageFilter,
    String? preferredAuthor,
  }) : _languageFilter = (languageFilter == null || languageFilter.isEmpty)
           ? null
           : languageFilter,
       _normalizedPreferredAuthor =
           (preferredAuthor == null || preferredAuthor.trim().isEmpty)
           ? null
           : normalizeForSearch(preferredAuthor.trim()),
       super(const RecitationState.initial()) {
    _downloadSub = _poetryRepository.onPoemsDownloaded.listen(
      _onPoemsDownloaded,
    );
  }

  static const _midPoemSwitchMinWords = 4;
  static const _midPoemSwitchMinScore = 0.6;
  static const _maxProbeTokens = 12;
  static const _anchorSize = 4;
  static const _anchorDriftOffsets = [0, -1, 1, -2, 2, -3, 3, -4, 4];
  static const _passagePrefetchRankRatio = 1.4;
  static const _passagePrefetchMinScore = 2.0;
  static const _redecodeBeamSize = 4;
  static const _rescoreIlmWeight = 0.2;
  static const _rescoreDeltaThreshold = 0.0;
  static const _rescoreMinTokenLogpThreshold = -2.5;

  final PoetryRepository _poetryRepository;
  RecitationTarget? _target;
  final Phonemizer? _phonemizer;
  final NumberNormalizer? _numberNormalizer;
  final AutoDownloadGuard? autoDownloadGuard;
  final void Function(VoidCallback onAllowAlways)?
  onCellularAutoDownloadBlocked;
  final AcousticSpanRescorer? rescoreSpan;
  AcousticSpanRedecoder? redecodeSpan;
  String? _languageFilter;
  final String? _normalizedPreferredAuthor;

  final Map<String, bool> _rescoreCache = <String, bool>{};

  /// Updates the corpus language filter used by FTS candidate retrieval.
  void setLanguageFilter(String? languageFilter) {
    _languageFilter = (languageFilter == null || languageFilter.isEmpty)
        ? null
        : languageFilter;
  }

  /// Monotonic id of the latest listening attempt. Retrieval is async, so
  /// a newer transcript (or [stop]/[start]) must invalidate results that
  /// are still in flight; stale results are discarded, never emitted.
  int _attempt = 0;

  /// Monotonic id of the current listening session (incremented on [start] and
  /// [stop] so in-flight passage prefetches survive new words in the same
  /// session).
  int _sessionId = 0;

  /// Whether a candidate-passage lookup is currently running.
  bool _lookupInFlight = false;

  /// Latest transcript queued while a lookup is in flight.
  String? _pendingText;

  /// Token timestamps paired with [_pendingText].
  List<TimedToken>? _pendingTokens;

  /// Finality flag paired with [_pendingText].
  bool _pendingIsFinal = false;

  void _clearPending() {
    _pendingText = null;
    _pendingTokens = null;
    _pendingIsFinal = false;
  }

  /// Latest transcript received while listening (used to re-align after a
  /// speculative shard download completes).
  String _latestTranscript = '';

  /// Poem keys already prefetched (or attempted) during this session.
  final Set<String> _prefetchedPoemKeys = <String>{};

  /// Completes when the active lookup loop settles.
  Completer<void>? _lookupIdle;

  /// Subscription watching shard/body downloads started outside this cubit.
  StreamSubscription<Set<String>>? _downloadSub;

  /// Undownloaded candidate poem keys from the last unlocated FTS lookup.
  Set<String> _undownloadedCandidateKeys = const <String>{};

  /// True while this cubit itself is executing a speculative shard prefetch.
  bool _prefetchInFlight = false;

  /// Normalized poem bodies by stable poem key (or id fallback), kept for the
  /// session.
  final _normalizedBodies = <String, NormalizedText>{};

  NormalizedText _normalizedFor(int poemId, String poemKey, String body) {
    final key = poemKey.isNotEmpty ? poemKey : '$poemId';
    final cached = _normalizedBodies[key];
    if (cached != null && cached.original == body) return cached;
    final fresh = normalizeRecitationText(body);
    _normalizedBodies[key] = fresh;
    return fresh;
  }

  /// Start token index in the cumulative transcript for the current poem.
  int _segmentStart = 0;

  /// Up to 4 tokens immediately before [_segmentStart] for drift recovery.
  List<String> _segmentPrefixAnchor = const [];

  /// Up to 4 tokens starting at [_segmentStart] for drift recovery.
  List<String> _segmentStartAnchor = const [];

  /// Token keys from the latest full transcript seen in free mode.
  List<String> _lastFullKeys = const [];

  void _resetCursor() {
    _segmentStart = 0;
    _segmentPrefixAnchor = const [];
    _segmentStartAnchor = const [];
    _lastFullKeys = const [];
    _rescoreCache.clear();
  }

  /// Updates the focused practice target and resets the cubit to idle.
  void setTarget(RecitationTarget target) {
    _attempt++;
    _clearPending();
    _resetCursor();
    _target = target;
    emit(const RecitationState.initial());
  }

  /// Starts accepting transcripts, clearing any previous attempt.
  void start() {
    _attempt++;
    _sessionId++;
    _clearPending();
    _undownloadedCandidateKeys = const <String>{};
    _resetCursor();
    emit(const RecitationState(phase: RecitationPhase.listening));
  }

  /// Stops accepting transcripts, keeping the last attempt visible.
  /// In-flight retrievals are invalidated along with the phase change.
  void stop() {
    _attempt++;
    _sessionId++;
    _clearPending();
    _undownloadedCandidateKeys = const <String>{};
    emit(state.copyWith(phase: RecitationPhase.idle));
  }

  /// Cancels the active take, clearing location, feedback, and hypothesis
  /// while preserving any previously completed poems in the session.
  void cancelCurrentAttempt() {
    _attempt++;
    _sessionId++;
    _clearPending();
    _undownloadedCandidateKeys = const <String>{};
    _resetCursor();
    emit(
      RecitationState(
        phase: RecitationPhase.idle,
        completed: state.completed,
      ),
    );
  }

  /// Commits the currently located poem and prepares for the next poem
  /// without stopping the recording.
  CompletedRecitation? nextPoem() {
    final located = state.located;
    if (isClosed ||
        state.phase != RecitationPhase.listening ||
        _target != null ||
        located == null) {
      return null;
    }
    _attempt++;
    _clearPending();
    final committed = CompletedRecitation(
      passage: located,
      feedback: state.feedback,
      extraWords: state.extraWords,
      score: state.score,
    );
    _segmentStart = _lastFullKeys.length;
    _segmentPrefixAnchor = _sliceAnchor(
      _lastFullKeys,
      _segmentStart - _anchorSize,
      _segmentStart,
    );
    _segmentStartAnchor = const [];
    emit(
      state.copyWith(
        hypothesis: '',
        clearLocated: true,
        feedback: const [],
        extraWords: 0,
        score: 0,
        trailingAfterEnd: false,
        completed: List.unmodifiable([...state.completed, committed]),
      ),
    );
    return committed;
  }

  /// Scores one recognizer transcript, interim or final.
  Future<void> onTranscript(
    String text, {
    List<TimedToken>? tokens,
    bool isFinal = false,
  }) async {
    if (isClosed || state.phase != RecitationPhase.listening) return;
    _latestTranscript = text;

    final fullNormalized = normalizeRecitationText(text);
    final fullKeys = [for (final token in fullNormalized.tokens) token.key];

    final target = _target;
    if (target != null) {
      if (fullKeys.isEmpty) {
        _attempt++;
        _clearPending();
        emit(
          state.copyWith(
            hypothesis: text,
            clearLocated: true,
            feedback: const [],
            extraWords: 0,
            score: 0,
            trailingAfterEnd: false,
          ),
        );
        return;
      }
      final attempt = ++_attempt;
      _clearPending();
      final normalized = _normalizedFor(
        target.poemId,
        target.poemKey,
        target.poemBody,
      );
      final start = (target.startToken ?? 0).clamp(0, normalized.tokens.length);
      final end = (target.endToken ?? normalized.tokens.length).clamp(
        start,
        normalized.tokens.length,
      );
      final expectedKeys = [
        for (var i = start; i < end; i++) normalized.tokens[i].key,
      ];
      final lang = target.language.isNotEmpty
          ? target.language
          : _languageFilter;
      final toLoad = _unloadedNumberLanguages(
        hypothesisKeys: fullKeys,
        expectedKeys: expectedKeys,
        language: lang,
      );
      if (toLoad.isNotEmpty &&
          !await _ensureNumberLanguagesLoaded(toLoad, attempt)) {
        return;
      }
      final located = _alignTarget(target, fullKeys);
      emit(
        state.copyWith(
          hypothesis: text,
          located: located.passage,
          feedback: located.feedback,
          extraWords: located.extraWords,
          score: located.score,
          trailingAfterEnd: false,
        ),
      );
      await _maybeVerifyDisputedSpans(
        located: located,
        fullNormalized: fullNormalized,
        segStart: 0,
        hypothesisKeys: fullKeys,
        displayHypothesis: text,
        tokens: tokens,
        isFinal: isFinal,
        attempt: attempt,
        trailingAfterEnd: false,
      );
      return;
    }

    _lastFullKeys = fullKeys;
    final segStart = _resolveSegmentStart(fullKeys);
    final activeKeys = segStart == 0 ? fullKeys : fullKeys.sublist(segStart);
    final activeText = _activeHypothesisText(fullNormalized, segStart);

    if (activeKeys.isEmpty) {
      _attempt++;
      _clearPending();
      emit(
        state.copyWith(
          hypothesis: activeText,
          clearLocated: true,
          feedback: const [],
          extraWords: 0,
          score: 0,
          trailingAfterEnd: false,
        ),
      );
      return;
    }

    if (activeKeys.length < 2) {
      _attempt++;
      _clearPending();
      emit(
        state.copyWith(
          hypothesis: activeText,
          clearLocated: true,
          feedback: const [],
          extraWords: 0,
          score: 0,
          trailingAfterEnd: false,
        ),
      );
      return;
    }

    if (_lookupInFlight) {
      _pendingText = text;
      _pendingTokens = tokens;
      _pendingIsFinal = isFinal;
      emit(state.copyWith(hypothesis: activeText));
      await _lookupIdle?.future;
      return;
    }

    final currentLocated = state.located;
    if (currentLocated != null) {
      final toLoad = _unloadedNumberLanguagesForPassage(
        currentLocated,
        activeKeys,
      );
      if (toLoad.isNotEmpty) {
        final attempt = ++_attempt;
        if (!await _ensureNumberLanguagesLoaded(toLoad, attempt)) return;
      }
      final extended = _tryExtendLocated(currentLocated, activeKeys);
      if (extended != null) {
        final tailStart = extended.lastMatchedHypIndex + 1;
        final tailLength = activeKeys.length - tailStart;
        final nearEnd = _isNearPoemEnd(extended);
        final probeThreshold = nearEnd
            ? minLocatedWords
            : _midPoemSwitchMinWords;
        if (tailLength < probeThreshold) {
          final attempt = ++_attempt;
          _clearPending();
          emit(
            state.copyWith(
              hypothesis: activeText,
              located: extended.passage,
              feedback: extended.feedback,
              extraWords: extended.extraWords,
              score: extended.score,
              trailingAfterEnd: nearEnd && tailLength > 0,
            ),
          );
          await _maybeVerifyDisputedSpans(
            located: extended,
            fullNormalized: fullNormalized,
            segStart: segStart,
            hypothesisKeys: activeKeys,
            displayHypothesis: activeText,
            tokens: tokens,
            isFinal: isFinal,
            attempt: attempt,
            trailingAfterEnd: nearEnd && tailLength > 0,
          );
          return;
        }
      }
    }

    await _runLookupLoop(text, tokens: tokens, isFinal: isFinal);
  }

  Future<void> _runLookupLoop(
    String initialText, {
    List<TimedToken>? tokens,
    bool isFinal = false,
  }) async {
    _lookupInFlight = true;
    final idle = Completer<void>();
    _lookupIdle = idle;
    var currentText = initialText;
    var currentTokens = tokens;
    var currentIsFinal = isFinal;
    try {
      while (!isClosed && state.phase == RecitationPhase.listening) {
        final attempt = ++_attempt;
        final fullNormalized = normalizeRecitationText(currentText);
        final fullKeys = [for (final token in fullNormalized.tokens) token.key];
        _lastFullKeys = fullKeys;
        final segStart = _resolveSegmentStart(fullKeys);
        final activeKeys = segStart == 0
            ? fullKeys
            : fullKeys.sublist(segStart);
        final activeText = _activeHypothesisText(fullNormalized, segStart);

        if (activeKeys.length < 2) {
          emit(
            state.copyWith(
              hypothesis: activeText,
              clearLocated: true,
              feedback: const [],
              extraWords: 0,
              score: 0,
              trailingAfterEnd: false,
            ),
          );
          break;
        }

        final currentLocated = state.located;
        if (currentLocated != null) {
          final toLoad = _unloadedNumberLanguagesForPassage(
            currentLocated,
            activeKeys,
          );
          if (toLoad.isNotEmpty &&
              !await _ensureNumberLanguagesLoaded(toLoad, attempt)) {
            break;
          }
          final prefixMatch =
              _tryExtendLocated(currentLocated, activeKeys) ??
              _matchPrefixOfLocated(currentLocated, activeKeys);
          if (prefixMatch != null) {
            final tailStart = prefixMatch.lastMatchedHypIndex + 1;
            final tailKeys = activeKeys.sublist(tailStart);
            final nearEnd = _isNearPoemEnd(prefixMatch);
            final probeThreshold = nearEnd
                ? minLocatedWords
                : _midPoemSwitchMinWords;
            if (tailKeys.length < probeThreshold) {
              emit(
                state.copyWith(
                  hypothesis: activeText,
                  located: prefixMatch.passage,
                  feedback: prefixMatch.feedback,
                  extraWords: prefixMatch.extraWords,
                  score: prefixMatch.score,
                  trailingAfterEnd: nearEnd && tailKeys.isNotEmpty,
                ),
              );
              await _maybeVerifyDisputedSpans(
                located: prefixMatch,
                fullNormalized: fullNormalized,
                segStart: segStart,
                hypothesisKeys: activeKeys,
                displayHypothesis: activeText,
                tokens: currentTokens,
                isFinal: currentIsFinal,
                attempt: attempt,
                trailingAfterEnd: nearEnd && tailKeys.isNotEmpty,
              );
              break;
            }

            final probeWindows = tailKeys.length > _maxProbeTokens
                ? [
                    (
                      offset: tailStart,
                      keys: tailKeys.sublist(0, _maxProbeTokens),
                    ),
                    (
                      offset: tailStart + tailKeys.length - _maxProbeTokens,
                      keys: tailKeys.sublist(tailKeys.length - _maxProbeTokens),
                    ),
                  ]
                : [(offset: tailStart, keys: tailKeys)];
            var reprocessCurrent = false;
            var transitioned = false;
            var valid = true;
            try {
              for (final window in probeWindows) {
                final candidates = await _poetryRepository
                    .findCandidatePassages(
                      window.keys,
                      language: _languageFilter,
                    );
                if (isClosed ||
                    attempt != _attempt ||
                    state.phase != RecitationPhase.listening) {
                  valid = false;
                  break;
                }
                final toLoad = _unloadedNumberLanguagesForCandidates(
                  candidates,
                  window.keys,
                );
                if (toLoad.isNotEmpty &&
                    !await _ensureNumberLanguagesLoaded(toLoad, attempt)) {
                  valid = false;
                  break;
                }
                final next = _locateBest(candidates, window.keys);
                if (_shouldTransition(
                  current: currentLocated,
                  next: next,
                  nearEnd: nearEnd,
                )) {
                  transitioned = true;
                  reprocessCurrent = _commitTransition(
                    currentLocated: currentLocated,
                    next: next!,
                    fullNormalized: fullNormalized,
                    fullKeys: fullKeys,
                    segStart: segStart,
                    activeKeys: activeKeys,
                    tailStart: tailStart,
                    probeOffset: window.offset,
                  );
                  break;
                }
              }
              if (valid && !transitioned) {
                final displayHypothesis = _displayHypothesis(
                  fullNormalized,
                  segStart,
                );
                emit(
                  state.copyWith(
                    hypothesis: displayHypothesis,
                    located: prefixMatch.passage,
                    feedback: prefixMatch.feedback,
                    extraWords: prefixMatch.extraWords,
                    score: prefixMatch.score,
                    trailingAfterEnd: nearEnd && tailKeys.isNotEmpty,
                  ),
                );
                await _maybeVerifyDisputedSpans(
                  located: prefixMatch,
                  fullNormalized: fullNormalized,
                  segStart: segStart,
                  hypothesisKeys: activeKeys,
                  displayHypothesis: displayHypothesis,
                  tokens: currentTokens,
                  isFinal: currentIsFinal,
                  attempt: attempt,
                  trailingAfterEnd: nearEnd && tailKeys.isNotEmpty,
                );
              }
            } on Object catch (error) {
              if (!isClosed &&
                  attempt == _attempt &&
                  state.phase == RecitationPhase.listening) {
                emit(state.copyWith(hypothesis: activeText, error: error));
              }
            }
            if (reprocessCurrent) continue;
            final nextText = _pendingText;
            if (nextText == null) break;
            currentText = nextText;
            currentTokens = _pendingTokens;
            currentIsFinal = _pendingIsFinal;
            _clearPending();
            continue;
          }
        }

        try {
          final candidates = await _poetryRepository.findCandidatePassages(
            activeKeys,
            language: _languageFilter,
          );
          if (!isClosed &&
              attempt == _attempt &&
              state.phase == RecitationPhase.listening) {
            final toLoad = _unloadedNumberLanguagesForCandidates(
              candidates,
              activeKeys,
            );
            if (toLoad.isNotEmpty &&
                !await _ensureNumberLanguagesLoaded(toLoad, attempt)) {
              break;
            }
            final located = _locateBest(candidates, activeKeys);
            final displayHypothesis = _displayHypothesis(
              fullNormalized,
              segStart,
            );
            if (located == null) {
              _undownloadedCandidateKeys = {
                for (final c in candidates)
                  if (!c.bodyDownloaded && c.poemKey.isNotEmpty) c.poemKey,
              };
              emit(
                state.copyWith(
                  hypothesis: displayHypothesis,
                  clearLocated: true,
                  feedback: const [],
                  extraWords: 0,
                  score: 0,
                  trailingAfterEnd: false,
                ),
              );
              if (candidates.isNotEmpty &&
                  _poetryRepository.shardLoader != null) {
                final prefetchTarget =
                    _selectHighConfidenceUndownloadedCandidate(
                      candidates,
                      activeKeys,
                    );
                if (prefetchTarget != null) {
                  unawaited(
                    _prefetchPassageCandidate(prefetchTarget, _sessionId),
                  );
                }
              }
            } else {
              _undownloadedCandidateKeys = const <String>{};
              if (segStart > 0 && _segmentStartAnchor.isEmpty) {
                _segmentStartAnchor = _sliceAnchor(
                  fullKeys,
                  segStart,
                  segStart + _anchorSize,
                );
              }
              emit(
                state.copyWith(
                  hypothesis: displayHypothesis,
                  located: located.passage,
                  feedback: located.feedback,
                  extraWords: located.extraWords,
                  score: located.score,
                  trailingAfterEnd: false,
                ),
              );
              await _maybeVerifyDisputedSpans(
                located: located,
                fullNormalized: fullNormalized,
                segStart: segStart,
                hypothesisKeys: activeKeys,
                displayHypothesis: displayHypothesis,
                tokens: currentTokens,
                isFinal: currentIsFinal,
                attempt: attempt,
                trailingAfterEnd: false,
              );
            }
          }
        } on Object catch (error) {
          if (!isClosed &&
              attempt == _attempt &&
              state.phase == RecitationPhase.listening) {
            emit(state.copyWith(hypothesis: activeText, error: error));
          }
        }
        final nextText = _pendingText;
        if (nextText == null) break;
        currentText = nextText;
        currentTokens = _pendingTokens;
        currentIsFinal = _pendingIsFinal;
        _clearPending();
      }
    } finally {
      _lookupInFlight = false;
      _clearPending();
      _lookupIdle = null;
      idle.complete();
    }
  }

  /// Finalizes [currentLocated], advances the transcript cursor to [next],
  /// emits the transitioned state, and returns true if the remaining tail of
  /// [fullKeys] warrants another transition check in the same loop.
  bool _commitTransition({
    required LocatedPassage currentLocated,
    required _Located next,
    required NormalizedText fullNormalized,
    required List<String> fullKeys,
    required int segStart,
    required List<String> activeKeys,
    required int tailStart,
    required int probeOffset,
  }) {
    var nextStartInActive = probeOffset + next.firstMatchedHypIndex;
    var nextPoemStart = next.passage.startToken;
    final nextTokens = next.passage.normalizedText.tokens;
    while (nextStartInActive > tailStart &&
        nextPoemStart > 0 &&
        activeKeys[nextStartInActive - 1] ==
            nextTokens[nextPoemStart - 1].key) {
      nextStartInActive--;
      nextPoemStart--;
    }

    final poem1End = (nextStartInActive - tailStart <= 2)
        ? nextStartInActive
        : tailStart;
    final poem1Total = currentLocated.normalizedText.tokens.length;
    final poem1DesiredEnd = (currentLocated.startToken + poem1End).clamp(
      currentLocated.endToken,
      poem1Total,
    );
    final finalizedPoem1 = _alignSpan(
      base: currentLocated,
      start: currentLocated.startToken,
      end: poem1DesiredEnd,
      hypothesisKeys: activeKeys.sublist(0, poem1End),
      passageId: 0,
    );
    final committed = CompletedRecitation(
      passage: finalizedPoem1.passage,
      feedback: finalizedPoem1.feedback,
      extraWords: finalizedPoem1.extraWords,
      score: finalizedPoem1.score,
    );

    _segmentStart = segStart + nextStartInActive;
    _segmentPrefixAnchor = _sliceAnchor(
      fullKeys,
      _segmentStart - _anchorSize,
      _segmentStart,
    );
    _segmentStartAnchor = _sliceAnchor(
      fullKeys,
      _segmentStart,
      _segmentStart + _anchorSize,
    );

    final newActiveKeys = fullKeys.sublist(_segmentStart);
    final nextTotal = nextTokens.length;
    final nextDesiredEnd =
        newActiveKeys.length > (next.passage.endToken - nextPoemStart)
        ? (nextPoemStart + newActiveKeys.length + 32).clamp(
            next.passage.endToken,
            nextTotal,
          )
        : next.passage.endToken;
    final cleanNext = _alignSpan(
      base: next.passage,
      start: nextPoemStart,
      end: nextDesiredEnd,
      hypothesisKeys: newActiveKeys,
      passageId: next.passageId,
    );
    final nextTailLength =
        newActiveKeys.length - (cleanNext.lastMatchedHypIndex + 1);
    final nextNearEnd = _isNearPoemEnd(cleanNext);
    final nextThreshold = nextNearEnd
        ? minLocatedWords
        : _midPoemSwitchMinWords;

    emit(
      state.copyWith(
        hypothesis: _activeHypothesisText(fullNormalized, _segmentStart),
        located: cleanNext.passage,
        feedback: cleanNext.feedback,
        extraWords: cleanNext.extraWords,
        score: cleanNext.score,
        completed: List.unmodifiable([...state.completed, committed]),
        trailingAfterEnd: nextNearEnd && nextTailLength > 0,
      ),
    );
    return nextTailLength >= nextThreshold;
  }

  String _displayHypothesis(NormalizedText currentNormalized, int segStart) {
    final pending = _pendingText;
    if (pending == null) {
      return _activeHypothesisText(currentNormalized, segStart);
    }
    return _activeHypothesisText(normalizeRecitationText(pending), segStart);
  }

  int _resolveSegmentStart(List<String> fullKeys) {
    if (_segmentStart == 0) return 0;
    if (_segmentStartAnchor.isNotEmpty) {
      for (final d in _anchorDriftOffsets) {
        final pos = _segmentStart + d;
        if (_matchesAt(fullKeys, pos, _segmentStartAnchor)) {
          _segmentStart = pos;
          return pos;
        }
      }
    } else if (_segmentPrefixAnchor.isNotEmpty) {
      for (final d in _anchorDriftOffsets) {
        final pos = _segmentStart + d;
        if (_matchesAt(
          fullKeys,
          pos - _segmentPrefixAnchor.length,
          _segmentPrefixAnchor,
        )) {
          _segmentStart = pos;
          return pos;
        }
      }
    }
    return _segmentStart = _segmentStart.clamp(0, fullKeys.length);
  }

  static List<String> _sliceAnchor(List<String> keys, int start, int end) {
    final lo = start.clamp(0, keys.length);
    final hi = end.clamp(lo, keys.length);
    return lo == hi ? const [] : List.unmodifiable(keys.sublist(lo, hi));
  }

  static bool _matchesAt(
    List<String> keys,
    int start,
    List<String> anchor,
  ) {
    if (start < 0 || start + anchor.length > keys.length) return false;
    for (var i = 0; i < anchor.length; i++) {
      if (keys[start + i] != anchor[i]) return false;
    }
    return true;
  }

  static String _activeHypothesisText(
    NormalizedText fullNormalized,
    int start,
  ) {
    if (start <= 0) return fullNormalized.original;
    if (start >= fullNormalized.tokens.length) return '';
    return fullNormalized.original.substring(
      fullNormalized.tokens[start].start,
    );
  }

  static bool _isNearPoemEnd(_Located located) {
    var lastCorrect = -1;
    for (final word in located.feedback) {
      if (word.verdict == WordVerdict.correct &&
          word.tokenIndex > lastCorrect) {
        lastCorrect = word.tokenIndex;
      }
    }
    return lastCorrect >= located.passage.normalizedText.tokens.length - 2;
  }

  static bool _shouldTransition({
    required LocatedPassage current,
    required _Located? next,
    required bool nearEnd,
  }) {
    if (next == null || next.firstMatchedHypIndex < 0) return false;
    if (next.poemId != current.poemId) {
      if (nearEnd) return true;
      return next.matchedWords >= _midPoemSwitchMinWords &&
          next.score >= _midPoemSwitchMinScore;
    }
    return nearEnd && next.passage.startToken <= current.startToken + 2;
  }

  _Located? _matchPrefixOfLocated(
    LocatedPassage current,
    List<String> hypothesisKeys,
  ) {
    final total = current.normalizedText.tokens.length;
    final start = current.startToken.clamp(0, total);
    final maxPrefix = (total - start) + 8;
    final prefixKeys = hypothesisKeys.length < maxPrefix
        ? hypothesisKeys
        : hypothesisKeys.sublist(0, maxPrefix);
    final aligned = _alignSpan(
      base: current,
      start: start,
      end: total,
      hypothesisKeys: prefixKeys,
      passageId: 0,
    );
    if (!isLocated(
          matchedWords: aligned.matchedWords,
          score: aligned.score,
        ) ||
        aligned.lastMatchedHypIndex < 0) {
      return null;
    }
    return aligned;
  }

  List<String> _unloadedNumberLanguages({
    required List<String> hypothesisKeys,
    required List<String> expectedKeys,
    required String? language,
  }) {
    final normalizer = _numberNormalizer;
    if (normalizer == null) return const [];
    final hypHasDigits = hasDigitStartingToken(hypothesisKeys);
    final expHasDigits = hasDigitStartingToken(expectedKeys);
    if (!hypHasDigits && !expHasDigits) return const [];
    final toLoad = <String>{};
    if (hypHasDigits) {
      for (final lang in normalizer.languagesToPreload(
        language: language,
        tokens: expectedKeys,
      )) {
        if (!normalizer.isLoaded(lang)) toLoad.add(lang);
      }
    }
    if (expHasDigits) {
      for (final lang in normalizer.languagesToPreload(
        language: language,
        tokens: hypothesisKeys,
      )) {
        if (!normalizer.isLoaded(lang)) toLoad.add(lang);
      }
    }
    return toLoad.toList();
  }

  List<String> _unloadedNumberLanguagesForPassage(
    LocatedPassage current,
    List<String> hypothesisKeys,
  ) {
    final normalizer = _numberNormalizer;
    if (normalizer == null) return const [];
    final total = current.normalizedText.tokens.length;
    final start = current.startToken.clamp(0, total);
    final minEnd = current.endToken.clamp(start, total);
    final desiredEnd = hypothesisKeys.length > (minEnd - start)
        ? (start + hypothesisKeys.length + 32).clamp(minEnd, total)
        : minEnd;
    final expectedKeys = [
      for (var i = start; i < desiredEnd; i++)
        current.normalizedText.tokens[i].key,
    ];
    final lang = current.language.isNotEmpty
        ? current.language
        : _languageFilter;
    return _unloadedNumberLanguages(
      hypothesisKeys: hypothesisKeys,
      expectedKeys: expectedKeys,
      language: lang,
    );
  }

  List<String> _unloadedNumberLanguagesForCandidates(
    List<RecitationCandidate> candidates,
    List<String> hypothesisKeys,
  ) {
    final normalizer = _numberNormalizer;
    if (normalizer == null || candidates.isEmpty) return const [];
    final toLoad = <String>{};
    for (final candidate in candidates) {
      final normalized = _normalizedFor(
        candidate.poemId,
        candidate.poemKey,
        candidate.poemBody,
      );
      final start = candidate.startToken.clamp(0, normalized.tokens.length);
      final end = candidate.endToken.clamp(start, normalized.tokens.length);
      final expectedKeys = [
        for (var i = start; i < end; i++) normalized.tokens[i].key,
      ];
      final lang = candidate.language.isNotEmpty
          ? candidate.language
          : _languageFilter;
      toLoad.addAll(
        _unloadedNumberLanguages(
          hypothesisKeys: hypothesisKeys,
          expectedKeys: expectedKeys,
          language: lang,
        ),
      );
    }
    return toLoad.toList();
  }

  Future<bool> _ensureNumberLanguagesLoaded(
    List<String> languages,
    int attempt,
  ) async {
    final normalizer = _numberNormalizer!;
    for (final lang in languages) {
      await normalizer.preload(lang);
    }
    return !isClosed &&
        attempt == _attempt &&
        state.phase == RecitationPhase.listening;
  }

  /// Aligns [hypothesisKeys] directly against a fixed [RecitationTarget].
  _Located _alignTarget(
    RecitationTarget target,
    List<String> hypothesisKeys,
  ) {
    final normalized = _normalizedFor(
      target.poemId,
      target.poemKey,
      target.poemBody,
    );
    final start = (target.startToken ?? 0).clamp(0, normalized.tokens.length);
    final end = (target.endToken ?? normalized.tokens.length).clamp(
      start,
      normalized.tokens.length,
    );
    final base = LocatedPassage(
      poemId: target.poemId,
      poemKey: target.poemKey,
      poemTitle: target.poemTitle,
      poemAuthorNames: target.poemAuthorNames,
      language: target.language,
      normalizedText: normalized,
      startToken: start,
      endToken: end,
    );
    return _alignSpan(
      base: base,
      start: start,
      end: end,
      hypothesisKeys: hypothesisKeys,
      passageId: 0,
    );
  }

  static double _alignmentScore({
    required AlignmentResult alignment,
    required int expectedLength,
    required int hypothesisLength,
    required int wrongWords,
  }) {
    if (expectedLength == 0 || hypothesisLength == 0) return 0;
    if (hypothesisLength < expectedLength) {
      final hypPrecision = alignment.matchedHypothesisWords / hypothesisLength;
      final covered = alignment.matchedWords + wrongWords;
      final coveredAccuracy = covered == 0
          ? 0.0
          : alignment.matchedWords / covered;
      return (hypPrecision < coveredAccuracy ? hypPrecision : coveredAccuracy)
          .clamp(0.0, 1.0);
    }
    return (alignment.matchedWords / expectedLength).clamp(0.0, 1.0);
  }

  _Located _alignSpan({
    required LocatedPassage base,
    required int start,
    required int end,
    required List<String> hypothesisKeys,
    required int passageId,
  }) {
    final normalized = base.normalizedText;
    final clampedStart = start.clamp(0, normalized.tokens.length);
    final clampedEnd = end.clamp(clampedStart, normalized.tokens.length);
    final expectedKeys = [
      for (var i = clampedStart; i < clampedEnd; i++) normalized.tokens[i].key,
    ];
    final alignment = alignRecitation(
      expectedKeys: expectedKeys,
      hypothesisKeys: hypothesisKeys,
      phonemizer: _phonemizer,
      numberNormalizer: _numberNormalizer,
      language: base.language.isNotEmpty ? base.language : _languageFilter,
    );
    final wrongWords = alignment.words
        .where((word) => word.verdict == WordVerdict.wrong)
        .length;
    final score = _alignmentScore(
      alignment: alignment,
      expectedLength: expectedKeys.length,
      hypothesisLength: hypothesisKeys.length,
      wrongWords: wrongWords,
    );
    return _Located(
      passage: LocatedPassage(
        poemId: base.poemId,
        poemKey: base.poemKey,
        poemTitle: base.poemTitle,
        poemAuthorNames: base.poemAuthorNames,
        language: base.language,
        normalizedText: normalized,
        startToken: clampedStart,
        endToken: clampedEnd,
      ),
      feedback: [
        for (final word in alignment.words)
          (
            tokenIndex: word.tokenIndex + clampedStart,
            verdict: word.verdict,
            heard: word.heard,
          ),
      ],
      extraWords: alignment.extraWords,
      score: score,
      matchedWords: alignment.matchedWords,
      wrongWords: wrongWords,
      poemId: base.poemId,
      passageId: passageId,
      firstMatchedHypIndex: alignment.firstMatchedHypothesisIndex,
      lastMatchedHypIndex: alignment.lastMatchedHypothesisIndex,
      longestCorrectRun: alignment.longestCorrectRun,
      matchedRunCount: alignment.matchedRunCount,
      isolatedMatches: alignment.isolatedMatches,
      alignment: alignment,
    );
  }

  _Located? _tryExtendLocated(
    LocatedPassage current,
    List<String> hypothesisKeys,
  ) {
    final total = current.normalizedText.tokens.length;
    final start = current.startToken.clamp(0, total);
    final minEnd = current.endToken.clamp(start, total);
    if (hypothesisKeys.length > (total - start) + 16) return null;
    final desiredEnd = hypothesisKeys.length > (minEnd - start)
        ? (start + hypothesisKeys.length + 32).clamp(minEnd, total)
        : minEnd;
    final aligned = _alignSpan(
      base: current,
      start: start,
      end: desiredEnd,
      hypothesisKeys: hypothesisKeys,
      passageId: 0,
    );
    if (!isLocated(
          matchedWords: aligned.matchedWords,
          score: aligned.score,
        ) ||
        aligned.extraWords > hypothesisKeys.length ~/ 2) {
      return null;
    }
    return aligned;
  }

  bool _matchesPreferredAuthor(RecitationCandidate candidate) {
    final preferredAuthor = _normalizedPreferredAuthor;
    if (preferredAuthor == null) return false;
    return splitAuthorNames(
      candidate.poemAuthorNames,
    ).any((author) => normalizeForSearch(author) == preferredAuthor);
  }

  RecitationCandidate? _selectHighConfidenceUndownloadedCandidate(
    List<RecitationCandidate> candidates,
    List<String> activeKeys,
  ) {
    if (activeKeys.length < 3 || candidates.isEmpty) return null;
    final preferredAuthor = _normalizedPreferredAuthor;
    var pool = candidates;
    var matchedPreferred = false;
    if (preferredAuthor != null) {
      final preferred = [
        for (final c in candidates)
          if (_matchesPreferredAuthor(c)) c,
      ];
      if (preferred.isNotEmpty) {
        pool = preferred;
        matchedPreferred = true;
      }
    }

    final top = pool.first;
    final shardId = top.shardId;
    if (top.bodyDownloaded ||
        !top.isStrongPassageMatch ||
        top.poemKey.isEmpty ||
        shardId == null ||
        shardId.isEmpty ||
        _prefetchedPoemKeys.contains(top.poemKey)) {
      return null;
    }

    if (matchedPreferred) return top;

    // Require either a single distinct poem among strong hits or a clear
    // FTS rank lead over the second distinct poem.
    final bestRankByPoem = <String, double?>{};
    for (final candidate in pool) {
      if (!candidate.isStrongPassageMatch || candidate.poemKey.isEmpty) {
        continue;
      }
      final prev = bestRankByPoem[candidate.poemKey];
      final rank = candidate.ftsRank;
      if (!bestRankByPoem.containsKey(candidate.poemKey) ||
          (rank != null && (prev == null || rank < prev))) {
        bestRankByPoem[candidate.poemKey] = rank;
      }
    }
    if (bestRankByPoem.length <= 1) return top;

    final topRank = bestRankByPoem[top.poemKey];
    if (topRank == null) return null;
    double? secondRank;
    for (final entry in bestRankByPoem.entries) {
      if (entry.key == top.poemKey) continue;
      final rank = entry.value;
      if (rank == null) continue;
      if (secondRank == null || rank < secondRank) {
        secondRank = rank;
      }
    }
    if (secondRank == null) return top;
    final s1 = -topRank;
    final s2 = -secondRank;
    if (s1 >= _passagePrefetchMinScore &&
        (s2 <= 0 || s1 >= s2 * _passagePrefetchRankRatio)) {
      return top;
    }
    return null;
  }

  Future<void> _prefetchPassageCandidate(
    RecitationCandidate candidate,
    int sessionId,
  ) async {
    final shardId = candidate.shardId;
    if (shardId == null || shardId.isEmpty) return;
    final shardKey = '${candidate.language}/$shardId';
    final guard = autoDownloadGuard;
    if (guard != null) {
      if (guard.isShardFailed(shardKey) || guard.isSpeculativeInFlight) {
        return;
      }
      final check = await guard.checkPermission();
      if (isClosed ||
          _sessionId != sessionId ||
          state.phase != RecitationPhase.listening) {
        return;
      }
      if (check == AutoDownloadCheckResult.blockedCellular) {
        onCellularAutoDownloadBlocked?.call(() {
          if (!isClosed &&
              _sessionId == sessionId &&
              state.phase == RecitationPhase.listening) {
            unawaited(_prefetchPassageCandidate(candidate, sessionId));
          }
        });
        return;
      }
      if (check != AutoDownloadCheckResult.allowed) return;
      if (!guard.tryAcquireSpeculativeSlot()) return;
    }

    _prefetchedPoemKeys.add(candidate.poemKey);
    _prefetchInFlight = true;
    var loadedOk = false;
    try {
      final poem = await _poetryRepository.getPoemByKey(
        candidate.poemKey,
        language: candidate.language.isEmpty ? null : candidate.language,
      );
      if (poem != null && !poem.bodyDownloaded) {
        final loaded = await _poetryRepository.ensurePoemBodyLoaded(
          poem,
          language: poem.language,
        );
        loadedOk = loaded != null && loaded.bodyDownloaded;
        if (!loadedOk) {
          guard?.markShardFailed(shardKey);
        }
      } else if (poem != null && poem.bodyDownloaded) {
        loadedOk = true;
      }
    } on Object {
      guard?.markShardFailed(shardKey);
    } finally {
      _prefetchInFlight = false;
      guard?.releaseSpeculativeSlot();
    }

    if (loadedOk &&
        !isClosed &&
        _sessionId == sessionId &&
        state.phase == RecitationPhase.listening &&
        state.located == null &&
        _latestTranscript.trim().isNotEmpty) {
      unawaited(onTranscript(_latestTranscript));
    }
  }

  void _onPoemsDownloaded(Set<String> downloadedKeys) {
    if (isClosed ||
        _prefetchInFlight ||
        state.phase != RecitationPhase.listening ||
        state.located != null ||
        _latestTranscript.trim().isEmpty ||
        _undownloadedCandidateKeys.isEmpty) {
      return;
    }
    if (downloadedKeys.any(_undownloadedCandidateKeys.contains)) {
      unawaited(onTranscript(_latestTranscript));
    }
  }

  /// Selects the best alignment of [hypothesisKeys] across [candidates].
  ///
  /// Passage windows deliberately overlap, and recitation may begin at any
  /// token, so every offset inside each candidate window is tried: the
  /// reported passage starts where the match actually begins, and words
  /// before that offset are never marked wrong. Selection prefers more
  /// matched words, then fewer wrong words, then higher precision, then
  /// the lowest poem and passage ids, so equal matches resolve
  /// deterministically no matter which order FTS returns.
  _Located? _locateBest(
    List<RecitationCandidate> candidates,
    List<String> hypothesisKeys,
  ) {
    final preferredAuthor = _normalizedPreferredAuthor;
    if (preferredAuthor != null && candidates.isNotEmpty) {
      final preferred = <RecitationCandidate>[];
      final others = <RecitationCandidate>[];
      for (final candidate in candidates) {
        final matchesAuthor = splitAuthorNames(
          candidate.poemAuthorNames,
        ).any((author) => normalizeForSearch(author) == preferredAuthor);
        if (matchesAuthor) {
          preferred.add(candidate);
        } else {
          others.add(candidate);
        }
      }
      if (preferred.isNotEmpty) {
        final preferredMatch = _locateBestFrom(preferred, hypothesisKeys);
        if (preferredMatch != null) return preferredMatch;
      }
      if (others.isNotEmpty) {
        return _locateBestFrom(others, hypothesisKeys);
      }
      return null;
    }
    return _locateBestFrom(candidates, hypothesisKeys);
  }

  _Located? _locateBestFrom(
    List<RecitationCandidate> candidates,
    List<String> hypothesisKeys,
  ) {
    _Located? best;
    for (final candidate in candidates) {
      final normalized = _normalizedFor(
        candidate.poemId,
        candidate.poemKey,
        candidate.poemBody,
      );
      final start = candidate.startToken.clamp(0, normalized.tokens.length);
      final end = candidate.endToken.clamp(start, normalized.tokens.length);
      for (var offset = start; offset < end; offset++) {
        final expectedKeys = [
          for (var i = offset; i < end; i++) normalized.tokens[i].key,
        ];
        final alignment = alignRecitation(
          expectedKeys: expectedKeys,
          hypothesisKeys: hypothesisKeys,
          phonemizer: _phonemizer,
          numberNormalizer: _numberNormalizer,
          language: candidate.language.isNotEmpty
              ? candidate.language
              : _languageFilter,
        );
        final wrongWords = alignment.words
            .where((word) => word.verdict == WordVerdict.wrong)
            .length;
        // Precision against the window being aligned: a transcript
        // longer than the window scores its best window-sized span, so
        // long recitations still locate. Short transcripts are unchanged.
        final score = _alignmentScore(
          alignment: alignment,
          expectedLength: expectedKeys.length,
          hypothesisLength: hypothesisKeys.length,
          wrongWords: wrongWords,
        );
        if (!isLocated(matchedWords: alignment.matchedWords, score: score)) {
          continue;
        }
        if (best != null &&
            !_beats(
              matchedWords: alignment.matchedWords,
              wrongWords: wrongWords,
              longestCorrectRun: alignment.longestCorrectRun,
              matchedRunCount: alignment.matchedRunCount,
              isolatedMatches: alignment.isolatedMatches,
              startToken: offset,
              score: score,
              poemId: candidate.poemId,
              passageId: candidate.passageId,
              best: best,
            )) {
          continue;
        }
        best = _Located(
          passage: LocatedPassage(
            poemId: candidate.poemId,
            poemKey: candidate.poemKey,
            poemTitle: candidate.poemTitle,
            poemAuthorNames: candidate.poemAuthorNames,
            language: candidate.language,
            normalizedText: normalized,
            startToken: offset,
            endToken: end,
          ),
          feedback: [
            for (final word in alignment.words)
              (
                tokenIndex: word.tokenIndex + offset,
                verdict: word.verdict,
                heard: word.heard,
              ),
          ],
          extraWords: alignment.extraWords,
          score: score,
          matchedWords: alignment.matchedWords,
          wrongWords: wrongWords,
          poemId: candidate.poemId,
          passageId: candidate.passageId,
          firstMatchedHypIndex: alignment.firstMatchedHypothesisIndex,
          lastMatchedHypIndex: alignment.lastMatchedHypothesisIndex,
          longestCorrectRun: alignment.longestCorrectRun,
          matchedRunCount: alignment.matchedRunCount,
          isolatedMatches: alignment.isolatedMatches,
          alignment: alignment,
        );
      }
    }
    if (best != null &&
        hypothesisKeys.length >
            (best.passage.endToken - best.passage.startToken) &&
        best.passage.endToken < best.passage.normalizedText.tokens.length) {
      final total = best.passage.normalizedText.tokens.length;
      final extendedEnd = (best.passage.startToken + hypothesisKeys.length + 32)
          .clamp(best.passage.endToken, total);
      best = _alignSpan(
        base: best.passage,
        start: best.passage.startToken,
        end: extendedEnd,
        hypothesisKeys: hypothesisKeys,
        passageId: best.passageId,
      );
    }
    return best;
  }

  /// Scores a located alignment so contiguous chunks and poem openings beat
  /// fragmented cherry-picked single-word matches.
  static int _passageQuality({
    required int matchedWords,
    required int wrongWords,
    required int longestCorrectRun,
    required int matchedRunCount,
    required int isolatedMatches,
    required int startToken,
  }) {
    var quality = matchedWords * 10 - wrongWords * 10;
    if (longestCorrectRun > 1) {
      quality += (longestCorrectRun - 1) * 2;
    }
    if (matchedRunCount > 1) {
      quality -= (matchedRunCount - 1) * 6;
    }
    if (matchedWords > 1 && isolatedMatches > 0) {
      quality -= isolatedMatches * 8;
    }
    if (startToken == 0) {
      quality += 12;
    }
    return quality;
  }

  /// Whether a new alignment outranks [best]: higher contiguity/start-aware
  /// quality, then higher precision, then earlier start token, then
  /// deterministic id order.
  bool _beats({
    required int matchedWords,
    required int wrongWords,
    required int longestCorrectRun,
    required int matchedRunCount,
    required int isolatedMatches,
    required int startToken,
    required double score,
    required int poemId,
    required int passageId,
    required _Located best,
  }) {
    final quality = _passageQuality(
      matchedWords: matchedWords,
      wrongWords: wrongWords,
      longestCorrectRun: longestCorrectRun,
      matchedRunCount: matchedRunCount,
      isolatedMatches: isolatedMatches,
      startToken: startToken,
    );
    final bestQuality = _passageQuality(
      matchedWords: best.matchedWords,
      wrongWords: best.wrongWords,
      longestCorrectRun: best.longestCorrectRun,
      matchedRunCount: best.matchedRunCount,
      isolatedMatches: best.isolatedMatches,
      startToken: best.passage.startToken,
    );
    if (quality != bestQuality) return quality > bestQuality;
    if (score != best.score) return score > best.score;
    if (startToken != best.passage.startToken) {
      return startToken < best.passage.startToken;
    }
    if (poemId != best.poemId) return poemId < best.poemId;
    return passageId < best.passageId;
  }

  Future<void> _maybeVerifyDisputedSpans({
    required _Located located,
    required NormalizedText fullNormalized,
    required int segStart,
    required List<String> hypothesisKeys,
    required String displayHypothesis,
    required List<TimedToken>? tokens,
    required bool isFinal,
    required int attempt,
    required bool trailingAfterEnd,
  }) async {
    final redecoder = redecodeSpan;
    final rescorer = rescoreSpan;
    if ((redecoder == null && rescorer == null) ||
        tokens == null ||
        tokens.isEmpty) {
      return;
    }
    final alignment = located.alignment;
    if (alignment == null || alignment.disputedSpans.isEmpty) return;

    final fullTimings = alignTokenTimingsToWords(
      normalized: fullNormalized,
      tokens: tokens,
    );
    final activeTimings = segStart == 0
        ? fullTimings
        : (segStart < fullTimings.length
              ? fullTimings.sublist(segStart)
              : const <WordTiming?>[]);
    final passage = located.passage;
    final expTokens = passage.normalizedText.tokens;
    final expectedKeys = [
      for (var i = passage.startToken; i < passage.endToken; i++)
        expTokens[i].key,
    ];

    final confirmed = <int>{};
    for (final span in alignment.disputedSpans) {
      if (span.expEnd - span.expStart > 3) continue;
      if (span.rightAnchorExpIndex == null && !isFinal) continue;
      final window = span.computeAudioWindow(activeTimings);
      if (window == null) continue;

      final leftCtx = span.leftAnchorExpIndex != null
          ? expectedKeys[span.leftAnchorExpIndex!]
          : '';
      final expSpan = expectedKeys
          .sublist(span.expStart, span.expEnd)
          .join(' ');
      final heardSpan = span.hypEnd > span.hypStart
          ? hypothesisKeys.sublist(span.hypStart, span.hypEnd).join(' ')
          : null;
      final rightCtx = span.rightAnchorExpIndex != null
          ? expectedKeys[span.rightAnchorExpIndex!]
          : '';
      final cacheKey =
          '${redecoder != null ? "rd" : "rs"}:${passage.poemId}:'
          '${passage.startToken}:${span.expStart}:${span.expEnd}:'
          '${heardSpan ?? ""}:${window.t0Ms}:${window.t1Ms}';
      bool accepted;
      final cached = _rescoreCache[cacheKey];
      if (cached != null) {
        accepted = cached;
      } else if (redecoder != null) {
        final text = await redecoder(
          t0Ms: window.t0Ms,
          t1Ms: window.t1Ms,
          leftContext: leftCtx,
          expectedSpan: expSpan,
          rightContext: rightCtx,
          beamSize: _redecodeBeamSize,
        );
        if (isClosed ||
            attempt != _attempt ||
            state.phase != RecitationPhase.listening) {
          return;
        }
        accepted =
            text != null &&
            matchesRedecodedSpan(
              redecodedText: text,
              leftContext: leftCtx,
              expectedSpan: expSpan,
              rightContext: rightCtx,
            );
        _rescoreCache[cacheKey] = accepted;
      } else {
        final result = await rescorer!(
          t0Ms: window.t0Ms,
          t1Ms: window.t1Ms,
          leftContext: leftCtx,
          expectedSpan: expSpan,
          heardSpan: heardSpan,
          rightContext: rightCtx,
          ilmWeight: _rescoreIlmWeight,
        );
        if (isClosed ||
            attempt != _attempt ||
            state.phase != RecitationPhase.listening) {
          return;
        }
        accepted =
            result != null &&
            result.deltaScore >= _rescoreDeltaThreshold &&
            result.expectedMinTokenLogp >= _rescoreMinTokenLogpThreshold;
        _rescoreCache[cacheKey] = accepted;
      }
      if (accepted) {
        for (var k = span.expStart; k < span.expEnd; k++) {
          confirmed.add(k);
        }
      }
    }
    if (confirmed.isEmpty) return;
    if (isClosed ||
        attempt != _attempt ||
        state.phase != RecitationPhase.listening) {
      return;
    }

    final updated = applyAcousticConfirmations(
      alignment: alignment,
      confirmedExpectedIndices: confirmed,
    );
    final wrongWords = updated.words
        .where((word) => word.verdict == WordVerdict.wrong)
        .length;
    final score = _alignmentScore(
      alignment: updated,
      expectedLength: expectedKeys.length,
      hypothesisLength: hypothesisKeys.length,
      wrongWords: wrongWords,
    );
    emit(
      state.copyWith(
        hypothesis: displayHypothesis,
        located: passage,
        feedback: [
          for (final word in updated.words)
            (
              tokenIndex: word.tokenIndex + passage.startToken,
              verdict: word.verdict,
              heard: word.heard,
            ),
        ],
        extraWords: updated.extraWords,
        score: score,
        trailingAfterEnd: trailingAfterEnd,
      ),
    );
  }

  @override
  Future<void> close() {
    // Invalidate retrievals that outlive the widget: their attempt can no
    // longer match, so they return before emitting on a closed cubit.
    _attempt++;
    _clearPending();
    unawaited(_downloadSub?.cancel());
    _downloadSub = null;
    return super.close();
  }
}

class _Located {
  const _Located({
    required this.passage,
    required this.feedback,
    required this.extraWords,
    required this.score,
    required this.matchedWords,
    required this.wrongWords,
    required this.poemId,
    required this.passageId,
    required this.firstMatchedHypIndex,
    required this.lastMatchedHypIndex,
    required this.longestCorrectRun,
    required this.matchedRunCount,
    required this.isolatedMatches,
    this.alignment,
  });

  final LocatedPassage passage;
  final List<WordFeedback> feedback;
  final int extraWords;
  final double score;
  final int matchedWords;
  final int wrongWords;
  final int poemId;
  final int passageId;
  final int firstMatchedHypIndex;
  final int lastMatchedHypIndex;
  final int longestCorrectRun;
  final int matchedRunCount;
  final int isolatedMatches;
  final AlignmentResult? alignment;
}
