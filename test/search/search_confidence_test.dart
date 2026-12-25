import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/search/search_confidence.dart';
import 'package:mneme/search/vector_index.dart';

Poem _poem({
  required int id,
  required String key,
  required String title,
  String? firstLine,
  String? altTitles,
}) {
  return Poem(
    id: id,
    title: title,
    authorNames: 'Poet',
    body: '',
    altTitles: altTitles,
    poemKey: key,
    language: 'ru',
    contentHash: id.toString().padLeft(64, '0'),
    firstLine: firstLine,
    shardId: 's1',
    bodyDownloaded: false,
  );
}

void main() {
  group('selectHighConfidencePoem', () {
    test('matches unique single-word exact title', () {
      final sail = _poem(id: 1, key: 'ru:sail', title: 'Парус');
      final other = _poem(
        id: 2,
        key: 'ru:other',
        title: 'Одинокий парус в тумане',
      );
      final hit = selectHighConfidencePoem(
        SearchConfidenceSignal(
          query: 'парус',
          lexicalHits: [
            LexicalSearchHit(poem: other, bm25: -4),
            LexicalSearchHit(poem: sail, bm25: -5),
          ],
        ),
      );
      expect(hit?.poemKey, 'ru:sail');
    });

    test('rejects ambiguous duplicate single-word exact titles', () {
      final p1 = _poem(id: 1, key: 'ru:1', title: 'Парус');
      final p2 = _poem(id: 2, key: 'ru:2', title: 'Парус');
      final hit = selectHighConfidencePoem(
        SearchConfidenceSignal(
          query: 'Парус',
          lexicalHits: [
            LexicalSearchHit(poem: p1, bm25: -5),
            LexicalSearchHit(poem: p2, bm25: -4.8),
          ],
        ),
      );
      expect(hit, isNull);
    });

    test('matches exact altTitle ignoring ё/е and punctuation', () {
      final p = _poem(
        id: 1,
        key: 'ru:birch',
        title: 'Стихотворение',
        altTitles: 'Первая строка; Белая берёза!',
      );
      final hit = selectHighConfidencePoem(
        SearchConfidenceSignal(
          query: 'белая береза',
          lexicalHits: [LexicalSearchHit(poem: p, bm25: -3)],
        ),
      );
      expect(hit?.poemKey, 'ru:birch');
    });

    test('matches unique exact first line without punctuation', () {
      final p1 = _poem(
        id: 1,
        key: 'ru:winter',
        title: 'Зимнее утро',
        firstLine: 'Мороз и солнце; день чудесный!',
      );
      final p2 = _poem(
        id: 2,
        key: 'ru:frost',
        title: 'Мороз',
        firstLine: 'Мороз трещит над полем',
      );
      final hit = selectHighConfidencePoem(
        SearchConfidenceSignal(
          query: 'мороз и солнце день чудесный',
          lexicalHits: [
            LexicalSearchHit(poem: p2, bm25: -2),
            LexicalSearchHit(poem: p1, bm25: -8),
          ],
        ),
      );
      expect(hit?.poemKey, 'ru:winter');
    });

    test('matches unique FTS hit for >= 2 words and >= 8 chars', () {
      final p = _poem(id: 1, key: 'ru:1', title: 'Осень');
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'тихая осень',
            lexicalHits: [LexicalSearchHit(poem: p, bm25: -3)],
          ),
        )?.poemKey,
        'ru:1',
      );
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'а б',
            lexicalHits: [LexicalSearchHit(poem: p, bm25: -3)],
          ),
        ),
        isNull,
      );
    });

    test('matches dominant BM25 leader with ratio and margin', () {
      final p1 = _poem(id: 1, key: 'ru:1', title: 'One');
      final p2 = _poem(id: 2, key: 'ru:2', title: 'Two');
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'очень редкая фраза',
            lexicalHits: [
              LexicalSearchHit(poem: p1, bm25: -10),
              LexicalSearchHit(poem: p2, bm25: -5),
            ],
          ),
        )?.poemKey,
        'ru:1',
      );
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'очень редкая фраза',
            lexicalHits: [
              LexicalSearchHit(poem: p1, bm25: -6),
              LexicalSearchHit(poem: p2, bm25: -5),
            ],
          ),
        ),
        isNull,
      );
    });

    test('matches hybrid FTS #1 == Vector #1 agreement >= 0.72', () {
      final p1 = _poem(id: 1, key: 'ru:1', title: 'Alpha');
      final p2 = _poem(id: 2, key: 'ru:2', title: 'Beta');
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'зимний лес',
            lexicalHits: [
              LexicalSearchHit(poem: p1, bm25: -4),
              LexicalSearchHit(poem: p2, bm25: -3.8),
            ],
            semanticHits: const [
              VectorSearchHit(poemKey: 'ru:1', score: 0.75),
              VectorSearchHit(poemKey: 'ru:2', score: 0.71),
            ],
          ),
        )?.poemKey,
        'ru:1',
      );
      // Below threshold 0.72 -> null.
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'зимний лес',
            lexicalHits: [
              LexicalSearchHit(poem: p1, bm25: -4),
              LexicalSearchHit(poem: p2, bm25: -3.8),
            ],
            semanticHits: const [
              VectorSearchHit(poemKey: 'ru:1', score: 0.68),
            ],
          ),
        ),
        isNull,
      );
    });

    test('matches vector-only with >= 3 words, score >= 0.82, gap >= 0.06', () {
      final p1 = _poem(id: 1, key: 'ru:1', title: 'Alpha');
      final p2 = _poem(id: 2, key: 'ru:2', title: 'Beta');
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'стихи про грустную осень',
            semanticHits: const [
              VectorSearchHit(poemKey: 'ru:1', score: 0.86),
              VectorSearchHit(poemKey: 'ru:2', score: 0.78),
            ],
            poemsByKey: {'ru:1': p1, 'ru:2': p2},
          ),
        )?.poemKey,
        'ru:1',
      );
      // Only 2 words -> null.
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'грустная осень',
            semanticHits: const [
              VectorSearchHit(poemKey: 'ru:1', score: 0.92),
              VectorSearchHit(poemKey: 'ru:2', score: 0.70),
            ],
            poemsByKey: {'ru:1': p1, 'ru:2': p2},
          ),
        ),
        isNull,
      );
      // Gap too small -> null.
      expect(
        selectHighConfidencePoem(
          SearchConfidenceSignal(
            query: 'стихи про грустную осень',
            semanticHits: const [
              VectorSearchHit(poemKey: 'ru:1', score: 0.85),
              VectorSearchHit(poemKey: 'ru:2', score: 0.82),
            ],
            poemsByKey: {'ru:1': p1, 'ru:2': p2},
          ),
        ),
        isNull,
      );
    });
  });
}
