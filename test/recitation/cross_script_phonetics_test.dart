import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';

class _FakePhonemizer implements Phonemizer {
  _FakePhonemizer(this._table, {this.isAvailable = true});

  final Map<(String, String), String> _table;

  @override
  final bool isAvailable;

  @override
  Future<void> prepare() async {}

  @override
  String? phonemize(String text, String lang) => _table[(lang, text)];

  @override
  void dispose() {}
}

void main() {
  group('detectTextScript', () {
    test('detects major Unicode writing systems', () {
      expect(detectTextScript('dandy'), TextScript.latin);
      expect(detectTextScript('tête'), TextScript.latin);
      expect(detectTextScript('денди'), TextScript.cyrillic);
      expect(detectTextScript('άνθρωποι'), TextScript.greek);
      expect(detectTextScript('سلام'), TextScript.arabic);
      expect(detectTextScript('שלום'), TextScript.hebrew);
      expect(detectTextScript('नमस्ते'), TextScript.devanagari);
      expect(detectTextScript('深圳'), TextScript.han);
      expect(detectTextScript('ひらがな'), TextScript.hiragana);
      expect(detectTextScript('カタカナ'), TextScript.katakana);
      expect(detectTextScript('한국어'), TextScript.hangul);
      expect(detectTextScript('հայ'), TextScript.armenian);
      expect(detectTextScript('ქარ'), TextScript.georgian);
      expect(detectTextScript('ไทย'), TextScript.thai);
      expect(detectTextScript('Ⴀ'), TextScript.georgian);
      expect(detectTextScript('Ꭰ'), TextScript.other);
    });

    test('returns null for empty, numeric, or mixed-script tokens', () {
      expect(detectTextScript(''), isNull);
      expect(detectTextScript('123'), isNull);
      expect(detectTextScript('aя'), isNull);
      expect(detectTextScript('αa'), isNull);
    });
  });

  group('candidatePhonemizerLangs', () {
    test('covers every TextScript value', () {
      expect(
        candidatePhonemizerLangs(TextScript.latin),
        const ['en-us', 'fr', 'de', 'it', 'es'],
      );
      expect(candidatePhonemizerLangs(TextScript.cyrillic), const ['ru', 'uk']);
      expect(candidatePhonemizerLangs(TextScript.greek), const ['el']);
      expect(candidatePhonemizerLangs(TextScript.arabic), const ['ar']);
      expect(candidatePhonemizerLangs(TextScript.hebrew), const ['he']);
      expect(candidatePhonemizerLangs(TextScript.devanagari), const ['hi']);
      expect(candidatePhonemizerLangs(TextScript.han), const ['cmn']);
      expect(candidatePhonemizerLangs(TextScript.hiragana), const ['ja']);
      expect(candidatePhonemizerLangs(TextScript.katakana), const ['ja']);
      expect(candidatePhonemizerLangs(TextScript.hangul), const ['ko']);
      expect(candidatePhonemizerLangs(TextScript.georgian), const ['ka']);
      expect(candidatePhonemizerLangs(TextScript.thai), const ['th']);
      expect(candidatePhonemizerLangs(TextScript.armenian), isEmpty);
      expect(candidatePhonemizerLangs(TextScript.other), isEmpty);
    });
  });

  group('romanizeToAsciiLetters', () {
    test('romanizes diverse scripts and folds diacritics via any_ascii', () {
      expect(romanizeToAsciiLetters('Борис'), 'boris');
      expect(romanizeToAsciiLetters("l'abbé"), 'labbe');
      expect(romanizeToAsciiLetters('tête-à-tête'), 'teteatete');
      expect(romanizeToAsciiLetters('άνθρωποι'), 'anthropoi');
      expect(romanizeToAsciiLetters('φιλοσοφία'), 'filosofia');
      expect(romanizeToAsciiLetters('straße'), 'strasse');
      expect(romanizeToAsciiLetters('Dvořák'), 'dvorak');
      expect(romanizeToAsciiLetters('深圳'), 'shenzhen');
      expect(romanizeToAsciiLetters('سلام'), isNotEmpty);
      expect(romanizeToAsciiLetters('שלום'), isNotEmpty);
    });
  });

  group('ipaPhoneticCode', () {
    test('maps IPA strings across consonant, vowel, and nasal classes', () {
      expect(ipaPhoneticCode('məsjˈø'), 'MS');
      expect(ipaPhoneticCode('mʲˈesʲjə'), 'MS');
      expect(ipaPhoneticCode('msʲjˈe'), 'MS');
      expect(ipaPhoneticCode('talˈɔ̃'), 'TLN');
      expect(ipaPhoneticCode('tɐɫˈon'), 'TLN');
      expect(ipaPhoneticCode('ɑ̃tʁɛʃˈat'), 'ANTRXT');
      expect(ipaPhoneticCode('fˌilosofˈia'), 'FLSF');
      expect(ipaPhoneticCode('ˈeros'), 'ARS');
      expect(ipaPhoneticCode('dʲˈenʲɡʲɪ'), 'TNK');
      expect(ipaPhoneticCode('tˈɛt a tˈɛt'), 'TTTT');
      expect(ipaPhoneticCode('tʲɪtˈatʲɪt'), 'TTTT');
      expect(ipaPhoneticCode('xχɣhɦħʕ'), 'H');
      expect(ipaPhoneticCode('pɓb'), 'P');
      expect(ipaPhoneticCode('tdθð'), 'T');
      expect(ipaPhoneticCode('kgɡqɢ'), 'K');
      expect(ipaPhoneticCode('fvʋɸβ'), 'F');
      expect(ipaPhoneticCode('sz'), 'S');
      expect(ipaPhoneticCode('ʃʒʂʐɕʑ'), 'X');
      expect(ipaPhoneticCode('mɱ'), 'M');
      expect(ipaPhoneticCode('nɳɲŋɴ'), 'N');
      expect(ipaPhoneticCode('lɫɭʎʟ'), 'L');
      expect(ipaPhoneticCode('rɾɽɹɻʁʀ'), 'R');
    });
  });

  group('asciiPhoneticCodes', () {
    test('handles digraphs, initial h, x, c, and silent final consonants', () {
      expect(asciiPhoneticCodes(''), isEmpty);
      expect(asciiPhoneticCodes('schule'), contains('XL'));
      expect(asciiPhoneticCodes('almanach'), contains('ALMNH'));
      expect(asciiPhoneticCodes('almanakh'), contains('ALMNH'));
      expect(asciiPhoneticCodes('bordeaux'), contains('PRT'));
      expect(asciiPhoneticCodes('breguet'), containsAll(['PRKT', 'PRK']));
      expect(asciiPhoneticCodes('champagne'), contains('XMPN'));
      expect(asciiPhoneticCodes('bonjour'), contains('PNXR'));
      expect(asciiPhoneticCodes('bonzhur'), contains('PNXR'));
      expect(asciiPhoneticCodes('hello'), contains('HL'));
      expect(asciiPhoneticCodes('taxi'), contains('TKS'));
      expect(asciiPhoneticCodes('merci'), contains('MRS'));
      expect(asciiPhoneticCodes('clicquot'), containsAll(['KLKT', 'KLK']));
      expect(asciiPhoneticCodes('spleen'), contains('SPLN'));
      expect(asciiPhoneticCodes('tsar'), contains('SR'));
      expect(asciiPhoneticCodes('tzar'), contains('SR'));
      expect(asciiPhoneticCodes('ph'), contains('F'));
      expect(asciiPhoneticCodes('th'), contains('T'));
      expect(asciiPhoneticCodes('ck'), contains('K'));
      expect(asciiPhoneticCodes('qu'), contains('K'));
    });
  });

  group('matchesCrossScript', () {
    final positives = <(String, String)>[
      // English -> Russian
      ('dandy', 'денди'),
      ('dandy', 'дэнди'),
      ('spleen', 'сплин'),
      ('roastbeef', 'ростбиф'),
      ('fashionable', 'фешенебл'),
      ('vulgar', 'вульгар'),
      ('byron', 'байрон'),
      ('smith', 'смит'),
      ('sherry', 'шерри'),
      ('whist', 'вист'),
      ('richardson', 'ричардсон'),
      ('grandison', 'грандисон'),
      // French -> Russian
      ('talon', 'талон'),
      ('bordeaux', 'бордо'),
      ('breguet', 'брегет'),
      ('breguet', 'бреге'),
      ('clicquot', 'клико'),
      ('madame', 'мадам'),
      ('mademoiselle', 'мадемуазель'),
      ('mademoiselle', 'мадмуазель'),
      ("l'abbé", 'лабе'),
      ("l'abbé", 'лаббе'),
      ('commeilfaut', 'комильфо'),
      ('entrechat', 'антраша'),
      ('enfant', 'анфан'),
      ('vaudeville', 'водевиль'),
      ('champagne', 'шампань'),
      ('quadrille', 'кадриль'),
      ('polonaise', 'полонез'),
      ('ecossaise', 'экосез'),
      ('parterre', 'партер'),
      ('amour', 'амур'),
      ('bonjour', 'бонжур'),
      ('merci', 'мерси'),
      ('pardon', 'пардон'),
      ('adieu', 'адье'),
      ('chic', 'шик'),
      ('teteatete', 'тетатет'),
      ('visavis', 'визави'),
      ('beaumonde', 'бомонд'),
      ('bonton', 'бонтон'),
      ('apropos', 'апропо'),
      // Latin / Italian -> Russian
      ('vale', 'вале'),
      ('farniente', 'фарньенте'),
      ('sotto', 'сотто'),
      ('duenna', 'дуэнья'),
      ('almanach', 'альманах'),
      ('rus', 'рус'),
      // Greek -> Russian & Greek -> Latin
      ('άνθρωποι', 'антропой'),
      ('ἔρως', 'эрос'),
      ('φιλοσοφία', 'философия'),
      ('ἔρως', 'eros'),
      // Bidirectional Cyrillic -> Latin
      ('пушкин', 'pushkin'),
      ('онегин', 'onegin'),
      // Short exact romanized cross-script matches
      ('o', 'о'),
      ('à', 'а'),
      ('de', 'де'),
      ('la', 'ла'),
      ('on', 'он'),
      ('in', 'ин'),
    ];

    for (final (expected, hypothesis) in positives) {
      test('matches $expected ↔ $hypothesis', () {
        expect(matchesCrossScript(expected, hypothesis), isTrue);
      });
    }

    final negatives = <(String, String)>[
      ('dandy', 'деньги'),
      ('spleen', 'блин'),
      ('talon', 'салон'),
      ('o', 'и'),
      ('de', 'ты'),
      ('de', 'не'),
      ('la', 'да'),
      ('in', 'он'),
      ('123', 'abc'),
      ('abc', '123'),
      ('!!', 'абв'),
      ('абв', '!!'),
      ('денди', 'денди'),
      ('dandy', 'dendi'),
      ('чудное', 'чудная'),
    ];

    for (final (expected, hypothesis) in negatives) {
      test('rejects $expected vs $hypothesis', () {
        expect(matchesCrossScript(expected, hypothesis), isFalse);
      });
    }

    test('matches irregular Monsieur -> месье via Phonemizer IPA', () async {
      final phonemizer = _FakePhonemizer(const {
        ('fr', 'Monsieur'): 'məsjˈø',
        ('ru', 'месье'): 'mʲˈesʲjə',
        ('ru', 'мсье'): 'msʲjˈe',
      });
      await phonemizer.prepare();
      expect(matchesCrossScript('Monsieur', 'месье'), isFalse);
      expect(
        matchesCrossScript('Monsieur', 'месье', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        matchesCrossScript('Monsieur', 'мсье', phonemizer: phonemizer),
        isTrue,
      );
      expect(
        crossScriptPhoneticCodes('Monsieur', phonemizer: phonemizer),
        contains('MS'),
      );
      expect(crossScriptPhoneticCodes('123', phonemizer: phonemizer), isEmpty);
      phonemizer.dispose();
    });

    test('ignores unavailable Phonemizer cleanly', () {
      final phonemizer = _FakePhonemizer(
        const {('fr', 'Monsieur'): 'məsjˈø'},
        isAvailable: false,
      );
      expect(
        matchesCrossScript('Monsieur', 'месье', phonemizer: phonemizer),
        isFalse,
      );
    });
  });
}
