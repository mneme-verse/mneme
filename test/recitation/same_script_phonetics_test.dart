import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/same_script_phonetics.dart';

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

void main() {
  group('russianPhoneticKey', () {
    test('normalizes homophones, silent clusters, glides, and endings', () {
      expect(russianPhoneticKey('луг'), russianPhoneticKey('лук'));
      expect(russianPhoneticKey('пруд'), russianPhoneticKey('прут'));
      expect(russianPhoneticKey('глас'), russianPhoneticKey('глаз'));
      expect(russianPhoneticKey('леса'), russianPhoneticKey('лиса'));
      expect(russianPhoneticKey('мгновенье'), russianPhoneticKey('мгновение'));
      expect(russianPhoneticKey('солнце'), russianPhoneticKey('сонце'));
      expect(russianPhoneticKey('сердце'), russianPhoneticKey('серце'));
      expect(russianPhoneticKey('снится'), russianPhoneticKey('сниться'));
      expect(russianPhoneticKey('того'), russianPhoneticKey('тово'));
    });

    test('preserves word-initial voicing contrast before vowels', () {
      expect(russianPhoneticKey('дом'), isNot(russianPhoneticKey('том')));
      expect(russianPhoneticKey('год'), isNot(russianPhoneticKey('кот')));
      expect(russianPhoneticKey('гора'), isNot(russianPhoneticKey('кора')));
    });

    test('applies right-to-left voicing assimilation across obstruents', () {
      expect(russianPhoneticKey('сказка'), russianPhoneticKey('скаска'));
      expect(russianPhoneticKey('лодка'), russianPhoneticKey('лотка'));
      expect(russianPhoneticKey('сделать'), russianPhoneticKey('зделать'));
    });
  });

  group('isSameScriptPhoneticallyClose', () {
    test('matches Russian homophones and poetic/archaic near-matches', () {
      final pairs = <(String, String)>[
        ('луг', 'лук'),
        ('пруд', 'прут'),
        ('глас', 'глаз'),
        ('леса', 'лиса'),
        ('мгновенье', 'мгновение'),
        ('солнце', 'сонце'),
        ('сердце', 'серце'),
        ('снится', 'сниться'),
        ('того', 'тово'),
        ('персты', 'версты'),
        ('десница', 'ресница'),
        ('златой', 'золотой'),
        ('младой', 'молодой'),
        ('чудесный', 'чудесной'),
      ];
      for (final (expected, heard) in pairs) {
        expect(
          isSameScriptPhoneticallyClose(expected, heard),
          isTrue,
          reason:
              '$expected vs $heard '
              '(${russianPhoneticKey(expected)} vs '
              '${russianPhoneticKey(heard)})',
        );
      }
    });

    test('rejects Russian non-homophones, short tokens, and digits', () {
      final pairs = <(String, String)>[
        ('дом', 'том'),
        ('год', 'кот'),
        ('гора', 'кора'),
        ('мороз', 'морозы'),
        ('лес', 'лев'),
        ('солнце', 'месяц'),
        ('не', 'на'),
        ('он', 'от'),
        ('слово500', 'слово501'),
        ('луг', 'луг'),
      ];
      for (final (expected, heard) in pairs) {
        expect(
          isSameScriptPhoneticallyClose(expected, heard),
          isFalse,
          reason: '$expected vs $heard',
        );
      }
    });

    test('matches English pairs via phonemizer IPA', () {
      const phonemizer = _FakePhonemizer({
        ('knight', 'en-us'): 'nˈaɪt',
        ('night', 'en-us'): 'nˈaɪt',
        ('flower', 'en-us'): 'flˈaʊɚ',
        ('flour', 'en-us'): 'flˈaʊɚ',
        ('midnight', 'en-us'): 'mˈɪdnaɪt',
        ('midnights', 'en-us'): 'mˈɪdnaɪts',
      });
      expect(
        isSameScriptPhoneticallyClose(
          'knight',
          'night',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'flower',
          'flour',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'midnight',
          'midnights',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
    });

    test('supports Latin fallback and rejects unrelated words', () {
      expect(isSameScriptPhoneticallyClose('knights', 'nights'), isTrue);
      expect(isSameScriptPhoneticallyClose('once', 'banana'), isFalse);
      expect(isSameScriptPhoneticallyClose('quiet', 'silent'), isFalse);
      expect(isSameScriptPhoneticallyClose('cat', 'bat'), isFalse);
    });

    test('rejects cross-script tokens', () {
      expect(isSameScriptPhoneticallyClose('dandy', 'денди'), isFalse);
    });
  });

  group('normalizeIpaForDistance and phoneticEditDistance', () {
    test('strips stress, length, diacritics, and punctuation', () {
      expect(normalizeIpaForDistance('mˈɪd.naɪtː'), 'mɪdnaɪt');
      expect(normalizeIpaForDistance('flˈaʊ.ɚ'), 'flaʊɚ');
    });

    test('computes Levenshtein edit distance accurately', () {
      expect(phoneticEditDistance('abc', 'abc'), 0);
      expect(phoneticEditDistance('kitten', 'sitting'), 3);
      expect(phoneticEditDistance('', 'abc'), 3);
    });
  });
}
