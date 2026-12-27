import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/reader/poem_text_search.dart';

void main() {
  group('PoemTextMatch', () {
    test('supports value equality and hashCode', () {
      const a = PoemTextMatch(start: 2, end: 7);
      const b = PoemTextMatch(start: 2, end: 7);
      const c = PoemTextMatch(start: 3, end: 7);
      expect(a, equals(a));
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });
  });

  group('findPoemTextMatches', () {
    test('returns empty list for empty body or non-word query', () {
      expect(findPoemTextMatches('', 'rose'), isEmpty);
      expect(findPoemTextMatches('Rose', ''), isEmpty);
      expect(findPoemTextMatches('Rose', ' , . — ! '), isEmpty);
      expect(findPoemTextMatches('... --- ...', 'rose'), isEmpty);
    });

    test('matches case-insensitively and folds Russian yo to e', () {
      const body =
          'Мороз и солнце; день чудесный!\nЕщё ты дремлешь, друг прелестный.';
      final matches = findPoemTextMatches(body, 'еще ты');
      expect(matches, hasLength(1));
      expect(
        body.substring(matches.single.start, matches.single.end),
        'Ещё ты',
      );
    });

    test('ignores punctuation, hyphens, and line breaks between words', () {
      const body = 'Summer’s\n  day — love, forever!\nSummer day love';
      final matches = findPoemTextMatches(body, 'summer s day love');
      expect(matches, hasLength(1));
      expect(
        body.substring(matches.single.start, matches.single.end),
        'Summer’s\n  day — love',
      );
    });

    test('finds multiple non-overlapping matches', () {
      const body = 'No no, no! NO';
      final matches = findPoemTextMatches(body, 'no');
      expect(
        [for (final m in matches) body.substring(m.start, m.end)],
        ['No', 'no', 'no', 'NO'],
      );
    });

    test('handles UTF-16 surrogate pair letters accurately', () {
      // Mathematical bold capital A (U+1D400) followed by b, and standalone.
      const body = 'x \u{1D400}b y \u{1D400} z';
      final pairMatches = findPoemTextMatches(body, '\u{1D400}b');
      expect(pairMatches, hasLength(1));
      expect(
        body.substring(pairMatches.single.start, pairMatches.single.end),
        '\u{1D400}b',
      );
      final singleMatches = findPoemTextMatches(body, '\u{1D400}');
      expect(singleMatches, hasLength(2));
      expect(
        [for (final m in singleMatches) body.substring(m.start, m.end)],
        ['\u{1D400}', '\u{1D400}'],
      );
    });
  });

  group('stripAuthorFromQuery', () {
    test('strips exact and prefix author tokens', () {
      expect(stripAuthorFromQuery('Пушкин', 'Александр Пушкин'), '');
      expect(stripAuthorFromQuery('Пушк', 'Александр Пушкин'), '');
      expect(
        stripAuthorFromQuery('Пушкин, зимнее утро', 'Александр Пушкин'),
        'зимнее утро',
      );
      expect(
        stripAuthorFromQuery('Ёсенин береза', 'Сергей Есенин'),
        'береза',
      );
      expect(
        stripAuthorFromQuery('буря мглою', 'Александр Пушкин'),
        'буря мглою',
      );
    });

    test('handles empty query, punctuation-only tokens, and empty author', () {
      expect(stripAuthorFromQuery('   ', 'Pushkin'), '');
      expect(stripAuthorFromQuery('winter', ''), 'winter');
      expect(stripAuthorFromQuery('winter , rose', 'Pushkin'), 'winter rose');
    });
  });
}
