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

/// Granularity of a same-script phonetic similarity match.
enum SameScriptPhoneticMatch {
  /// Tokens are not phonetically close.
  none,

  /// Normalized phonetic keys are identical (indistinguishable by sound).
  exactHomophone,

  /// Tokens differ slightly within the length-scaled articulatory threshold.
  close,
}

/// Articulatory weighted Levenshtein distance between [a] and [b] over Unicode
/// runes (full edit = `2`).
///
/// - Identical symbol: cost `0`.
/// - Universal voiced↔voiceless obstruent pair in non-initial position
///   (including word-final): cost `1`.
/// - Word-initial voicing contrast: cost `2`.
/// - Vowel-to-vowel substitution: cost `1`.
/// - Vowel insertion or deletion (unstressed elision/epenthesis): cost `1`.
/// - Any other substitution, or consonant insertion/deletion: cost `2`.
int weightedPhoneticDistance(
  String a,
  String b, {
  required bool isIpa,
}) {
  final ra = a.runes.toList(growable: false);
  final rb = b.runes.toList(growable: false);
  final vowels = isIpa ? _ipaVowelRunes : _asciiVowelRunes;
  int indelCost(int rune) => vowels.contains(rune) ? 1 : 2;

  if (ra.isEmpty) {
    var total = 0;
    for (final rune in rb) {
      total += indelCost(rune);
    }
    return total;
  }
  if (rb.isEmpty) {
    var total = 0;
    for (final rune in ra) {
      total += indelCost(rune);
    }
    return total;
  }

  final prev = List<int>.filled(rb.length + 1, 0);
  for (var j = 1; j <= rb.length; j++) {
    prev[j] = prev[j - 1] + indelCost(rb[j - 1]);
  }
  final curr = List<int>.filled(rb.length + 1, 0);

  for (var i = 1; i <= ra.length; i++) {
    final ca = ra[i - 1];
    final delCost = indelCost(ca);
    curr[0] = prev[0] + delCost;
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
      final del = prev[j] + delCost;
      final ins = curr[j - 1] + indelCost(cb);
      final sub = prev[j - 1] + subCost;
      curr[j] = math.min(del, math.min(ins, sub));
    }
    for (var j = 0; j <= rb.length; j++) {
      prev[j] = curr[j];
    }
  }
  return prev[rb.length];
}

/// Classifies normalized phonetic keys [a] and [b] under universal
/// length-scaled thresholds.
SameScriptPhoneticMatch classifyPhoneticKeyMatch(
  String a,
  String b, {
  required bool isIpa,
}) {
  final aLen = a.runes.length;
  final bLen = b.runes.length;
  if (math.min(aLen, bLen) < 3) return SameScriptPhoneticMatch.none;
  if (a == b) return SameScriptPhoneticMatch.exactHomophone;

  final maxLen = math.max(aLen, bLen);
  final maxCost = maxLen >= 9 ? 4 : (maxLen >= 5 ? 2 : 0);
  if (maxCost == 0 || (aLen - bLen).abs() > maxCost) {
    return SameScriptPhoneticMatch.none;
  }
  return weightedPhoneticDistance(a, b, isIpa: isIpa) <= maxCost
      ? SameScriptPhoneticMatch.close
      : SameScriptPhoneticMatch.none;
}

/// Whether normalized phonetic keys [a] and [b] are close enough for a soft
/// `WordVerdict.unclear` match under universal length-scaled thresholds.
bool isPhoneticKeyClose(
  String a,
  String b, {
  required bool isIpa,
}) =>
    classifyPhoneticKeyMatch(a, b, isIpa: isIpa) !=
    SameScriptPhoneticMatch.none;

/// Classifies distinct same-script tokens [expected] and [hypothesis] as
/// [SameScriptPhoneticMatch.exactHomophone], [SameScriptPhoneticMatch.close],
/// or [SameScriptPhoneticMatch.none].
///
/// Uses a universal two-layer strategy:
/// 1. When [phonemizer] produces non-empty normalized IPA for both tokens under
///    any candidate tag (prioritizing [language] when supplied), trusts IPA
///    exclusively and does not fall back to spelling similarity.
/// 2. Otherwise falls back to [universalRomanizedKey] with the same
///    articulatory weighted distance metric.
SameScriptPhoneticMatch classifySameScriptPhonetics(
  String expected,
  String hypothesis, {
  Phonemizer? phonemizer,
  String? language,
}) {
  if (expected.isEmpty || hypothesis.isEmpty || expected == hypothesis) {
    return SameScriptPhoneticMatch.none;
  }
  if (_asciiDigit.hasMatch(expected) || _asciiDigit.hasMatch(hypothesis)) {
    return SameScriptPhoneticMatch.none;
  }

  final expScript = detectTextScript(expected);
  if (expScript == null) return SameScriptPhoneticMatch.none;
  final hypScript = detectTextScript(hypothesis);
  if (hypScript == null || expScript != hypScript) {
    return SameScriptPhoneticMatch.none;
  }

  // Layer 1: Primary IPA comparison via phonemizer (e.g. uccharan).
  if (phonemizer != null && phonemizer.isAvailable) {
    var anyIpaCompared = false;
    var best = SameScriptPhoneticMatch.none;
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
      final match = classifyPhoneticKeyMatch(expNorm, hypNorm, isIpa: true);
      if (match == SameScriptPhoneticMatch.exactHomophone) return match;
      if (match == SameScriptPhoneticMatch.close) best = match;
    }
    if (anyIpaCompared) return best;
  }

  // Layer 2: Script-agnostic romanized fallback when IPA is unavailable.
  final expKey = universalRomanizedKey(expected);
  final hypKey = universalRomanizedKey(hypothesis);
  return classifyPhoneticKeyMatch(expKey, hypKey, isIpa: false);
}

/// Returns `true` when distinct same-script tokens [expected] and [hypothesis]
/// are phonetically close enough to treat as `WordVerdict.unclear` when
/// bracketed by correct neighbors.
bool isSameScriptPhoneticallyClose(
  String expected,
  String hypothesis, {
  Phonemizer? phonemizer,
  String? language,
}) =>
    classifySameScriptPhonetics(
      expected,
      hypothesis,
      phonemizer: phonemizer,
      language: language,
    ) !=
    SameScriptPhoneticMatch.none;
