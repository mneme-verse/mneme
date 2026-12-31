import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/number_normalizer.dart';
import 'package:mneme/recitation/rbnf_engine.dart';

Future<String> _loadFromDisk(String assetPath) =>
    File(assetPath).readAsString();

void main() {
  group('CldrNumberNormalizer', () {
    test('loads index, resolves BCP-47 tags and aliases, and caches', () async {
      var loads = 0;
      final normalizer = CldrNumberNormalizer(
        loadAsset: (path) async {
          loads++;
          return _loadFromDisk(path);
        },
        aliases: const {'custom_ru': 'ru'},
      );

      expect(normalizer.isLoaded(''), isFalse);
      expect(normalizer.isLoaded('ru'), isFalse);
      await normalizer.preload('');

      // Concurrent preload deduplicates index and language fetches.
      await Future.wait([
        normalizer.preload('ru-RU'),
        normalizer.preload('custom_ru'),
      ]);
      expect(normalizer.isLoaded('ru'), isTrue);
      expect(normalizer.isLoaded('ru-RU'), isTrue);
      expect(normalizer.isLoaded('custom_ru'), isTrue);
      expect(loads, 2); // index.json + ru.json

      // Second preload is a no-op.
      await normalizer.preload('ru');
      expect(loads, 2);

      // Alias from index.json (`nb` -> `no`).
      await normalizer.preload('nb');
      expect(normalizer.isLoaded('nb'), isTrue);
      expect(normalizer.isLoaded('no'), isTrue);

      // Unsupported language fails silently and is remembered.
      await normalizer.preload('zz_UNKNOWN');
      await normalizer.preload('zz');
      expect(normalizer.isLoaded('zz'), isFalse);

      // Repeated lookups hit cache and respect cache eviction limit.
      final first = normalizer.spelloutVariants(21, languages: const ['ru']);
      final second = normalizer.spelloutVariants(21, languages: const ['ru']);
      expect(first, second);
      expect(first, contains(equals(['двадцать', 'первого'])));
      expect(
        normalizer.spelloutVariants(1000, languages: const ['ru']),
        containsAll([
          equals(['одна', 'тысяча']),
          equals(['тысяча']),
          equals(['тысячного']),
        ]),
      );

      for (var n = 0; n < 520; n++) {
        normalizer.spelloutVariants(n, languages: const ['ru']);
      }
      expect(normalizer.spelloutVariants(1, languages: const []), isEmpty);
      expect(
        normalizer.spelloutVariants(1, languages: const ['missing']),
        isEmpty,
      );
    });

    test(
      'handles missing index and broken language asset gracefully',
      () async {
        final brokenIndex = CldrNumberNormalizer(
          loadAsset: (_) async => throw Exception('missing'),
        );
        await brokenIndex.preload('ru');
        expect(brokenIndex.isLoaded('ru'), isFalse);
        // Repeat call hits _unavailable fast path.
        await brokenIndex.preload('ru');
        expect(brokenIndex.isLoaded('ru'), isFalse);
      },
    );

    test('resolves explicit language and script fallbacks', () async {
      final normalizer = CldrNumberNormalizer(loadAsset: _loadFromDisk);
      await normalizer.preload('ru');
      await normalizer.preload('en');

      expect(
        normalizer.loadedLanguagesFor(language: 'ru-RU'),
        ['ru'],
      );
      expect(
        normalizer.loadedLanguagesFor(tokens: const ['twenty', 'one', '123']),
        ['en'],
      );
      expect(
        normalizer.loadedLanguagesFor(tokens: const ['двадцать', 'один']),
        ['ru'],
      );
      expect(
        normalizer.languagesToPreload(tokens: const ['bonjour']),
        containsAll(['en', 'fr', 'de', 'es', 'it']),
      );
      expect(
        normalizer.languagesToPreload(
          language: 'de',
          tokens: const ['zwanzig'],
        ),
        ['de'],
      );
    });

    test('supports candidateNumberLangs for all TextScript values', () {
      expect(candidateNumberLangs(TextScript.greek), ['el']);
      expect(candidateNumberLangs(TextScript.arabic), ['ar']);
      expect(candidateNumberLangs(TextScript.hebrew), ['he']);
      expect(candidateNumberLangs(TextScript.devanagari), ['hi']);
      expect(candidateNumberLangs(TextScript.han), ['zh']);
      expect(candidateNumberLangs(TextScript.hiragana), ['ja']);
      expect(candidateNumberLangs(TextScript.katakana), ['ja']);
      expect(candidateNumberLangs(TextScript.hangul), ['ko']);
      expect(candidateNumberLangs(TextScript.armenian), ['hy']);
      expect(candidateNumberLangs(TextScript.georgian), ['ka']);
      expect(candidateNumberLangs(TextScript.thai), ['th']);
      expect(candidateNumberLangs(TextScript.other), isEmpty);
    });
  });

  group('extractDigitSpans & buildNumericMatchTable', () {
    test('extracts pure integers, grouped thousands, and suffixes', () {
      final spans = extractDigitSpans(
        const ['', 'abc', '21', 'го', '1', '000', 'х', '21st', 'слово42'],
      );
      expect(
        spans.map((s) => (s.start, s.length, s.value, s.suffix)),
        containsAll([
          (2, 1, 21, null),
          (2, 2, 21, 'го'),
          (4, 1, 1, null),
          (4, 2, 1000, null),
          (4, 3, 1000, 'х'),
          (5, 1, 0, null),
          (5, 2, 0, 'х'),
          (7, 1, 21, 'st'),
        ]),
      );
    });

    test('buildNumericMatchTable handles fast paths and matches', () async {
      final normalizer = CldrNumberNormalizer(loadAsset: _loadFromDisk);
      await normalizer.preload('ru');
      await normalizer.preload('en');

      expect(
        buildNumericMatchTable(
          expectedKeys: const ['hello', 'world'],
          hypothesisKeys: const ['hello', 'world'],
          normalizer: normalizer,
        ),
        isNull,
      );
      expect(
        buildNumericMatchTable(
          expectedKeys: const ['hello'],
          hypothesisKeys: const ['9999999999999'],
          normalizer: normalizer,
        ),
        isNull,
      );
      expect(
        buildNumericMatchTable(
          expectedKeys: const ['двадцать', 'один'],
          hypothesisKeys: const ['21', 'го'],
          normalizer: normalizer,
          language: 'ru',
        ),
        isNull,
      );
      expect(
        buildNumericMatchTable(
          expectedKeys: const ['1', '000'],
          hypothesisKeys: const ['1000'],
          normalizer: normalizer,
        ),
        isNotNull,
      );
      expect(
        buildNumericMatchTable(
          expectedKeys: const ['01'],
          hypothesisKeys: const ['1'],
          normalizer: normalizer,
        ),
        isNotNull,
      );
      expect(
        normalizer.languagesToPreload(
          language: 'zz',
          tokens: const ['двадцать', 'один'],
        ),
        contains('ru'),
      );
    });

    test('supports initialRuleSets without loading index', () {
      final normalizer = CldrNumberNormalizer(
        loadAsset: (_) async => throw Exception('unexpected'),
        initialRuleSets: {
          'ru': RbnfRuleSetGroup.fromJsonString(
            File('assets/rbnf/ru.json').readAsStringSync(),
          ),
        },
      );
      expect(normalizer.isLoaded('ru'), isTrue);
      expect(
        normalizer.spelloutVariants(5, languages: const ['ru']),
        isNotEmpty,
      );
    });
  });
}
