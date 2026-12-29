import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/passage_builder.dart';

void main() {
  test(
    'buildPassagesForPoem returns empty list for empty or punctuation body',
    () {
      expect(buildPassagesForPoem(poemKey: 'en:1', body: ''), isEmpty);
      expect(
        buildPassagesForPoem(poemKey: 'en:1', body: '  ... — !!  '),
        isEmpty,
      );
    },
  );

  test(
    'buildPassagesForPoem creates one window when tokens fit within window',
    () {
      final passages = buildPassagesForPoem(
        poemKey: 'en:1',
        body: 'Waves roll across the deep blue sea',
      );
      expect(passages, hasLength(1));
      expect(passages.single.poemKey, 'en:1');
      expect(passages.single.startToken, 0);
      expect(passages.single.endToken, 7);
      expect(passages.single.searchText, 'waves roll across the deep blue sea');
    },
  );

  test('buildPassagesForPoem splits long poem into overlapping windows', () {
    final words = [for (var i = 1; i <= 40; i++) 'w$i'];
    final passages = buildPassagesForPoem(
      poemKey: 'en:2',
      body: words.join(' '),
    );
    expect(passages, hasLength(2));
    expect(passages[0].startToken, 0);
    expect(passages[0].endToken, passageWindowTokens);
    expect(
      passages[0].searchText,
      words.sublist(0, passageWindowTokens).join(' '),
    );
    expect(passages[1].startToken, passageStrideTokens);
    expect(passages[1].endToken, 40);
    expect(
      passages[1].searchText,
      words.sublist(passageStrideTokens, 40).join(' '),
    );
  });

  test('buildPassagesForPoems processes a batch of poems in order', () {
    final passages = buildPassagesForPoems(const [
      (poemKey: 'ru:1', body: 'Белая берёза'),
      (poemKey: 'ru:2', body: ''),
      (poemKey: 'ru:3', body: 'Под моим окном'),
    ]);
    expect(passages, hasLength(2));
    expect(passages[0].poemKey, 'ru:1');
    expect(passages[1].poemKey, 'ru:3');
  });
}
