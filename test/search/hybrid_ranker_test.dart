import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/search/hybrid_ranker.dart';
import 'package:mneme/search/search_confidence.dart';
import 'package:mneme/search/vector_index.dart';

Poem _poem({
  required String key,
  required String title,
  String authorNames = 'Author',
  String body = '',
  String? altTitles,
  String? firstLine,
  int? popularity,
  bool bodyDownloaded = true,
}) {
  return Poem(
    id: key.hashCode,
    title: title,
    authorNames: authorNames,
    body: body,
    altTitles: altTitles,
    firstLine: firstLine,
    poemKey: key,
    language: 'ru',
    contentHash: '0' * 64,
    bodyDownloaded: bodyDownloaded,
    popularity: popularity,
  );
}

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
      expect(fused.map((e) => e.source).toList(), [
        SearchMatchSource.hybrid,
        SearchMatchSource.lexical,
        SearchMatchSource.semantic,
      ]);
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

  group('isSemanticQueryEligible', () {
    test('requires at least 3 normalized characters', () {
      expect(isSemanticQueryEligible(''), isFalse);
      expect(isSemanticQueryEligible('а'), isFalse);
      expect(isSemanticQueryEligible('он'), isFalse);
      expect(isSemanticQueryEligible('я!'), isFalse);
      expect(isSemanticQueryEligible(' ё '), isFalse);
      expect(isSemanticQueryEligible('сон'), isTrue);
      expect(isSemanticQueryEligible('парус'), isTrue);
      expect(isSemanticQueryEligible('я и'), isTrue);
    });
  });

  group('filterSemanticHits', () {
    test('applies absolute threshold and relative drop from top', () {
      final kept = filterSemanticHits(const [
        VectorSearchHit(poemKey: 'a', score: 0.88),
        VectorSearchHit(poemKey: 'b', score: 0.76),
        VectorSearchHit(poemKey: 'c', score: 0.75),
        VectorSearchHit(poemKey: 'd', score: 0.57),
      ]);
      expect(kept.map((h) => h.poemKey).toList(), ['a', 'b']);
    });

    test('uses absolute floor when top is close to minScore', () {
      final kept = filterSemanticHits(const [
        VectorSearchHit(poemKey: 'a', score: 0.65),
        VectorSearchHit(poemKey: 'b', score: 0.58),
        VectorSearchHit(poemKey: 'c', score: 0.57),
      ]);
      expect(kept.map((h) => h.poemKey).toList(), ['a', 'b']);
    });

    test('returns empty when top hit is below minScore', () {
      expect(
        filterSemanticHits(const [
          VectorSearchHit(poemKey: 'a', score: 0.57),
          VectorSearchHit(poemKey: 'b', score: 0.40),
        ]),
        isEmpty,
      );
    });

    test('deduplicates keeping highest finite score', () {
      final kept = filterSemanticHits(const [
        VectorSearchHit(poemKey: 'dup', score: 0.62),
        VectorSearchHit(poemKey: 'dup', score: 0.80),
        VectorSearchHit(poemKey: 'nan', score: double.nan),
        VectorSearchHit(poemKey: 'other', score: 0.70),
      ]);
      expect(kept.map((h) => h.poemKey).toList(), ['dup', 'other']);
      expect(kept.first.score, 0.80);
    });

    test('preserves original discovery order on equal scores', () {
      final kept = filterSemanticHits(const [
        VectorSearchHit(poemKey: 'first', score: 0.80),
        VectorSearchHit(poemKey: 'second', score: 0.80),
      ]);
      expect(kept.map((h) => h.poemKey).toList(), ['first', 'second']);
    });
  });

  group('classifyExactMatch', () {
    test('matches exactTitle on title and altTitles with normalization', () {
      final p1 = _poem(key: 'ru:1', title: 'Ёжик!');
      final p2 = _poem(
        key: 'ru:2',
        title: 'Другое название',
        altTitles: 'Первый вариант; Ежик; Третий',
      );
      final p3 = _poem(key: 'ru:3', title: 'Ежик в тумане', altTitles: 'Ежик');
      expect(classifyExactMatch('ежик', p1), ExactMatchTier.exactTitle);
      expect(classifyExactMatch('ЁЖИК', p2), ExactMatchTier.exactTitle);
      expect(classifyExactMatch('ежик', p3), ExactMatchTier.exactTitle);
    });

    test('matches word-boundary titlePrefix only at start', () {
      final prefix = _poem(key: 'ru:1', title: 'Парус одинокий');
      final altPrefix = _poem(
        key: 'ru:2',
        title: 'Стихотворение',
        altTitles: 'Песня; Парус в море',
      );
      final midWord = _poem(key: 'ru:3', title: 'Паруса над волнами');
      final laterWord = _poem(key: 'ru:4', title: 'Белеет парус');
      expect(classifyExactMatch('парус', prefix), ExactMatchTier.titlePrefix);
      expect(
        classifyExactMatch('парус', altPrefix),
        ExactMatchTier.titlePrefix,
      );
      expect(classifyExactMatch('парус', midWord), ExactMatchTier.none);
      expect(classifyExactMatch('парус', laterWord), ExactMatchTier.bodyPhrase);
    });

    test('matches firstLine exact and >= 2 word prefix with body fallback', () {
      final exactOneWord = _poem(
        key: 'ru:1',
        title: 'Без названия',
        firstLine: 'Море!',
      );
      final exactTwoWord = _poem(
        key: 'ru:2',
        title: 'Без названия',
        firstLine: 'Белеет парус одинокой',
      );
      final bodyFallback = _poem(
        key: 'ru:3',
        title: 'Без названия',
        body: '\n  Мороз и солнце; день чудесный!\nЕще ты дремлешь...',
      );
      expect(
        classifyExactMatch('море', exactOneWord),
        ExactMatchTier.firstLine,
      );
      expect(
        classifyExactMatch('белеет парус', exactTwoWord),
        ExactMatchTier.firstLine,
      );
      expect(
        classifyExactMatch('белеет', exactTwoWord),
        ExactMatchTier.bodyPhrase,
      );
      expect(
        classifyExactMatch('мороз и солнце', bodyFallback),
        ExactMatchTier.firstLine,
      );
    });

    test('matches bodyPhrase in body and via bodyPhraseMatchKeys', () {
      final inBody = _poem(
        key: 'ru:1',
        title: 'Стих',
        body: 'Первая строка\nТам тихо шумит зеленый лес.',
      );
      final midWord = _poem(
        key: 'ru:2',
        title: 'Стих',
        body: 'Первая строка\nТам тихо шумит перелесок.',
      );
      final undownloaded = _poem(
        key: 'ru:3',
        title: 'Стих',
        bodyDownloaded: false,
      );
      expect(
        classifyExactMatch('зеленый лес', inBody),
        ExactMatchTier.bodyPhrase,
      );
      expect(classifyExactMatch('лес', midWord), ExactMatchTier.none);
      expect(
        classifyExactMatch(
          'зеленый лес',
          undownloaded,
          bodyPhraseMatchKeys: const {'ru:3'},
        ),
        ExactMatchTier.bodyPhrase,
      );
    });
  });

  group('rankHybridResults', () {
    test('orders exact tiers above lexical and semantic tail', () {
      final exactTitle = _poem(key: 'ru:exact', title: 'Зимнее утро');
      final titlePrefix = _poem(
        key: 'ru:prefix',
        title: 'Зимнее утро в деревне',
      );
      final firstLine = _poem(
        key: 'ru:first',
        title: 'Без названия',
        firstLine: 'Зимнее утро настало',
      );
      final bodyPhrase = _poem(
        key: 'ru:phrase',
        title: 'Другой стих',
        body: 'Начало\nВспомнилось зимнее утро.',
      );
      final nonExact = _poem(
        key: 'ru:fts',
        title: 'Просто стих',
        body: 'Утро было снежное и зимнее',
      );

      final ranked = rankHybridResults(
        query: 'зимнее утро',
        lexicalHits: [
          LexicalSearchHit(poem: nonExact, bm25: -20),
          LexicalSearchHit(poem: bodyPhrase, bm25: -5),
          LexicalSearchHit(poem: firstLine, bm25: -4),
          LexicalSearchHit(poem: titlePrefix, bm25: -3),
          LexicalSearchHit(poem: exactTitle, bm25: -1),
        ],
        semanticHits: const [
          VectorSearchHit(poemKey: 'ru:fts', score: 0.90),
          VectorSearchHit(poemKey: 'ru:sem', score: 0.89),
        ],
      );

      expect(ranked.map((r) => r.poemKey).toList(), [
        'ru:exact',
        'ru:prefix',
        'ru:first',
        'ru:phrase',
        'ru:fts',
        'ru:sem',
      ]);
      expect(ranked.last.source, SearchMatchSource.semantic);
    });

    test('tie-breaks same exact tier by user poem, popularity, relevance', () {
      final lowPop = _poem(key: 'ru:low', title: 'Осень', popularity: 10);
      final highPop = _poem(key: 'ru:high', title: 'Осень', popularity: 500);
      final userPoem = _poem(key: 'user:1', title: 'Осень', popularity: 0);
      final highPopBoosted = _poem(
        key: 'ru:high-boost',
        title: 'Осень',
        popularity: 500,
      );

      final ranked = rankHybridResults(
        query: 'осень',
        lexicalHits: [
          LexicalSearchHit(poem: lowPop, bm25: -10),
          LexicalSearchHit(poem: highPop, bm25: -9),
          LexicalSearchHit(poem: highPopBoosted, bm25: -5),
          LexicalSearchHit(poem: userPoem, bm25: -1),
        ],
        semanticHits: const [
          VectorSearchHit(poemKey: 'ru:high-boost', score: 0.90),
        ],
      );

      expect(ranked.map((r) => r.poemKey).toList(), [
        'user:1',
        'ru:high-boost',
        'ru:high',
        'ru:low',
      ]);
    });

    test('does not boost non-exact FTS with sub-threshold semantic hits', () {
      final first = _poem(key: 'ru:1', title: 'А');
      final second = _poem(key: 'ru:2', title: 'Б');

      final ranked = rankHybridResults(
        query: 'тема',
        lexicalHits: [
          LexicalSearchHit(poem: first, bm25: -10),
          LexicalSearchHit(poem: second, bm25: -8),
        ],
        semanticHits: const [VectorSearchHit(poemKey: 'ru:2', score: 0.50)],
      );

      expect(ranked.map((r) => r.poemKey).toList(), ['ru:1', 'ru:2']);
      expect(ranked[1].source, SearchMatchSource.lexical);
    });

    test('caps semantic-only tail at semanticTailMaxResults', () {
      final ranked = rankHybridResults(
        query: 'тема',
        lexicalHits: [
          LexicalSearchHit(
            poem: _poem(key: 'ru:lex', title: 'А'),
          ),
        ],
        semanticHits: [
          for (var i = 0; i < 15; i++)
            VectorSearchHit(poemKey: 'ru:sem-$i', score: 0.90 - i * 0.005),
        ],
        limit: 30,
      );

      expect(ranked.first.poemKey, 'ru:lex');
      expect(ranked, hasLength(1 + semanticTailMaxResults));
    });

    test('tie-breaks equal relevance deterministically in level 1 and 2', () {
      final level1A = _poem(key: 'ru:e1', title: 'Сон', popularity: 100);
      final level1B = _poem(key: 'ru:e2', title: 'Сон', popularity: 100);
      final level2C1 = _poem(key: 'ru:c1', title: 'Прочее');
      final level2C2 = _poem(key: 'ru:c2', title: 'Прочее');
      final level2User = _poem(key: 'user:u1', title: 'Прочее');

      final ranked = rankHybridResults(
        query: 'сон',
        lexicalHits: [
          LexicalSearchHit(poem: level1A),
          LexicalSearchHit(poem: level1B),
          LexicalSearchHit(poem: level2C1),
          LexicalSearchHit(poem: level2C2),
          LexicalSearchHit(poem: level2User),
        ],
        lexicalWeight: 0,
        semanticWeight: 0,
      );

      expect(
        ranked.map((r) => r.poemKey).toList(),
        ['ru:e1', 'ru:e2', 'user:u1', 'ru:c1', 'ru:c2'],
      );
    });
  });
}
