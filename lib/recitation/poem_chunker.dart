import 'dart:convert';

import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';

/// Learning status of a poem chunk in spaced repetition.
enum StudyChunkStatus {
  /// Chunk had one or more wrong/skipped/substituted words during recitation.
  mistake('mistake'),

  /// Chunk has not yet been cleanly recited or was marked for learning.
  unlearned('unlearned'),

  /// Chunk was cleanly recited or graded Good/Easy.
  mastered('mastered');

  const StudyChunkStatus(this.value);

  /// Database wire value.
  final String value;

  /// Parses [value] back to a [StudyChunkStatus], defaulting to [unlearned].
  static StudyChunkStatus fromValue(String value) {
    for (final status in values) {
      if (status.value == value) return status;
    }
    return StudyChunkStatus.unlearned;
  }
}

/// One logical chunk (stanza or line group) of a normalized poem.
class PoemChunk {
  const PoemChunk({
    required this.index,
    required this.startToken,
    required this.endToken,
    required this.startLine,
    required this.endLine,
    required this.excerpt,
  });

  /// Zero-based chunk index within the poem.
  final int index;

  /// Inclusive start token index in [NormalizedText.tokens].
  final int startToken;

  /// Exclusive end token index in [NormalizedText.tokens].
  final int endToken;

  /// Zero-based inclusive first line index.
  final int startLine;

  /// Zero-based inclusive last line index.
  final int endLine;

  /// Short single-line preview of the chunk's opening words.
  final String excerpt;

  /// Number of tokens in this chunk.
  int get tokenCount => endToken - startToken;
}

/// Persisted word-level mistake inside a chunk, using poem-relative token
/// indices so `RecitationPoemText` can highlight it directly.
typedef SavedWordMistake = ({int tokenIndex, String? heard});

/// Outcome of evaluating one [PoemChunk] against recitation [WordFeedback].
class ChunkRecitationEvaluation {
  const ChunkRecitationEvaluation({
    required this.chunk,
    required this.status,
    required this.correctWords,
    required this.wrongWords,
    required this.pendingWords,
    required this.score,
    required this.mistakes,
    required this.wasAttempted,
  });

  final PoemChunk chunk;
  final StudyChunkStatus status;
  final int correctWords;
  final int wrongWords;
  final int pendingWords;
  final double score;
  final List<SavedWordMistake> mistakes;

  /// True when at least one word in this chunk was spoken or marked wrong.
  final bool wasAttempted;
}

/// Splits [normalized] into memorization chunks by blank-line stanzas from the
/// corpus, keeping each stanza intact regardless of line count.
///
/// Returns an empty list for poems with no tokens.
List<PoemChunk> splitPoemIntoChunks(NormalizedText normalized) {
  final tokens = normalized.tokens;
  if (tokens.isEmpty) return const [];

  final original = normalized.original;
  final chunks = <PoemChunk>[];
  var stanzaStart = 0;
  for (var i = 1; i < tokens.length; i++) {
    final gap = original.substring(tokens[i - 1].end, tokens[i].start);
    if (_hasBlankLine(gap)) {
      chunks.add(_buildChunk(chunks.length, normalized, stanzaStart, i));
      stanzaStart = i;
    }
  }
  chunks.add(
    _buildChunk(chunks.length, normalized, stanzaStart, tokens.length),
  );
  return chunks;
}

/// Evaluates every chunk of [normalized] against live/final [feedback].
List<ChunkRecitationEvaluation> evaluateRecitationChunks({
  required NormalizedText normalized,
  required List<WordFeedback> feedback,
}) {
  final chunks = splitPoemIntoChunks(normalized);
  if (chunks.isEmpty) return const [];

  final byToken = <int, WordFeedback>{
    for (final item in feedback) item.tokenIndex: item,
  };

  final evaluations = <ChunkRecitationEvaluation>[];
  for (final chunk in chunks) {
    var correct = 0;
    var wrong = 0;
    var pending = 0;
    final mistakes = <SavedWordMistake>[];
    for (var t = chunk.startToken; t < chunk.endToken; t++) {
      final item = byToken[t];
      final verdict = item?.verdict ?? WordVerdict.pending;
      switch (verdict) {
        case WordVerdict.correct:
          correct++;
        case WordVerdict.wrong:
          wrong++;
          mistakes.add((tokenIndex: t, heard: item?.heard));
        case WordVerdict.pending:
          pending++;
      }
    }
    final total = chunk.tokenCount;
    final score = total == 0 ? 0.0 : correct / total;
    final wasAttempted = correct > 0 || wrong > 0;
    final StudyChunkStatus status;
    if (wrong > 0) {
      status = StudyChunkStatus.mistake;
    } else if (pending == 0 && correct > 0) {
      status = StudyChunkStatus.mastered;
    } else {
      status = StudyChunkStatus.unlearned;
    }
    evaluations.add(
      ChunkRecitationEvaluation(
        chunk: chunk,
        status: status,
        correctWords: correct,
        wrongWords: wrong,
        pendingWords: pending,
        score: score,
        mistakes: mistakes,
        wasAttempted: wasAttempted,
      ),
    );
  }
  return evaluations;
}

/// Extracts the original slice of [normalized] covering
/// `[startToken, endToken)`.
String extractChunkText(
  NormalizedText normalized, {
  required int startToken,
  required int endToken,
}) {
  final tokens = normalized.tokens;
  if (tokens.isEmpty) return '';
  final clampedStart = startToken.clamp(0, tokens.length - 1);
  final clampedEnd = endToken.clamp(clampedStart + 1, tokens.length);
  final startOffset = tokens[clampedStart].start;
  var endOffset = tokens[clampedEnd - 1].end;
  // Include trailing punctuation on the last line of the chunk.
  final original = normalized.original;
  while (endOffset < original.length) {
    final unit = original.codeUnitAt(endOffset);
    if (unit == 10 || unit == 13) break;
    if (clampedEnd < tokens.length && endOffset >= tokens[clampedEnd].start) {
      break;
    }
    endOffset++;
  }
  return original.substring(startOffset, endOffset).trimRight();
}

/// Neighboring stanza texts surrounding a chunk being reviewed.
class ChunkContextWindow {
  const ChunkContextWindow({
    required this.beforeStanzas,
    required this.afterStanzas,
    required this.totalBefore,
    required this.totalAfter,
  });

  /// Visible stanzas before the current chunk, in poem reading order.
  final List<String> beforeStanzas;

  /// Visible stanzas after the current chunk, in poem reading order.
  final List<String> afterStanzas;

  /// Total number of stanzas preceding the current chunk.
  final int totalBefore;

  /// Total number of stanzas following the current chunk.
  final int totalAfter;

  /// Whether more stanzas exist before [beforeStanzas].
  bool get hasMoreBefore => beforeStanzas.length < totalBefore;

  /// Whether more stanzas exist after [afterStanzas].
  bool get hasMoreAfter => afterStanzas.length < totalAfter;
}

/// Extracts up to [beforeCount] stanzas immediately preceding [startToken] and
/// up to [afterCount] stanzas immediately following [endToken].
///
/// Only chunks strictly outside `[startToken, endToken)` are included so the
/// context never overlaps the current chunk.
ChunkContextWindow extractChunkContext(
  NormalizedText normalized, {
  required int startToken,
  required int endToken,
  int beforeCount = 0,
  int afterCount = 0,
}) {
  final chunks = splitPoemIntoChunks(normalized);
  if (chunks.isEmpty) {
    return const ChunkContextWindow(
      beforeStanzas: [],
      afterStanzas: [],
      totalBefore: 0,
      totalAfter: 0,
    );
  }

  final beforeChunks = [
    for (final chunk in chunks)
      if (chunk.endToken <= startToken) chunk,
  ];
  final afterChunks = [
    for (final chunk in chunks)
      if (chunk.startToken >= endToken) chunk,
  ];

  final clampedBefore = beforeCount.clamp(0, beforeChunks.length);
  final clampedAfter = afterCount.clamp(0, afterChunks.length);

  final selectedBefore = clampedBefore == 0
      ? const <PoemChunk>[]
      : beforeChunks.sublist(beforeChunks.length - clampedBefore);
  final selectedAfter = clampedAfter == 0
      ? const <PoemChunk>[]
      : afterChunks.sublist(0, clampedAfter);

  return ChunkContextWindow(
    beforeStanzas: [
      for (final chunk in selectedBefore)
        extractChunkText(
          normalized,
          startToken: chunk.startToken,
          endToken: chunk.endToken,
        ),
    ],
    afterStanzas: [
      for (final chunk in selectedAfter)
        extractChunkText(
          normalized,
          startToken: chunk.startToken,
          endToken: chunk.endToken,
        ),
    ],
    totalBefore: beforeChunks.length,
    totalAfter: afterChunks.length,
  );
}

/// Builds a masked active-recall cue for [chunkText]: keeps the first word of
/// each non-empty line and replaces remaining words with underscores.
String buildChunkHintText(String chunkText) {
  final lines = chunkText.split('\n');
  final result = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      result.add('');
      continue;
    }
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length <= 1) {
      result.add(parts.first);
      continue;
    }
    final hidden = List<String>.filled(parts.length - 1, '____').join(' ');
    result.add('${parts.first} $hidden');
  }
  return result.join('\n');
}

/// Serializes [mistakes] as compact JSON for database storage.
String encodeMistakesJson(List<SavedWordMistake> mistakes) {
  return jsonEncode([
    for (final m in mistakes)
      {'t': m.tokenIndex, if (m.heard != null) 'h': m.heard},
  ]);
}

/// Decodes JSON stored by [encodeMistakesJson]. Returns an empty list on null
/// or malformed input.
List<SavedWordMistake> decodeMistakesJson(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    final result = <SavedWordMistake>[];
    for (final entry in decoded) {
      if (entry is Map) {
        final tokenIndex = entry['t'];
        final heard = entry['h'];
        if (tokenIndex is int) {
          result.add((
            tokenIndex: tokenIndex,
            heard: heard is String ? heard : null,
          ));
        }
      }
    }
    return result;
  } on FormatException {
    return const [];
  }
}

/// Converts [mistakes] for a chunk `[startToken, endToken)` into
/// [WordFeedback] relative to the extracted chunk's [NormalizedText] so
/// `RecitationPoemText` can render inline mistake highlights.
List<WordFeedback> buildChunkMistakeFeedback({
  required int startToken,
  required int endToken,
  required List<SavedWordMistake> mistakes,
}) {
  final mistakeByIndex = <int, String?>{
    for (final m in mistakes) m.tokenIndex: m.heard,
  };
  final feedback = <WordFeedback>[];
  for (var t = startToken; t < endToken; t++) {
    final localIndex = t - startToken;
    if (mistakeByIndex.containsKey(t)) {
      feedback.add((
        tokenIndex: localIndex,
        verdict: WordVerdict.wrong,
        heard: mistakeByIndex[t],
      ));
    } else {
      feedback.add((
        tokenIndex: localIndex,
        verdict: WordVerdict.correct,
        heard: null,
      ));
    }
  }
  return feedback;
}

bool _hasBlankLine(String gap) {
  var newlines = 0;
  for (var i = 0; i < gap.length; i++) {
    final unit = gap.codeUnitAt(i);
    if (unit == 10) {
      newlines++;
      if (newlines >= 2) return true;
    } else if (unit == 13) {
      if (i + 1 >= gap.length || gap.codeUnitAt(i + 1) != 10) {
        newlines++;
        if (newlines >= 2) return true;
      }
    }
  }
  return false;
}

PoemChunk _buildChunk(
  int index,
  NormalizedText normalized,
  int startToken,
  int endToken,
) {
  final tokens = normalized.tokens;
  final startLine = tokens[startToken].lineIndex;
  final endLine = tokens[endToken - 1].lineIndex;
  final text = extractChunkText(
    normalized,
    startToken: startToken,
    endToken: endToken,
  );
  final firstLine = text.split('\n').first.trim();
  return PoemChunk(
    index: index,
    startToken: startToken,
    endToken: endToken,
    startLine: startLine,
    endLine: endLine,
    excerpt: firstLine,
  );
}
