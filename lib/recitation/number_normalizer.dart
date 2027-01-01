/// Language-agnostic spoken-number normalization powered by Unicode CLDR RBNF
/// data in `assets/rbnf/`.
///
/// Expands digit expressions (integers, grouped thousands, and attached or
/// separated short suffixes such as `21st` or `21-го`) into normalized word
/// variants using the active language's CLDR `SpelloutRules`, matching in
/// either direction during recitation alignment without modifying
/// `NormalizedText` token boundaries or hardcoding per-language rules.
library;

import 'dart:async';
import 'dart:convert';

import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/rbnf_asset_loader_stub.dart'
    if (dart.library.ui) 'package:mneme/recitation/rbnf_asset_loader_flutter.dart';
import 'package:mneme/recitation/rbnf_engine.dart';

/// Maximum token span length allowed for a single numeric match in the DP.
const int maxNumberSpan = 12;

/// Largest integer accepted for digit-expression parsing (12 digits).
const int maxNumericValue = 999999999999;

const int _maxGroupTokens = 4;
const int _maxCachedValuesPerLanguage = 512;
const String _rbnfIndexAsset = 'assets/rbnf/index.json';

/// Loads a text asset at [assetPath].
typedef RbnfAssetLoader = Future<String> Function(String assetPath);

/// Interface for lazy-loaded, language-agnostic CLDR RBNF number expansion.
abstract interface class NumberNormalizer {
  /// Whether [language] (or its resolved alias) has RBNF rules loaded.
  bool isLoaded(String language);

  /// Loads RBNF rules for [language] if available. Never throws on missing
  /// or unsupported language tags.
  Future<void> preload(String language);

  /// Returns loaded CLDR language codes to use for [language] and [tokens].
  List<String> loadedLanguagesFor({
    String? language,
    Iterable<String> tokens = const [],
  });

  /// Returns CLDR language codes worth preloading for [language] and [tokens].
  List<String> languagesToPreload({
    required Iterable<String> tokens,
    String? language,
  });

  /// Returns unique normalized token sequences spelling out [value] across
  /// [languages], including leading-one-dropped forms when a multi-token
  /// variant begins with a language's word for `1`.
  List<List<String>> spelloutVariants(
    int value, {
    required List<String> languages,
  });
}

/// Returns candidate CLDR RBNF language codes for [script] when no explicit
/// language is provided or when a token is written in another script.
List<String> candidateNumberLangs(TextScript script) => switch (script) {
  TextScript.latin => const ['en', 'fr', 'de', 'es', 'it'],
  TextScript.cyrillic => const ['ru', 'uk'],
  TextScript.greek => const ['el'],
  TextScript.arabic => const ['ar'],
  TextScript.hebrew => const ['he'],
  TextScript.devanagari => const ['hi'],
  TextScript.han => const ['zh'],
  TextScript.hiragana || TextScript.katakana => const ['ja'],
  TextScript.hangul => const ['ko'],
  TextScript.armenian => const ['hy'],
  TextScript.georgian => const ['ka'],
  TextScript.thai => const ['th'],
  TextScript.other => const [],
};

class _LoadedLanguage {
  _LoadedLanguage(this.group, this.oneWords);

  final RbnfRuleSetGroup group;
  final Set<String> oneWords;
  final Map<int, List<List<String>>> variantCache = <int, List<List<String>>>{};
}

/// Default [NumberNormalizer] backed by generated `assets/rbnf/*.json` files.
class CldrNumberNormalizer implements NumberNormalizer {
  CldrNumberNormalizer({
    RbnfAssetLoader? loadAsset,
    Map<String, RbnfRuleSetGroup>? initialRuleSets,
    Map<String, String>? aliases,
  }) : _loadAsset = loadAsset ?? defaultRbnfAssetLoader {
    if (aliases != null) {
      for (final entry in aliases.entries) {
        _aliases[_normalizeTag(entry.key)] = _normalizeTag(entry.value);
      }
    }
    if (initialRuleSets != null) {
      for (final entry in initialRuleSets.entries) {
        final code = _normalizeTag(entry.key);
        _loaded[code] = _buildLoaded(entry.value);
      }
    }
  }

  final RbnfAssetLoader _loadAsset;
  final Map<String, _LoadedLanguage> _loaded = <String, _LoadedLanguage>{};
  final Map<String, Future<void>> _inFlight = <String, Future<void>>{};
  final Set<String> _unavailable = <String>{};
  final Set<String> _availableLanguages = <String>{};
  final Map<String, String> _aliases = <String, String>{};
  bool _indexLoaded = false;
  Future<void>? _indexInFlight;

  static _LoadedLanguage _buildLoaded(RbnfRuleSetGroup group) {
    final oneWords = <String>{};
    for (final raw in group.spellOutCardinals(1)) {
      final tokens = normalizeRecitationText(raw).tokens;
      if (tokens.length == 1) oneWords.add(tokens.first.key);
    }
    return _LoadedLanguage(group, oneWords);
  }

  static String _normalizeTag(String tag) =>
      tag.trim().toLowerCase().replaceAll('-', '_');

  String _resolveTag(String language) {
    final normalized = _normalizeTag(language);
    if (normalized.isEmpty) return '';
    final aliased = _aliases[normalized];
    if (aliased != null) return aliased;
    if (_loaded.containsKey(normalized) ||
        _availableLanguages.contains(normalized)) {
      return normalized;
    }
    final sep = normalized.indexOf('_');
    if (sep > 0) {
      final base = normalized.substring(0, sep);
      return _aliases[base] ?? base;
    }
    return normalized;
  }

  Future<void> _ensureIndex() {
    if (_indexLoaded) return Future<void>.value();
    return _indexInFlight ??= _loadIndex();
  }

  Future<void> _loadIndex() async {
    try {
      final raw = await _loadAsset(_rbnfIndexAsset);
      final json = jsonDecode(raw) as Map<String, Object?>;
      for (final lang in json['languages']! as List<Object?>) {
        _availableLanguages.add(_normalizeTag(lang! as String));
      }
      final rawAliases = json['aliases']! as Map<String, Object?>;
      for (final entry in rawAliases.entries) {
        _aliases[_normalizeTag(entry.key)] = _normalizeTag(
          entry.value! as String,
        );
      }
    } on Object {
      // Missing index leaves only explicitly injected initialRuleSets usable.
    } finally {
      _indexLoaded = true;
      _indexInFlight = null;
    }
  }

  @override
  bool isLoaded(String language) {
    final code = _resolveTag(language);
    return code.isNotEmpty && _loaded.containsKey(code);
  }

  @override
  Future<void> preload(String language) async {
    final normalized = _normalizeTag(language);
    if (normalized.isEmpty) return;
    await _ensureIndex();
    final code = _resolveTag(normalized);
    if (code.isEmpty || _loaded.containsKey(code)) return;
    if (_unavailable.contains(code)) return;
    if (_availableLanguages.isNotEmpty && !_availableLanguages.contains(code)) {
      _unavailable.add(code);
      return;
    }
    final pending = _inFlight.putIfAbsent(code, () => _loadLanguage(code));
    await pending;
  }

  Future<void> _loadLanguage(String code) async {
    try {
      final raw = await _loadAsset('assets/rbnf/$code.json');
      final group = RbnfRuleSetGroup.fromJsonString(raw);
      _loaded[code] = _buildLoaded(group);
    } on Object {
      _unavailable.add(code);
    } finally {
      unawaited(_inFlight.remove(code));
    }
  }

  List<String> _candidateCodes({
    required String? language,
    required Iterable<String> tokens,
    required bool loadedOnly,
  }) {
    final result = <String>[];
    final seen = <String>{};

    void addCode(String raw) {
      final code = _resolveTag(raw);
      if (code.isEmpty || !seen.add(code)) return;
      if (!loadedOnly || _loaded.containsKey(code)) result.add(code);
    }

    if (language != null && language.trim().isNotEmpty) {
      final resolved = _resolveTag(language);
      final isSupported =
          loadedOnly ||
          !_indexLoaded ||
          _availableLanguages.isEmpty ||
          _availableLanguages.contains(resolved);
      if (isSupported) {
        addCode(language);
      }
    }
    if (result.isEmpty) {
      for (final token in tokens) {
        final script = detectTextScript(token);
        if (script == null) continue;
        candidateNumberLangs(script).forEach(addCode);
      }
    }
    return result;
  }

  @override
  List<String> loadedLanguagesFor({
    String? language,
    Iterable<String> tokens = const [],
  }) => _candidateCodes(language: language, tokens: tokens, loadedOnly: true);

  @override
  List<String> languagesToPreload({
    required Iterable<String> tokens,
    String? language,
  }) => _candidateCodes(language: language, tokens: tokens, loadedOnly: false);

  @override
  List<List<String>> spelloutVariants(
    int value, {
    required List<String> languages,
  }) {
    if (languages.isEmpty) return const [];
    final seen = <String>{};
    final out = <List<String>>[];
    for (final rawLang in languages) {
      final loaded = _loaded[_resolveTag(rawLang)];
      if (loaded == null) continue;
      var cached = loaded.variantCache[value];
      if (cached == null) {
        if (loaded.variantCache.length >= _maxCachedValuesPerLanguage) {
          loaded.variantCache.remove(loaded.variantCache.keys.first);
        }
        cached = _expandForLanguage(loaded, value);
        loaded.variantCache[value] = cached;
      }
      for (final variant in cached) {
        if (seen.add(variant.join(' '))) out.add(variant);
      }
    }
    return out;
  }

  static List<List<String>> _expandForLanguage(
    _LoadedLanguage loaded,
    int value,
  ) {
    final seen = <String>{};
    final variants = <List<String>>[];

    void addVariant(List<String> keys) {
      if (keys.isEmpty || keys.length > maxNumberSpan) return;
      if (seen.add(keys.join(' '))) variants.add(keys);
    }

    for (final raw in loaded.group.spellOutAll(value)) {
      final tokens = normalizeRecitationText(raw).tokens;
      final keys = [for (final token in tokens) token.key];
      addVariant(keys);
      if (keys.length >= 2 && loaded.oneWords.contains(keys.first)) {
        addVariant(keys.sublist(1));
      }
    }
    return variants;
  }
}

/// A digit-bearing token span parsed from normalized tokens.
class DigitSpan {
  const DigitSpan({
    required this.start,
    required this.length,
    required this.value,
    this.suffix,
  });

  final int start;
  final int length;
  final int value;
  final String? suffix;

  int get end => start + length;
}

/// A matched `(expLen, hypLen)` token span pair for the recitation DP.
typedef NumericMatch = ({int expLen, int hypLen});

final RegExp _pureDigits = RegExp(r'^\d{1,12}$');
final RegExp _shortDigits = RegExp(r'^\d{1,3}$');
final RegExp _threeDigits = RegExp(r'^\d{3}$');
final RegExp _attachedSuffix = RegExp(
  r'^(\d{1,12})(\p{L}{1,4})$',
  unicode: true,
);
final RegExp _shortLetters = RegExp(r'^\p{L}{1,4}$', unicode: true);

/// Fast check for whether any token starts with an ASCII digit (`0`–`9`).
bool hasDigitStartingToken(List<String> tokens) {
  for (final token in tokens) {
    if (token.isNotEmpty) {
      final unit = token.codeUnitAt(0);
      if (unit >= 0x30 && unit <= 0x39) return true;
    }
  }
  return false;
}

/// Extracts digit expressions from [tokens]: pure integers, grouped thousands
/// (`1 000`), attached short suffixes (`21st`), and separated short suffixes
/// (`21` + `го`).
List<DigitSpan> extractDigitSpans(List<String> tokens) {
  final spans = <DigitSpan>[];
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    if (token.isEmpty) continue;
    final unit = token.codeUnitAt(0);
    if (unit < 0x30 || unit > 0x39) continue;

    if (_pureDigits.hasMatch(token)) {
      final value = int.parse(token);
      spans.add(DigitSpan(start: i, length: 1, value: value));
      if (i + 1 < tokens.length && _shortLetters.hasMatch(tokens[i + 1])) {
        spans.add(
          DigitSpan(start: i, length: 2, value: value, suffix: tokens[i + 1]),
        );
      }
      if (_shortDigits.hasMatch(token)) {
        final buf = StringBuffer(token);
        var groupLen = 1;
        while (groupLen < _maxGroupTokens &&
            i + groupLen < tokens.length &&
            _threeDigits.hasMatch(tokens[i + groupLen])) {
          buf.write(tokens[i + groupLen]);
          groupLen++;
          final groupedValue = int.parse(buf.toString());
          spans.add(
            DigitSpan(start: i, length: groupLen, value: groupedValue),
          );
          if (i + groupLen < tokens.length &&
              _shortLetters.hasMatch(tokens[i + groupLen])) {
            spans.add(
              DigitSpan(
                start: i,
                length: groupLen + 1,
                value: groupedValue,
                suffix: tokens[i + groupLen],
              ),
            );
          }
        }
      }
      continue;
    }

    final attached = _attachedSuffix.firstMatch(token);
    if (attached != null) {
      spans.add(
        DigitSpan(
          start: i,
          length: 1,
          value: int.parse(attached.group(1)!),
          suffix: attached.group(2),
        ),
      );
    }
  }
  return spans;
}

/// Precomputes numeric span matches indexed by `(expectedEnd, hypothesisEnd)`.
///
/// Returns `null` when neither side contains a digit-starting token or no
/// numeric matches exist.
List<Map<int, List<NumericMatch>>?>? buildNumericMatchTable({
  required List<String> expectedKeys,
  required List<String> hypothesisKeys,
  required NumberNormalizer normalizer,
  String? language,
}) {
  if (!hasDigitStartingToken(expectedKeys) &&
      !hasDigitStartingToken(hypothesisKeys)) {
    return null;
  }

  final expDigits = extractDigitSpans(expectedKeys);
  final hypDigits = extractDigitSpans(hypothesisKeys);
  if (expDigits.isEmpty && hypDigits.isEmpty) return null;

  final table = List<Map<int, List<NumericMatch>>?>.filled(
    expectedKeys.length + 1,
    null,
  );
  var found = false;

  void addMatch(int expEnd, int hypEnd, int expLen, int hypLen) {
    final row = table[expEnd] ??= <int, List<NumericMatch>>{};
    final list = row[hypEnd] ??= <NumericMatch>[];
    final pair = (expLen: expLen, hypLen: hypLen);
    if (!list.contains(pair)) {
      list.add(pair);
      found = true;
    }
  }

  // Digit-vs-digit matches (e.g. `1 000` <-> `1000`, `01` <-> `1`).
  for (final expSpan in expDigits) {
    for (final hypSpan in hypDigits) {
      if (expSpan.value == hypSpan.value &&
          expSpan.suffix == hypSpan.suffix &&
          (expSpan.length > 1 ||
              hypSpan.length > 1 ||
              expectedKeys[expSpan.start] != hypothesisKeys[hypSpan.start])) {
        addMatch(expSpan.end, hypSpan.end, expSpan.length, hypSpan.length);
      }
    }
  }

  void matchSide({
    required List<DigitSpan> digits,
    required List<String> sourceTokens,
    required List<String> oppositeTokens,
    required bool digitsAreExpected,
  }) {
    if (digits.isEmpty || oppositeTokens.isEmpty) return;
    final langs = normalizer.loadedLanguagesFor(
      language: language,
      tokens: oppositeTokens,
    );
    if (langs.isEmpty) return;

    final oppositeSet = oppositeTokens.toSet();
    final firstTokenIndex = <String, List<int>>{};
    for (var k = 0; k < oppositeTokens.length; k++) {
      firstTokenIndex.putIfAbsent(oppositeTokens[k], () => <int>[]).add(k);
    }

    for (final span in digits) {
      final variants = normalizer.spelloutVariants(
        span.value,
        languages: langs,
      );
      if (variants.isEmpty) continue;

      final suffix = span.suffix;
      if (suffix == null && span.end < sourceTokens.length) {
        final next = sourceTokens[span.end];
        if (_shortLetters.hasMatch(next) &&
            !oppositeSet.contains(next) &&
            variants.any(
              (v) => v.last.length > next.length && v.last.endsWith(next),
            )) {
          // Suppress bare digit match when the following short token looks
          // like a detached inflection/ordinal suffix absent from the other
          // side (so `21-го` cannot match `двадцать один` + insert `го`).
          continue;
        }
      }

      for (final variant in variants) {
        if (suffix != null &&
            !(variant.last.length > suffix.length &&
                variant.last.endsWith(suffix))) {
          continue;
        }
        final starts = firstTokenIndex[variant.first];
        if (starts == null) continue;
        for (final oppStart in starts) {
          final oppEnd = oppStart + variant.length;
          if (oppEnd > oppositeTokens.length) continue;
          var ok = true;
          for (var offset = 1; offset < variant.length; offset++) {
            if (oppositeTokens[oppStart + offset] != variant[offset]) {
              ok = false;
              break;
            }
          }
          if (!ok) continue;
          if (digitsAreExpected) {
            addMatch(span.end, oppEnd, span.length, variant.length);
          } else {
            addMatch(oppEnd, span.end, variant.length, span.length);
          }
        }
      }
    }
  }

  matchSide(
    digits: hypDigits,
    sourceTokens: hypothesisKeys,
    oppositeTokens: expectedKeys,
    digitsAreExpected: false,
  );
  matchSide(
    digits: expDigits,
    sourceTokens: expectedKeys,
    oppositeTokens: hypothesisKeys,
    digitsAreExpected: true,
  );

  return found ? table : null;
}
