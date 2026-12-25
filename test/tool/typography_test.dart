import 'package:test/test.dart';

import '../../tool/typography.dart';

void main() {
  void expectNormalized(
    String input,
    String expected, {
    String lang = 'ru',
  }) {
    final once = normalizePoemTypography(input, langCode: lang);
    expect(once, expected, reason: 'lang=$lang input=${input.codeUnits}');
    final twice = normalizePoemTypography(once, langCode: lang);
    expect(twice, once, reason: 'not idempotent for lang=$lang: "$once"');
  }

  group('normalizePoemTypography', () {
    test('returns empty string for empty input', () {
      expectNormalized('', '');
    });

    group('dashes and hyphens', () {
      test('replaces 2 to 4 consecutive hyphens with em-dash', () {
        expectNormalized('Один -- два', 'Один — два');
        expectNormalized('Скажи-ка ---', 'Скажи-ка —');
        expectNormalized('О ужас! ---- о Дойен!', 'О ужас! — о Дойен!');
        expectNormalized('Word--another', 'Word—another', lang: 'en');
      });

      test('preserves single compound hyphens and 5+ hyphen rules', () {
        expectNormalized('кто-то и где-нибудь', 'кто-то и где-нибудь');
        expectNormalized(
          'well-known sea-shore',
          'well-known sea-shore',
          lang: 'en',
        );
        expectNormalized('-----', '-----');
        expectNormalized('----------', '----------');
      });

      test('replaces horizontal bar with em-dash', () {
        expectNormalized('А \u2015 Б', 'А — Б');
      });

      test('replaces spaced, line-start, and line-end hyphens by language', () {
        expectNormalized(
          'Рази мечом - то божий меч!',
          'Рази мечом — то божий меч!',
        );
        expectNormalized('- Нож булатный', '— Нож булатный');
        expectNormalized('Лебединое крыло -', 'Лебединое крыло —');
        expectNormalized('Dark - light', 'Dark — light', lang: 'en');
        expectNormalized('Sol - lua', 'Sol — lua', lang: 'pt');

        for (final lang in ['cs', 'de', 'hu', 'no', 'sl']) {
          expectNormalized('Wort - Wort', 'Wort – Wort', lang: lang);
          expectNormalized('- Hallo', '– Hallo', lang: lang);
          expectNormalized('Ende -', 'Ende –', lang: lang);
        }
      });

      test('preserves numeric subtraction and apostrophe-hyphen forms', () {
        expectNormalized('5 - 3', '5 - 3');
        expectNormalized('5 - 3', '5 - 3', lang: 'en');
        expectNormalized(
          'will-o’ - the-wisps',
          'will-o’ - the-wisps',
          lang: 'en',
        );
        expectNormalized(
          "will-o' - the-wisps",
          'will-o’ - the-wisps',
          lang: 'en',
        );
        expectNormalized('now’ - days', 'now’ - days', lang: 'en');
      });

      test('normalizes spaced en-dash in Russian only', () {
        expectNormalized('храбреца – полмертвым', 'храбреца — полмертвым');
        expectNormalized('– Привет!', '— Привет!');
        expectNormalized('конец –', 'конец —');
        expectNormalized('1812–1814', '1812–1814');

        for (final lang in ['cs', 'de', 'hu', 'no', 'sl', 'en', 'pt']) {
          expectNormalized('A – B', 'A – B', lang: lang);
        }
      });

      test('fixes Russian em-dash spacing and preserves masked surnames', () {
        expectNormalized('сочинские ночи,--', 'сочинские ночи, —');
        expectNormalized('Всё, что было,-- нет', 'Всё, что было, — нет');
        expectNormalized('--«Как вам угодно»', '— «Как вам угодно»');
        expectNormalized('вспрыснул --и в минуту', 'вспрыснул — и в минуту');
        expectNormalized(
          'каждый злак-- хвала весне',
          'каждый злак — хвала весне',
        );
        expectNormalized('Длится труд--велик', 'Длится труд — велик');
        expectNormalized('„Привет!“— сказал он', '„Привет!“ — сказал он');
        expectNormalized('«Вся земля»--поет', '«Вся земля» — поет');

        // Masked surnames and short particles stay tight.
        expectNormalized('И. Ф. Г--ю', 'И. Ф. Г—ю');
        expectNormalized('Князю N--ой', 'Князю N—ой');
        expectNormalized('Т--й', 'Т—й');
        expectNormalized('М--ва', 'М—ва');
        expectNormalized('старо--с?', 'старо—с?');

        // English keeps closed em-dashes as-is.
        expectNormalized(
          'The sun is bright,— the air is clear',
          'The sun is bright,— the air is clear',
          lang: 'en',
        );
      });
    });

    group('ellipses', () {
      test('replaces three dots, spaced dots, and broken . ..', () {
        expectNormalized('...И снова к окну...', '…И снова к окну…');
        expectNormalized('звезды. . .', 'звезды…');
        expectNormalized('конец. ..', 'конец…');
        expectNormalized('Любовь? .. О нет!', 'Любовь?.. О нет!');
        expectNormalized('Стой! ..', 'Стой!..');
        expectNormalized('Waiting...', 'Waiting…', lang: 'en');
      });

      test('uses canonical Russian !.. and ?.. while keeping EN !…', () {
        expectNormalized('Здравствуй!... И вот', 'Здравствуй!.. И вот');
        expectNormalized('Кто там?...', 'Кто там?..');
        expectNormalized('Подушка одинокая?..', 'Подушка одинокая?..');
        expectNormalized('Души моей душа!..', 'Души моей душа!..');

        expectNormalized('Infidel!...', 'Infidel!…', lang: 'en');
        expectNormalized('Forgetting?...', 'Forgetting?…', lang: 'en');
      });

      test('preserves 4+ dots and 4+ spaced dots', () {
        expectNormalized('А. Б....ну', 'А. Б....ну');
        expectNormalized('цветки....»', 'цветки....»');
        expectNormalized('........ На ветвях', '........ На ветвях');
        expectNormalized(
          '. . . . . . кто-то третий',
          '. . . . . . кто-то третий',
        );
        expectNormalized(
          'Youths and maidens....',
          'Youths and maidens....',
          lang: 'en',
        );
      });
    });

    group('quotes and apostrophes', () {
      test('converts ASCII guillemets and TeX double quotes', () {
        expectNormalized('<<Привет>>', '«Привет»');
        expectNormalized("``Hello''", '“Hello”', lang: 'en');
        expectNormalized("``Привет''", '«Привет»');
        expectNormalized("``Hallo''", '„Hallo“', lang: 'de');
        expectNormalized("``Szia''", '„Szia”', lang: 'hu');
      });

      test('converts straight double quotes per language', () {
        expectNormalized(
          '"Что, что с тобою, бедное дитя?.."',
          '«Что, что с тобою, бедное дитя?..»',
        );
        expectNormalized(
          '"Вы, -- мыслил я, --\nВы, сверстники!"',
          '«Вы, — мыслил я, —\nВы, сверстники!»',
        );
        expectNormalized(
          'при кликах "торжествуем»',
          'при кликах «торжествуем»',
        );
        expectNormalized('о протекшем: "увы!» --', 'о протекшем: «увы!» —');

        expectNormalized('" Might ever son', '“Might ever son', lang: 'en');
        expectNormalized(
          '“Against so many may not stay. "',
          '“Against so many may not stay.”',
          lang: 'en',
        );
        expectNormalized('"Hello, world!"', '“Hello, world!”', lang: 'en');
        expectNormalized('"Olá!"', '“Olá!”', lang: 'pt');
        expectNormalized('"Hallo!"', '„Hallo!“', lang: 'de');
        expectNormalized('"Ahoj!"', '„Ahoj!“', lang: 'cs');
        expectNormalized('"Živjo!"', '„Živjo!“', lang: 'sl');
        expectNormalized('"Szia!"', '„Szia!”', lang: 'hu');
        expectNormalized('"Hei!"', '«Hei!»', lang: 'no');
      });

      test('leaves mid-word OCR quote artifacts untouched', () {
        expectNormalized('от не"ба -- свечою', 'от не"ба — свечою');
      });

      test('preserves Russian lapki and backtick stress marks', () {
        expectNormalized('Нам „терпение“ сказал?', 'Нам „терпение“ сказал?');
        expectNormalized('Гу`лкий шу`м в лесу', 'Гу`лкий шу`м в лесу');
      });

      test('converts straight apostrophes appropriately', () {
        expectNormalized(
          "Moldau's rushing stream",
          'Moldau’s rushing stream',
          lang: 'en',
        );
        expectNormalized("o'er the sea", 'o’er the sea', lang: 'en');
        expectNormalized(
          "'Tis hist! 'twas night 'neath pines",
          '’Tis hist! ’twas night ’neath pines',
          lang: 'en',
        );
        expectNormalized("larches' lane", 'larches’ lane', lang: 'en');
        expectNormalized("C'est bien, Д'Арк", 'C’est bien, Д’Арк');
      });
    });

    group('spacing and brackets', () {
      test('removes erroneous spaces inside parens and guillemets', () {
        expectNormalized('( в угоду )', '(в угоду)');
        expectNormalized('( To quote you )', '(To quote you)', lang: 'en');
        expectNormalized('« Леониду Ледяному »', '«Леониду Ледяному»');
        expectNormalized('« -- Сюда »', '«— Сюда»');
      });

      test('removes spaces before punctuation without touching .word', () {
        expectNormalized('печенегом ,', 'печенегом,');
        expectNormalized('Увидеть NN ?!', 'Увидеть NN?!');
        expectNormalized('Член ЦК : «Да»', 'Член ЦК: «Да»');
        expectNormalized('Скучала о зиме .', 'Скучала о зиме.');
        expectNormalized('наборная «5» .', 'наборная «5».');
        expectNormalized('Не надобно ли .нам', 'Не надобно ли .нам');
      });

      test('preserves leading indentation while collapsing inner spaces', () {
        expectNormalized(
          '    Два   пробела   внутри   ',
          '    Два пробела внутри',
        );
      });
    });

    group('HTML entities and invisible characters', () {
      test('decodes standard named and numeric HTML character references', () {
        expectNormalized(
          'Caf&eacute; d&#x301;Europa',
          'Café d\u0301Europa',
        );
        expectNormalized('Auf fl&uuml;geln', 'Auf flügeln', lang: 'de');
        expectNormalized(
          '«Друзья! „прости&#34;-- святое»',
          '«Друзья! „прости» — святое»',
        );
        expectNormalized('a&mdash;b &ndash; c&nbsp;d', 'a—b – c d', lang: 'en');
      });

      test(
        'preserves literal editorial angle brackets and unknown entities',
        () {
          expectNormalized('К Б<лудов>у', 'К Б<лудов>у');
          expectNormalized('<M. M. Хераскову>', '<M. M. Хераскову>');
          expectNormalized('К&Lt;Нязю&Gt;', 'К&Lt;Нязю&Gt;');
        },
      );

      test('strips invisible chars and normalizes line endings and spaces', () {
        expectNormalized(
          'Сло\u00ADво\u200B\uFEFF\u00A0мир\tтут\r\nВторая строка\rТретья',
          'Слово мир тут\nВторая строка\nТретья',
        );
      });
    });
  });
}
