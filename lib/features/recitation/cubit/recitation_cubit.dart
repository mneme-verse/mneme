import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/repository/poetry_repository.dart';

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
  });

  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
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
    this.startToken,
    this.endToken,
  });

  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
  final String poemBody;
  final int? startToken;
  final int? endToken;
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

  RecitationState copyWith({
    RecitationPhase? phase,
    String? hypothesis,
    LocatedPassage? located,
    bool clearLocated = false,
    List<WordFeedback>? feedback,
    int? extraWords,
    double? score,
    Object? error,
  }) {
    return RecitationState(
      phase: phase ?? this.phase,
      hypothesis: hypothesis ?? this.hypothesis,
      located: clearLocated ? null : (located ?? this.located),
      feedback: feedback ?? this.feedback,
      extraWords: extraWords ?? this.extraWords,
      score: score ?? this.score,
      error: error,
    );
  }
}

/// Scores live transcripts against the corpus and reports word feedback.
///
/// The cubit never invents transcript words: [onTranscript] takes recognizer
/// output, retrieves candidate passages with FTS, and aligns the hypothesis
/// against the best candidate window. A null [RecitationState.located] is an
/// honest uncertainty signal, not a failure.
class RecitationCubit extends Cubit<RecitationState> {
  RecitationCubit({
    required PoetryRepository poetryRepository,
    RecitationTarget? target,
  }) : _poetryRepository = poetryRepository,
       _target = target,
       super(const RecitationState.initial());

  final PoetryRepository _poetryRepository;
  RecitationTarget? _target;

  /// Monotonic id of the latest listening attempt. Retrieval is async, so
  /// a newer transcript (or [stop]/[start]) must invalidate results that
  /// are still in flight; stale results are discarded, never emitted.
  int _attempt = 0;

  /// Whether a candidate-passage lookup is currently running.
  bool _lookupInFlight = false;

  /// Latest transcript queued while a lookup is in flight.
  String? _pendingText;

  /// Completes when the active lookup loop settles.
  Completer<void>? _lookupIdle;

  /// Normalized poem bodies by poem id, kept for the session.
  final _normalizedBodies = <int, NormalizedText>{};

  /// Updates the focused practice target and resets the cubit to idle.
  void setTarget(RecitationTarget target) {
    _attempt++;
    _pendingText = null;
    _target = target;
    emit(const RecitationState.initial());
  }

  /// Starts accepting transcripts, clearing any previous attempt.
  void start() {
    _attempt++;
    _pendingText = null;
    emit(const RecitationState(phase: RecitationPhase.listening));
  }

  /// Stops accepting transcripts, keeping the last attempt visible.
  /// In-flight retrievals are invalidated along with the phase change.
  void stop() {
    _attempt++;
    _pendingText = null;
    emit(state.copyWith(phase: RecitationPhase.idle));
  }

  /// Scores one recognizer transcript, interim or final.
  Future<void> onTranscript(String text) async {
    if (isClosed || state.phase != RecitationPhase.listening) return;

    final hypothesisKeys = normalizeRecitationText(
      text,
    ).tokens.map((token) => token.key).toList();
    if (hypothesisKeys.isEmpty) {
      _attempt++;
      _pendingText = null;
      emit(
        state.copyWith(
          hypothesis: text,
          clearLocated: true,
          feedback: const [],
          extraWords: 0,
          score: 0,
        ),
      );
      return;
    }

    final target = _target;
    if (target != null) {
      _attempt++;
      _pendingText = null;
      final located = _alignTarget(target, hypothesisKeys);
      emit(
        state.copyWith(
          hypothesis: text,
          located: located.passage,
          feedback: located.feedback,
          extraWords: located.extraWords,
          score: located.score,
        ),
      );
      return;
    }

    if (hypothesisKeys.length < 2) {
      _attempt++;
      _pendingText = null;
      emit(
        state.copyWith(
          hypothesis: text,
          clearLocated: true,
          feedback: const [],
          extraWords: 0,
          score: 0,
        ),
      );
      return;
    }

    if (_lookupInFlight) {
      _pendingText = text;
      emit(state.copyWith(hypothesis: text));
      await _lookupIdle?.future;
      return;
    }

    final currentLocated = state.located;
    if (currentLocated != null) {
      final extended = _tryExtendLocated(currentLocated, hypothesisKeys);
      if (extended != null) {
        _attempt++;
        _pendingText = null;
        emit(
          state.copyWith(
            hypothesis: text,
            located: extended.passage,
            feedback: extended.feedback,
            extraWords: extended.extraWords,
            score: extended.score,
          ),
        );
        return;
      }
    }

    await _runLookupLoop(text, hypothesisKeys);
  }

  Future<void> _runLookupLoop(
    String initialText,
    List<String> initialKeys,
  ) async {
    _lookupInFlight = true;
    final idle = Completer<void>();
    _lookupIdle = idle;
    var currentText = initialText;
    var currentKeys = initialKeys;
    try {
      while (!isClosed && state.phase == RecitationPhase.listening) {
        final attempt = ++_attempt;
        try {
          final candidates = await _poetryRepository.findCandidatePassages(
            currentKeys,
          );
          if (!isClosed &&
              attempt == _attempt &&
              state.phase == RecitationPhase.listening) {
            final located = _locateBest(candidates, currentKeys);
            final displayHypothesis = _pendingText ?? currentText;
            if (located == null) {
              emit(
                state.copyWith(
                  hypothesis: displayHypothesis,
                  clearLocated: true,
                  feedback: const [],
                  extraWords: 0,
                  score: 0,
                ),
              );
            } else {
              emit(
                state.copyWith(
                  hypothesis: displayHypothesis,
                  located: located.passage,
                  feedback: located.feedback,
                  extraWords: located.extraWords,
                  score: located.score,
                ),
              );
            }
          }
        } on Object catch (error) {
          if (!isClosed &&
              attempt == _attempt &&
              state.phase == RecitationPhase.listening) {
            emit(state.copyWith(hypothesis: currentText, error: error));
          }
        }
        final nextText = _pendingText;
        if (nextText == null) break;
        _pendingText = null;
        currentText = nextText;
        currentKeys = normalizeRecitationText(
          nextText,
        ).tokens.map((token) => token.key).toList();
      }
    } finally {
      _lookupInFlight = false;
      _pendingText = null;
      _lookupIdle = null;
      idle.complete();
    }
  }

  /// Aligns [hypothesisKeys] directly against a fixed [RecitationTarget].
  _Located _alignTarget(
    RecitationTarget target,
    List<String> hypothesisKeys,
  ) {
    final normalized = _normalizedBodies.putIfAbsent(
      target.poemId,
      () => normalizeRecitationText(target.poemBody),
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
    );
    final span = expectedKeys.isEmpty
        ? hypothesisKeys.length
        : (hypothesisKeys.length < expectedKeys.length
              ? hypothesisKeys.length
              : expectedKeys.length);
    final score = (alignment.matchedWords / span).clamp(0.0, 1.0);
    final wrongWords = alignment.words
        .where((word) => word.verdict == WordVerdict.wrong)
        .length;
    return _Located(
      passage: LocatedPassage(
        poemId: base.poemId,
        poemKey: base.poemKey,
        poemTitle: base.poemTitle,
        poemAuthorNames: base.poemAuthorNames,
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
    _Located? best;
    for (final candidate in candidates) {
      final normalized = _normalizedBodies.putIfAbsent(
        candidate.poemId,
        () => normalizeRecitationText(candidate.poemBody),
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
        );
        // Precision against the window being aligned: a transcript
        // longer than the window scores its best window-sized span, so
        // long recitations still locate. Short transcripts are unchanged.
        final span = hypothesisKeys.length < expectedKeys.length
            ? hypothesisKeys.length
            : expectedKeys.length;
        final score = (alignment.matchedWords / span).clamp(0.0, 1.0);
        if (!isLocated(matchedWords: alignment.matchedWords, score: score)) {
          continue;
        }
        final wrongWords = alignment.words
            .where((word) => word.verdict == WordVerdict.wrong)
            .length;
        if (best != null &&
            !_beats(
              matchedWords: alignment.matchedWords,
              wrongWords: wrongWords,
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

  /// Whether a new alignment outranks [best]: more matched words, then
  /// fewer wrong words (a later offset beats leading skips), then higher
  /// precision, then deterministic id order.
  bool _beats({
    required int matchedWords,
    required int wrongWords,
    required double score,
    required int poemId,
    required int passageId,
    required _Located best,
  }) {
    if (matchedWords != best.matchedWords) {
      return matchedWords > best.matchedWords;
    }
    if (wrongWords != best.wrongWords) return wrongWords < best.wrongWords;
    if (score != best.score) return score > best.score;
    if (poemId != best.poemId) return poemId < best.poemId;
    return passageId < best.passageId;
  }

  @override
  Future<void> close() {
    // Invalidate retrievals that outlive the widget: their attempt can no
    // longer match, so they return before emitting on a closed cubit.
    _attempt++;
    _pendingText = null;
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
  });

  final LocatedPassage passage;
  final List<WordFeedback> feedback;
  final int extraWords;
  final double score;
  final int matchedWords;
  final int wrongWords;
  final int poemId;
  final int passageId;
}
