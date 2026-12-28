import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/poem_length.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/recitation/normalized_text.dart';

/// Canonical prefix for stable keys of user-imported works.
const String userPoemKeyPrefix = 'user:';

/// Passage sliding window size matching `tool/builder.dart`.
const int userPassageWindowTokens = 32;

/// Passage sliding window stride matching `tool/builder.dart`.
const int userPassageStrideTokens = 16;

/// One generated passage window ready to insert into `user_poem_passages`.
typedef UserPassageWindow = ({int startToken, int endToken, String searchText});

/// Original position of a low-confidence block hidden during URL extraction.
enum HiddenBlockPlacement { top, bottom }

/// A low-confidence block filtered during URL extraction so the user can
/// inspect and restore it in one tap.
class HiddenImportBlock {
  const HiddenImportBlock({
    required this.text,
    required this.placement,
  });

  final String text;
  final HiddenBlockPlacement placement;
}

/// Draft values extracted from a file, URL, share intent, or clipboard before
/// confirmation in `ImportPoemPage`.
class ImportedWorkDraft {
  const ImportedWorkDraft({
    this.title = '',
    this.author = '',
    this.year = '',
    this.body = '',
    this.language = 'ru',
    this.sourceUrl,
    this.hiddenBlocks = const <HiddenImportBlock>[],
  });

  final String title;
  final String author;
  final String year;
  final String body;
  final String language;
  final String? sourceUrl;
  final List<HiddenImportBlock> hiddenBlocks;

  ImportedWorkDraft copyWith({
    String? title,
    String? author,
    String? year,
    String? body,
    String? language,
    String? sourceUrl,
    List<HiddenImportBlock>? hiddenBlocks,
  }) {
    return ImportedWorkDraft(
      title: title ?? this.title,
      author: author ?? this.author,
      year: year ?? this.year,
      body: body ?? this.body,
      language: language ?? this.language,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      hiddenBlocks: hiddenBlocks ?? this.hiddenBlocks,
    );
  }
}

/// Whether [poemKey] identifies a user-imported work stored in `study.db`.
bool isUserPoemKey(String poemKey) => poemKey.startsWith(userPoemKeyPrefix);

/// Generates a unique `user:`-prefixed stable poem key using secure random
/// bytes (32 lowercase hex characters).
String generateUserPoemKey({Random? random}) {
  final rng = random ?? Random.secure();
  final buffer = StringBuffer(userPoemKeyPrefix);
  for (var i = 0; i < 16; i++) {
    buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Normalizes line endings to `\n` and removes outer leading/trailing blank
/// lines while preserving internal line breaks and stanza spacing.
String normalizeImportedBody(String raw) {
  final unified = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = unified.split('\n');
  var start = 0;
  while (start < lines.length && lines[start].trim().isEmpty) {
    start++;
  }
  var end = lines.length;
  while (end > start && lines[end - 1].trim().isEmpty) {
    end--;
  }
  if (start >= end) return '';
  return lines.sublist(start, end).join('\n');
}

/// Computes a deterministic SHA-256 hex digest of normalized [body] text for
/// duplicate detection across imports.
String computePoemContentHash(String body) {
  final canonical = normalizeImportedBody(body)
      .split('\n')
      .map((line) => line.trimRight())
      .join('\n')
      .trim();
  return sha256.convert(utf8.encode(canonical)).toString();
}

final RegExp _cyrillicPattern = RegExp(r'[\u0400-\u04FF]');
final RegExp _latinPattern = RegExp('[A-Za-z]');

/// Detects whether [text] is predominantly Russian (`ru`) or English (`en`).
///
/// Counts Cyrillic and Latin letters; defaults to `'ru'` when neither script
/// is present.
String detectPoemLanguage(String text) {
  final cyrillic = _cyrillicPattern.allMatches(text).length;
  final latin = _latinPattern.allMatches(text).length;
  if (cyrillic >= latin && cyrillic > 0) return 'ru';
  if (latin > 0) return 'en';
  return 'ru';
}

/// Builds sliding normalized recitation passages matching `tool/builder.dart`
/// so user-imported works participate in free-mode recitation discovery.
List<UserPassageWindow> buildPoemPassageWindows(String body) {
  final tokens = normalizeRecitationText(body).tokens;
  if (tokens.isEmpty) return const [];
  final windows = <UserPassageWindow>[];
  for (var start = 0; start < tokens.length; start += userPassageStrideTokens) {
    final end = min(start + userPassageWindowTokens, tokens.length);
    windows.add((
      startToken: start,
      endToken: end,
      searchText: tokens.sublist(start, end).map((t) => t.key).join(' '),
    ));
    if (end == tokens.length) break;
  }
  return windows;
}

/// Maps a persisted [UserPoem] row from `study.db` to the shared [Poem] model.
///
/// Uses negative IDs (`-row.id`) so user works never collide with positive
/// autoincrement row IDs in corpus databases.
Poem userPoemToPoem(UserPoem row) {
  return Poem(
    id: -row.id,
    title: row.title,
    authorNames: row.authorNames,
    body: row.body,
    year: row.year,
    poemKey: row.poemKey,
    language: row.language,
    contentHash: row.contentHash,
    bodyDownloaded: true,
    lineCount: countPoemLength(row.body),
  );
}

final RegExp _comparePunctPattern = RegExp(
  r'''[«»""''„“”‘’—–\-:.,;*#]+''',
);
final RegExp _whitespaceCollapsePattern = RegExp(r'\s+');
final RegExp _authorPrefixPattern = RegExp(
  r'^(?:by|автор\s*:)\s+(.+)$',
  caseSensitive: false,
);
final RegExp _trailingYearPattern = RegExp(
  r'^[\(\[]?\s*((?:1[0-9]{3}|20[0-9]{2})'
  r'(?:\s*[-–—]\s*(?:1[0-9]{3}|20[0-9]{2}|[0-9]{2}))?)'
  r'\s*(?:г\.?|гг\.?)?\s*[\)\]]?\.?$',
  caseSensitive: false,
);
final RegExp _sentenceEndPattern = RegExp(
  r'[!?]$|[\p{L}]{2,}\.',
  unicode: true,
);
final RegExp _blankBlockSplitPattern = RegExp(r'\n[ \t]*\n+');

String _normalizeForCompare(String raw) {
  return raw
      .toLowerCase()
      .replaceAll(_comparePunctPattern, ' ')
      .replaceAll(_whitespaceCollapsePattern, ' ')
      .trim();
}

/// Cleans standalone duplicate title/author header blocks and extracts a
/// trailing standalone year/range from [draft].
///
/// Only standalone single-line leading blocks are inspected when at least two
/// blocks exist so the first line of a multi-line stanza is never stripped even
/// when it matches the poem title.
ImportedWorkDraft cleanImportedMetadata(ImportedWorkDraft draft) {
  final normalizedBody = normalizeImportedBody(draft.body);
  if (normalizedBody.isEmpty) return draft;

  final blocks = [
    for (final raw in normalizedBody.split(_blankBlockSplitPattern))
      if (normalizeImportedBody(raw).isNotEmpty) normalizeImportedBody(raw),
  ];
  final title = draft.title.trim();
  var author = draft.author.trim();
  var year = draft.year.trim();

  final normTitle = _normalizeForCompare(title);
  final normAuthor = _normalizeForCompare(author);

  for (var pass = 0; pass < 2 && blocks.length >= 2; pass++) {
    final first = blocks.first;
    if (first.contains('\n')) break;
    final normFirst = _normalizeForCompare(first);
    final authorMatch = _authorPrefixPattern.firstMatch(first.trim());
    final strippedAuthorPrefix = authorMatch?.group(1)?.trim() ?? '';

    if (normTitle.isNotEmpty && normFirst == normTitle) {
      blocks.removeAt(0);
      continue;
    }
    if (normAuthor.isNotEmpty &&
        (normFirst == normAuthor ||
            (strippedAuthorPrefix.isNotEmpty &&
                _normalizeForCompare(strippedAuthorPrefix) == normAuthor))) {
      blocks.removeAt(0);
      continue;
    }
    if (author.isEmpty &&
        strippedAuthorPrefix.isNotEmpty &&
        strippedAuthorPrefix.length <= 60 &&
        !_sentenceEndPattern.hasMatch(strippedAuthorPrefix)) {
      author = strippedAuthorPrefix;
      blocks.removeAt(0);
      continue;
    }
    break;
  }

  final lastLines = blocks.last.split('\n');
  final lastLineTrimmed = lastLines.last.trim();
  final yearMatch = _trailingYearPattern.firstMatch(lastLineTrimmed);
  final hasOtherContent = blocks.length >= 2 || lastLines.length >= 2;
  if (yearMatch != null && hasOtherContent) {
    final extractedYear = yearMatch
        .group(1)!
        .replaceAllMapped(RegExp(r'\s*([-–—])\s*'), (m) => m.group(1)!)
        .trim();
    if (lastLines.length == 1) {
      blocks.removeLast();
    } else {
      lastLines.removeLast();
      blocks[blocks.length - 1] = normalizeImportedBody(lastLines.join('\n'));
    }
    if (year.isEmpty) year = extractedYear;
  }

  return draft.copyWith(
    title: title,
    author: author,
    year: year,
    body: blocks.join('\n\n'),
  );
}
