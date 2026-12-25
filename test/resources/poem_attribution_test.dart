import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/poem_attribution.dart';

void main() {
  group('poemAttributionFromKey', () {
    test('returns PoeTree source with Zenodo DOI URL for poetree keys', () {
      final result = poemAttributionFromKey('poetree:en:123');
      expect(result, isNotNull);
      expect(result!.kind, PoemSourceKind.poeTree);
      expect(result.sourceUrl, poeTreeDatasetUrl);
    });

    test('returns Russian Wikisource with curid URL for ws-<id> keys', () {
      final result = poemAttributionFromKey('wikisource:ru:ws-45678');
      expect(result, isNotNull);
      expect(result!.kind, PoemSourceKind.russianWikisource);
      expect(result.sourceUrl, 'https://ru.wikisource.org/?curid=45678');
    });

    test('returns Russian Wikisource without URL for non-numeric id', () {
      final result = poemAttributionFromKey('wikisource:ru:custom-id');
      expect(result, isNotNull);
      expect(result!.kind, PoemSourceKind.russianWikisource);
      expect(result.sourceUrl, isNull);
    });

    test('returns English Wikisource with curid URL for ws-<id> keys', () {
      final result = poemAttributionFromKey('wikisource:en:ws-608877');
      expect(result, isNotNull);
      expect(result!.kind, PoemSourceKind.englishWikisource);
      expect(result.sourceUrl, 'https://en.wikisource.org/?curid=608877');
    });

    test('returns English Wikisource without URL for non-numeric id', () {
      final result = poemAttributionFromKey('wikisource:en:custom-id');
      expect(result, isNotNull);
      expect(result!.kind, PoemSourceKind.englishWikisource);
      expect(result.sourceUrl, isNull);
    });

    test('returns null for user-imported and unrecognized keys', () {
      expect(poemAttributionFromKey('user:abcdef0123456789'), isNull);
      expect(poemAttributionFromKey(''), isNull);
      expect(poemAttributionFromKey('unknown:1'), isNull);
    });
  });
}
