/// Counts non-empty trimmed lines in [body], returning `0` when [body] is
/// blank.
int countPoemLength(String body) {
  if (body.trim().isEmpty) return 0;
  var count = 0;
  for (final line in body.split('\n')) {
    if (line.trim().isNotEmpty) count++;
  }
  return count;
}

/// Resolves the line count for a poem, preferring a positive [storedLineCount]
/// (available on undownloaded L0 catalog rows in schema v7+).
///
/// Undownloaded poems without a positive [storedLineCount] return `0`;
/// downloaded or legacy rows fall back to [countPoemLength].
int resolvePoemLineCount({
  required String body,
  int? storedLineCount,
  bool bodyDownloaded = true,
}) {
  if (storedLineCount != null && storedLineCount > 0) {
    return storedLineCount;
  }
  if (!bodyDownloaded) return 0;
  return countPoemLength(body);
}
