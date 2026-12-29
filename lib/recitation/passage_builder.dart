import 'dart:math' as math;

import 'package:mneme/recitation/normalized_text.dart';

/// Number of normalized tokens covered by one recitation passage window.
const passageWindowTokens = 32;

/// Token stride between successive passage windows.
const passageStrideTokens = 16;

/// One bounded recitation passage window ready for storage or shard merging.
typedef RecitationPassageRow = ({
  String poemKey,
  int startToken,
  int endToken,
  String searchText,
});

/// Generates bounded recitation passage windows for a single poem body.
///
/// Each window stores the space-joined normalized token keys over
/// `[startToken, endToken)`. Windows advance by [passageStrideTokens],
/// guaranteeing any recitation start position is covered by at least one
/// passage.
List<RecitationPassageRow> buildPassagesForPoem({
  required String poemKey,
  required String body,
}) {
  final tokens = normalizeRecitationText(body).tokens;
  if (tokens.isEmpty) return const [];

  final out = <RecitationPassageRow>[];
  for (var start = 0; start < tokens.length; start += passageStrideTokens) {
    final end = math.min(start + passageWindowTokens, tokens.length);
    out.add((
      poemKey: poemKey,
      startToken: start,
      endToken: end,
      searchText: tokens
          .sublist(start, end)
          .map((token) => token.key)
          .join(' '),
    ));
    if (end == tokens.length) break;
  }
  return out;
}

/// Generates bounded recitation passage windows for a batch of poems.
List<RecitationPassageRow> buildPassagesForPoems(
  Iterable<({String poemKey, String body})> poemBodies,
) {
  final out = <RecitationPassageRow>[];
  for (final entry in poemBodies) {
    out.addAll(buildPassagesForPoem(poemKey: entry.poemKey, body: entry.body));
  }
  return out;
}
