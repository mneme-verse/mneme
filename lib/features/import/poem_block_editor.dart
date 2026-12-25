import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';

final RegExp _blankLineSplitPattern = RegExp(r'\n[ \t]*\n+');

/// Splits [body] into non-empty stanza/chunk blocks separated by blank lines.
List<String> splitBodyIntoBlocks(String body) {
  final normalized = normalizeImportedBody(body);
  if (normalized.isEmpty) return const <String>[];
  return [
    for (final raw in normalized.split(_blankLineSplitPattern))
      if (normalizeImportedBody(raw).isNotEmpty) normalizeImportedBody(raw),
  ];
}

/// Joins non-empty [blocks] back into a poem body separated by blank lines.
String joinBlocksIntoBody(List<String> blocks) {
  return [
    for (final raw in blocks)
      if (normalizeImportedBody(raw).isNotEmpty) normalizeImportedBody(raw),
  ].join('\n\n');
}

/// Splits a single block's [text] into two non-empty blocks.
///
/// Priority order:
/// 1. At [cursorOffset] when inside [text] and both sides have text.
/// 2. At the first internal blank line if present.
/// 3. At the midpoint line when there are at least two lines.
///
/// Returns a single-element list `[text]` when the block cannot be split.
List<String> splitBlockText(String text, {int? cursorOffset}) {
  if (cursorOffset != null && cursorOffset > 0 && cursorOffset < text.length) {
    final before = normalizeImportedBody(text.substring(0, cursorOffset));
    final after = normalizeImportedBody(text.substring(cursorOffset));
    if (before.isNotEmpty && after.isNotEmpty) {
      return [before, after];
    }
  }

  final blankMatch = _blankLineSplitPattern.firstMatch(text);
  if (blankMatch != null) {
    final before = normalizeImportedBody(text.substring(0, blankMatch.start));
    final after = normalizeImportedBody(text.substring(blankMatch.end));
    if (before.isNotEmpty && after.isNotEmpty) {
      return [before, after];
    }
  }

  final lines = text.split('\n');
  if (lines.length >= 2) {
    final mid = (lines.length / 2).ceil();
    final before = normalizeImportedBody(lines.sublist(0, mid).join('\n'));
    final after = normalizeImportedBody(lines.sublist(mid).join('\n'));
    if (before.isNotEmpty && after.isNotEmpty) {
      return [before, after];
    }
  }

  return [text];
}

/// Whether [text] can be split into two blocks at [cursorOffset] or midpoint.
bool canSplitBlock(String text, {int? cursorOffset}) {
  return splitBlockText(text, cursorOffset: cursorOffset).length == 2;
}

/// Returns a new list with the block at [index] removed.
List<String> deleteBlockAt(List<String> blocks, int index) {
  return [
    ...blocks.sublist(0, index),
    ...blocks.sublist(index + 1),
  ];
}

/// Returns blocks starting from [index] (dropping everything above it).
List<String> trimBlocksAbove(List<String> blocks, int index) {
  return blocks.sublist(index);
}

/// Returns blocks up to and including [index] (dropping everything below it).
List<String> trimBlocksBelow(List<String> blocks, int index) {
  return blocks.sublist(0, index + 1);
}

/// Merges block at [index] into the preceding block separated by a newline.
List<String> mergeBlockWithPrevious(List<String> blocks, int index) {
  final merged = [
    normalizeImportedBody(blocks[index - 1]),
    normalizeImportedBody(blocks[index]),
  ].where((part) => part.isNotEmpty).join('\n');
  return [
    ...blocks.sublist(0, index - 1),
    merged,
    ...blocks.sublist(index + 1),
  ];
}

/// Merges block at [index] with the following block separated by a newline.
List<String> mergeBlockWithNext(List<String> blocks, int index) {
  return mergeBlockWithPrevious(blocks, index + 1);
}

/// Inserts [text] into [blocks] at [index].
List<String> insertBlockAt(
  List<String> blocks,
  int index, [
  String text = '',
]) {
  return [
    ...blocks.sublist(0, index),
    text,
    ...blocks.sublist(index),
  ];
}

/// Compact spaced-repetition status badge shown on edit-mode block cards.
enum BlockProgressBadge { mastered, mistake, learning }

String _tokenSignature(NormalizedText normalized, int start, int end) {
  final safeStart = start.clamp(0, normalized.tokens.length);
  final safeEnd = end.clamp(safeStart, normalized.tokens.length);
  if (safeStart >= safeEnd) return '';
  return normalized.tokens
      .sublist(safeStart, safeEnd)
      .map((token) => token.key)
      .join(' ');
}

/// Matches edited [blocks] against persisted [existingChunks] by normalized
/// token sequence (same strategy as `StudyRepository._planChunkPreservation`).
List<BlockProgressBadge?> matchBlockChunkBadges({
  required List<StudyChunk> existingChunks,
  required NormalizedText originalNormalized,
  required List<String> blocks,
}) {
  if (existingChunks.isEmpty) {
    return List<BlockProgressBadge?>.filled(blocks.length, null);
  }
  final queues = <String, List<StudyChunk>>{};
  for (final row in existingChunks) {
    final sig = _tokenSignature(
      originalNormalized,
      row.startToken,
      row.endToken,
    );
    if (sig.isEmpty) continue;
    queues.putIfAbsent(sig, () => <StudyChunk>[]).add(row);
  }

  final badges = <BlockProgressBadge?>[];
  for (final block in blocks) {
    final normalized = normalizeRecitationText(block);
    final sig = _tokenSignature(normalized, 0, normalized.tokens.length);
    final queue = queues[sig];
    if (queue == null || queue.isEmpty) {
      badges.add(null);
      continue;
    }
    final chunk = queue.removeAt(0);
    if (chunk.status == StudyChunkStatus.mastered.value) {
      badges.add(BlockProgressBadge.mastered);
    } else if (chunk.status == StudyChunkStatus.mistake.value) {
      badges.add(BlockProgressBadge.mistake);
    } else if (chunk.lastReviewMillis != null) {
      badges.add(BlockProgressBadge.learning);
    } else {
      badges.add(null);
    }
  }
  return badges;
}
