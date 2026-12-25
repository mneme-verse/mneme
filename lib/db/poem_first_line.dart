final RegExp _combiningMarksPattern = RegExp(r'[\u0300-\u036f\u0483-\u0489]');
final RegExp _wordTokenPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);
final RegExp _trailingEllipsisPattern = RegExp(
  r'(?:(?<=[!?])\.{2,}|\.{3,}|…)\s*$',
);
final RegExp _bracketedNotePattern = RegExp(r'^(?:\[[^\]]*\]|\([^)]*\))$');
final RegExp _guillemetSpanPattern = RegExp('«([^»]*)»');
final RegExp _trailingSuffixPattern = RegExp(
  r'^(«.*»)\s+((?:\|?\s*(?:\[[^\]]*\]|\([^)]*\))\s*)+)$',
);
final RegExp _outerSpacePattern = RegExp(r'\s+');

/// Returns the first non-empty trimmed line of [body], or `null` when [body]
/// has no visible text.
String? extractFirstBodyLine(String body) {
  if (body.isEmpty) return null;
  for (final line in body.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

/// Lowercases [raw], folds `ё` to `е`, removes combining diacritics (such as
/// Russian stress marks `\u0301`), and joins word tokens with single spaces.
String normalizeFirstLineComparison(String raw) {
  if (raw.isEmpty) return '';
  final folded = raw
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(_combiningMarksPattern, '');
  final tokens = _wordTokenPattern.allMatches(folded).map((m) => m.group(0)!);
  return tokens.join(' ');
}

bool _hasEllipsis(String value) => value.contains('...') || value.contains('…');

/// Whether [firstLine] is already represented by [title] (or [originalTitle]
/// before stripping trailing ellipsis).
///
/// Ordinary short titles without ellipsis (e.g. `Зачем?` vs
/// `Зачем ты мне приснилася,` or `The Mystic` vs
/// `The mystic sits by the sacred stream`) are NOT treated as duplicates.
bool isFirstLineDuplicateOfTitle(
  String title,
  String firstLine, {
  String? originalTitle,
}) {
  final nt = normalizeFirstLineComparison(title);
  final nf = normalizeFirstLineComparison(firstLine);
  if (nf.isEmpty) return true;
  if (nt.isEmpty) return false;
  if (nt == nf) return true;
  if (nt.contains(nf)) return true;
  final ellipsis =
      _hasEllipsis(title) ||
      (originalTitle != null && _hasEllipsis(originalTitle));
  if (ellipsis && nf.startsWith(nt)) {
    return true;
  }
  return false;
}

/// Strips one outer pair of `«»` and any trailing ellipsis from an untitled
/// first-line title while preserving leading ellipsis (e.g.
/// `«...И снова подхожу к окну...»` -> `...И снова подхожу к окну`).
String _stripGuillemetsAndTrailingEllipsis(String text) {
  var result = text.trim();
  if (result.startsWith('«') && result.endsWith('»') && result.length >= 2) {
    result = result.substring(1, result.length - 1).trim();
  }
  return result.replaceFirst(_trailingEllipsisPattern, '').trim();
}

bool _isBracketedNote(String segment) =>
    _bracketedNotePattern.hasMatch(segment.trim());

bool _segmentMatchesFirstLine(String segment, String firstLine) {
  final trimmed = segment.trim();
  if (trimmed.isEmpty) return false;
  if (isFirstLineDuplicateOfTitle(trimmed, firstLine)) return true;

  // Also check text inside the last outer «...» span if the segment carries
  // a trailing bracketed note or similar punctuation.
  final match = _guillemetSpanPattern.allMatches(trimmed).lastOrNull;
  if (match != null) {
    final inner = match.group(1) ?? '';
    if (inner.trim().isNotEmpty &&
        isFirstLineDuplicateOfTitle(
          inner,
          firstLine,
          originalTitle: trimmed,
        )) {
      return true;
    }
  }
  return false;
}

/// Finds the end index of the matching `»` for a string that starts with `«`,
/// tracking nested guillemets when present.
int _findMatchingGuillemetEnd(String text) {
  var depth = 0;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (ch == '«') {
      depth++;
    } else if (ch == '»') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Cleans compound and untitled PoeTree titles and computes the deduplicated
/// `first_line` to persist alongside the poem.
({String title, String? firstLine}) cleanPoemTitleAndFirstLine({
  required String rawTitle,
  required String body,
}) {
  final fl = extractFirstBodyLine(body);
  var title = rawTitle.trim();
  var hadEllipsisPrefix = false;

  // 1. Placeholder titles without word characters (e.g. "...", "***").
  if (normalizeFirstLineComparison(title).isEmpty) {
    if (fl != null) {
      return (title: fl, firstLine: null);
    }
    return (title: title, firstLine: null);
  }

  // 2. Compound titles with "|" or " / «".
  if (title.contains('|')) {
    final parts = [
      for (final part in title.split('|'))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    final matching = <bool>[
      for (final part in parts)
        fl != null && _segmentMatchesFirstLine(part, fl),
    ];
    if (matching.any((m) => m)) {
      final remaining = <String>[
        for (var i = 0; i < parts.length; i++)
          if (!matching[i]) parts[i],
      ];
      final hasRealTitle =
          remaining.isNotEmpty && !remaining.every(_isBracketedNote);
      if (hasRealTitle) {
        title = remaining.join(' | ');
      } else if (remaining.isEmpty) {
        // Every segment matched the first line (e.g. "FL | «FL...»").
        final nonQuoted = parts.where((p) => !p.startsWith('«')).firstOrNull;
        title = nonQuoted ?? parts.first;
        hadEllipsisPrefix = parts.any(_hasEllipsis);
      }
      // Else remaining is solely bracketed note(s) like "[Случайные мысли, 25]"
      // -> keep full title so step 3 can unwrap the leading «...» segment.
    }
  } else if (title.contains(' / «') && fl != null) {
    final idx = title.lastIndexOf(' / «');
    final left = title.substring(0, idx).trim();
    final right = title.substring(idx + 3).trim();
    if (left.isNotEmpty &&
        !_isBracketedNote(left) &&
        _segmentMatchesFirstLine(right, fl)) {
      title = left;
    }
  }

  // 3. Strip outer guillemets «...» and trailing ellipsis on untitled
  //    first-line titles (including suffixes like "[из Гафиза]" or
  //    "| [Случайные мысли, 25]").
  if (fl != null && title.startsWith('«') && title.contains('»')) {
    final matchEnd = _findMatchingGuillemetEnd(title);
    if (matchEnd > 0) {
      final quotedPart = title.substring(0, matchEnd + 1);
      final suffix = title.substring(matchEnd + 1).trim();
      final inner = quotedPart.substring(1, quotedPart.length - 1);
      if (isFirstLineDuplicateOfTitle(
        inner,
        fl,
        originalTitle: quotedPart,
      )) {
        final cleanedQuoted = _stripGuillemetsAndTrailingEllipsis(quotedPart);
        if (cleanedQuoted.isNotEmpty) {
          if (_hasEllipsis(quotedPart)) {
            hadEllipsisPrefix = true;
          }
          title = suffix.isEmpty ? cleanedQuoted : '$cleanedQuoted $suffix';
        }
      }
    } else {
      final suffixMatch = _trailingSuffixPattern.firstMatch(title);
      if (suffixMatch != null) {
        final quotedPart = suffixMatch.group(1)!;
        final suffix = suffixMatch.group(2)!.trim();
        final inner = quotedPart.substring(1, quotedPart.length - 1);
        if (isFirstLineDuplicateOfTitle(
          inner,
          fl,
          originalTitle: quotedPart,
        )) {
          final cleanedQuoted = _stripGuillemetsAndTrailingEllipsis(quotedPart);
          if (cleanedQuoted.isNotEmpty) {
            if (_hasEllipsis(quotedPart)) {
              hadEllipsisPrefix = true;
            }
            title = '$cleanedQuoted $suffix';
          }
        }
      }
    }
  }

  title = title.replaceAll(_outerSpacePattern, ' ').trim();

  // 4. Final deduplication of first_line.
  final isDup =
      fl == null ||
      isFirstLineDuplicateOfTitle(
        title,
        fl,
        originalTitle: hadEllipsisPrefix ? '$rawTitle...' : rawTitle,
      );
  return (title: title, firstLine: isDup ? null : fl);
}

/// Resolves the first line to display in poem list cards.
///
/// Prefers [storedFirstLine] when populated (e.g. from L0 catalog or v4 full
/// DB); otherwise falls back to extracting and deduplicating from [body] (for
/// `UserPoems` or migrated v3 databases).
String? resolveDisplayFirstLine({
  required String title,
  required String body,
  String? storedFirstLine,
}) {
  if (storedFirstLine != null) {
    final trimmed = storedFirstLine.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  if (body.trim().isEmpty) return null;
  final fl = extractFirstBodyLine(body);
  if (fl == null || isFirstLineDuplicateOfTitle(title, fl)) return null;
  return fl;
}
