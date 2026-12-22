/// Word-level comparison of a speech-recognition hypothesis against the
/// expected poem text.
///
/// All inputs are normalized token keys from `normalizeRecitationText`; the
/// matcher never sees display surfaces or audio. It cannot tell whether a
/// matched word was pronounced well, only that the recognizer produced the
/// expected word.
library;

import 'dart:typed_data';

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

/// Result of aligning one hypothesis against one expected token window.
class AlignmentResult {
  const AlignmentResult({required this.words, required this.extraWords});

  /// One entry per expected token, in poem-token order.
  final List<WordFeedback> words;

  /// Hypothesis words consumed by no expected token (repetitions, restarts).
  final int extraWords;

  /// Expected words the recognizer produced.
  int get matchedWords =>
      words.where((word) => word.verdict == WordVerdict.correct).length;
}

/// Minimum hypothesis words that must match before a passage locates.
const minLocatedWords = 3;

/// Minimum `matchedWords / hypothesisLength` for a passage to locate.
const minLocatedScore = 0.5;

// Scaled DP costs (x10) so exact 1:1 matches strictly beat word-boundary
// shifts, while substitution still ties delete + insert (20 == 10 + 10).
const _costExact = 0;
const _costCompoundExact = 1;
const _costResegmentExact = 2;
const _costDelete = 10;
const _costInsert = 10;
const _costSubstitute = 20;

/// Aligns [hypothesisKeys] against [expectedKeys] with word edit distance.
///
/// Matching is strict on word spelling (no stemming or fuzzy substitution),
/// while tolerating exact word-boundary (space) errors against the known
/// reference text:
/// - **1:2 split**: one expected token heard as two hypothesis tokens
///   (`незаметно` → `не` + `заметно`).
/// - **2:1 merge**: two expected tokens heard as one hypothesis token
///   (`в` + `лесу` → `влесу`).
/// - **2:2 re-segmentation**: shifted space across two adjacent tokens
///   (`передо` + `мной` → `перед` + `омной`).
///
/// Substitutions tie delete + insert (`20 == 10 + 10`) and win ties, so a
/// misrecognized word reports what was heard. Insertions (repeated or
/// restarted words) never punish expected tokens; they count as
/// [AlignmentResult.extraWords]. Leading skips are [WordVerdict.wrong]:
/// alignment assumes the window is where recitation happens. Trailing
/// unreached tokens are [WordVerdict.pending], never wrong, so live
/// recitation does not flag words the learner has not reached.
AlignmentResult alignRecitation({
  required List<String> expectedKeys,
  required List<String> hypothesisKeys,
}) {
  final operations = _computeAlignment(expectedKeys, hypothesisKeys);

  var lastHeardOp = -1;
  for (var i = 0; i < operations.length; i++) {
    if (operations[i].type != _OpType.delete) lastHeardOp = i;
  }

  final words = <WordFeedback>[];
  var extraWords = 0;
  var tokenIndex = 0;
  for (var i = 0; i < operations.length; i++) {
    final op = operations[i];
    switch (op.type) {
      case _OpType.match:
      case _OpType.split:
        words.add((
          tokenIndex: tokenIndex,
          verdict: WordVerdict.correct,
          heard: null,
        ));
        tokenIndex++;
      case _OpType.merge:
      case _OpType.resegment:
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
        tokenIndex += 2;
      case _OpType.substitute:
        words.add((
          tokenIndex: tokenIndex,
          verdict: WordVerdict.wrong,
          heard: hypothesisKeys[op.hypothesisIndex],
        ));
        tokenIndex++;
      case _OpType.delete:
        words.add((
          tokenIndex: tokenIndex,
          verdict: i > lastHeardOp ? WordVerdict.pending : WordVerdict.wrong,
          heard: null,
        ));
        tokenIndex++;
      case _OpType.insert:
        extraWords++;
    }
  }
  return AlignmentResult(words: words, extraWords: extraWords);
}

/// Precision of [hypothesisKeys] against [expectedKeys]: matched words over
/// hypothesis length, clamped to `[0, 1]`. Zero when the hypothesis is empty.
double scoreRecitation({
  required List<String> expectedKeys,
  required List<String> hypothesisKeys,
}) {
  if (hypothesisKeys.isEmpty) return 0;
  final matched = alignRecitation(
    expectedKeys: expectedKeys,
    hypothesisKeys: hypothesisKeys,
  ).matchedWords;
  return (matched / hypothesisKeys.length).clamp(0.0, 1.0);
}

/// Whether an alignment is strong enough to claim "which poem and where".
bool isLocated({required int matchedWords, required double score}) =>
    matchedWords >= minLocatedWords && score >= minLocatedScore;

enum _OpType { match, split, merge, resegment, substitute, delete, insert }

typedef _Op = ({_OpType type, int hypothesisIndex});

List<_Op> _computeAlignment(
  List<String> expectedKeys,
  List<String> hypothesisKeys,
) {
  final n = expectedKeys.length;
  final m = hypothesisKeys.length;
  final stride = m + 1;
  var prev2 = Int32List(stride);
  var prev1 = Int32List(stride);
  var curr = Int32List(stride);
  final ops = Uint8List((n + 1) * stride);

  for (var j = 1; j <= m; j++) {
    prev1[j] = j * _costInsert;
    ops[j] = _OpType.insert.index;
  }

  for (var i = 1; i <= n; i++) {
    final exp = expectedKeys[i - 1];
    final rowOffset = i * stride;
    curr[0] = i * _costDelete;
    ops[rowOffset] = _OpType.delete.index;
    for (var j = 1; j <= m; j++) {
      final hyp = hypothesisKeys[j - 1];

      // 1:1 exact match or substitute (checked first so substitution wins ties
      // against delete + insert).
      int best;
      _OpType bestOp;
      if (exp == hyp) {
        best = prev1[j - 1] + _costExact;
        bestOp = _OpType.match;
      } else {
        best = prev1[j - 1] + _costSubstitute;
        bestOp = _OpType.substitute;
      }

      // 1:0 deletion (skip).
      final deletion = prev1[j] + _costDelete;
      if (deletion < best) {
        best = deletion;
        bestOp = _OpType.delete;
      }

      // 0:1 insertion (extra).
      final insertion = curr[j - 1] + _costInsert;
      if (insertion < best) {
        best = insertion;
        bestOp = _OpType.insert;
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
            bestOp = _OpType.split;
          }
        }
      }

      // 2:1 merge: two expected tokens heard as one hypothesis token
      // (e.g. `в` + `лесу` -> `влесу`).
      if (i >= 2) {
        final prevExp = expectedKeys[i - 2];
        if (prevExp.length + exp.length == hyp.length &&
            '$prevExp$exp' == hyp) {
          final candidate = prev2[j - 1] + _costCompoundExact;
          if (candidate < best) {
            best = candidate;
            bestOp = _OpType.merge;
          }
        }
      }

      // 2:2 re-segmentation: shifted word boundary across two adjacent tokens
      // (e.g. `передо` + `мной` -> `перед` + `омной`).
      if (i >= 2 && j >= 2) {
        final prevExp = expectedKeys[i - 2];
        final prevHyp = hypothesisKeys[j - 2];
        if (prevExp != prevHyp &&
            exp != hyp &&
            prevExp.length + exp.length == prevHyp.length + hyp.length &&
            '$prevExp$exp' == '$prevHyp$hyp') {
          final candidate = prev2[j - 2] + _costResegmentExact;
          if (candidate < best) {
            best = candidate;
            bestOp = _OpType.resegment;
          }
        }
      }

      curr[j] = best;
      ops[rowOffset + j] = bestOp.index;
    }
    final recycled = prev2;
    prev2 = prev1;
    prev1 = curr;
    curr = recycled;
  }

  final operations = <_Op>[];
  var i = n;
  var j = m;
  while (i > 0 || j > 0) {
    final op = _OpType.values[ops[i * stride + j]];
    switch (op) {
      case _OpType.match:
      case _OpType.substitute:
        operations.add((type: op, hypothesisIndex: j - 1));
        i--;
        j--;
      case _OpType.split:
        operations.add((type: op, hypothesisIndex: j - 1));
        i--;
        j -= 2;
      case _OpType.merge:
        operations.add((type: op, hypothesisIndex: j - 1));
        i -= 2;
        j--;
      case _OpType.resegment:
        operations.add((type: op, hypothesisIndex: j - 1));
        i -= 2;
        j -= 2;
      case _OpType.delete:
        operations.add((type: op, hypothesisIndex: -1));
        i--;
      case _OpType.insert:
        operations.add((type: op, hypothesisIndex: j - 1));
        j--;
    }
  }
  return operations.reversed.toList();
}
