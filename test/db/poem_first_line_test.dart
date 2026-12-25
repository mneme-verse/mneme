import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/poem_first_line.dart';

void main() {
  group('extractFirstBodyLine', () {
    test('returns first non-empty trimmed line', () {
      expect(
        extractFirstBodyLine('\n  \n  First line  \nSecond line'),
        'First line',
      );
    });

    test('returns null for blank body', () {
      expect(extractFirstBodyLine(''), isNull);
      expect(extractFirstBodyLine('   \n\n\t '), isNull);
    });
  });

  group('normalizeFirstLineComparison', () {
    test('folds case, yo, combining stress accents, and punctuation', () {
      expect(
        normalizeFirstLineComparison('Там глубо́ко, ёлки-палки!'),
        'там глубоко елки палки',
      );
    });
  });

  group('isFirstLineDuplicateOfTitle', () {
    test('matches exact normalized equality ignoring stress and ё/е', () {
      expect(
        isFirstLineDuplicateOfTitle(
          'Там глубоко, там глубоко, там на дне…',
          'Там глубо́ко, там глубо́ко, там на дне,',
        ),
        isTrue,
      );
      expect(
        isFirstLineDuplicateOfTitle('Елка в лесу', 'Ёлка в лесу!'),
        isTrue,
      );
    });

    test('matches ellipsis-truncated prefix', () {
      expect(
        isFirstLineDuplicateOfTitle(
          '«Был день как день...»',
          'Был день как день. / Ко мне пришла подруга,',
        ),
        isTrue,
      );
    });

    test('matches when title already contains full first line', () {
      expect(
        isFirstLineDuplicateOfTitle(
          'Тоска / «Но зачем же вы убиты...»',
          'Но зачем же вы убиты,',
        ),
        isTrue,
      );
    });

    test('does not deduplicate short titles without ellipsis', () {
      expect(
        isFirstLineDuplicateOfTitle('Зачем?', 'Зачем ты мне приснилася,'),
        isFalse,
      );
      expect(
        isFirstLineDuplicateOfTitle(
          'THE MYSTIC',
          'The mystic sits by the sacred stream',
        ),
        isFalse,
      );
    });
  });

  group('cleanPoemTitleAndFirstLine', () {
    test('splits compound pipe title and keeps deduplicated first line', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle:
            'Матери на именины | '
            '«От ранних детских лет, как свет среди теней...»',
        body: 'От ранних детских лет, как свет среди теней,\nВторая строка',
      );
      expect(result.title, 'Матери на именины');
      expect(result.firstLine, 'От ранних детских лет, как свет среди теней,');
    });

    test('splits slash-guillemet compound title', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle: 'Тоска / «Но зачем же вы убиты...»',
        body: 'Но зачем же вы убиты,\nВторая строка',
      );
      expect(result.title, 'Тоска');
      expect(result.firstLine, 'Но зачем же вы убиты,');
    });

    test('handles 3-segment pipe title with cycle note', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle:
            'По поводу дождя и снега | «Сегодня снег примчали облака...» | '
            '[Сельские впечатления и картинки. Серия первая, 8]',
        body: 'Сегодня снег примчали облака.\nВторая строка',
      );
      expect(
        result.title,
        'По поводу дождя и снега | '
        '[Сельские впечатления и картинки. Серия первая, 8]',
      );
      expect(result.firstLine, 'Сегодня снег примчали облака.');
    });

    test('handles duplicated first line on both sides of pipe', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle:
            'С губами, сладко улыбающимися | '
            '«С губами, сладко улыбающимися...»',
        body: 'С губами, сладко улыбающимися,\nВторая строка',
      );
      expect(result.title, 'С губами, сладко улыбающимися');
      expect(result.firstLine, isNull);
    });

    test('strips outer guillemets on untitled title with cycle note', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle: '«Нерона юного портрет...» | [Случайные мысли, 25]',
        body: 'Нерона юного портрет\nВторая строка',
      );
      expect(result.title, 'Нерона юного портрет | [Случайные мысли, 25]');
      expect(result.firstLine, isNull);
    });

    test(
      'strips outer guillemets and trailing ellipsis, keeps leading ...',
      () {
        expect(
          cleanPoemTitleAndFirstLine(
            rawTitle: '«Хороша ты, хороша...»',
            body: 'Хороша ты, хороша,\nВторая строка',
          ),
          (title: 'Хороша ты, хороша', firstLine: null),
        );
        expect(
          cleanPoemTitleAndFirstLine(
            rawTitle: '«...И снова подхожу к окну...»',
            body: '...И снова подхожу к окну,\nВторая строка',
          ),
          (title: '...И снова подхожу к окну', firstLine: null),
        );
        expect(
          cleanPoemTitleAndFirstLine(
            rawTitle: '«А мы?..»',
            body: 'А мы?\nВторая строка',
          ),
          (title: 'А мы?', firstLine: null),
        );
        expect(
          cleanPoemTitleAndFirstLine(
            rawTitle: '«Консуэла! -- Утешенье!..»',
            body: 'Консуэла! -- Утешенье!\nВторая строка',
          ),
          (title: 'Консуэла! -- Утешенье!', firstLine: null),
        );
        expect(
          cleanPoemTitleAndFirstLine(
            rawTitle: '«О, если бы озером был я ночным...» [из Гафиза]',
            body: 'О, если бы озером был я ночным,\nВторая строка',
          ),
          (
            title: 'О, если бы озером был я ночным [из Гафиза]',
            firstLine: null,
          ),
        );
      },
    );

    test('deduplicates ellipsis prefix after stripping guillemets', () {
      final result = cleanPoemTitleAndFirstLine(
        rawTitle: '«Был день как день...»',
        body: 'Был день как день. / Ко мне пришла подруга,',
      );
      expect(result.title, 'Был день как день');
      expect(result.firstLine, isNull);
    });

    test('keeps first line for short non-duplicate titles', () {
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: 'Зачем?',
          body: 'Зачем ты мне приснилася,',
        ),
        (title: 'Зачем?', firstLine: 'Зачем ты мне приснилася,'),
      );
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: 'THE MYSTIC',
          body: 'The mystic sits by the sacred stream',
        ),
        (
          title: 'THE MYSTIC',
          firstLine: 'The mystic sits by the sacred stream',
        ),
      );
    });

    test('promotes first line to title for placeholder non-word titles', () {
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: '...',
          body: 'There stands a stone, a rounded stone,',
        ),
        (title: 'There stands a stone, a rounded stone,', firstLine: null),
      );
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: '***',
          body: 'To love and to remember; that is good:',
        ),
        (title: 'To love and to remember; that is good:', firstLine: null),
      );
    });

    test('handles unbalanced guillemets and quoted pipe edge cases', () {
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: '««Незакрытый заголовок»',
          body: 'Первая строка',
        ),
        (title: '««Незакрытый заголовок»', firstLine: 'Первая строка'),
      );
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: 'Название | «Был день как день...» [заметка]',
          body: 'Был день как день. / Ко мне пришла подруга,',
        ),
        (
          title: 'Название',
          firstLine: 'Был день как день. / Ко мне пришла подруга,',
        ),
      );
      expect(
        cleanPoemTitleAndFirstLine(
          rawTitle: '«Хороша ты, хороша...» | «Хороша ты, хороша...»',
          body: 'Хороша ты, хороша,',
        ),
        (title: 'Хороша ты, хороша', firstLine: null),
      );
    });
  });

  group('resolveDisplayFirstLine', () {
    test('prefers storedFirstLine when non-empty', () {
      expect(
        resolveDisplayFirstLine(
          title: 'The Raven',
          storedFirstLine: 'Once upon a midnight dreary,',
          body: '',
        ),
        'Once upon a midnight dreary,',
      );
    });

    test('falls back to body for UserPoems or migrated v3 rows', () {
      expect(
        resolveDisplayFirstLine(
          title: 'My Poem',
          body: '\nOpening verse here\nSecond line',
        ),
        'Opening verse here',
      );
      expect(
        resolveDisplayFirstLine(
          title: 'Opening verse here',
          body: 'Opening verse here\nSecond line',
        ),
        isNull,
      );
    });
  });
}
