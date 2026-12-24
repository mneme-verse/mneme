import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:mneme/db/database.dart';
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
  });

  final String title;
  final String author;
  final String year;
  final String body;
  final String language;
  final String? sourceUrl;

  ImportedWorkDraft copyWith({
    String? title,
    String? author,
    String? year,
    String? body,
    String? language,
    String? sourceUrl,
  }) {
    return ImportedWorkDraft(
      title: title ?? this.title,
      author: author ?? this.author,
      year: year ?? this.year,
      body: body ?? this.body,
      language: language ?? this.language,
      sourceUrl: sourceUrl ?? this.sourceUrl,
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
  );
}
