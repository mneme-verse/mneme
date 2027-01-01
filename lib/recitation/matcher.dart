/// Word-level comparison of a speech-recognition hypothesis against the
/// expected poem text.
///
/// All inputs are normalized token keys from `normalizeRecitationText`; the
/// matcher never sees display surfaces or audio. It cannot tell whether a
/// matched word was pronounced well, only that the recognizer produced the
/// expected word.
library;

import 'dart:typed_data';

import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/engine/timed_transcript.dart';
import 'package:mneme/recitation/number_normalizer.dart';

export 'package:mneme/recitation/cross_script_phonetics.dart';
export 'package:mneme/recitation/engine/timed_transcript.dart';
export 'package:mneme/recitation/number_normalizer.dart';

/// Verdict for one expected word.
enum WordVerdict {
  /// The recognizer produced the expected word.
  correct,

  /// The word was skipped or a different word was heard.
  wrong,

  /// Nothing heard yet at or after this position (recitation in progress).
  pending,
}

/// Feedback for one expected token.
///
/// `tokenIndex` is the token's index in the normalized poem, so the UI can
/// highlight the source word via its stored offsets. `heard` is the
/// normalized hypothesis key when a different word was heard, null when the
/// word was skipped or nothing was heard yet.
typedef WordFeedback = ({
  int tokenIndex,
  WordVerdict verdict,
  String? heard,
});

/// Contiguous wrong expected tokens paired with their aligned hypothesis span
/// and nearest correct anchor words for acoustic rescoring.
class DisputedSpan {
  /// Creates a disputed span.
  const DisputedSpan({
    required this.expStart,
    required this.expEnd,
    required this.hypStart,
    required this.hypEnd,
    required this.isDeletion,
    this.leftAnchorExpIndex,
    this.rightAnchorExpIndex,
    this.leftAnchorHypIndex,
    this.rightAnchorHypIndex,
  });

  /// Inclusive start index in `expectedKeys`.
  final int expStart;

  /// Exclusive end index in `expectedKeys`.
  final int expEnd;

  /// Inclusive start index in `hypothesisKeys` (equals [hypEnd] on deletions).
  final int hypStart;

  /// Exclusive end index in `hypothesisKeys`.
  final int hypEnd;

  /// Whether no hypothesis tokens aligned to this span (pure omission).
  final bool isDeletion;

  /// Nearest preceding [WordVerdict.correct] expected token index, if any.
  final int? leftAnchorExpIndex;

  /// Nearest following [WordVerdict.correct] expected token index, if any.
  final int? rightAnchorExpIndex;

  /// Hypothesis token index corresponding to [leftAnchorExpIndex], if any.
  final int? leftAnchorHypIndex;

  /// Hypothesis token index corresponding to [rightAnchorExpIndex], if any.
  final int? rightAnchorHypIndex;

  /// Computes a padded millisecond audio window covering the disputed span and
  /// its surrounding anchors using [hypTimings], or `null` if no usable timing
  /// bounds exist.
  WordTiming? computeAudioWindow(
    List<WordTiming?> hypTimings, {
    int padMs = 160,
    int edgeFallbackMs = 450,
  }) {
    WordTiming? timingAt(int? idx) {
      if (idx == null || idx < 0 || idx >= hypTimings.length) return null;
      return hypTimings[idx];
    }

    WordTiming? firstInRange(int start, int end) {
      for (var i = start; i < end && i < hypTimings.length; i++) {
        if (i >= 0 && hypTimings[i] != null) return hypTimings[i];
      }
      return null;
    }

    WordTiming? lastInRange(int start, int end) {
      final hi = end < hypTimings.length ? end : hypTimings.length;
      for (var i = hi - 1; i >= start && i >= 0; i--) {
        if (hypTimings[i] != null) return hypTimings[i];
      }
      return null;
    }

    final left = timingAt(leftAnchorHypIndex);
    final right = timingAt(rightAnchorHypIndex);
    final midFirst = firstInRange(hypStart, hypEnd);
    final midLast = lastInRange(hypStart, hypEnd);

    var rawStart = left?.t0Ms ?? midFirst?.t0Ms;
    var rawEnd = right?.t1Ms ?? midLast?.t1Ms;

    if (rawStart == null && rawEnd == null) return null;
    if (rawStart == null) {
      rawStart = rawEnd! - edgeFallbackMs;
    } else {
      rawEnd ??= rawStart + edgeFallbackMs;
    }
    final start = rawStart - padMs;
    final end = rawEnd + padMs;
    return WordTiming(
      t0Ms: start < 0 ? 0 : start,
      t1Ms: end > (start < 0 ? 0 : start) ? end : (start < 0 ? 0 : start) + 40,
    );
  }
}

/// Result of aligning one hypothesis against one expected token window.
class AlignmentResult {
  const AlignmentResult({
    required this.words,
    required this.extraWords,
    this.firstMatchedHypothesisIndex = -1,
    this.lastMatchedHypothesisIndex = -1,
    this.longestCorrectRun = 0,
    this.matchedRunCount = 0,
    this.isolatedMatches = 0,
    this.matchedHypothesisWords = 0,
    this.disputedSpans = const [],
  });

  /// One entry per expected token, in poem-token order.
  final List<WordFeedback> words;

  /// Hypothesis words consumed by no expected token (repetitions, restarts).
  final int extraWords;

  /// First hypothesis token index matched as correct, or `-1` if none.
  final int firstMatchedHypothesisIndex;

  /// Last hypothesis token index matched as correct, or `-1` if none.
  final int lastMatchedHypothesisIndex;

  /// Length of the longest contiguous run of [WordVerdict.correct] tokens.
  final int longestCorrectRun;

  /// Number of separate contiguous runs of [WordVerdict.correct] tokens.
  final int matchedRunCount;

  /// Number of single-token [WordVerdict.correct] runs isolated by gaps.
  final int isolatedMatches;

  /// Number of hypothesis tokens aligned to correct expected words.
  final int matchedHypothesisWords;

  /// Grouped wrong spans with anchor indices for optional acoustic rescoring.
  final List<DisputedSpan> disputedSpans;

  /// Expected words the recognizer produced.
  int get matchedWords =>
      words.where((word) => word.verdict == WordVerdict.correct).length;
}

/// Minimum hypothesis words that must match before a passage locates.
const minLocatedWords = 3;

/// Minimum `matchedWords / hypothesisLength` for a passage to locate.
const minLocatedScore = 0.5;

// Scaled DP costs (x10) so exact 1:1 matches strictly beat word-boundary
// shifts and cross-script matches. Substitution equals delete/insert (10) so
// skipping k expected words only pays off when matching at least k contiguous
// words, refusing to cherry-pick isolated words across large gaps.
const _costExact = 0;
const _costCompoundExact = 1;
const _costCrossScript = 1;
const _costNumber = 1;
const _costResegmentExact = 2;
const _costCrossScriptCompound = 2;
const _costNumberCompound = 2;
const _costDelete = 10;
const _costInsert = 10;
const _costSubstitute = 10;

const _maxCrossScriptSpan = 3;
const int _maxNumberSpan = maxNumberSpan;
const int _ringSize = _maxNumberSpan + 1;
const _opCrossScriptBase = 16;
const _opNumberBase = 32;

/// Aligns [hypothesisKeys] against [expectedKeys] with word edit distance.
///
/// Matching is strict on word spelling within the same script (no stemming or
/// fuzzy substitution), while tolerating exact word-boundary (space) errors
/// against the known reference text:
/// - **1:2 split**: one expected token heard as two hypothesis tokens
///   (`незаметно` → `не` + `заметно`).
/// - **2:1 merge**: two expected tokens heard as one hypothesis token
///   (`в` + `лесу` → `влесу`).
/// - **2:2 re-segmentation**: shifted space across two adjacent tokens
///   (`передо` + `мной` → `перед` + `омной`).
///
/// When [allowCrossScript] is `true` (default), tokens written in distinct
/// Unicode scripts (e.g. Latin↔Cyrillic, Greek↔Cyrillic, Greek↔Latin,
/// Cyrillic↔Latin) are matched via `any_ascii` romanization and Double
/// Metaphone phonetic codes across 1:1 and multi-token spans up to length 3.
///
/// When [allowNumberNormalization] is `true` (default) and [numberNormalizer]
/// is supplied, digit expressions (integers, grouped thousands, and short
/// attached or separated suffixes) match equivalent CLDR RBNF word numbers
/// across spans up to [maxNumberSpan] tokens using [language] (or script
/// fallback when omitted). Word-to-word mismatches remain errors.
///
/// Substitutions cost the same as delete or insert (`10`) and win ties, so a
/// misrecognized word reports what was heard instead of skipping ahead to
/// cherry-pick isolated words. Insertions (repeated or restarted words) never
/// punish expected tokens; they count as [AlignmentResult.extraWords]. Leading
/// skips are [WordVerdict.wrong]: alignment assumes the window is where
/// recitation happens. Trailing unreached tokens are free (semi-global prefix
/// alignment) and marked [WordVerdict.pending], never wrong, so live
/// recitation does not flag words the learner has not reached.
AlignmentResult alignRecitation({
  required List<String> expectedKeys,
  required List<String> hypothesisKeys,
  bool allowCrossScript = true,
  bool allowNumberNormalization = true,
  Phonemizer? phonemizer,
  NumberNormalizer? numberNormalizer,
  String? language,
}) {
  final operations = _computeAlignment(
    expectedKeys,
    hypothesisKeys,
    allowCrossScript: allowCrossScript,
    allowNumberNormalization: allowNumberNormalization,
    phonemizer: phonemizer,
    numberNormalizer: numberNormalizer,
    language: language,
  );

  var lastHeardOp = -1;
  for (var i = 0; i < operations.length; i++) {
    if (operations[i].type != _OpType.delete) lastHeardOp = i;
  }

  final words = <WordFeedback>[];
  final expToHypFirst = <int?>[];
  final expToHypLast = <int?>[];
  final expHypRanges = <(int hypStart, int hypEnd)>[];
  var extraWords = 0;
  var matchedHypothesisWords = 0;
  var tokenIndex = 0;
  var firstMatchedHyp = -1;
  var lastMatchedHyp = -1;
  for (var i = 0; i < operations.length; i++) {
    final op = operations[i];
    switch (op.type) {
      case _OpType.match:
        if (firstMatchedHyp < 0) firstMatchedHyp = op.hypothesisIndex;
        lastMatchedHyp = op.hypothesisIndex;
        matchedHypothesisWords++;
        words.add((
          tokenIndex: tokenIndex,
          verdict: WordVerdict.correct,
          heard: null,
        ));
        expToHypFirst.add(op.hypothesisIndex);
        expToHypLast.add(op.hypothesisIndex);
        expHypRanges.add((op.hypothesisIndex, op.hypothesisIndex + 1));
        tokenIndex++;
      case _OpType.split:
        final hypStart = op.hypothesisIndex - 1;
        if (firstMatchedHyp < 0) firstMatchedHyp = hypStart;
        lastMatchedHyp = op.hypothesisIndex;
        matchedHypothesisWords += 2;
        words.add((
          tokenIndex: tokenIndex,
          verdict: WordVerdict.correct,
          heard: null,
        ));
        expToHypFirst.add(hypStart);
        expToHypLast.add(op.hypothesisIndex);
        expHypRanges.add((hypStart, op.hypothesisIndex + 1));
        tokenIndex++;
      case _OpType.merge:
        if (firstMatchedHyp < 0) firstMatchedHyp = op.hypothesisIndex;
        lastMatchedHyp = op.hypothesisIndex;
        matchedHypothesisWords++;
        words
          ..add((
            tokenIndex: tokenIndex,
            verdict: WordVerdict.correct,
            heard: null,
          ))
          ..add((
            tokenIndex: tokenIndex + 1,
            verdict: WordVerdict.correct,
            heard: null,
          ));
        expToHypFirst
          ..add(op.hypothesisIndex)
          ..add(op.hypothesisIndex);
        expToHypLast
          ..add(op.hypothesisIndex)
          ..add(op.hypothesisIndex);
        expHypRanges
          ..add((op.hypothesisIndex, op.hypothesisIndex + 1))
          ..add((op.hypothesisIndex, op.hypothesisIndex + 1));
        tokenIndex += 2;
      case _OpType.resegment:
        final hypStart = op.hypothesisIndex - 1;
        if (firstMatchedHyp < 0) firstMatchedHyp = hypStart;
        lastMatchedHyp = op.hypothesisIndex;
        matchedHypothesisWords += 2;
        words
          ..add((
            tokenIndex: tokenIndex,
            verdict: WordVerdict.correct,
            heard: null,
          ))
          ..add((
            tokenIndex: tokenIndex + 1,
            verdict: WordVerdict.correct,
            heard: null,
          ));
        expToHypFirst
          ..add(hypStart)
          ..add(op.hypothesisIndex);
        expToHypLast
          ..add(hypStart)
          ..add(op.hypothesisIndex);
        expHypRanges
          ..add((hypStart, op.hypothesisIndex + 1))
          ..add((hypStart, op.hypothesisIndex + 1));
        tokenIndex += 2;
      case _OpType.crossScript:
      case _OpType.numberMatch:
        final hypStart = op.hypothesisIndex - op.hypLen + 1;
        if (firstMatchedHyp < 0) firstMatchedHyp = hypStart;
        lastMatchedHyp = op.hypothesisIndex;
        matchedHypothesisWords += op.hypLen;
        for (var k = 0; k < op.expLen; k++) {
          words.add((
            tokenIndex: tokenIndex + k,
            verdict: WordVerdict.correct,
            heard: null,
          ));
          expToHypFirst.add(hypStart);
          expToHypLast.add(op.hypothesisIndex);
          expHypRanges.add((hypStart, op.hypothesisIndex + 1));
        }
        tokenIndex += op.expLen;
      case _OpType.substitute:
        words.add((
          tokenIndex: tokenIndex,
          verdict: WordVerdict.wrong,
          heard: hypothesisKeys[op.hypothesisIndex],
        ));
        expToHypFirst.add(op.hypothesisIndex);
        expToHypLast.add(op.hypothesisIndex);
        expHypRanges.add((op.hypothesisIndex, op.hypothesisIndex + 1));
        tokenIndex++;
      case _OpType.delete:
        words.add((
          tokenIndex: tokenIndex,
          verdict: i > lastHeardOp ? WordVerdict.pending : WordVerdict.wrong,
          heard: null,
        ));
        expToHypFirst.add(null);
        expToHypLast.add(null);
        expHypRanges.add((0, 0));
        tokenIndex++;
      case _OpType.insert:
        extraWords++;
    }
  }
  final disputedSpans = _extractDisputedSpans(
    words: words,
    expToHypFirst: expToHypFirst,
    expToHypLast: expToHypLast,
    expHypRanges: expHypRanges,
  );
  var longestCorrectRun = 0;
  var matchedRunCount = 0;
  var isolatedMatches = 0;
  var currentRun = 0;
  for (final word in words) {
    if (word.verdict == WordVerdict.correct) {
      currentRun++;
      if (currentRun > longestCorrectRun) longestCorrectRun = currentRun;
    } else if (currentRun > 0) {
      matchedRunCount++;
      if (currentRun == 1) isolatedMatches++;
      currentRun = 0;
    }
  }
  if (currentRun > 0) {
    matchedRunCount++;
    if (currentRun == 1) isolatedMatches++;
  }
  return AlignmentResult(
    words: words,
    extraWords: extraWords,
    firstMatchedHypothesisIndex: firstMatchedHyp,
    lastMatchedHypothesisIndex: lastMatchedHyp,
    longestCorrectRun: longestCorrectRun,
    matchedRunCount: matchedRunCount,
    isolatedMatches: isolatedMatches,
    matchedHypothesisWords: matchedHypothesisWords,
    disputedSpans: disputedSpans,
  );
}

List<DisputedSpan> _extractDisputedSpans({
  required List<WordFeedback> words,
  required List<int?> expToHypFirst,
  required List<int?> expToHypLast,
  required List<(int hypStart, int hypEnd)> expHypRanges,
}) {
  final spans = <DisputedSpan>[];
  var i = 0;
  while (i < words.length) {
    if (words[i].verdict != WordVerdict.wrong) {
      i++;
      continue;
    }
    final expStart = i;
    while (i < words.length && words[i].verdict == WordVerdict.wrong) {
      i++;
    }
    final expEnd = i;
    final leftAnchorExp =
        expStart > 0 && words[expStart - 1].verdict == WordVerdict.correct
        ? expStart - 1
        : null;
    final rightAnchorExp =
        expEnd < words.length && words[expEnd].verdict == WordVerdict.correct
        ? expEnd
        : null;
    final leftAnchorHyp = leftAnchorExp == null
        ? null
        : expToHypLast[leftAnchorExp];
    final rightAnchorHyp = rightAnchorExp == null
        ? null
        : expToHypFirst[rightAnchorExp];

    var hasSub = false;
    var minHyp = 1 << 30;
    var maxHyp = -1;
    for (var k = expStart; k < expEnd; k++) {
      final (hs, he) = expHypRanges[k];
      if (he > hs) {
        hasSub = true;
        if (hs < minHyp) minHyp = hs;
        if (he > maxHyp) maxHyp = he;
      }
    }
    final hypStart = hasSub ? minHyp : (leftAnchorHyp ?? -1) + 1;
    final hypEnd = hasSub ? maxHyp : hypStart;
    spans.add(
      DisputedSpan(
        expStart: expStart,
        expEnd: expEnd,
        hypStart: hypStart,
        hypEnd: hypEnd,
        isDeletion: !hasSub,
        leftAnchorExpIndex: leftAnchorExp,
        rightAnchorExpIndex: rightAnchorExp,
        leftAnchorHypIndex: leftAnchorHyp,
        rightAnchorHypIndex: rightAnchorHyp,
      ),
    );
  }
  return spans;
}

/// Returns a copy of [alignment] with expected tokens in
/// [confirmedExpectedIndices] promoted from [WordVerdict.wrong] to
/// [WordVerdict.correct].
AlignmentResult applyAcousticConfirmations({
  required AlignmentResult alignment,
  required Set<int> confirmedExpectedIndices,
}) {
  if (confirmedExpectedIndices.isEmpty) return alignment;
  final updated = <WordFeedback>[
    for (var i = 0; i < alignment.words.length; i++)
      if (alignment.words[i].verdict == WordVerdict.wrong &&
          confirmedExpectedIndices.contains(i))
        (
          tokenIndex: alignment.words[i].tokenIndex,
          verdict: WordVerdict.correct,
          heard: null,
        )
      else
        alignment.words[i],
  ];
  return AlignmentResult(
    words: updated,
    extraWords: alignment.extraWords,
    firstMatchedHypothesisIndex: alignment.firstMatchedHypothesisIndex,
    lastMatchedHypothesisIndex: alignment.lastMatchedHypothesisIndex,
    longestCorrectRun: alignment.longestCorrectRun,
    matchedRunCount: alignment.matchedRunCount,
    isolatedMatches: alignment.isolatedMatches,
    matchedHypothesisWords: alignment.matchedHypothesisWords,
    disputedSpans: alignment.disputedSpans,
  );
}

/// Precision of [hypothesisKeys] against [expectedKeys]: matched words over
/// hypothesis length, clamped to `[0, 1]`. Zero when the hypothesis is empty.
double scoreRecitation({
  required List<String> expectedKeys,
  required List<String> hypothesisKeys,
  bool allowCrossScript = true,
  bool allowNumberNormalization = true,
  Phonemizer? phonemizer,
  NumberNormalizer? numberNormalizer,
  String? language,
}) {
  if (hypothesisKeys.isEmpty) return 0;
  final alignment = alignRecitation(
    expectedKeys: expectedKeys,
    hypothesisKeys: hypothesisKeys,
    allowCrossScript: allowCrossScript,
    allowNumberNormalization: allowNumberNormalization,
    phonemizer: phonemizer,
    numberNormalizer: numberNormalizer,
    language: language,
  );
  final matched = alignment.matchedHypothesisWords > alignment.matchedWords
      ? alignment.matchedHypothesisWords
      : alignment.matchedWords;
  return (matched / hypothesisKeys.length).clamp(0.0, 1.0);
}

/// Whether an alignment is strong enough to claim "which poem and where".
bool isLocated({required int matchedWords, required double score}) =>
    matchedWords >= minLocatedWords && score >= minLocatedScore;

enum _OpType {
  match,
  split,
  merge,
  resegment,
  substitute,
  delete,
  insert,
  crossScript,
  numberMatch,
}

int _encodeCrossScriptOp(int expLen, int hypLen) =>
    _opCrossScriptBase + (expLen - 1) * _maxCrossScriptSpan + (hypLen - 1);

int _encodeNumberOp(int expLen, int hypLen) =>
    _opNumberBase + (expLen - 1) * _maxNumberSpan + (hypLen - 1);

typedef _Op = ({_OpType type, int hypothesisIndex, int expLen, int hypLen});

_Op _decodeOp(int opCode, int j) {
  if (opCode >= _opNumberBase) {
    final encoded = opCode - _opNumberBase;
    final expLen = (encoded ~/ _maxNumberSpan) + 1;
    final hypLen = (encoded % _maxNumberSpan) + 1;
    return (
      type: _OpType.numberMatch,
      hypothesisIndex: j - 1,
      expLen: expLen,
      hypLen: hypLen,
    );
  }
  if (opCode >= _opCrossScriptBase) {
    final encoded = opCode - _opCrossScriptBase;
    final expLen = (encoded ~/ _maxCrossScriptSpan) + 1;
    final hypLen = (encoded % _maxCrossScriptSpan) + 1;
    return (
      type: _OpType.crossScript,
      hypothesisIndex: j - 1,
      expLen: expLen,
      hypLen: hypLen,
    );
  }
  final type = _OpType.values[opCode];
  return switch (type) {
    _OpType.match ||
    _OpType.substitute ||
    _OpType.crossScript ||
    _OpType.numberMatch => (
      type: type == _OpType.crossScript || type == _OpType.numberMatch
          ? _OpType.substitute
          : type,
      hypothesisIndex: j - 1,
      expLen: 1,
      hypLen: 1,
    ),
    _OpType.split => (
      type: type,
      hypothesisIndex: j - 1,
      expLen: 1,
      hypLen: 2,
    ),
    _OpType.merge => (
      type: type,
      hypothesisIndex: j - 1,
      expLen: 2,
      hypLen: 1,
    ),
    _OpType.resegment => (
      type: type,
      hypothesisIndex: j - 1,
      expLen: 2,
      hypLen: 2,
    ),
    _OpType.delete => (
      type: type,
      hypothesisIndex: -1,
      expLen: 1,
      hypLen: 0,
    ),
    _OpType.insert => (
      type: type,
      hypothesisIndex: j - 1,
      expLen: 0,
      hypLen: 1,
    ),
  };
}

class _CrossScriptContext {
  _CrossScriptContext._({
    required this.expectedKeys,
    required this.hypothesisKeys,
    required this.expectedScripts,
    required this.hypothesisScripts,
    required this.expectedRunLen,
    required this.hypothesisRunLen,
    required this.expectedAscii,
    required this.hypothesisAscii,
    required this.expectedCodes,
    required this.hypothesisCodes,
    required this.codeCache,
    required this.phonemizer,
  });

  final List<String> expectedKeys;
  final List<String> hypothesisKeys;
  final List<TextScript?> expectedScripts;
  final List<TextScript?> hypothesisScripts;
  final List<int> expectedRunLen;
  final List<int> hypothesisRunLen;
  final List<String> expectedAscii;
  final List<String> hypothesisAscii;
  final List<Set<String>> expectedCodes;
  final List<Set<String>> hypothesisCodes;
  final Map<(TextScript?, String), Set<String>> codeCache;
  final Phonemizer? phonemizer;

  Set<String> codesFor(String text, TextScript? script) {
    if (text.isEmpty) return const {};
    return codeCache.putIfAbsent(
      (script, text),
      () => crossScriptPhoneticCodes(
        text,
        script: script,
        phonemizer: phonemizer,
      ),
    );
  }

  String joinedExpectedAscii(int endExclusive, int len) {
    if (len == 1) return expectedAscii[endExclusive - 1];
    final buf = StringBuffer();
    final start = endExclusive - len;
    for (var k = start; k < endExclusive; k++) {
      buf.write(expectedAscii[k]);
    }
    return buf.toString();
  }

  String joinedExpectedText(int endExclusive, int len) {
    if (len == 1) return expectedKeys[endExclusive - 1];
    return expectedKeys.sublist(endExclusive - len, endExclusive).join(' ');
  }

  String joinedHypothesisAscii(int endExclusive, int len) {
    if (len == 1) return hypothesisAscii[endExclusive - 1];
    final buf = StringBuffer();
    final start = endExclusive - len;
    for (var k = start; k < endExclusive; k++) {
      buf.write(hypothesisAscii[k]);
    }
    return buf.toString();
  }

  String joinedHypothesisText(int endExclusive, int len) {
    if (len == 1) return hypothesisKeys[endExclusive - 1];
    return hypothesisKeys.sublist(endExclusive - len, endExclusive).join(' ');
  }

  static _CrossScriptContext? tryBuild({
    required List<String> expectedKeys,
    required List<String> hypothesisKeys,
    required bool allowCrossScript,
    required Phonemizer? phonemizer,
  }) {
    final n = expectedKeys.length;
    final m = hypothesisKeys.length;
    if (!allowCrossScript || n == 0 || m == 0) return null;

    final expectedScripts = List<TextScript?>.filled(n, null);
    final expectedScriptSet = <TextScript>{};
    for (var i = 0; i < n; i++) {
      final script = detectTextScript(expectedKeys[i]);
      expectedScripts[i] = script;
      if (script != null) expectedScriptSet.add(script);
    }
    if (expectedScriptSet.isEmpty) return null;

    final hypothesisScripts = List<TextScript?>.filled(m, null);
    final hypothesisScriptSet = <TextScript>{};
    for (var j = 0; j < m; j++) {
      final script = detectTextScript(hypothesisKeys[j]);
      hypothesisScripts[j] = script;
      if (script != null) hypothesisScriptSet.add(script);
    }
    if (hypothesisScriptSet.isEmpty) return null;

    // Fast path: when both sides use the exact same single script, avoid all
    // romanization and phonetic work in the DP loop.
    if (expectedScriptSet.length == 1 &&
        hypothesisScriptSet.length == 1 &&
        expectedScriptSet.first == hypothesisScriptSet.first) {
      return null;
    }

    final expectedRunLen = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final script = expectedScripts[i];
      if (script == null) continue;
      if (i > 0 && expectedScripts[i - 1] == script) {
        final next = expectedRunLen[i - 1] + 1;
        expectedRunLen[i] = next > _maxCrossScriptSpan
            ? _maxCrossScriptSpan
            : next;
      } else {
        expectedRunLen[i] = 1;
      }
    }

    final hypothesisRunLen = List<int>.filled(m, 0);
    for (var j = 0; j < m; j++) {
      final script = hypothesisScripts[j];
      if (script == null) continue;
      if (j > 0 && hypothesisScripts[j - 1] == script) {
        final next = hypothesisRunLen[j - 1] + 1;
        hypothesisRunLen[j] = next > _maxCrossScriptSpan
            ? _maxCrossScriptSpan
            : next;
      } else {
        hypothesisRunLen[j] = 1;
      }
    }

    final codeCache = <(TextScript?, String), Set<String>>{};
    Set<String> lookupCodes(String text, TextScript script, String ascii) {
      if (ascii.length < 3) return const {};
      return codeCache.putIfAbsent(
        (script, text),
        () => crossScriptPhoneticCodes(
          text,
          script: script,
          phonemizer: phonemizer,
        ),
      );
    }

    final expectedAscii = List<String>.filled(n, '');
    final expectedCodes = List<Set<String>>.filled(n, const {});
    for (var i = 0; i < n; i++) {
      final script = expectedScripts[i];
      if (script == null) continue;
      final hasOpposite =
          hypothesisScriptSet.length > 1 ||
          !hypothesisScriptSet.contains(script);
      if (!hasOpposite) continue;
      final token = expectedKeys[i];
      final ascii = romanizeToAsciiLetters(token);
      expectedAscii[i] = ascii;
      expectedCodes[i] = lookupCodes(token, script, ascii);
    }

    final hypothesisAscii = List<String>.filled(m, '');
    final hypothesisCodes = List<Set<String>>.filled(m, const {});
    for (var j = 0; j < m; j++) {
      final script = hypothesisScripts[j];
      if (script == null) continue;
      final hasOpposite =
          expectedScriptSet.length > 1 || !expectedScriptSet.contains(script);
      if (!hasOpposite) continue;
      final token = hypothesisKeys[j];
      final ascii = romanizeToAsciiLetters(token);
      hypothesisAscii[j] = ascii;
      hypothesisCodes[j] = lookupCodes(token, script, ascii);
    }

    return _CrossScriptContext._(
      expectedKeys: expectedKeys,
      hypothesisKeys: hypothesisKeys,
      expectedScripts: expectedScripts,
      hypothesisScripts: hypothesisScripts,
      expectedRunLen: expectedRunLen,
      hypothesisRunLen: hypothesisRunLen,
      expectedAscii: expectedAscii,
      hypothesisAscii: hypothesisAscii,
      expectedCodes: expectedCodes,
      hypothesisCodes: hypothesisCodes,
      codeCache: codeCache,
      phonemizer: phonemizer,
    );
  }
}

class _NumberMatchContext {
  _NumberMatchContext._(this.matchesByExpectedEnd);

  final List<Map<int, List<NumericMatch>>?> matchesByExpectedEnd;

  static _NumberMatchContext? tryBuild({
    required List<String> expectedKeys,
    required List<String> hypothesisKeys,
    required bool allowNumberNormalization,
    required NumberNormalizer? numberNormalizer,
    required String? language,
  }) {
    if (!allowNumberNormalization ||
        numberNormalizer == null ||
        expectedKeys.isEmpty ||
        hypothesisKeys.isEmpty) {
      return null;
    }
    final table = buildNumericMatchTable(
      expectedKeys: expectedKeys,
      hypothesisKeys: hypothesisKeys,
      normalizer: numberNormalizer,
      language: language,
    );
    return table == null ? null : _NumberMatchContext._(table);
  }
}

const _bandedThreshold = 250000;
const _initialBand = 128;
const _maxBand = 1024;
const int _infCost = 1 << 29;

List<_Op> _computeAlignment(
  List<String> expectedKeys,
  List<String> hypothesisKeys, {
  required bool allowCrossScript,
  required bool allowNumberNormalization,
  required Phonemizer? phonemizer,
  required NumberNormalizer? numberNormalizer,
  required String? language,
}) {
  final context = _CrossScriptContext.tryBuild(
    expectedKeys: expectedKeys,
    hypothesisKeys: hypothesisKeys,
    allowCrossScript: allowCrossScript,
    phonemizer: phonemizer,
  );
  final numberContext = _NumberMatchContext.tryBuild(
    expectedKeys: expectedKeys,
    hypothesisKeys: hypothesisKeys,
    allowNumberNormalization: allowNumberNormalization,
    numberNormalizer: numberNormalizer,
    language: language,
  );
  final n = expectedKeys.length;
  final m = hypothesisKeys.length;
  if (n * m > _bandedThreshold) {
    for (var band = _initialBand; band <= _maxBand; band *= 2) {
      final (ops, touchedEdge) = _computeBandedAlignment(
        expectedKeys,
        hypothesisKeys,
        band,
        context,
        numberContext,
      );
      if (!touchedEdge) return ops;
    }
  }
  return _computeFullAlignment(
    expectedKeys,
    hypothesisKeys,
    context,
    numberContext,
  );
}

(List<_Op>, bool) _computeBandedAlignment(
  List<String> expectedKeys,
  List<String> hypothesisKeys,
  int band,
  _CrossScriptContext? context,
  _NumberMatchContext? numberContext,
) {
  final n = expectedKeys.length;
  final m = hypothesisKeys.length;
  final effectiveN = n < m + band ? n : m + band;
  final stride = 2 * band + 1;
  final rows = List<Int32List>.generate(_ringSize, (_) => Int32List(stride));
  rows[0].fillRange(0, stride, _infCost);
  final ops = Uint8List((effectiveN + 1) * stride);

  final jEnd0 = m < band ? m : band;
  for (var j = 0; j <= jEnd0; j++) {
    final col = j + band;
    rows[0][col] = j * _costInsert;
    ops[col] = _OpType.insert.index;
  }

  var bestEndCost = m <= band ? rows[0][m + band] : _infCost;
  var bestEndI = m <= band ? 0 : -1;

  for (var i = 1; i <= effectiveN; i++) {
    final exp = expectedKeys[i - 1];
    final rowOffset = i * stride;
    final curr = rows[i % _ringSize]..fillRange(0, stride, _infCost);
    final prev1 = rows[(i - 1) % _ringSize];
    final prev2 = i >= 2 ? rows[(i - 2) % _ringSize] : null;
    final expScript = context?.expectedScripts[i - 1];
    final expRun = context?.expectedRunLen[i - 1] ?? 0;
    final expAscii = context?.expectedAscii[i - 1] ?? '';
    final expCodes = context?.expectedCodes[i - 1] ?? const {};
    final expNumMatches = numberContext?.matchesByExpectedEnd[i];
    final jLow = i - band > 0 ? i - band : 0;
    final jHigh = i + band < m ? i + band : m;

    for (var j = jLow; j <= jHigh; j++) {
      final col = j - i + band;
      if (j == 0) {
        curr[col] = i * _costDelete;
        ops[rowOffset + col] = _OpType.delete.index;
        continue;
      }
      final hyp = hypothesisKeys[j - 1];
      final hypScript = context?.hypothesisScripts[j - 1];
      final isCrossScript =
          expScript != null && hypScript != null && expScript != hypScript;

      // 1:1 exact match, cross-script match, or substitute from (i-1, j-1).
      final diag = prev1[col];
      int best;
      int bestOpCode;
      if (exp == hyp) {
        best = diag + _costExact;
        bestOpCode = _OpType.match.index;
      } else if (isCrossScript &&
          matchesCrossScriptAscii(
            expAscii,
            expCodes,
            context!.hypothesisAscii[j - 1],
            context.hypothesisCodes[j - 1],
          )) {
        best = diag + _costCrossScript;
        bestOpCode = _encodeCrossScriptOp(1, 1);
      } else {
        best = diag + _costSubstitute;
        bestOpCode = _OpType.substitute.index;
      }

      // 1:0 deletion from (i-1, j) -> col + 1 in prev1.
      if (col + 1 < stride) {
        final deletion = prev1[col + 1] + _costDelete;
        if (deletion < best) {
          best = deletion;
          bestOpCode = _OpType.delete.index;
        }
      }

      // 0:1 insertion from (i, j-1) -> col - 1 in curr.
      if (col - 1 >= 0) {
        final insertion = curr[col - 1] + _costInsert;
        if (insertion < best) {
          best = insertion;
          bestOpCode = _OpType.insert.index;
        }
      }

      // 1:2 split from (i-1, j-2) -> col - 1 in prev1.
      if (j >= 2 && col - 1 >= 0 && prev1[col - 1] < _infCost) {
        final prevHyp = hypothesisKeys[j - 2];
        if (prevHyp.length + hyp.length == exp.length &&
            '$prevHyp$hyp' == exp) {
          final candidate = prev1[col - 1] + _costCompoundExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.split.index;
          }
        }
      }

      // 2:1 merge from (i-2, j-1) -> col + 1 in prev2.
      if (prev2 != null && col + 1 < stride && prev2[col + 1] < _infCost) {
        final prevExp = expectedKeys[i - 2];
        if (prevExp.length + exp.length == hyp.length &&
            '$prevExp$exp' == hyp) {
          final candidate = prev2[col + 1] + _costCompoundExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.merge.index;
          }
        }
      }

      // 2:2 re-segmentation from (i-2, j-2) -> col in prev2.
      if (prev2 != null && j >= 2 && prev2[col] < _infCost) {
        final prevExp = expectedKeys[i - 2];
        final prevHyp = hypothesisKeys[j - 2];
        if (prevExp != prevHyp &&
            exp != hyp &&
            prevExp.length + exp.length == prevHyp.length + hyp.length &&
            '$prevExp$exp' == '$prevHyp$hyp') {
          final candidate = prev2[col] + _costResegmentExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.resegment.index;
          }
        }
      }

      // Multi-token cross-script spans (1..3 x 1..3, excluding 1:1).
      if (isCrossScript) {
        final hypRun = context!.hypothesisRunLen[j - 1];
        for (var expLen = 1; expLen <= expRun; expLen++) {
          if (i < expLen) break;
          final row = rows[(i - expLen) % _ringSize];
          for (var hypLen = 1; hypLen <= hypRun; hypLen++) {
            if (expLen == 1 && hypLen == 1) continue;
            if (j < hypLen) break;
            final prevCol = col + expLen - hypLen;
            if (prevCol < 0 || prevCol >= stride) continue;
            final prevCost = row[prevCol];
            if (prevCost >= _infCost) continue;
            final candidate = prevCost + _costCrossScriptCompound;
            if (candidate >= best) continue;
            final expJoined = context.joinedExpectedAscii(i, expLen);
            if (expJoined.length < 4) continue;
            final hypJoined = context.joinedHypothesisAscii(j, hypLen);
            if (hypJoined.length < 4) continue;
            final expText = context.joinedExpectedText(i, expLen);
            final hypText = context.joinedHypothesisText(j, hypLen);
            if (matchesCrossScriptAscii(
              expJoined,
              context.codesFor(expText, expScript),
              hypJoined,
              context.codesFor(hypText, hypScript),
            )) {
              best = candidate;
              bestOpCode = _encodeCrossScriptOp(expLen, hypLen);
            }
          }
        }
      }

      // Numeric span matches (digits <-> CLDR RBNF word numbers).
      final numPairs = expNumMatches?[j];
      if (numPairs != null) {
        for (final pair in numPairs) {
          final expLen = pair.expLen;
          final hypLen = pair.hypLen;
          final prevCol = col + expLen - hypLen;
          if (prevCol < 0 || prevCol >= stride) continue;
          final prevCost = rows[(i - expLen) % _ringSize][prevCol];
          if (prevCost >= _infCost) continue;
          final cost = (expLen == 1 && hypLen == 1)
              ? _costNumber
              : _costNumberCompound;
          final candidate = prevCost + cost;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _encodeNumberOp(expLen, hypLen);
          }
        }
      }

      curr[col] = best;
      ops[rowOffset + col] = bestOpCode;
    }

    if (m >= jLow && m <= jHigh) {
      final endCol = m - i + band;
      final cost = curr[endCol];
      if (cost < _infCost && cost <= bestEndCost) {
        bestEndCost = cost;
        bestEndI = i;
      }
    }
  }

  if (bestEndI < 0 || bestEndCost >= _infCost) {
    return (const [], true);
  }

  final operations = <_Op>[];
  var touchedEdge =
      bestEndCost > band * _costDelete ||
      (effectiveN < n && bestEndI == effectiveN);
  var i = bestEndI;
  var j = m;
  while (i > 0 || j > 0) {
    final col = j - i + band;
    if ((col == 0 && j > 0 && i < bestEndI) || (col == stride - 1 && j < m)) {
      touchedEdge = true;
    }
    final op = _decodeOp(ops[i * stride + col], j);
    operations.add(op);
    i -= op.expLen;
    j -= op.hypLen;
  }
  final forward = operations.reversed.toList();
  for (var k = bestEndI; k < n; k++) {
    forward.add((
      type: _OpType.delete,
      hypothesisIndex: -1,
      expLen: 1,
      hypLen: 0,
    ));
  }
  return (forward, touchedEdge);
}

List<_Op> _computeFullAlignment(
  List<String> expectedKeys,
  List<String> hypothesisKeys,
  _CrossScriptContext? context,
  _NumberMatchContext? numberContext,
) {
  final n = expectedKeys.length;
  final m = hypothesisKeys.length;
  final stride = m + 1;
  final rows = List<Int32List>.generate(_ringSize, (_) => Int32List(stride));
  final ops = Uint8List((n + 1) * stride);

  for (var j = 1; j <= m; j++) {
    rows[0][j] = j * _costInsert;
    ops[j] = _OpType.insert.index;
  }

  var bestEndCost = rows[0][m];
  var bestEndI = 0;

  for (var i = 1; i <= n; i++) {
    final exp = expectedKeys[i - 1];
    final rowOffset = i * stride;
    final curr = rows[i % _ringSize];
    final prev1 = rows[(i - 1) % _ringSize];
    final prev2 = i >= 2 ? rows[(i - 2) % _ringSize] : null;
    final expScript = context?.expectedScripts[i - 1];
    final expRun = context?.expectedRunLen[i - 1] ?? 0;
    final expAscii = context?.expectedAscii[i - 1] ?? '';
    final expCodes = context?.expectedCodes[i - 1] ?? const {};
    final expNumMatches = numberContext?.matchesByExpectedEnd[i];

    curr[0] = i * _costDelete;
    ops[rowOffset] = _OpType.delete.index;
    for (var j = 1; j <= m; j++) {
      final hyp = hypothesisKeys[j - 1];
      final hypScript = context?.hypothesisScripts[j - 1];
      final isCrossScript =
          expScript != null && hypScript != null && expScript != hypScript;

      // 1:1 exact match, cross-script match, or substitute (checked first so
      // substitution wins ties against delete + insert).
      int best;
      int bestOpCode;
      if (exp == hyp) {
        best = prev1[j - 1] + _costExact;
        bestOpCode = _OpType.match.index;
      } else if (isCrossScript &&
          matchesCrossScriptAscii(
            expAscii,
            expCodes,
            context!.hypothesisAscii[j - 1],
            context.hypothesisCodes[j - 1],
          )) {
        best = prev1[j - 1] + _costCrossScript;
        bestOpCode = _encodeCrossScriptOp(1, 1);
      } else {
        best = prev1[j - 1] + _costSubstitute;
        bestOpCode = _OpType.substitute.index;
      }

      // 1:0 deletion (skip).
      final deletion = prev1[j] + _costDelete;
      if (deletion < best) {
        best = deletion;
        bestOpCode = _OpType.delete.index;
      }

      // 0:1 insertion (extra).
      final insertion = curr[j - 1] + _costInsert;
      if (insertion < best) {
        best = insertion;
        bestOpCode = _OpType.insert.index;
      }

      // 1:2 split: one expected token heard as two hypothesis tokens
      // (e.g. `незаметно` -> `не` + `заметно`).
      if (j >= 2) {
        final prevHyp = hypothesisKeys[j - 2];
        if (prevHyp.length + hyp.length == exp.length &&
            '$prevHyp$hyp' == exp) {
          final candidate = prev1[j - 2] + _costCompoundExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.split.index;
          }
        }
      }

      // 2:1 merge: two expected tokens heard as one hypothesis token
      // (e.g. `в` + `лесу` -> `влесу`).
      if (prev2 != null) {
        final prevExp = expectedKeys[i - 2];
        if (prevExp.length + exp.length == hyp.length &&
            '$prevExp$exp' == hyp) {
          final candidate = prev2[j - 1] + _costCompoundExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.merge.index;
          }
        }
      }

      // 2:2 re-segmentation: shifted word boundary across two adjacent tokens
      // (e.g. `передо` + `мной` -> `перед` + `омной`).
      if (prev2 != null && j >= 2) {
        final prevExp = expectedKeys[i - 2];
        final prevHyp = hypothesisKeys[j - 2];
        if (prevExp != prevHyp &&
            exp != hyp &&
            prevExp.length + exp.length == prevHyp.length + hyp.length &&
            '$prevExp$exp' == '$prevHyp$hyp') {
          final candidate = prev2[j - 2] + _costResegmentExact;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _OpType.resegment.index;
          }
        }
      }

      // Multi-token cross-script spans (1..3 x 1..3, excluding 1:1).
      if (isCrossScript) {
        final hypRun = context!.hypothesisRunLen[j - 1];
        for (var expLen = 1; expLen <= expRun; expLen++) {
          if (i < expLen) break;
          final row = rows[(i - expLen) % _ringSize];
          for (var hypLen = 1; hypLen <= hypRun; hypLen++) {
            if (expLen == 1 && hypLen == 1) continue;
            if (j < hypLen) break;
            final candidate = row[j - hypLen] + _costCrossScriptCompound;
            if (candidate >= best) continue;
            final expJoined = context.joinedExpectedAscii(i, expLen);
            if (expJoined.length < 4) continue;
            final hypJoined = context.joinedHypothesisAscii(j, hypLen);
            if (hypJoined.length < 4) continue;
            final expText = context.joinedExpectedText(i, expLen);
            final hypText = context.joinedHypothesisText(j, hypLen);
            if (matchesCrossScriptAscii(
              expJoined,
              context.codesFor(expText, expScript),
              hypJoined,
              context.codesFor(hypText, hypScript),
            )) {
              best = candidate;
              bestOpCode = _encodeCrossScriptOp(expLen, hypLen);
            }
          }
        }
      }

      // Numeric span matches (digits <-> CLDR RBNF word numbers).
      final numPairs = expNumMatches?[j];
      if (numPairs != null) {
        for (final pair in numPairs) {
          final expLen = pair.expLen;
          final hypLen = pair.hypLen;
          final cost = (expLen == 1 && hypLen == 1)
              ? _costNumber
              : _costNumberCompound;
          final candidate = rows[(i - expLen) % _ringSize][j - hypLen] + cost;
          if (candidate < best) {
            best = candidate;
            bestOpCode = _encodeNumberOp(expLen, hypLen);
          }
        }
      }

      curr[j] = best;
      ops[rowOffset + j] = bestOpCode;
    }

    if (curr[m] <= bestEndCost) {
      bestEndCost = curr[m];
      bestEndI = i;
    }
  }

  final operations = <_Op>[];
  var i = bestEndI;
  var j = m;
  while (i > 0 || j > 0) {
    final op = _decodeOp(ops[i * stride + j], j);
    operations.add(op);
    i -= op.expLen;
    j -= op.hypLen;
  }
  final forward = operations.reversed.toList();
  for (var k = bestEndI; k < n; k++) {
    forward.add((
      type: _OpType.delete,
      hypothesisIndex: -1,
      expLen: 1,
      hypLen: 0,
    ));
  }
  return forward;
}
