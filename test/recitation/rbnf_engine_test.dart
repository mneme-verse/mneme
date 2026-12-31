import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/rbnf_engine.dart';

RbnfRuleSetGroup _loadLang(String code) => RbnfRuleSetGroup.fromJsonString(
  File('assets/rbnf/$code.json').readAsStringSync(),
);

void main() {
  group('RbnfRuleSetGroup', () {
    test('formats Russian cardinals, cases, ordinals, and years', () {
      final ru = _loadLang('ru');
      expect(ru.spellOutAll(0), containsAll(['ноль', 'нулевого']));
      expect(
        ru.spellOutAll(1),
        containsAll(['один', 'одна', 'одно', 'первого']),
      );
      expect(ru.spellOutAll(2), containsAll(['два', 'две', 'двух', 'второго']));
      expect(
        ru.spellOutAll(19),
        containsAll(['девятнадцать', 'девятнадцатого']),
      );
      expect(
        ru.spellOutAll(21),
        containsAll(['двадцать один', 'двадцать первого']),
      );
      expect(
        ru.spellOutAll(1812),
        containsAll([
          'тысяча восемьсот двенадцатого',
          'одна тысяча восемьсот двенадцать',
          'одной тысячи восьмисот двенадцати',
        ]),
      );
      expect(
        ru.spellOutAll(2000),
        containsAll(['две тысячи', 'двухтысячного']),
      );
      expect(
        ru.spellOutAll(2024),
        containsAll([
          'две тысячи двадцать четыре',
          'две тысячи двадцать четвертого',
        ]),
      );
      expect(ru.spellOutCardinals(1), containsAll(['один', 'одна', 'одно']));
      expect(ru.spellOutCardinals(1), isNot(contains('первого')));
    });

    test('formats English cardinals, verbose forms, ordinals, and years', () {
      final en = _loadLang('en');
      expect(en.spellOutAll(0), containsAll(['zero', 'zeroth']));
      expect(en.spellOutAll(21), containsAll(['twenty-one', 'twenty-first']));
      expect(
        en.spellOutAll(120),
        containsAll(['one hundred twenty', 'one hundred and twenty']),
      );
      expect(en.spellOutAll(1905), contains('nineteen oh-five'));
      expect(en.spellOutAll(1984), contains('nineteen eighty-four'));
      expect(en.spellOutAll(2024), contains('twenty twenty-four'));
    });

    test('formats French, German, Ukrainian, and Akan (>>>) rules', () {
      final fr = _loadLang('fr');
      expect(fr.spellOutAll(71), contains('soixante-et-onze'));
      expect(fr.spellOutAll(80), contains('quatre-vingts'));
      expect(fr.spellOutAll(99), contains('quatre-vingt-dix-neuf'));
      expect(
        fr.spellOutAll(1984),
        contains('mille neuf cent quatre-vingt-quatre'),
      );

      final de = _loadLang('de');
      expect(de.spellOutAll(21), contains('einundzwanzig'));
      expect(
        de.spellOutAll(1984),
        contains('neunzehnhundertvierundachtzig'),
      );

      final uk = _loadLang('uk');
      expect(uk.spellOutAll(21), contains('двадцять один'));
      expect(uk.spellOutAll(2000), contains('дві тисячі'));

      final ak = _loadLang('ak');
      expect(ak.spellOutAll(1905), contains('koro akron hwee anum'));
    });

    test('handles missing ruleset, decimal fallback, and recursion limit', () {
      final empty = RbnfRuleSetGroup.fromJson(const {
        'pub': ['%cardinal', '%missing', '%empty', '%loop'],
        'sets': {
          '%cardinal': [
            [1, 1, 'one'],
            [10, 10, '=#,##0='],
          ],
          '%empty': <Object?>[],
          '%loop': [
            [0, 1, '=%loop='],
          ],
        },
      });
      expect(empty.format('%cardinal', 0), isNull);
      expect(empty.format('%cardinal', 1), 'one');
      expect(empty.format('%cardinal', 10), isNull);
      expect(empty.format('%missing', 1), isNull);
      expect(empty.format('%empty', 1), isNull);
      expect(empty.format('%loop', 1), isNull);
      expect(empty.spellOutAll(1), ['one']);
    });

    test('parses ordinal plural expressions inside rulesets', () {
      final group = RbnfRuleSetGroup.fromJson(const {
        'pub': ['%ord'],
        'sets': {
          '%ord': [
            [
              1,
              1,
              r'$(ordinal,one{st}two{nd}few{rd}other{th})$',
            ],
          ],
        },
        'p': {
          'o': [
            [
              'one',
              [
                [
                  [10, 1, 1, 1],
                  [100, 0, 11, 11],
                ],
              ],
            ],
          ],
        },
      });
      expect(group.format('%ord', 21), 'st');
      expect(group.format('%ord', 11), 'th');
    });

    test('smoke-tests every generated CLDR RBNF language file', () {
      final index = jsonDecode(
        File('assets/rbnf/index.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final languages = [
        for (final lang in index['languages']! as List<Object?>)
          lang! as String,
      ];
      expect(languages.length, greaterThanOrEqualTo(95));
      for (final lang in languages) {
        final group = _loadLang(lang);
        expect(group.publicRuleSets, isNotEmpty, reason: lang);
        for (final n in const [0, 1, 2, 12, 21, 100, 1000, 1984, 2024]) {
          final forms = group.spellOutAll(n);
          expect(forms, isNotEmpty, reason: '$lang:$n');
        }
      }
    });
  });
}
