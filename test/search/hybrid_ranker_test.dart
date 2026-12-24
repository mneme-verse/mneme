import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/hybrid_ranker.dart';

void main() {
  group('fuseRrf', () {
    test('boosts poems present in both lexical and semantic results', () {
      final fused = fuseRrf(
        lexicalKeys: ['only-lex', 'both'],
        semanticKeys: ['only-sem', 'both'],
        limit: 3,
      );
      expect(fused.first.poemKey, 'both');
      expect(fused.first.source, SearchMatchSource.hybrid);
      expect(
        fused.map((e) => e.source).toList(),
        [
          SearchMatchSource.hybrid,
          SearchMatchSource.lexical,
          SearchMatchSource.semantic,
        ],
      );
    });

    test('deduplicates repeated keys keeping their best rank', () {
      final fused = fuseRrf(
        lexicalKeys: ['a', 'a', 'b'],
        semanticKeys: ['b', 'b'],
      );
      expect(fused.length, 2);
      expect(fused.map((e) => e.poemKey).toSet(), {'a', 'b'});
      expect(fused.first.poemKey, 'b');
      expect(fused.first.source, SearchMatchSource.hybrid);
    });

    test('respects weights and limit', () {
      final fused = fuseRrf(
        lexicalKeys: ['lex'],
        semanticKeys: ['sem'],
        lexicalWeight: 0.5,
        semanticWeight: 2,
        limit: 1,
      );
      expect(fused.length, 1);
      expect(fused.single.poemKey, 'sem');
    });
  });
}
