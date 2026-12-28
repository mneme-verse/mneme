import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/poem_length.dart';

void main() {
  group('countPoemLength', () {
    test('returns 0 for empty or whitespace-only bodies', () {
      expect(countPoemLength(''), 0);
      expect(countPoemLength('   \n\t\n  '), 0);
    });

    test('counts non-empty trimmed lines ignoring blank separators', () {
      expect(countPoemLength('Line 1\n\n  Line 2  \n\nLine 3\n'), 3);
    });
  });

  group('resolvePoemLineCount', () {
    test('prefers positive storedLineCount even when undownloaded', () {
      expect(
        resolvePoemLineCount(
          body: '',
          storedLineCount: 12,
          bodyDownloaded: false,
        ),
        12,
      );
      expect(
        resolvePoemLineCount(
          body: 'One\nTwo',
          storedLineCount: 12,
        ),
        12,
      );
    });

    test('returns 0 when undownloaded and storedLineCount is null or zero', () {
      expect(
        resolvePoemLineCount(
          body: 'One\nTwo',
          bodyDownloaded: false,
        ),
        0,
      );
      expect(
        resolvePoemLineCount(
          body: 'One\nTwo',
          storedLineCount: 0,
          bodyDownloaded: false,
        ),
        0,
      );
    });

    test('falls back to countPoemLength when downloaded and missing count', () {
      expect(
        resolvePoemLineCount(
          body: 'One\n\nTwo\nThree',
        ),
        3,
      );
      expect(
        resolvePoemLineCount(
          body: 'One\n\nTwo\nThree',
          storedLineCount: 0,
        ),
        3,
      );
    });
  });
}
