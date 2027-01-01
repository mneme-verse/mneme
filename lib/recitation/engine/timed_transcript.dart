/// Shared value types for token-level timestamps and contrastive acoustic
/// span rescoring across native and web transcription engines.
library;

import 'package:mneme/recitation/normalized_text.dart';

/// A single decoded ASR token with utterance-relative millisecond bounds.
class TimedToken {
  /// Creates a timed token entry.
  const TimedToken({
    required this.text,
    required this.t0Ms,
    required this.t1Ms,
  });

  /// Raw token text piece emitted by the recognizer (may include leading
  /// space).
  final String text;

  /// Token start time in milliseconds relative to utterance start.
  final int t0Ms;

  /// Token end time in milliseconds relative to utterance start.
  final int t1Ms;
}

/// Utterance-relative millisecond interval covering one word or audio span.
class WordTiming {
  /// Creates a millisecond interval.
  const WordTiming({
    required this.t0Ms,
    required this.t1Ms,
  });

  /// Interval start time in milliseconds.
  final int t0Ms;

  /// Interval end time in milliseconds.
  final int t1Ms;
}

/// Transcript text paired with its raw token-level timestamps.
class TimedTranscript {
  /// Creates a timed transcript snapshot.
  const TimedTranscript({
    required this.text,
    this.tokens = const [],
  });

  /// Human-readable transcript text.
  final String text;

  /// Token-level timestamps corresponding to [text], or empty when unavailable.
  final List<TimedToken> tokens;
}

/// Contrastive RNN-T acoustic rescoring output for one disputed word span.
class AcousticRescoreResult {
  /// Creates a rescore result.
  const AcousticRescoreResult({
    required this.expectedScore,
    required this.heardScore,
    required this.deltaScore,
    required this.expectedMinTokenLogp,
    required this.heardMinTokenLogp,
    required this.expectedTokenCount,
    required this.heardTokenCount,
    required this.frameCount,
  });

  /// Forward log-likelihood of `left + expectedSpan + right`.
  final double expectedScore;

  /// Forward log-likelihood of `left + heardSpan + right`.
  final double heardScore;

  /// `expectedScore - heardScore` (positive favors the expected poem text).
  final double deltaScore;

  /// Minimum raw acoustic token log-probability across the expected middle
  /// span.
  final double expectedMinTokenLogp;

  /// Minimum raw acoustic token log-probability across the heard middle span.
  final double heardMinTokenLogp;

  /// Number of subword tokens in the expected middle span.
  final int expectedTokenCount;

  /// Number of subword tokens in the heard middle span.
  final int heardTokenCount;

  /// Number of encoder frames scored.
  final int frameCount;
}

/// Maps subword [tokens] with millisecond bounds onto each normalized word in
/// [normalized] using character-offset overlap.
///
/// Handles the single leading space or SentencePiece word-boundary marker
/// (`▁`, U+2581) that decoders sometimes emit before trimming `full_text`
/// (e.g. `"▁stub"` when `normalized.original` starts with `"stub"`).
List<WordTiming?> alignTokenTimingsToWords({
  required NormalizedText normalized,
  required List<TimedToken> tokens,
}) {
  final words = normalized.tokens;
  if (words.isEmpty) return const [];
  if (tokens.isEmpty) {
    return List<WordTiming?>.filled(words.length, null);
  }

  final rawBuffer = StringBuffer();
  final tokenStarts = List<int>.filled(tokens.length, 0);
  final tokenEnds = List<int>.filled(tokens.length, 0);
  for (var i = 0; i < tokens.length; i++) {
    final start = rawBuffer.length;
    rawBuffer.write(tokens[i].text.replaceAll('\u2581', ' '));
    tokenStarts[i] = start;
    tokenEnds[i] = rawBuffer.length;
  }

  final raw = rawBuffer.toString();
  final leadingTrim =
      raw.isNotEmpty &&
          raw.startsWith(' ') &&
          !normalized.original.startsWith(' ')
      ? raw.length - raw.trimLeft().length
      : 0;

  final out = List<WordTiming?>.filled(words.length, null);
  var tokCursor = 0;
  for (var w = 0; w < words.length; w++) {
    final word = words[w];
    final wStart = word.start + leadingTrim;
    final wEnd = word.end + leadingTrim;
    while (tokCursor < tokens.length && tokenEnds[tokCursor] <= wStart) {
      tokCursor++;
    }
    int? minT0;
    int? maxT1;
    for (var t = tokCursor; t < tokens.length; t++) {
      final tStart = tokenStarts[t];
      final tEnd = tokenEnds[t];
      if (tStart >= wEnd) break;
      if (tEnd <= wStart) continue;
      final piece = tokens[t];
      if (minT0 == null || piece.t0Ms < minT0) minT0 = piece.t0Ms;
      if (maxT1 == null || piece.t1Ms > maxT1) maxT1 = piece.t1Ms;
    }
    if (minT0 != null && maxT1 != null) {
      out[w] = WordTiming(t0Ms: minT0, t1Ms: maxT1);
    }
  }
  return out;
}

/// Returns `true` when [redecodedText] contains the exact contiguous sequence
/// of normalized words `[...leftContext, ...expectedSpan, ...rightContext]`
/// (or `[...expectedSpan]` when no anchor context is provided).
bool matchesRedecodedSpan({
  required String redecodedText,
  required String leftContext,
  required String expectedSpan,
  required String rightContext,
}) {
  final expKeys = [
    for (final t in normalizeRecitationText(expectedSpan).tokens) t.key,
  ];
  if (expKeys.isEmpty) return false;
  final leftKeys = [
    for (final t in normalizeRecitationText(leftContext).tokens) t.key,
  ];
  final rightKeys = [
    for (final t in normalizeRecitationText(rightContext).tokens) t.key,
  ];
  final needle = [...leftKeys, ...expKeys, ...rightKeys];
  final hay = [
    for (final t in normalizeRecitationText(redecodedText).tokens) t.key,
  ];
  if (needle.length > hay.length) return false;
  for (var i = 0; i <= hay.length - needle.length; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return true;
  }
  return false;
}
