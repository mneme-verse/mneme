import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/import/user_poem_utils.dart';

void main() {
  group('user_poem_utils', () {
    test('generateUserPoemKey creates unique user:-prefixed 32-hex keys', () {
      final key1 = generateUserPoemKey(random: Random(1));
      final key2 = generateUserPoemKey(random: Random(2));

      expect(isUserPoemKey(key1), isTrue);
      expect(isUserPoemKey(key2), isTrue);
      expect(key1, isNot(equals(key2)));
      expect(key1, matches(RegExp(r'^user:[0-9a-f]{32}$')));
      expect(isUserPoemKey('poetree:ru:123'), isFalse);
    });

    test('normalizeImportedBody normalizes line endings and trims edges', () {
      const raw = '\r\n\r\n  First line  \r\nSecond line\r\n\r\nThird\r\n\r\n';
      expect(
        normalizeImportedBody(raw),
        '  First line  \nSecond line\n\nThird',
      );
      expect(normalizeImportedBody('  \r\n\t\n '), '');
    });

    test('computePoemContentHash ignores outer blanks and trailing spaces', () {
      final h1 = computePoemContentHash('Line one  \r\nLine two\n\n');
      final h2 = computePoemContentHash('\nLine one\nLine two  ');
      final h3 = computePoemContentHash('Line one\nLine three');

      expect(h1.length, 64);
      expect(h1, equals(h2));
      expect(h1, isNot(equals(h3)));
    });

    test('detectPoemLanguage detects Russian, English, and defaults to ru', () {
      expect(detectPoemLanguage('Я помню чудное мгновенье'), 'ru');
      expect(detectPoemLanguage('Once upon a midnight dreary'), 'en');
      expect(detectPoemLanguage('12345 !!!'), 'ru');
      expect(detectPoemLanguage('Стих и hello'), 'ru');
      expect(detectPoemLanguage('Hello мир world friend'), 'en');
    });

    test('buildPoemPassageWindows matches stride 16 and window 32', () {
      final words = [for (var i = 0; i < 50; i++) 'word$i'].join(' ');
      final windows = buildPoemPassageWindows(words);

      expect(windows.length, 3);
      expect(windows[0].startToken, 0);
      expect(windows[0].endToken, 32);
      expect(windows[1].startToken, 16);
      expect(windows[1].endToken, 48);
      expect(windows[2].startToken, 32);
      expect(windows[2].endToken, 50);
      expect(buildPoemPassageWindows('   ...   '), isEmpty);
    });

    test('ImportedWorkDraft.copyWith preserves and overrides fields', () {
      const draft = ImportedWorkDraft(
        title: 'Title',
        author: 'Author',
        year: '1829',
        body: 'Body text',
        language: 'en',
        sourceUrl: 'https://example.com/orig',
      );
      final unchanged = draft.copyWith();
      expect(unchanged.title, 'Title');
      expect(unchanged.author, 'Author');
      expect(unchanged.year, '1829');
      expect(unchanged.body, 'Body text');
      expect(unchanged.language, 'en');
      expect(unchanged.sourceUrl, 'https://example.com/orig');

      final updated = draft.copyWith(
        title: 'New Title',
        author: 'New Author',
        year: '1830',
        body: 'New body',
        language: 'ru',
        sourceUrl: 'https://example.com/new',
      );
      expect(updated.title, 'New Title');
      expect(updated.author, 'New Author');
      expect(updated.year, '1830');
      expect(updated.body, 'New body');
      expect(updated.language, 'ru');
      expect(updated.sourceUrl, 'https://example.com/new');
    });
  });
}
