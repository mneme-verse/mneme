import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/rbnf_engine.dart';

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

    test('refuses to skip multiple words to cherry-pick one isolated word', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'вас', 'любил', 'любовь', 'еще', 'быть'],
        hypothesisKeys: const ['я', 'быть'],
      );

      expect(result.matchedWords, 1);
      expect(result.words[0].verdict, WordVerdict.correct);
      expect(result.words[1].verdict, WordVerdict.wrong);
      expect(result.words[1].heard, 'быть');
      expect(
        result.words.sublist(2).map((w) => w.verdict),
        everyElement(WordVerdict.pending),
      );
    });

    test('accepts skipping two words to match a contiguous two-word chunk', () {
      final result = alignRecitation(
        expectedKeys: const ['я', 'вас', 'любил', 'любовь', 'еще', 'быть'],
        hypothesisKeys: const ['я', 'любовь', 'еще'],
      );

      expect(result.matchedWords, 3);
      expect(result.words[0].verdict, WordVerdict.correct);
      expect(result.words[1].verdict, WordVerdict.wrong);
      expect(result.words[2].verdict, WordVerdict.wrong);
      expect(result.words[3].verdict, WordVerdict.correct);
      expect(result.words[4].verdict, WordVerdict.correct);
      expect(result.words[5].verdict, WordVerdict.pending);
    });

    test(
      'computes longestCorrectRun, matchedRunCount, and isolatedMatches',
      () {
        // Mid-array isolated word + multi-word run + trailing isolated word.
        final mixed = alignRecitation(
          expectedKeys: const ['a', 'b', 'c', 'd', 'e', 'f', 'g'],
          hypothesisKeys: const ['a', 'x', 'c', 'd', 'e', 'y', 'g'],
        );
        expect(mixed.longestCorrectRun, 3);
        expect(mixed.matchedRunCount, 3);
        expect(mixed.isolatedMatches, 2);

        // Trailing multi-word run closes cleanly at loop end.
        final trailingChunk = alignRecitation(
          expectedKeys: const ['a', 'b', 'c', 'd', 'e'],
          hypothesisKeys: const ['x', 'b', 'c', 'd', 'e'],
        );
        expect(trailingChunk.longestCorrectRun, 4);
        expect(trailingChunk.matchedRunCount, 1);
        expect(trailingChunk.isolatedMatches, 0);

        // No matches leaves all contiguity metrics zero.
        final none = alignRecitation(
          expectedKeys: const ['a', 'b'],
          hypothesisKeys: const ['x', 'y'],
        );
        expect(none.longestCorrectRun, 0);
        expect(none.matchedRunCount, 0);
        expect(none.isolatedMatches, 0);
      },
    );

    test(
      'banded DP semi-global prefix refuses isolated trailing cherry-pick',
      () {
        final expected = List<String>.generate(4000, (i) => 'слово$i')
          ..[200] = 'маяк';
        final heard = [...expected.sublist(0, 100), 'маяк'];

        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );

        expect(result.matchedWords, 100);
        expect(result.words[100].verdict, WordVerdict.wrong);
        expect(result.words[100].heard, 'маяк');
        expect(result.words[200].verdict, WordVerdict.pending);
        expect(
          result.words.sublist(101).map((w) => w.verdict),
          everyElement(WordVerdict.pending),
        );
      },
    );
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

  group('universal cross-script matching', () {
    test('matches Eugene Onegin single-word insertions in Cyrillic', () {
      for (final heard in ['денди', 'дэнди']) {
        final result = alignRecitation(
          expectedKeys: const ['как', 'dandy', 'лондонский', 'одет'],
          hypothesisKeys: ['как', heard, 'лондонский', 'одет'],
        );
        expect(result.extraWords, 0);
        expect(result.matchedWords, 4);
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      }
    });

    test('matches roast-beef as single or split Cyrillic tokens', () {
      for (final heard in [
        const ['пред', 'ним', 'ростбиф', 'окровавленный'],
        const ['пред', 'ним', 'рост', 'биф', 'окровавленный'],
      ]) {
        final result = alignRecitation(
          expectedKeys: const ['пред', 'ним', 'roast', 'beef', 'окровавленный'],
          hypothesisKeys: heard,
        );
        expect(result.extraWords, 0);
        expect(result.matchedWords, 5);
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      }
    });

    test('matches multi-word French, English, and Italian phrases', () {
      final cases = <(List<String>, List<String>)>[
        (const ['comme', 'il', 'faut'], const ['комильфо']),
        (const ['tête', 'à', 'tête'], const ['тетатет']),
        (const ['tête', 'à', 'tête'], const ['тет', 'а', 'тет']),
        (const ['far', 'niente'], const ['фарньенте']),
        (const ['far', 'niente'], const ['фар', 'ньенте']),
        (const ['vis', 'à', 'vis'], const ['визави']),
        (const ['beau', 'monde'], const ['бомонд']),
        (const ['bon', 'ton'], const ['бонтон']),
        (const ['à', 'propos'], const ['апропо']),
      ];

      for (final (expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );
        expect(result.extraWords, 0, reason: '$expected vs $heard');
        expect(
          result.matchedWords,
          expected.length,
          reason: '$expected vs $heard',
        );
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
          reason: '$expected vs $heard',
        );
      }
    });

    test("matches mademoiselle and l'abbé variants", () {
      for (final heard in [
        const ['мадемуазель'],
        const ['мадмуазель'],
        const ['маде', 'муазель'],
      ]) {
        final result = alignRecitation(
          expectedKeys: const ['одна', 'mademoiselle', 'там'],
          hypothesisKeys: ['одна', ...heard, 'там'],
        );
        expect(result.extraWords, 0);
        expect(result.matchedWords, 3);
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      }

      for (final heard in [
        const ['лабе'],
        const ['л', 'аббе'],
      ]) {
        final result = alignRecitation(
          expectedKeys: const ['наш', "l'abbé", 'пришел'],
          hypothesisKeys: ['наш', ...heard, 'пришел'],
        );
        expect(result.extraWords, 0);
        expect(result.matchedWords, 3);
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      }
    });

    test(
      'matches Onegin French and English vocabulary without dictionaries',
      () {
        final cases = <(String, String)>[
          ('bordeaux', 'бордо'),
          ('clicquot', 'клико'),
          ('breguet', 'брегет'),
          ('breguet', 'бреге'),
          ('entrechat', 'антраша'),
          ('spleen', 'сплин'),
          ('talon', 'талон'),
          ('almanach', 'альманах'),
          ('grandison', 'грандисон'),
          ('richardson', 'ричардсон'),
        ];

        for (final (latin, cyrillic) in cases) {
          final result = alignRecitation(
            expectedKeys: ['в', latin, 'был'],
            hypothesisKeys: ['в', cyrillic, 'был'],
          );
          expect(result.extraWords, 0, reason: '$latin vs $cyrillic');
          expect(result.matchedWords, 3, reason: '$latin vs $cyrillic');
          expect(
            result.words.map((w) => w.verdict),
            everyElement(WordVerdict.correct),
            reason: '$latin vs $cyrillic',
          );
        }
      },
    );

    test('matches Greek and Cyrillic insertions across scripts', () {
      final greekInRu = alignRecitation(
        expectedKeys: const ['слово', 'ἔρως', 'и', 'φιλοσοφία'],
        hypothesisKeys: const ['слово', 'эрос', 'и', 'философия'],
      );
      expect(greekInRu.extraWords, 0);
      expect(greekInRu.matchedWords, 4);
      expect(
        greekInRu.words.map((w) => w.verdict),
        everyElement(WordVerdict.correct),
      );

      final cyrillicInEn = alignRecitation(
        expectedKeys: const ['read', 'онегин', 'today'],
        hypothesisKeys: const ['read', 'onegin', 'today'],
      );
      expect(cyrillicInEn.extraWords, 0);
      expect(cyrillicInEn.matchedWords, 3);
      expect(
        cyrillicInEn.words.map((w) => w.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('rejects false-positive cross-script mismatches', () {
      final cases = <(String, String)>[
        ('dandy', 'деньги'),
        ('spleen', 'блин'),
        ('talon', 'салон'),
        ('o', 'и'),
        ('de', 'ты'),
      ];

      for (final (expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: ['как', expected, 'одет'],
          hypothesisKeys: ['как', heard, 'одет'],
        );
        expect(
          result.words[1].verdict,
          WordVerdict.wrong,
          reason: '$expected vs $heard',
        );
        expect(result.words[1].heard, heard);
      }
    });

    test('disables cross-script matching when allowCrossScript is false', () {
      final disabled = alignRecitation(
        expectedKeys: const ['как', 'dandy', 'одет'],
        hypothesisKeys: const ['как', 'денди', 'одет'],
        allowCrossScript: false,
      );
      expect(disabled.words[1].verdict, WordVerdict.wrong);
      expect(disabled.words[1].heard, 'денди');
    });

    test('clamps scoreRecitation to 1.0 for M:1 cross-script matches', () {
      expect(
        scoreRecitation(
          expectedKeys: const ['comme', 'il', 'faut'],
          hypothesisKeys: const ['комильфо'],
        ),
        1.0,
      );
    });

    test('keeps unreached trailing words pending after cross-script match', () {
      final result = alignRecitation(
        expectedKeys: const ['comme', 'il', 'faut', 'далее'],
        hypothesisKeys: const ['комильфо'],
      );
      expect(
        result.words.take(3).map((w) => w.verdict),
        everyElement(WordVerdict.correct),
      );
      expect(result.words[3].verdict, WordVerdict.pending);
    });

    test(
      'banded DP handles multilingual insertions in a 4000-word chapter',
      () {
        final expected = List<String>.generate(4000, (i) => 'слово$i')
          ..[200] = 'dandy'
          ..[800] = 'roast'
          ..[801] = 'beef'
          ..[1500] = 'comme'
          ..[1501] = 'il'
          ..[1502] = 'faut'
          ..[2500] = "l'abbé"
          ..[3100] = 'φιλοσοφία'
          ..[3500] = 'bordeaux';
        final heard = List<String>.of(expected)
          ..[3500] = 'бордо'
          ..[3100] = 'философия'
          ..[2500] = 'лабе'
          ..replaceRange(1500, 1503, const ['комильфо'])
          ..replaceRange(800, 802, const ['ростбиф'])
          ..[200] = 'денди';

        final sw = Stopwatch()..start();
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
        );
        sw.stop();

        expect(result.words, hasLength(4000));
        expect(result.extraWords, 0);
        expect(result.matchedWords, 4000);
        for (final idx in [200, 800, 801, 1500, 1501, 1502, 2500, 3100, 3500]) {
          expect(result.words[idx].verdict, WordVerdict.correct);
        }
        expect(sw.elapsedMilliseconds, lessThan(2000));
      },
    );

    test(
      'matches Monsieur l’Abbé via Phonemizer in full and banded DP',
      () {
        const phonemizer = _FakePhonemizer({
          ('monsieur', 'fr'): 'məsjˈø',
          ("l'abbé", 'fr'): 'labˈe',
          ('comme il faut', 'fr'): 'kɔm il fˈo',
          ('месье', 'ru'): 'mʲˈesʲjə',
          ('лабе', 'ru'): 'ɫˈabʲɪ',
          ('комильфо', 'ru'): 'kɐmʲˈilʲfə',
        });

        final fullResult = alignRecitation(
          expectedKeys: const ['monsieur', "l'abbé", 'comme', 'il', 'faut'],
          hypothesisKeys: const ['месье', 'лабе', 'комильфо'],
          phonemizer: phonemizer,
        );
        expect(fullResult.extraWords, 0);
        expect(fullResult.matchedWords, 5);
        expect(fullResult.firstMatchedHypothesisIndex, 0);
        expect(fullResult.lastMatchedHypothesisIndex, 2);
        expect(
          fullResult.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );

        final expected = List<String>.generate(4000, (i) => 'слово$i')
          ..[500] = 'monsieur'
          ..[501] = "l'abbé"
          ..[1500] = 'comme'
          ..[1501] = 'il'
          ..[1502] = 'faut';
        final heard = List<String>.of(expected)
          ..replaceRange(1500, 1503, const ['комильфо'])
          ..[501] = 'лабе'
          ..[500] = 'месье';

        final bandedResult = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          phonemizer: phonemizer,
        );
        expect(bandedResult.extraWords, 0);
        expect(bandedResult.matchedWords, 4000);
        for (final idx in [500, 501, 1500, 1501, 1502]) {
          expect(bandedResult.words[idx].verdict, WordVerdict.correct);
        }
      },
    );
  });

  group('number normalization', () {
    final cldr = CldrNumberNormalizer(
      initialRuleSets: {
        for (final lang in const ['ru', 'en', 'fr', 'de', 'uk'])
          lang: RbnfRuleSetGroup.fromJsonString(
            File('assets/rbnf/$lang.json').readAsStringSync(),
          ),
      },
    );

    test('matches Russian word numbers against digits and suffixes', () {
      final cases = <(List<String>, List<String>)>[
        (
          const ['тридцать', 'три', 'богатыря'],
          const ['33', 'богатыря'],
        ),
        (
          const ['двадцать', 'первого'],
          const ['21', 'го'],
        ),
        (
          const ['двадцать', 'первого'],
          const ['21'],
        ),
        (
          const ['в', 'тысяча', 'восемьсот', 'двенадцатом', 'году'],
          const ['в', '1812', 'году'],
        ),
        (
          const ['в', 'тысяча', 'восемьсот', 'двенадцатом', 'году'],
          const ['в', '1812', 'м', 'году'],
        ),
        (
          const ['в', 'двух', 'шагах'],
          const ['в', '2', 'х', 'шагах'],
        ),
        (
          const ['до', 'пяти', 'часов'],
          const ['до', '5', 'ти', 'часов'],
        ),
        (
          const ['две', 'тысячи'],
          const ['2000'],
        ),
        (
          const ['две', 'тысячи'],
          const ['2', '000'],
        ),
        (
          const ['двухтысячного'],
          const ['2000', 'го'],
        ),
        (
          const ['миллион', 'алых', 'роз'],
          const ['1', '000', '000', 'алых', 'роз'],
        ),
        (
          const ['девятнадцать', 'октября'],
          const ['19', 'октября'],
        ),
      ];

      for (final (expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: 'ru',
        );
        expect(
          result.extraWords,
          0,
          reason: '$expected <-> $heard',
        );
        expect(
          result.matchedWords,
          expected.length,
          reason: '$expected <-> $heard',
        );
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
          reason: '$expected <-> $heard',
        );
      }
    });

    test('matches English word numbers and years against digits', () {
      final cases = <(List<String>, List<String>)>[
        (const ['six', 'hundred'], const ['600']),
        (const ['twenty', 'first'], const ['21st']),
        (const ['hundred'], const ['100']),
        (const ['one', 'hundred'], const ['100']),
        (const ['one', 'hundred', 'and', 'twenty'], const ['120']),
        (const ['nineteen', 'oh', 'five'], const ['1905']),
        (const ['nineteen', 'eighty', 'four'], const ['1984']),
      ];

      for (final (expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: 'en',
        );
        expect(
          result.extraWords,
          0,
          reason: '$expected <-> $heard',
        );
        expect(
          result.matchedWords,
          expected.length,
          reason: '$expected <-> $heard',
        );
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
          reason: '$expected <-> $heard',
        );
      }
    });

    test('matches French, German, and Ukrainian numbers via CLDR data', () {
      final cases = <(String, List<String>, List<String>)>[
        ('fr', const ['quatre', 'vingts'], const ['80']),
        ('fr', const ['soixante', 'et', 'onze'], const ['71']),
        ('de', const ['neunzehnhundertvierundachtzig'], const ['1984']),
        ('uk', const ['двадцять', 'один'], const ['21']),
      ];
      for (final (lang, expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: lang,
        );
        expect(result.extraWords, 0, reason: '$lang: $expected <-> $heard');
        expect(
          result.matchedWords,
          expected.length,
          reason: '$lang: $expected <-> $heard',
        );
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
          reason: '$lang: $expected <-> $heard',
        );
      }
    });

    test(
      'matches reverse direction when poem has digits and ASR has words',
      () {
        final result = alignRecitation(
          expectedKeys: const ['19', 'июля', '1825'],
          hypothesisKeys: const [
            'девятнадцатого',
            'июля',
            'тысяча',
            'восемьсот',
            'двадцать',
            'пятого',
          ],
          numberNormalizer: cldr,
          language: 'ru',
        );
        expect(result.extraWords, 0);
        expect(result.matchedWords, 3);
        expect(
          result.words.map((w) => w.verdict),
          everyElement(WordVerdict.correct),
        );
      },
    );

    test('does not consume pronoun я after a digit', () {
      final result = alignRecitation(
        expectedKeys: const ['двадцать', 'один', 'я', 'пришел'],
        hypothesisKeys: const ['21', 'я', 'пришел'],
        numberNormalizer: cldr,
        language: 'ru',
      );
      expect(result.extraWords, 0);
      expect(result.matchedWords, 4);
      expect(
        result.words.map((w) => w.verdict),
        everyElement(WordVerdict.correct),
      );
    });

    test('supports streaming prefix progression for multi-word numbers', () {
      final partial = alignRecitation(
        expectedKeys: const ['двадцать', 'пять'],
        hypothesisKeys: const ['20'],
        numberNormalizer: cldr,
        language: 'ru',
      );
      expect(partial.words[0].verdict, WordVerdict.correct);
      expect(partial.words[1].verdict, WordVerdict.pending);

      final complete = alignRecitation(
        expectedKeys: const ['двадцать', 'пять'],
        hypothesisKeys: const ['25'],
        numberNormalizer: cldr,
        language: 'ru',
      );
      expect(complete.words[0].verdict, WordVerdict.correct);
      expect(complete.words[1].verdict, WordVerdict.correct);
    });

    test('rejects false positives and word-vs-word mismatches', () {
      final cases = <(String?, List<String>, List<String>)>[
        ('ru', const ['один'], const ['одна']),
        ('ru', const ['два'], const ['две']),
        ('ru', const ['один'], const ['первый']),
        ('en', const ['one'], const ['first']),
        ('ru', const ['двадцать', 'пять'], const ['26']),
        ('ru', const ['двадцать', 'один'], const ['21', 'го']),
        ('en', const ['one'], const ['1st']),
        ('ru', const ['19', 'го'], const ['19', 'й']),
      ];

      for (final (lang, expected, heard) in cases) {
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: lang,
        );
        expect(
          result.matchedWords,
          lessThan(expected.length),
          reason: '$expected vs $heard',
        );
        expect(
          result.words.any((w) => w.verdict == WordVerdict.wrong),
          isTrue,
          reason: '$expected vs $heard',
        );
      }
    });

    test(
      'disables number normalization when allowNumberNormalization is false',
      () {
        final disabled = alignRecitation(
          expectedKeys: const ['тридцать', 'три', 'богатыря'],
          hypothesisKeys: const ['33', 'богатыря'],
          allowNumberNormalization: false,
          numberNormalizer: cldr,
          language: 'ru',
        );
        expect(disabled.words[0].verdict, WordVerdict.wrong);
        expect(disabled.words[1].verdict, WordVerdict.wrong);
        expect(disabled.words[2].verdict, WordVerdict.correct);
      },
    );

    test('clamps scoreRecitation to 1.0 for M:1 number matches', () {
      expect(
        scoreRecitation(
          expectedKeys: const ['тридцать', 'три', 'богатыря'],
          hypothesisKeys: const ['33', 'богатыря'],
          numberNormalizer: cldr,
          language: 'ru',
        ),
        1.0,
      );
    });

    test(
      'scores 1:M spoken numbers accurately without penalizing isLocated',
      () {
        const expected = ['in', '1984', 'the', 'clock'];
        const heard = ['in', 'nineteen', 'eighty', 'four', 'the', 'clock'];
        final alignment = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: 'en',
        );
        expect(alignment.matchedWords, 4);
        expect(alignment.matchedHypothesisWords, 6);
        final score = scoreRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
          language: 'en',
        );
        expect(score, 1.0);
        expect(
          isLocated(matchedWords: alignment.matchedWords, score: score),
          isTrue,
        );
      },
    );

    test(
      'banded DP handles multi-word numbers and cross-script insertions',
      () {
        final expected = List<String>.generate(4000, (i) => 'слово$i')
          ..[200] = 'dandy'
          ..replaceRange(600, 603, const [
            'тысяча',
            'восемьсот',
            'двенадцатом',
          ])
          ..replaceRange(1500, 1503, const ['comme', 'il', 'faut'])
          ..replaceRange(2200, 2202, const ['тридцать', 'три'])
          ..replaceRange(3100, 3103, const ['nineteen', 'eighty', 'four']);

        // Replace from highest index to lowest so offsets stay aligned.
        final heard = List<String>.of(expected)
          ..replaceRange(3100, 3103, const ['1984'])
          ..replaceRange(2200, 2202, const ['33'])
          ..replaceRange(1500, 1503, const ['комильфо'])
          ..replaceRange(600, 603, const ['1812', 'м'])
          ..[200] = 'денди';

        final sw = Stopwatch()..start();
        final result = alignRecitation(
          expectedKeys: expected,
          hypothesisKeys: heard,
          numberNormalizer: cldr,
        );
        sw.stop();

        expect(result.words, hasLength(4000));
        expect(result.extraWords, 0);
        expect(result.matchedWords, 4000);
        for (final idx in [
          200,
          600,
          601,
          602,
          1500,
          1501,
          1502,
          2200,
          2201,
          3100,
          3101,
          3102,
        ]) {
          expect(result.words[idx].verdict, WordVerdict.correct);
        }
        expect(sw.elapsedMilliseconds, lessThan(2000));
      },
    );
  });

  group('same-script phonetic unclear verdict', () {
    test('promotes bracketed interior, leading, and trailing close words', () {
      final interior = alignRecitation(
        expectedKeys: const ['там', 'тёмное', 'солнце', 'шумит'],
        hypothesisKeys: const ['там', 'тёмное', 'сонце', 'шумит'],
      );
      expect(interior.matchedWords, 3);
      expect(interior.unclearWords, 1);
      expect(interior.words[2].verdict, WordVerdict.unclear);
      expect(interior.words[2].heard, 'сонце');

      final leading = alignRecitation(
        expectedKeys: const ['персты', 'белые', 'дрожат'],
        hypothesisKeys: const ['версты', 'белые', 'дрожат'],
      );
      expect(leading.words[0].verdict, WordVerdict.unclear);
      expect(leading.words[0].heard, 'версты');

      final trailing = alignRecitation(
        expectedKeys: const ['белые', 'дрожат', 'персты'],
        hypothesisKeys: const ['белые', 'дрожат', 'версты'],
      );
      expect(trailing.words[2].verdict, WordVerdict.unclear);
      expect(trailing.words[2].heard, 'версты');
    });

    test(
      'promotes short homophones via phonemizer and honors language hint',
      () {
        const phonemizer = _FakePhonemizer({
          ('луг', 'ru'): 'lˈuk',
          ('лук', 'ru'): 'lˈuk',
          ('knight', 'en-us'): 'nˈaɪt',
          ('night', 'en-us'): 'nˈaɪt',
        });
        final ru = alignRecitation(
          expectedKeys: const ['там', 'зелёный', 'луг', 'шумит'],
          hypothesisKeys: const ['там', 'зелёный', 'лук', 'шумит'],
          phonemizer: phonemizer,
          language: 'ru',
        );
        expect(ru.unclearWords, 1);
        expect(ru.words[2].verdict, WordVerdict.unclear);
        expect(ru.words[2].heard, 'лук');

        final en = alignRecitation(
          expectedKeys: const ['the', 'knight', 'rode', 'away'],
          hypothesisKeys: const ['the', 'night', 'rode', 'away'],
          phonemizer: phonemizer,
          language: 'en',
        );
        expect(en.unclearWords, 1);
        expect(en.words[1].verdict, WordVerdict.unclear);
        expect(en.words[1].heard, 'night');
      },
    );

    test(
      'never promotes consecutive mismatches or chain-promotes neighbors',
      () {
        final consecutive = alignRecitation(
          expectedKeys: const ['я', 'помню', 'чудное', 'мгновенье'],
          hypothesisKeys: const ['я', 'помню', 'чудная', 'мгновение'],
        );
        expect(consecutive.unclearWords, 0);
        expect(consecutive.words[2].verdict, WordVerdict.wrong);
        expect(consecutive.words[3].verdict, WordVerdict.wrong);
      },
    );

    test('never promotes single-word target or omitted words', () {
      final single = alignRecitation(
        expectedKeys: const ['солнце'],
        hypothesisKeys: const ['сонце'],
      );
      expect(single.unclearWords, 0);
      expect(single.words[0].verdict, WordVerdict.wrong);

      final omitted = alignRecitation(
        expectedKeys: const ['там', 'солнце', 'шумит'],
        hypothesisKeys: const ['там', 'шумит'],
      );
      expect(omitted.unclearWords, 0);
      expect(omitted.words[1].verdict, WordVerdict.wrong);
      expect(omitted.words[1].heard, isNull);
    });

    test('respects allowSameScriptPhonetic: false', () {
      final strict = alignRecitation(
        expectedKeys: const ['там', 'тёмное', 'солнце', 'шумит'],
        hypothesisKeys: const ['там', 'тёмное', 'сонце', 'шумит'],
        allowSameScriptPhonetic: false,
      );
      expect(strict.unclearWords, 0);
      expect(strict.words[2].verdict, WordVerdict.wrong);
      expect(strict.words[2].heard, 'сонце');
    });

    test('keeps scoreRecitation counting strictly WordVerdict.correct', () {
      expect(
        scoreRecitation(
          expectedKeys: const ['там', 'тёмное', 'солнце', 'шумит'],
          hypothesisKeys: const ['там', 'тёмное', 'сонце', 'шумит'],
        ),
        0.75,
      );
    });

    test('promotes adjacent exact IPA homophones even beside a skip', () {
      const phonemizer = _FakePhonemizer({
        ('мосье', 'ru'): 'mɐsʲjˈe',
        ('масье', 'ru'): 'mɐsʲjˈe',
        ('трике', 'ru'): 'trʲɪkʲˈe',
        ('треке', 'ru'): 'trʲɪkʲˈe',
      });
      final result = alignRecitation(
        expectedKeys: const [
          'а',
          'на',
          'полу',
          'мосье',
          'трике',
          'в',
          'фуфайке',
          'в',
          'старом',
          'колпаке',
        ],
        hypothesisKeys: const [
          'а',
          'на',
          'полу',
          'масье',
          'треке',
          'в',
          'фуфайке',
          'старом',
          'колпаке',
        ],
        phonemizer: phonemizer,
        language: 'ru',
      );
      expect(result.words[3].verdict, WordVerdict.unclear);
      expect(result.words[3].heard, 'масье');
      expect(result.words[4].verdict, WordVerdict.unclear);
      expect(result.words[4].heard, 'треке');
      expect(result.words[5].verdict, WordVerdict.correct);
      expect(result.words[7].verdict, WordVerdict.wrong);
      expect(result.words[7].heard, isNull);
    });

    test('promotes bracketed vowel-elision close matches via IPA', () {
      const phonemizer = _FakePhonemizer({
        ('драгой', 'ru'): 'drɐɡˈoj',
        ('дорогой', 'ru'): 'dərɐɡˈoj',
        ('осклабя', 'ru'): 'ɐskɫˈabʲə',
        ('склабе', 'ru'): 'skɫˈabʲɪ',
      });
      final dragoy = alignRecitation(
        expectedKeys: const ['в', 'плен', 'драгой', 'залог'],
        hypothesisKeys: const ['в', 'плен', 'дорогой', 'залог'],
        phonemizer: phonemizer,
        language: 'ru',
      );
      expect(dragoy.words[2].verdict, WordVerdict.unclear);
      expect(dragoy.words[2].heard, 'дорогой');

      final osklabya = alignRecitation(
        expectedKeys: const ['онегину', 'осклабя', 'взор'],
        hypothesisKeys: const ['онегину', 'склабе', 'взор'],
        phonemizer: phonemizer,
        language: 'ru',
      );
      expect(osklabya.words[1].verdict, WordVerdict.unclear);
      expect(osklabya.words[1].heard, 'склабе');
    });
  });
}

class _FakePhonemizer implements Phonemizer {
  const _FakePhonemizer(this._table);

  final Map<(String, String), String> _table;

  @override
  bool get isAvailable => true;

  @override
  Future<void> prepare() async {}

  @override
  String? phonemize(String text, String lang) =>
      _table[(text.toLowerCase(), lang)];

  @override
  void dispose() {}
}
