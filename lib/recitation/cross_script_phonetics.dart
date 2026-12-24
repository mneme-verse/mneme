import 'package:any_ascii/any_ascii.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Interface for a multilingual grapheme-to-phoneme (G2P) engine producing IPA.
abstract interface class Phonemizer {
  /// Whether the phonemizer is initialized and ready for synchronous calls.
  bool get isAvailable;

  /// Initializes runtime assets (no-op when language tables are embedded).
  Future<void> prepare();

  /// Converts [text] in BCP-47/espeak [lang] to IPA, or `null` if unavailable.
  String? phonemize(String text, String lang);

  /// Releases underlying resources. Idempotent.
  void dispose();
}

/// Broad Unicode writing systems recognized by [detectTextScript].
enum TextScript {
  latin,
  cyrillic,
  greek,
  arabic,
  hebrew,
  devanagari,
  han,
  hiragana,
  katakana,
  hangul,
  armenian,
  georgian,
  thai,
  other,
}

final List<(TextScript, RegExp)> _scriptPatterns = [
  (TextScript.latin, RegExp(r'\p{Script=Latin}', unicode: true)),
  (TextScript.cyrillic, RegExp(r'\p{Script=Cyrillic}', unicode: true)),
  (TextScript.greek, RegExp(r'\p{Script=Greek}', unicode: true)),
  (TextScript.arabic, RegExp(r'\p{Script=Arabic}', unicode: true)),
  (TextScript.hebrew, RegExp(r'\p{Script=Hebrew}', unicode: true)),
  (TextScript.devanagari, RegExp(r'\p{Script=Devanagari}', unicode: true)),
  (TextScript.han, RegExp(r'\p{Script=Han}', unicode: true)),
  (TextScript.hiragana, RegExp(r'\p{Script=Hiragana}', unicode: true)),
  (TextScript.katakana, RegExp(r'\p{Script=Katakana}', unicode: true)),
  (TextScript.hangul, RegExp(r'\p{Script=Hangul}', unicode: true)),
  (TextScript.armenian, RegExp(r'\p{Script=Armenian}', unicode: true)),
  (TextScript.georgian, RegExp(r'\p{Script=Georgian}', unicode: true)),
  (TextScript.thai, RegExp(r'\p{Script=Thai}', unicode: true)),
];

final RegExp _anyLetter = RegExp(r'\p{L}', unicode: true);
final RegExp _nonAsciiLower = RegExp('[^a-z]');

const Set<String> _silentFinalConsonants = {'t', 's', 'd', 'p', 'z'};

/// Detects the single writing system used by [token].
///
/// Returns `null` when [token] contains no letters or mixes letters from
/// multiple scripts.
TextScript? detectTextScript(String token) {
  TextScript? found;
  for (final (script, pattern) in _scriptPatterns) {
    if (pattern.hasMatch(token)) {
      if (found != null) return null;
      found = script;
    }
  }
  if (found != null) return found;
  return _anyLetter.hasMatch(token) ? TextScript.other : null;
}

/// Returns candidate `uccharan` language tags to try when phonemizing text
/// written in [script].
List<String> candidatePhonemizerLangs(TextScript script) => switch (script) {
  TextScript.latin => const ['en-us', 'fr', 'de', 'it', 'es'],
  TextScript.cyrillic => const ['ru', 'uk'],
  TextScript.greek => const ['el'],
  TextScript.arabic => const ['ar'],
  TextScript.hebrew => const ['he'],
  TextScript.devanagari => const ['hi'],
  TextScript.han => const ['cmn'],
  TextScript.hiragana || TextScript.katakana => const ['ja'],
  TextScript.hangul => const ['ko'],
  TextScript.georgian => const ['ka'],
  TextScript.thai => const ['th'],
  TextScript.armenian || TextScript.other => const [],
};

/// Transliterates [token] via `any_ascii` and keeps only lowercase ASCII
/// letters `a`–`z`.
String romanizeToAsciiLetters(String token) =>
    anyAscii(token).toLowerCase().replaceAll(_nonAsciiLower, '');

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

/// Maps an IPA string into the shared consonant-manner phonetic alphabet
/// (`P, T, K, F, S, X, M, N, L, R, H, A`).
String ipaPhoneticCode(String ipa) {
  final decomposed = unorm.nfd(ipa.toLowerCase());
  final out = StringBuffer();
  var last = '';

  void emit(String code) {
    if (code != last) {
      out.write(code);
      last = code;
    }
  }

  for (final rune in decomposed.runes) {
    final ch = String.fromCharCode(rune);
    if (rune == 0x0303) {
      emit('N');
      continue;
    }
    if (_ipaVowels.contains(ch)) {
      if (out.isEmpty) {
        emit('A');
      } else {
        last = '';
      }
      continue;
    }
    final mapped = switch (ch) {
      'p' || 'b' || 'ɓ' => 'P',
      't' || 'd' || 'ʈ' || 'ɖ' || 'ɗ' || 'θ' || 'ð' => 'T',
      'k' || 'g' || 'ɡ' || 'q' || 'ɢ' => 'K',
      'f' || 'v' || 'ʋ' || 'ɸ' || 'β' => 'F',
      's' || 'z' => 'S',
      'ʃ' || 'ʒ' || 'ʂ' || 'ʐ' || 'ɕ' || 'ʑ' => 'X',
      'm' || 'ɱ' => 'M',
      'n' || 'ɳ' || 'ɲ' || 'ŋ' || 'ɴ' => 'N',
      'l' || 'ɫ' || 'ɭ' || 'ʎ' || 'ʟ' => 'L',
      'r' || 'ɾ' || 'ɽ' || 'ɹ' || 'ɻ' || 'ʁ' || 'ʀ' => 'R',
      'x' || 'χ' || 'ɣ' || 'h' || 'ɦ' || 'ħ' || 'ʕ' => 'H',
      _ => '',
    };
    if (mapped.isNotEmpty) emit(mapped);
  }
  return out.toString();
}

/// Encodes a lowercase ASCII-romanized word into the shared consonant-manner
/// phonetic alphabet (`P, T, K, F, S, X, M, N, L, R, H, A`), including silent
/// final consonant stripping for words of length 4 or more.
Set<String> asciiPhoneticCodes(String ascii) {
  if (ascii.isEmpty) return const {};
  final codes = <String>{};
  final full = _encodeAscii(ascii);
  if (full.isNotEmpty) codes.add(full);

  if (ascii.length >= 4 &&
      _silentFinalConsonants.contains(ascii[ascii.length - 1])) {
    final trimmed = _encodeAscii(ascii.substring(0, ascii.length - 1));
    if (trimmed.length >= 3) codes.add(trimmed);
  }
  return codes;
}

String _encodeAscii(String ascii) {
  final out = StringBuffer();
  var last = '';

  void emit(String code) {
    if (code != last) {
      out.write(code);
      last = code;
    }
  }

  var i = 0;
  while (i < ascii.length) {
    if (i + 3 <= ascii.length && ascii.substring(i, i + 3) == 'sch') {
      emit('X');
      i += 3;
      continue;
    }
    if (i + 2 <= ascii.length) {
      final pair = ascii.substring(i, i + 2);
      final mapped = switch (pair) {
        'sh' || 'zh' => 'X',
        'ch' => i + 2 == ascii.length ? 'H' : 'X',
        'ph' => 'F',
        'th' => 'T',
        'kh' => 'H',
        'gn' => 'N',
        'qu' || 'ck' || 'cq' => 'K',
        'ts' || 'tz' => 'S',
        _ => null,
      };
      if (mapped != null) {
        emit(mapped);
        i += 2;
        continue;
      }
    }
    final ch = ascii[i];
    switch (ch) {
      case 'a':
      case 'e':
      case 'i':
      case 'o':
      case 'u':
      case 'y':
        if (out.isEmpty) {
          emit('A');
        } else {
          last = '';
        }
      case 'b':
      case 'p':
        emit('P');
      case 'd':
      case 't':
        emit('T');
      case 'g':
      case 'k':
      case 'q':
        emit('K');
      case 'c':
        final next = i + 1 < ascii.length ? ascii[i + 1] : '';
        emit(next == 'e' || next == 'i' || next == 'y' ? 'S' : 'K');
      case 'f':
      case 'v':
      case 'w':
        emit('F');
      case 's':
      case 'z':
        emit('S');
      case 'j':
        emit('X');
      case 'm':
        emit('M');
      case 'n':
        emit('N');
      case 'l':
        emit('L');
      case 'r':
        emit('R');
      case 'h':
        if (i == 0) emit('H');
      case 'x':
        final silent = i == ascii.length - 1 && i > 0 && ascii[i - 1] == 'u';
        if (!silent) {
          emit('K');
          emit('S');
        }
    }
    i++;
  }
  return out.toString();
}

/// Generates cross-script phonetic comparison codes for [text] using
/// `any_ascii` fallback plus optional [phonemizer] IPA encodings.
Set<String> crossScriptPhoneticCodes(
  String text, {
  TextScript? script,
  Phonemizer? phonemizer,
}) {
  final ascii = romanizeToAsciiLetters(text);
  if (ascii.isEmpty) return const {};
  final codes = <String>{...asciiPhoneticCodes(ascii)};

  if (phonemizer != null && phonemizer.isAvailable) {
    final resolvedScript = script ?? detectTextScript(text);
    if (resolvedScript != null) {
      for (final lang in candidatePhonemizerLangs(resolvedScript)) {
        final ipa = phonemizer.phonemize(text, lang);
        if (ipa == null || ipa.isEmpty) continue;
        final code = ipaPhoneticCode(ipa);
        if (code.length >= 2) codes.add(code);
      }
    }
  }
  return codes;
}

/// Compares two already-romanized ASCII strings and their phonetic code sets.
///
/// Exact romanized equality matches short cross-script tokens accurately
/// (e.g. `o` ↔ `о`, `de` ↔ `де`), while phonetic overlap requires both tokens
/// to be at least 3 ASCII letters long and share a code of length >= 2.
bool matchesCrossScriptAscii(
  String expAscii,
  Set<String> expCodes,
  String hypAscii,
  Set<String> hypCodes,
) {
  if (expAscii.isEmpty || hypAscii.isEmpty) return false;
  if (expAscii == hypAscii) return true;
  if (expAscii.length < 3 || hypAscii.length < 3) return false;
  for (final code in expCodes) {
    if (code.length >= 2 && hypCodes.contains(code)) return true;
  }
  return false;
}

/// Returns `true` when [expected] and [hypothesis] belong to distinct single
/// Unicode scripts and match either by romanization or phonetic codes.
bool matchesCrossScript(
  String expected,
  String hypothesis, {
  Phonemizer? phonemizer,
}) {
  final expScript = detectTextScript(expected);
  if (expScript == null) return false;
  final hypScript = detectTextScript(hypothesis);
  if (hypScript == null || expScript == hypScript) return false;
  final expAscii = romanizeToAsciiLetters(expected);
  final hypAscii = romanizeToAsciiLetters(hypothesis);
  if (expAscii.isEmpty || hypAscii.isEmpty) return false;
  if (expAscii == hypAscii) return true;
  if (expAscii.length < 3 || hypAscii.length < 3) return false;
  return matchesCrossScriptAscii(
    expAscii,
    crossScriptPhoneticCodes(
      expected,
      script: expScript,
      phonemizer: phonemizer,
    ),
    hypAscii,
    crossScriptPhoneticCodes(
      hypothesis,
      script: hypScript,
      phonemizer: phonemizer,
    ),
  );
}
