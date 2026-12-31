import 'dart:math' as math;

import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

final RegExp _asciiDigit = RegExp('[0-9]');
final RegExp _ipaStripped = RegExp(
  r'[\u0300-\u036F\sˈˌːˑʲʰʷˠˤⁿˡʼ.\-–—_,;:!?"()\[\]{}/\\|<>‿͡]+',
);

const Set<String> _ipaVowels = {
  'a',
  'e',
  'i',
  'o',
  'u',
  'y',
  'ə',
  'ɐ',
  'ɛ',
  'ɔ',
  'ɪ',
  'ʊ',
  'æ',
  'ɑ',
  'ʌ',
  'ɒ',
  'ø',
  'œ',
  'ɵ',
  'ɨ',
  'ɯ',
  'ʉ',
  'ɜ',
  'ɚ',
  'ɝ',
  'ʏ',
};

const Set<int> _asciiVowelRunes = {
  0x61, // a
  0x65, // e
  0x69, // i
  0x6F, // o
  0x75, // u
  0x79, // y
};

final Set<int> _ipaVowelRunes = {
  for (final v in _ipaVowels) v.runes.first,
};

/// Universal homorganic voiced↔voiceless obstruent pairs (code points).
final Set<(int, int)> _voicingPairs = _buildVoicingPairs();

Set<(int, int)> _buildVoicingPairs() {
  const raw = <(String, String)>[
    ('p', 'b'),
    ('t', 'd'),
    ('k', 'g'),
    ('k', 'ɡ'), // U+0261 Latin small letter script g
    ('f', 'v'),
    ('s', 'z'),
    ('ʃ', 'ʒ'),
    ('ʂ', 'ʐ'),
    ('ɕ', 'ʑ'),
    ('θ', 'ð'),
    ('x', 'ɣ'),
    ('c', 'ɟ'),
    ('q', 'ɢ'),
    ('ʈ', 'ɖ'),
  ];
  final pairs = <(int, int)>{};
  for (final (a, b) in raw) {
    final ra = a.runes.first;
    final rb = b.runes.first;
    pairs
      ..add((ra, rb))
      ..add((rb, ra));
  }
  return pairs;
}

String _collapseDuplicateRunes(String input) {
  final runes = input.runes;
  if (runes.isEmpty) return '';
  final out = StringBuffer();
  int? prev;
  for (final rune in runes) {
    if (rune != prev) {
      out.writeCharCode(rune);
      prev = rune;
    }
  }
  return out.toString();
}

/// Normalizes a corpus language code into a `uccharan` phonemizer tag.
///
/// Returns `null` when [language] is null or blank.
String? normalizePhonemizerLang(String? language) {
  if (language == null) return null;
  final tag = language.trim().toLowerCase();
  if (tag.isEmpty) return null;
  return switch (tag) {
    'en' => 'en-us',
    'zh' => 'cmn',
    'no' => 'nb',
    _ => tag,
  };
}

/// Returns deduplicated `uccharan` language tags to try for [script], putting
/// normalized [preferredLanguage] first when provided.
List<String> resolvePhonemizerLangs(
  TextScript script, {
  String? preferredLanguage,
}) {
  final langs = <String>[];
  final preferred = normalizePhonemizerLang(preferredLanguage);
  if (preferred != null) langs.add(preferred);
  for (final lang in candidatePhonemizerLangs(script)) {
    if (!langs.contains(lang)) langs.add(lang);
  }
  return langs;
}

/// Strips combining diacritics, stress/length/prosody marks, secondary
/// articulation modifiers, punctuation, and whitespace from [ipa], then
/// collapses consecutive identical base symbols.
String normalizeIpaForDistance(String ipa) {
  if (ipa.isEmpty) return '';
  final decomposed = unorm.nfd(ipa.toLowerCase());
  final stripped = decomposed.replaceAll(_ipaStripped, '');
  return _collapseDuplicateRunes(stripped);
}

/// Transliterates [token] via `any_ascii` and collapses consecutive duplicate
/// ASCII letters, with no language-specific orthographic rules.
String universalRomanizedKey(String token) {
  final ascii = romanizeToAsciiLetters(token);
  if (ascii.isEmpty) return '';
  return _collapseDuplicateRunes(ascii);
}

/// Articulatory weighted Levenshtein distance between [a] and [b] over Unicode
/// runes (full edit = `2`).
///
/// - Identical symbol: cost `0`.
/// - Universal voiced↔voiceless obstruent pair in non-initial position
///   (including word-final): cost `1`.
/// - Word-initial voicing contrast: cost `2`.
/// - Vowel-to-vowel substitution: cost `1`.
/// - Any other substitution, insertion, or deletion: cost `2`.
int weightedPhoneticDistance(
  String a,
  String b, {
  required bool isIpa,
}) {
  final ra = a.runes.toList(growable: false);
  final rb = b.runes.toList(growable: false);
  if (ra.isEmpty) return rb.length * 2;
  if (rb.isEmpty) return ra.length * 2;

  final vowels = isIpa ? _ipaVowelRunes : _asciiVowelRunes;
  final prev = List<int>.generate(rb.length + 1, (j) => j * 2);
  final curr = List<int>.filled(rb.length + 1, 0);

  for (var i = 1; i <= ra.length; i++) {
    curr[0] = i * 2;
    final ca = ra[i - 1];
    for (var j = 1; j <= rb.length; j++) {
      final cb = rb[j - 1];
      final int subCost;
      if (ca == cb) {
        subCost = 0;
      } else if (i > 1 && j > 1 && _voicingPairs.contains((ca, cb))) {
        subCost = 1;
      } else if (vowels.contains(ca) && vowels.contains(cb)) {
        subCost = 1;
      } else {
        subCost = 2;
      }
      final del = prev[j] + 2;
      final ins = curr[j - 1] + 2;
      final sub = prev[j - 1] + subCost;
      curr[j] = math.min(del, math.min(ins, sub));
    }
    for (var j = 0; j <= rb.length; j++) {
      prev[j] = curr[j];
    }
  }
  return prev[rb.length];
}

/// Whether normalized phonetic keys [a] and [b] are close enough for a soft
/// `WordVerdict.unclear` match under universal length-scaled thresholds.
bool isPhoneticKeyClose(
  String a,
  String b, {
  required bool isIpa,
}) {
  final aLen = a.runes.length;
  final bLen = b.runes.length;
  if (math.min(aLen, bLen) < 3) return false;

  final maxLen = math.max(aLen, bLen);
  final maxCost = maxLen >= 9 ? 4 : (maxLen >= 5 ? 2 : 0);
  if ((aLen - bLen).abs() * 2 > maxCost) return false;
  if (maxCost == 0) return a == b;
  return weightedPhoneticDistance(a, b, isIpa: isIpa) <= maxCost;
}

/// Returns `true` when distinct same-script tokens [expected] and [hypothesis]
/// are phonetically close enough to treat as `WordVerdict.unclear` when
/// bracketed by correct neighbors.
///
/// Uses a universal two-layer strategy:
/// 1. When [phonemizer] produces non-empty normalized IPA for both tokens under
///    any candidate tag (prioritizing [language] when supplied), trusts IPA
///    exclusively and does not fall back to spelling similarity.
/// 2. Otherwise falls back to [universalRomanizedKey] with the same
///    articulatory weighted distance metric.
bool isSameScriptPhoneticallyClose(
  String expected,
  String hypothesis, {
  Phonemizer? phonemizer,
  String? language,
}) {
  if (expected.isEmpty || hypothesis.isEmpty || expected == hypothesis) {
    return false;
  }
  if (_asciiDigit.hasMatch(expected) || _asciiDigit.hasMatch(hypothesis)) {
    return false;
  }

  final expScript = detectTextScript(expected);
  if (expScript == null) return false;
  final hypScript = detectTextScript(hypothesis);
  if (hypScript == null || expScript != hypScript) return false;

  // Layer 1: Primary IPA comparison via phonemizer (e.g. uccharan).
  if (phonemizer != null && phonemizer.isAvailable) {
    var anyIpaCompared = false;
    final langs = resolvePhonemizerLangs(
      expScript,
      preferredLanguage: language,
    );
    for (final lang in langs) {
      final expIpa = phonemizer.phonemize(expected, lang);
      final hypIpa = phonemizer.phonemize(hypothesis, lang);
      if (expIpa == null ||
          expIpa.isEmpty ||
          hypIpa == null ||
          hypIpa.isEmpty) {
        continue;
      }
      final expNorm = normalizeIpaForDistance(expIpa);
      final hypNorm = normalizeIpaForDistance(hypIpa);
      if (expNorm.isEmpty || hypNorm.isEmpty) continue;
      anyIpaCompared = true;
      if (isPhoneticKeyClose(expNorm, hypNorm, isIpa: true)) {
        return true;
      }
    }
    if (anyIpaCompared) return false;
  }

  // Layer 2: Script-agnostic romanized fallback when IPA is unavailable.
  final expKey = universalRomanizedKey(expected);
  final hypKey = universalRomanizedKey(hypothesis);
  return isPhoneticKeyClose(expKey, hypKey, isIpa: false);
}
