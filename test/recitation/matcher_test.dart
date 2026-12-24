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

    test('reports first and last matched hypothesis indices', () {
      final exact = alignRecitation(
        expectedKeys: const ['a', 'b', 'c'],
        hypothesisKeys: const ['a', 'b', 'c'],
      );
      expect(exact.firstMatchedHypothesisIndex, 0);
      expect(exact.lastMatchedHypothesisIndex, 2);

      final extra = alignRecitation(
        expectedKeys: const ['a', 'b', 'c'],
        hypothesisKeys: const ['uh', 'a', 'b', 'c', 'next'],
      );
      expect(extra.firstMatchedHypothesisIndex, 1);
      expect(extra.lastMatchedHypothesisIndex, 3);

      final sub = alignRecitation(
        expectedKeys: const ['a', 'b', 'c'],
        hypothesisKeys: const ['x', 'b', 'y'],
      );
      expect(sub.firstMatchedHypothesisIndex, 1);
      expect(sub.lastMatchedHypothesisIndex, 1);

      final split = alignRecitation(
        expectedKeys: const ['вдали', 'берег'],
        hypothesisKeys: const ['в', 'дали', 'берег'],
      );
      expect(split.firstMatchedHypothesisIndex, 0);
      expect(split.lastMatchedHypothesisIndex, 2);

      final merge = alignRecitation(
        expectedKeys: const ['не', 'знаю', 'дороги'],
        hypothesisKeys: const ['незнаю', 'дороги'],
      );
      expect(merge.firstMatchedHypothesisIndex, 0);
      expect(merge.lastMatchedHypothesisIndex, 1);

      final resegment = alignRecitation(
        expectedKeys: const ['передо', 'мной'],
        hypothesisKeys: const ['перед', 'омной'],
      );
      expect(resegment.firstMatchedHypothesisIndex, 0);
      expect(resegment.lastMatchedHypothesisIndex, 1);

      final none = alignRecitation(
        expectedKeys: const ['a', 'b'],
        hypothesisKeys: const ['x', 'y'],
      );
      expect(none.firstMatchedHypothesisIndex, -1);
      expect(none.lastMatchedHypothesisIndex, -1);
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

    test(
      'banded DP aligns a 4000-word chapter accurately and quickly',
      () {
        final expected = List<String>.generate(4000, (i) => 'слово$i')
          ..[3600] = 'передо'
          ..[3601] = 'мной';
        // Mutate in descending index order so edits don't shift indices.
        final heard = List<String>.of(expected)
          ..[3600] = 'перед'
          ..[3601] = 'омной'
          ..removeAt(3200)
          ..[3200] = 'слово3200слово3201'
          ..removeAt(2500)
          ..insertAll(2500, const ['сло', 'во2500'])
          ..insert(1800, 'лишнее')
          ..removeAt(1200)
          ..[500] = 'ошибка';

        final sw = Stopwatch()..start();
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );
        sw.stop();

        expect(result.words, hasLength(4000));
        expect(result.words[500].verdict, WordVerdict.wrong);
        expect(result.words[500].heard, 'ошибка');
        expect(result.words[1200].verdict, WordVerdict.wrong);
        expect(result.words[1200].heard, isNull);
        expect(result.extraWords, 1);
        expect(result.words[2500].verdict, WordVerdict.correct);
        expect(result.words[3200].verdict, WordVerdict.correct);
        expect(result.words[3201].verdict, WordVerdict.correct);
        expect(result.words[3600].verdict, WordVerdict.correct);
        expect(result.words[3601].verdict, WordVerdict.correct);
        expect(result.matchedWords, 3998);
        expect(sw.elapsedMilliseconds, lessThan(2000));
      },
    );

    test(
      'banded DP handles skewed prefix recitation over a 4000-word chapter',
      () {
        final expected = List<String>.generate(4000, (i) => 'строка$i');
        final heard = expected.sublist(0, 200);

        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );

        expect(result.words, hasLength(4000));
        expect(result.matchedWords, 200);
        expect(
          result.words.sublist(0, 200).map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
        expect(
          result.words.sublist(200).map((w) => w.verdict),
          everyElement(WordVerdict.pending),
        );
      },
    );

    test(
      'banded DP expands automatically on a large leading skip',
      () {
        final expected = List<String>.generate(600, (i) => 'токен$i');
        // Skip first 160 words (> _initialBand = 128) and recite next 440.
        final heard = expected.sublist(160);

        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );

        expect(result.words, hasLength(600));
        expect(result.matchedWords, 440);
        expect(
          result.words.sublist(0, 160).map((w) => w.verdict),
          everyElement(WordVerdict.wrong),
        );
        expect(
          result.words.sublist(160).map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      },
    );
  });
}
