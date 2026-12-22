import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/matcher.dart';

void main() {
  group('alignRecitation', () {
    test('marks a perfect recitation all correct', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'помню', 'чудное', 'мгновенье'],
        hypothesisKeys: const ['я', 'помню', 'чудное', 'мгновенье'],
      );

      expect(result.extraWords, 0);
      expect(result.matchedWords, 4);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.correct),
      );
      expect(
        result.words.map((word) => word.tokenIndex),
        [0, 1, 2, 3],
      );
    });

    test('reports a misrecognized word with what was heard', () {
      final result = alignRecitation(
        expectedKeys: const ['once', 'upon', 'a', 'midnight'],
        hypothesisKeys: const ['once', 'upon', 'banana', 'midnight'],
      );

      expect(result.matchedWords, 3);
      expect(result.words[2].verdict, WordVerdict.wrong);
      expect(result.words[2].heard, 'banana');
      expect(result.words[3].verdict, WordVerdict.correct);
    });

    test('marks a skipped word wrong without shifting the rest', () {
      final result = alignRecitation(
        expectedKeys: const ['once', 'upon', 'a', 'midnight', 'dreary'],
        hypothesisKeys: const ['once', 'upon', 'midnight', 'dreary'],
      );

      expect(result.words[2].verdict, WordVerdict.wrong);
      expect(result.words[2].heard, isNull);
      expect(result.words[3].verdict, WordVerdict.correct);
      expect(result.words[4].verdict, WordVerdict.correct);
    });

    test('counts restarted words as extras, never as errors', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'помню'],
        hypothesisKeys: const ['я', 'помню', 'я', 'помню'],
      );

      expect(result.matchedWords, 2);
      expect(result.extraWords, 2);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('marks unreached trailing words pending, not wrong', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'помню', 'чудное', 'мгновенье'],
        hypothesisKeys: const ['я', 'помню'],
      );

      expect(result.words[0].verdict, WordVerdict.correct);
      expect(result.words[1].verdict, WordVerdict.correct);
      expect(result.words[2].verdict, WordVerdict.pending);
      expect(result.words[3].verdict, WordVerdict.pending);
    });

    test('marks everything pending when nothing was heard', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'помню'],
        hypothesisKeys: const [],
      );

      expect(result.matchedWords, 0);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.pending),
      );
    });

    test('matches a single expected word split by an extra ASR space', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'вдали', 'увидел', 'берег'],
        hypothesisKeys: const ['я', 'в', 'дали', 'увидел', 'берег'],
      );

      expect(result.extraWords, 0);
      expect(result.matchedWords, 4);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('matches two expected words merged by a missing ASR space', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'не', 'знаю', 'этой', 'дороги'],
        hypothesisKeys: const ['я', 'незнаю', 'этой', 'дороги'],
      );

      expect(result.extraWords, 0);
      expect(result.matchedWords, 5);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('matches two adjacent words with a shifted ASR space', () {
      final result = alignRecitation(
        expectedKeys: const ['передо', 'мной', 'явилась', 'ты'],
        hypothesisKeys: const ['перед', 'омной', 'явилась', 'ты'],
      );

      expect(result.extraWords, 0);
      expect(result.matchedWords, 4);
      expect(
        result.words.map((word) => word.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('keeps ending mismatches strict without false positives', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'помню', 'чудное', 'мгновенье'],
        hypothesisKeys: const ['я', 'помню', 'чудная', 'мгновение'],
      );

      expect(result.matchedWords, 2);
      expect(result.words[2].verdict, WordVerdict.wrong);
      expect(result.words[2].heard, 'чудная');
      expect(result.words[3].verdict, WordVerdict.wrong);
      expect(result.words[3].heard, 'мгновение');
    });
  });

  group('scoreRecitation and isLocated', () {
    test('scores precision over the hypothesis length', () {
      expect(
        scoreRecitation(
          expectedKeys: const ['a', 'b', 'c', 'd'],
          hypothesisKeys: const ['a', 'b'],
        ),
        1.0,
      );
      expect(
        scoreRecitation(
          expectedKeys: const ['a', 'b', 'c', 'd'],
          hypothesisKeys: const ['a', 'x'],
        ),
        0.5,
      );
      expect(
        scoreRecitation(
          expectedKeys: const ['a', 'b'],
          hypothesisKeys: const [],
        ),
        0,
      );
    });

    test('clamps precision to 1.0 when merged tokens match two words', () {
      expect(
        scoreRecitation(
          expectedKeys: const ['я', 'не', 'знаю'],
          hypothesisKeys: const ['я', 'незнаю'],
        ),
        1.0,
      );
    });

    test('refuses to locate on one or two matching words', () {
      expect(isLocated(matchedWords: 2, score: 1), isFalse);
      expect(isLocated(matchedWords: 3, score: 0.4), isFalse);
      expect(isLocated(matchedWords: 3, score: 0.75), isTrue);
    });

    test('aligns a 40-line recitation accurately across the whole poem', () {
      final expected = <String>[
        for (var line = 0; line < 40; line++) ...[
          'line$line',
          if (line == 25) 'beneath' else 'under$line',
          'the$line',
          'quiet$line',
          'autumn$line',
          'moon$line',
          'at$line',
          'night$line',
        ],
      ];
      // Recite 36 of 40 lines with one split, one skip, and one substitution.
      final heard = expected.sublist(0, 36 * 8).toList()
        ..removeAt(25 * 8 + 1)
        ..insertAll(25 * 8 + 1, const ['be', 'neath']) // split on line 25
        ..removeAt(20 * 8 + 4) // skip on line 20
        ..[10 * 8 + 3] = 'silent'; // substitution on line 10

      final sw = Stopwatch()..start();
      final result = alignRecitation(
        expectedKeys: expected,
        hypothesisKeys: heard,
      );
      sw.stop();

      expect(result.words.length, expected.length);
      expect(result.matchedWords, 36 * 8 - 2);
      expect(result.words[10 * 8 + 3].verdict, WordVerdict.wrong);
      expect(result.words[10 * 8 + 3].heard, 'silent');
      expect(result.words[20 * 8 + 4].verdict, WordVerdict.wrong);
      expect(result.words[20 * 8 + 4].heard, isNull);
      expect(result.words[25 * 8 + 1].verdict, WordVerdict.correct);
      expect(
        result.words.sublist(36 * 8).map((w) => w.verdict),
        everyElement(WordVerdict.pending),
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
