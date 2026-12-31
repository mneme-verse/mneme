import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/same_script_phonetics.dart';

class _FakePhonemizer implements Phonemizer {
  const _FakePhonemizer(this._table, {this.calls});

  final Map<(String, String), String> _table;
  final List<(String, String)>? calls;

  @override
  bool get isAvailable => true;

  @override
  Future<void> prepare() async {}

  @override
  String? phonemize(String text, String lang) {
    final key = (text.toLowerCase(), lang);
    calls?.add(key);
    return _table[key];
  }

  @override
  void dispose() {}
}

void main() {
  group('language tag resolution', () {
    test('normalizes common short corpus language tags', () {
      expect(normalizePhonemizerLang(null), isNull);
      expect(normalizePhonemizerLang('  '), isNull);
      expect(normalizePhonemizerLang('en'), 'en-us');
      expect(normalizePhonemizerLang('EN'), 'en-us');
      expect(normalizePhonemizerLang('zh'), 'cmn');
      expect(normalizePhonemizerLang('no'), 'nb');
      expect(normalizePhonemizerLang('ru'), 'ru');
      expect(normalizePhonemizerLang('fr'), 'fr');
      expect(normalizePhonemizerLang('de'), 'de');
    });

    test('places preferred language first without duplicates', () {
      expect(
        resolvePhonemizerLangs(TextScript.latin, preferredLanguage: 'de'),
        const ['de', 'en-us', 'fr', 'it', 'es'],
      );
      expect(
        resolvePhonemizerLangs(TextScript.latin, preferredLanguage: 'en'),
        const ['en-us', 'fr', 'de', 'it', 'es'],
      );
      expect(
        resolvePhonemizerLangs(TextScript.cyrillic, preferredLanguage: 'uk'),
        const ['uk', 'ru'],
      );
      expect(
        resolvePhonemizerLangs(TextScript.cyrillic),
        const ['ru', 'uk'],
      );
    });
  });

  group('normalizeIpaForDistance and universalRomanizedKey', () {
    test('strips stress, length, modifiers, diacritics, and duplicates', () {
      expect(normalizeIpaForDistance('mˈɪd.naɪtː'), 'mɪdnaɪt');
      expect(normalizeIpaForDistance('mʲˈesʲjə'), 'mesjə');
      expect(normalizeIpaForDistance('pʰɑːtʼ'), 'pɑt');
      expect(normalizeIpaForDistance('flˈaʊ.ɚ'), 'flaʊɚ');
      expect(normalizeIpaForDistance('sˈoːnːə'), 'sonə');
    });

    test('romanizes diverse scripts and collapses duplicate letters', () {
      expect(universalRomanizedKey('солнце'), 'solntse');
      expect(universalRomanizedKey('schöne'), 'schone');
      expect(universalRomanizedKey('dreery'), 'drery');
      expect(universalRomanizedKey('άνθρωποι'), 'anthropoi');
      expect(universalRomanizedKey('беее'), 'be');
    });
  });

  group('weightedPhoneticDistance', () {
    test('assigns articulatory costs for exact, voicing, vowel, and edits', () {
      expect(weightedPhoneticDistance('abc', 'abc', isIpa: false), 0);
      // Non-initial / word-final voicing pair costs 1.
      expect(weightedPhoneticDistance('bad', 'bat', isIpa: false), 1);
      expect(weightedPhoneticDistance('lodka', 'lotka', isIpa: false), 1);
      expect(weightedPhoneticDistance('skazka', 'skaska', isIpa: true), 1);
      // Word-initial voicing contrast costs 2.
      expect(weightedPhoneticDistance('dom', 'tom', isIpa: false), 2);
      expect(weightedPhoneticDistance('pat', 'bat', isIpa: true), 2);
      // Vowel-to-vowel substitution and vowel insertion/deletion cost 1.
      expect(weightedPhoneticDistance('lisa', 'lesa', isIpa: true), 1);
      expect(weightedPhoneticDistance('dragoj', 'dorogoj', isIpa: false), 2);
      expect(weightedPhoneticDistance('ab', 'aba', isIpa: false), 1);
      // Unrelated substitution or consonant insertion/deletion costs 2.
      expect(weightedPhoneticDistance('cat', 'car', isIpa: false), 2);
      expect(weightedPhoneticDistance('ab', 'abc', isIpa: false), 2);
      expect(weightedPhoneticDistance('', 'abc', isIpa: false), 5);
      expect(weightedPhoneticDistance('abc', '', isIpa: false), 5);
      expect(isPhoneticKeyClose('dragoj', 'dorogoj', isIpa: false), isTrue);
      expect(isPhoneticKeyClose('bad', 'bat', isIpa: false), isFalse);
    });
  });

  group('isSameScriptPhoneticallyClose with IPA phonemizer', () {
    test('matches homophones and close forms across multiple languages', () {
      const phonemizer = _FakePhonemizer({
        // Russian
        ('луг', 'ru'): 'lˈuk',
        ('лук', 'ru'): 'lˈuk',
        ('леса', 'ru'): 'lʲɪsˈa',
        ('лиса', 'ru'): 'lʲɪsˈa',
        ('златой', 'ru'): 'zɫɐtˈoj',
        ('золотой', 'ru'): 'zəɫɐtˈoj',
        ('мгновенье', 'ru'): 'mɡnɐvʲˈenʲjə',
        ('мгновение', 'ru'): 'mɡnɐvʲˈenʲɪjə',
        ('дом', 'ru'): 'dˈom',
        ('том', 'ru'): 'tˈom',
        // English
        ('knight', 'en-us'): 'nˈaɪt',
        ('night', 'en-us'): 'nˈaɪt',
        ('flower', 'en-us'): 'flˈaʊɚ',
        ('flour', 'en-us'): 'flˈaʊɚ',
        ('for', 'en-us'): 'fˈɔːɹ',
        ('four', 'en-us'): 'fˈɔːɹ',
        ('midnight', 'en-us'): 'mˈɪdnaɪt',
        ('midnights', 'en-us'): 'mˈɪdnaɪts',
        ('bad', 'en-us'): 'bˈæd',
        ('bat', 'en-us'): 'bˈæt',
        // French
        ('vert', 'fr'): 'vˈɛʁ',
        ('verre', 'fr'): 'vˈɛʁ',
        ('mer', 'fr'): 'mˈɛʁ',
        ('mère', 'fr'): 'mˈɛʁ',
        // German
        ('rad', 'de'): 'ʁˈaːt',
        ('rat', 'de'): 'ʁˈaːt',
        ('schöne', 'de'): 'ʃˈøːnə',
        ('schönen', 'de'): 'ʃˈøːnən',
        // Spanish
        ('vaca', 'es'): 'bˈaka',
        ('baca', 'es'): 'bˈaka',
        // CJK (2-char tokens whose IPA has >= 3 phones)
        ('北京', 'cmn'): 'pèɪtɕíŋ',
        ('背经', 'cmn'): 'pèɪtɕíŋ',
      });

      // Russian
      expect(
        isSameScriptPhoneticallyClose('луг', 'лук', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose('леса', 'лиса', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'златой',
          'золотой',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'мгновенье',
          'мгновение',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose('дом', 'том', phonemizer: phonemizer),
        isFalse,
      );

      // English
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
        isSameScriptPhoneticallyClose('for', 'four', phonemizer: phonemizer),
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
      expect(
        isSameScriptPhoneticallyClose('bad', 'bat', phonemizer: phonemizer),
        isFalse,
      );

      // French, German, Spanish
      expect(
        isSameScriptPhoneticallyClose('vert', 'verre', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose('mer', 'mère', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose('rad', 'rat', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'schöne',
          'schönen',
          phonemizer: phonemizer,
        ),
        isTrue,
      );
      expect(
        isSameScriptPhoneticallyClose('vaca', 'baca', phonemizer: phonemizer),
        isTrue,
      );

      // CJK / logographic tokens (raw length < 3, normalized IPA >= 3)
      expect(
        isSameScriptPhoneticallyClose(
          '北京',
          '背经',
          phonemizer: phonemizer,
          language: 'zh',
        ),
        isTrue,
      );
    });

    test('trusts IPA exclusively and skips spelling fallback on mismatch', () {
      const phonemizer = _FakePhonemizer({
        ('rough', 'en-us'): 'ɹˈʌf',
        ('bough', 'en-us'): 'bˈaʊ',
        ('cough', 'en-us'): 'kˈɔːf',
        ('though', 'en-us'): 'ðˈoʊ',
      });
      // Spelling is only 1 edit apart, but IPA disagrees strongly.
      expect(
        isSameScriptPhoneticallyClose(
          'rough',
          'bough',
          phonemizer: phonemizer,
          language: 'en',
        ),
        isFalse,
      );
      expect(
        isSameScriptPhoneticallyClose(
          'cough',
          'though',
          phonemizer: phonemizer,
          language: 'en',
        ),
        isFalse,
      );
    });

    test('queries preferred language hint before other script candidates', () {
      final calls = <(String, String)>[];
      final phonemizer = _FakePhonemizer(
        const {
          ('schöne', 'de'): 'ʃˈøːnə',
          ('schönen', 'de'): 'ʃˈøːnən',
        },
        calls: calls,
      );

      expect(
        isSameScriptPhoneticallyClose(
          'schöne',
          'schönen',
          phonemizer: phonemizer,
          language: 'de',
        ),
        isTrue,
      );
      expect(calls.first, ('schöne', 'de'));
    });
  });

  group('isSameScriptPhoneticallyClose universal romanized fallback', () {
    test('matches close 5+ rune pairs across scripts without phonemizer', () {
      final pairs = <(String, String)>[
        // Cyrillic
        ('лодка', 'лотка'),
        ('сказка', 'скаска'),
        ('солнце', 'сонце'),
        ('сердце', 'серце'),
        ('снится', 'сниться'),
        ('мгновенье', 'мгновение'),
        ('персты', 'версты'),
        ('десница', 'ресница'),
        ('чудесный', 'чудесной'),
        // Latin (German, French, English)
        ('schöne', 'schönen'),
        ('beauté', 'beautés'),
        ('midnight', 'midnights'),
        ('dreary', 'dreery'),
        // Greek
        ('άνθρωποι', 'άνθρωπος'),
      ];
      for (final (expected, heard) in pairs) {
        expect(
          isSameScriptPhoneticallyClose(expected, heard),
          isTrue,
          reason:
              '$expected vs $heard '
              '(${universalRomanizedKey(expected)} vs '
              '${universalRomanizedKey(heard)})',
        );
      }
    });

    test(
      'rejects short pairs, initial voicing contrasts, and unrelated words',
      () {
        final pairs = <(String, String)>[
          // 3-4 rune words without IPA require exact romanized match.
          ('bad', 'bat'),
          ('bed', 'bet'),
          ('луг', 'лук'),
          // Initial voicing contrast and non-matching short words.
          ('дом', 'том'),
          ('год', 'кот'),
          ('гора', 'кора'),
          ('рука', 'река'),
          ('лес', 'лев'),
          ('pat', 'bat'),
          ('cat', 'bat'),
          // Unrelated words.
          ('once', 'banana'),
          ('quiet', 'silent'),
          ('солнце', 'месяц'),
          // Short function words.
          ('не', 'на'),
          ('он', 'от'),
          ('to', 'do'),
          // Digits, identical tokens, and cross-script pairs.
          ('слово500', 'слово501'),
          ('солнце', 'солнце'),
          ('dandy', 'денди'),
        ];
        for (final (expected, heard) in pairs) {
          expect(
            isSameScriptPhoneticallyClose(expected, heard),
            isFalse,
            reason: '$expected vs $heard',
          );
        }
      },
    );
  });

  group('classifySameScriptPhonetics and vowel elision', () {
    test('distinguishes exactHomophone, close, and none across languages', () {
      const phonemizer = _FakePhonemizer({
        ('мосье', 'ru'): 'mɐsʲjˈe',
        ('масье', 'ru'): 'mɐsʲjˈe',
        ('трике', 'ru'): 'trʲɪkʲˈe',
        ('треке', 'ru'): 'trʲɪkʲˈe',
        ('рассчетливо', 'ru'): 'rɐɕːˈɵtlʲɪvə',
        ('расчетливо', 'ru'): 'rɐɕːˈɵtlʲɪvə',
        ('нимало', 'ru'): 'nʲɪmˈaɫə',
        ('немало', 'ru'): 'nʲɪmˈaɫə',
        ('драгой', 'ru'): 'drɐɡˈoj',
        ('дорогой', 'ru'): 'dərɐɡˈoj',
        ('осклабя', 'ru'): 'ɐskɫˈabʲə',
        ('склабе', 'ru'): 'skɫˈabʲɪ',
        ('златой', 'ru'): 'zɫɐtˈoj',
        ('золотой', 'ru'): 'zəɫɐtˈoj',
        ('младой', 'ru'): 'mɫɐdˈoj',
        ('молодой', 'ru'): 'məɫɐdˈoj',
        ('исторья', 'ru'): 'ɪstˈorʲjə',
        ('история', 'ru'): 'ɪstˈorʲɪjə',
        ('дом', 'ru'): 'dˈom',
        ('дома', 'ru'): 'dˈomə',
        ('чести', 'ru'): 'tɕˈesʲtʲɪ',
        ('их', 'ru'): 'ˈix',
        ('и', 'ru'): 'ˈi',
        ('knight', 'en-us'): 'nˈaɪt',
        ('night', 'en-us'): 'nˈaɪt',
        ('camera', 'en-us'): 'kˈæmrə',
        ('camera_full', 'en-us'): 'kˈæmərə',
        ('memory', 'en-us'): 'mˈɛmri',
        ('memory_full', 'en-us'): 'mˈɛməri',
        ('bad', 'en-us'): 'bˈæd',
        ('bat', 'en-us'): 'bˈæt',
        ('rough', 'en-us'): 'ɹˈʌf',
        ('bough', 'en-us'): 'bˈaʊ',
      });

      // Exact homophones
      for (final (a, b, lang) in [
        ('мосье', 'масье', 'ru'),
        ('трике', 'треке', 'ru'),
        ('рассчетливо', 'расчетливо', 'ru'),
        ('нимало', 'немало', 'ru'),
        ('knight', 'night', 'en'),
      ]) {
        expect(
          classifySameScriptPhonetics(
            a,
            b,
            phonemizer: phonemizer,
            language: lang,
          ),
          SameScriptPhoneticMatch.exactHomophone,
          reason: '$a vs $b',
        );
      }

      // Close vowel-elision matches
      for (final (a, b, lang) in [
        ('драгой', 'дорогой', 'ru'),
        ('осклабя', 'склабе', 'ru'),
        ('златой', 'золотой', 'ru'),
        ('младой', 'молодой', 'ru'),
        ('исторья', 'история', 'ru'),
        ('camera', 'camera_full', 'en'),
        ('memory', 'memory_full', 'en'),
      ]) {
        expect(
          classifySameScriptPhonetics(
            a,
            b,
            phonemizer: phonemizer,
            language: lang,
          ),
          SameScriptPhoneticMatch.close,
          reason: '$a vs $b',
        );
      }

      // Non-matches
      for (final (a, b, lang) in [
        ('дом', 'дома', 'ru'),
        ('чести', 'и', 'ru'),
        ('их', 'и', 'ru'),
        ('bad', 'bat', 'en'),
        ('rough', 'bough', 'en'),
      ]) {
        expect(
          classifySameScriptPhonetics(
            a,
            b,
            phonemizer: phonemizer,
            language: lang,
          ),
          SameScriptPhoneticMatch.none,
          reason: '$a vs $b',
        );
      }
    });
  });
}
