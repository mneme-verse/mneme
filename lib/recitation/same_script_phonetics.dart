import 'dart:math' as math;

import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

final RegExp _asciiDigit = RegExp('[0-9]');
final RegExp _ipaNonLetter = RegExp(
  r'[\u0300-\u036F\sˈˌːˑ.\-–—_,;:!?"()\[\]{}/\\|<>‿͡]+',
);

const Set<String> _ruVoicelessObstruents = {
  'п',
  'т',
  'к',
  'ф',
  'с',
  'ш',
  'х',
  'ц',
  'ч',
  'щ',
};

const Set<String> _ruVoicedObstruents = {'б', 'д', 'г', 'з', 'ж'};

const Map<String, String> _ruDevoice = {
  'б': 'п',
  'д': 'т',
  'г': 'к',
  'в': 'ф',
  'з': 'с',
  'ж': 'ш',
};

const Map<String, String> _ruVoice = {
  'п': 'б',
  'т': 'д',
  'к': 'г',
  'ф': 'в',
  'с': 'з',
  'ш': 'ж',
};

const Set<String> _asciiVowels = {'a', 'e', 'i', 'o', 'u', 'y'};

String _collapseDuplicates(String input) {
  if (input.length <= 1) return input;
  final out = StringBuffer()..write(input[0]);
  var prev = input[0];
  for (var i = 1; i < input.length; i++) {
    final ch = input[i];
    if (ch != prev) {
      out.write(ch);
      prev = ch;
    }
  }
  return out.toString();
}

/// Computes a compact ASCII phonetic key for a single Russian/Cyrillic token.
///
/// Applies silent-cluster simplification, reflexive ending normalization,
/// genitive `-ого/-его` → `-ово/-ево`, soft-sign vowel-glide normalization,
/// position-aware right-to-left voicing assimilation, and vowel reduction.
String russianPhoneticKey(String token) {
  if (token.isEmpty) return '';
  var s = token.toLowerCase().replaceAll('ё', 'е');

  // Exact common pronunciation override.
  if (s == 'что') {
    s = 'што';
  }

  // Silent and simplified consonant clusters.
  s = s
      .replaceAll('нтск', 'нск')
      .replaceAll('ндск', 'нск')
      .replaceAll('вств', 'ств')
      .replaceAll('стн', 'сн')
      .replaceAll('здн', 'зн')
      .replaceAll('лнц', 'нц')
      .replaceAll('рдц', 'рц')
      .replaceAll('стл', 'сл')
      .replaceAll('ться', 'ца')
      .replaceAll('тся', 'ца')
      .replaceAll('сч', 'щ')
      .replaceAll('зч', 'щ')
      .replaceAll('дс', 'ц')
      .replaceAll('тс', 'ц');

  // Genitive endings (-ого/-его pronounced -ово/-ево).
  if (s.length >= 4) {
    if (s.endsWith('ого')) {
      s = '${s.substring(0, s.length - 3)}ово';
    } else if (s.endsWith('его')) {
      s = '${s.substring(0, s.length - 3)}ево';
    }
  }

  // Normalize soft-sign vowel glides (e.g. мгновенье <-> мгновение).
  s = s
      .replaceAll('ья', 'иа')
      .replaceAll('ье', 'ие')
      .replaceAll('ью', 'иу')
      .replaceAll('ьи', 'и')
      .replaceAll('ъ', '')
      .replaceAll('ь', '');

  s = _collapseDuplicates(s);
  if (s.isEmpty) return '';

  // Position-aware Russian voicing assimilation right-to-left.
  final chars = s.split('');
  for (var i = chars.length - 1; i >= 0; i--) {
    final ch = chars[i];
    if (i == chars.length - 1) {
      final devoiced = _ruDevoice[ch];
      if (devoiced != null) chars[i] = devoiced;
    } else {
      final next = chars[i + 1];
      if (_ruVoicelessObstruents.contains(next)) {
        final devoiced = _ruDevoice[ch];
        if (devoiced != null) chars[i] = devoiced;
      } else if (_ruVoicedObstruents.contains(next)) {
        final voiced = _ruVoice[ch];
        if (voiced != null) chars[i] = voiced;
      }
    }
  }

  // Vowel reduction and compact ASCII mapping.
  final out = StringBuffer();
  for (final ch in chars) {
    final mapped = switch (ch) {
      'о' || 'а' => 'a',
      'е' || 'и' || 'я' || 'э' || 'ы' => 'i',
      'у' || 'ю' => 'u',
      'б' => 'b',
      'п' => 'p',
      'д' => 'd',
      'т' => 't',
      'г' => 'g',
      'к' => 'k',
      'в' => 'v',
      'ф' => 'f',
      'з' => 'z',
      'с' => 's',
      'ж' => 'Z',
      'ш' => 'S',
      'ч' => 'c',
      'щ' => 'C',
      'ц' => 'ts',
      'м' => 'm',
      'н' => 'n',
      'л' => 'l',
      'р' => 'r',
      'х' => 'h',
      'й' => 'j',
      _ => ch,
    };
    out.write(mapped);
  }
  return _collapseDuplicates(out.toString());
}

/// Computes a compact phonetic key for a Latin-script token via romanization
/// and common English/European digraph and vowel-reduction rules.
String latinPhoneticKey(String token) {
  var s = romanizeToAsciiLetters(token);
  if (s.isEmpty) return '';

  // Common silent leading digraphs.
  if (s.startsWith('kn') || s.startsWith('gn')) {
    s = s.substring(1);
  } else if (s.startsWith('wr') || s.startsWith('ps')) {
    s = s.substring(1);
  }

  // Common multi-letter patterns.
  s = s
      .replaceAll('tion', 'Sn')
      .replaceAll('sion', 'Sn')
      .replaceAll('ough', 'o')
      .replaceAll('igh', 'i')
      .replaceAll('ph', 'f')
      .replaceAll('ck', 'k')
      .replaceAll('qu', 'kw')
      .replaceAll('sh', 'S')
      .replaceAll('ch', 'c')
      .replaceAll('th', 'T')
      .replaceAll('wh', 'w');

  // Drop silent final 'e' when preceded by a consonant.
  if (s.length >= 4 &&
      s.endsWith('e') &&
      !_asciiVowels.contains(s[s.length - 2])) {
    s = s.substring(0, s.length - 1);
  }

  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    switch (ch) {
      case 'c':
        final next = i + 1 < s.length ? s[i + 1] : '';
        out.write(next == 'e' || next == 'i' || next == 'y' ? 's' : 'k');
      case 'x':
        out.write('ks');
      case 'a' || 'o':
        out.write('a');
      case 'e' || 'i' || 'y':
        out.write('i');
      case 'u':
        out.write('u');
      default:
        out.write(ch);
    }
  }
  return _collapseDuplicates(out.toString());
}

/// Strips combining diacritics, stress/length marks, punctuation, and
/// whitespace from an IPA transcription so edit distance compares base phones.
String normalizeIpaForDistance(String ipa) {
  if (ipa.isEmpty) return '';
  final decomposed = unorm.nfd(ipa.toLowerCase());
  return decomposed.replaceAll(_ipaNonLetter, '');
}

/// Standard Levenshtein edit distance between [a] and [b].
int phoneticEditDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  final prev = List<int>.generate(b.length + 1, (j) => j);
  final curr = List<int>.filled(b.length + 1, 0);

  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      curr[j] = math.min(del, math.min(ins, sub));
    }
    for (var j = 0; j <= b.length; j++) {
      prev[j] = curr[j];
    }
  }
  return prev[b.length];
}

/// Whether two phonetic keys [a] and [b] are close enough for a soft match.
bool isPhoneticKeyClose(
  String a,
  String b, {
  required bool allowTinyFuzzy,
}) {
  if (a.length < 3 || b.length < 3) return false;
  final maxLen = math.max(a.length, b.length);
  if (allowTinyFuzzy) {
    if (a == b) return true;
    final maxDist = maxLen >= 9 ? 2 : (maxLen >= 5 ? 1 : 0);
    if (maxDist == 0) return false;
    return phoneticEditDistance(a, b) <= maxDist;
  }
  if (a == b && a.length >= 4) return true;
  final maxDist = maxLen >= 10 ? 2 : (maxLen >= 6 ? 1 : 0);
  if (maxDist == 0) return false;
  return phoneticEditDistance(a, b) <= maxDist;
}

/// Returns `true` when distinct same-script tokens [expected] and [hypothesis]
/// are phonetically close enough to treat as `WordVerdict.unclear` when
/// bracketed by correct neighbors.
bool isSameScriptPhoneticallyClose(
  String expected,
  String hypothesis, {
  Phonemizer? phonemizer,
}) {
  if (expected.isEmpty ||
      hypothesis.isEmpty ||
      expected == hypothesis ||
      expected.length < 3 ||
      hypothesis.length < 3) {
    return false;
  }
  if (_asciiDigit.hasMatch(expected) || _asciiDigit.hasMatch(hypothesis)) {
    return false;
  }

  final expScript = detectTextScript(expected);
  if (expScript == null) return false;
  final hypScript = detectTextScript(hypothesis);
  if (hypScript == null || expScript != hypScript) return false;

  if (expScript == TextScript.cyrillic) {
    final expKey = russianPhoneticKey(expected);
    final hypKey = russianPhoneticKey(hypothesis);
    if (isPhoneticKeyClose(expKey, hypKey, allowTinyFuzzy: true)) {
      return true;
    }
    if (phonemizer != null && phonemizer.isAvailable) {
      for (final lang in candidatePhonemizerLangs(expScript)) {
        final expIpa = phonemizer.phonemize(expected, lang);
        final hypIpa = phonemizer.phonemize(hypothesis, lang);
        if (expIpa == null ||
            expIpa.isEmpty ||
            hypIpa == null ||
            hypIpa.isEmpty) {
          continue;
        }
        if (isPhoneticKeyClose(
          normalizeIpaForDistance(expIpa),
          normalizeIpaForDistance(hypIpa),
          allowTinyFuzzy: true,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  if (phonemizer != null && phonemizer.isAvailable) {
    for (final lang in candidatePhonemizerLangs(expScript)) {
      final expIpa = phonemizer.phonemize(expected, lang);
      final hypIpa = phonemizer.phonemize(hypothesis, lang);
      if (expIpa == null ||
          expIpa.isEmpty ||
          hypIpa == null ||
          hypIpa.isEmpty) {
        continue;
      }
      if (isPhoneticKeyClose(
        normalizeIpaForDistance(expIpa),
        normalizeIpaForDistance(hypIpa),
        allowTinyFuzzy: true,
      )) {
        return true;
      }
    }
  }

  return isPhoneticKeyClose(
    latinPhoneticKey(expected),
    latinPhoneticKey(hypothesis),
    allowTinyFuzzy: false,
  );
}
