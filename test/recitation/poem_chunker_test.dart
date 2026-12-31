import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';

void main() {
  group('StudyChunkStatus', () {
    test('fromValue maps known values and defaults unknown to unlearned', () {
      expect(
        StudyChunkStatus.fromValue('mistake'),
        StudyChunkStatus.mistake,
      );
      expect(
        StudyChunkStatus.fromValue('unlearned'),
        StudyChunkStatus.unlearned,
      );
      expect(
        StudyChunkStatus.fromValue('mastered'),
        StudyChunkStatus.mastered,
      );
      expect(
        StudyChunkStatus.fromValue('unknown'),
        StudyChunkStatus.unlearned,
      );
    });
  });

  group('splitPoemIntoChunks', () {
    test('returns empty list for empty poem', () {
      expect(splitPoemIntoChunks(normalizeRecitationText('   ')), isEmpty);
    });

    test('splits blank-line stanzas into separate chunks (LF and CR)', () {
      const body =
          'Once upon a midnight dreary,\n'
          'While I pondered weak and weary.\n\n'
          'Over many a quaint volume\r\r'
          'Of forgotten lore!';
      final normalized = normalizeRecitationText(body);
      final chunks = splitPoemIntoChunks(normalized);

      expect(chunks, hasLength(3));
      expect(chunks[0].index, 0);
      expect(chunks[0].startLine, 0);
      expect(chunks[0].endLine, 1);
      expect(chunks[0].excerpt, 'Once upon a midnight dreary,');
      expect(chunks[1].index, 1);
      expect(chunks[2].index, 2);
      expect(chunks[2].excerpt, 'Of forgotten lore!');
    });

    test(
      'balances long stanzas above maxChunkLines into evenly sized chunks',
      () {
        final firstStanza = [
          for (var i = 1; i <= 14; i++) 'Line $i word here',
        ].join('\n');
        final secondStanza = [
          for (var i = 15; i <= 19; i++) 'Line $i word here',
        ].join('\n');
        final body = '$firstStanza\n\n$secondStanza';
        final chunks = splitPoemIntoChunks(normalizeRecitationText(body));

        expect(chunks, hasLength(4));
        expect((chunks[0].startLine, chunks[0].endLine), (0, 4));
        expect((chunks[1].startLine, chunks[1].endLine), (5, 9));
        expect((chunks[2].startLine, chunks[2].endLine), (10, 13));
        expect((chunks[3].startLine, chunks[3].endLine), (15, 19));
      },
    );
  });

  group('evaluateRecitationChunks', () {
    test('returns empty for empty poem', () {
      expect(
        evaluateRecitationChunks(
          normalized: normalizeRecitationText(''),
          feedback: const [],
        ),
        isEmpty,
      );
    });

    test('classifies mistake, mastered, partial, and untouched chunks', () {
      const body =
          'First line words\n\n'
          'Second stanza words\n\n'
          'Third partial words\n\n'
          'Fourth untouched words';
      final normalized = normalizeRecitationText(body);
      // 3 words per stanza:
      // 0..2: 1 wrong -> mistake
      // 3..5: all correct -> mastered
      // 6..8: 2 correct, 1 pending -> unlearned (wasAttempted = true)
      // 9..11: no feedback -> unlearned (wasAttempted = false)
      const feedback = <WordFeedback>[
        (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'bad'),
        (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 4, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 5, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 6, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 7, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 8, verdict: WordVerdict.pending, heard: null),
      ];

      final evaluations = evaluateRecitationChunks(
        normalized: normalized,
        feedback: feedback,
      );

      expect(evaluations, hasLength(4));
      expect(evaluations[0].status, StudyChunkStatus.mistake);
      expect(evaluations[0].wrongWords, 1);
      expect(evaluations[0].wasAttempted, isTrue);
      expect(evaluations[0].mistakes, [(tokenIndex: 1, heard: 'bad')]);

      expect(evaluations[1].status, StudyChunkStatus.mastered);
      expect(evaluations[1].score, 1.0);
      expect(evaluations[1].wasAttempted, isTrue);

      expect(evaluations[2].status, StudyChunkStatus.unlearned);
      expect(evaluations[2].pendingWords, 1);
      expect(evaluations[2].wasAttempted, isTrue);

      expect(evaluations[3].status, StudyChunkStatus.unlearned);
      expect(evaluations[3].wasAttempted, isFalse);
    });
  });

  group('extractChunkText and buildChunkHintText', () {
    test('extractChunkText handles empty and trailing punctuation', () {
      expect(
        extractChunkText(
          normalizeRecitationText(''),
          startToken: 0,
          endToken: 1,
        ),
        '',
      );
      final normalized = normalizeRecitationText('Hello, world! Next word');
      expect(
        extractChunkText(normalized, startToken: 0, endToken: 2),
        'Hello, world!',
      );
    });

    test('buildChunkHintText keeps first word and masks remaining words', () {
      const text = 'Once upon a midnight\n\nSingle';
      expect(
        buildChunkHintText(text),
        'Once ____ ____ ____\n\nSingle',
      );
    });

    test('concealWordLetters is deterministic, monotonic, and keeps punct', () {
      final seed = chunkConcealmentSeed(7, 12);
      expect(concealWordLetters('Hello!', fraction: 0, seed: seed), 'Hello!');
      expect(concealWordLetters('---', fraction: 1, seed: seed), '---');
      expect(concealWordLetters('a', fraction: 0.1, seed: seed), 'a');
      expect(concealWordLetters('Hello!', fraction: 1, seed: seed), '_____!');

      final quarter = concealWordLetters(
        'abcdefgh',
        fraction: 0.25,
        seed: seed,
      );
      final half = concealWordLetters('abcdefgh', fraction: 0.5, seed: seed);
      final threeQuarter = concealWordLetters(
        'abcdefgh',
        fraction: 0.75,
        seed: seed,
      );
      expect('_'.allMatches(quarter).length, 2);
      expect('_'.allMatches(half).length, 4);
      expect('_'.allMatches(threeQuarter).length, 6);
      for (var i = 0; i < quarter.length; i++) {
        if (quarter[i] == '_') expect(half[i], '_');
        if (half[i] == '_') expect(threeQuarter[i], '_');
      }
    });

    test('buildConcealedChunkText respects peekedTokens and punctuation', () {
      final normalized = normalizeRecitationText('Alpha, beta!');
      final seed = chunkConcealmentSeed(1, 0);
      expect(
        buildConcealedChunkText(
          normalized,
          fraction: 1,
          seed: seed,
        ),
        '_____, ____!',
      );
      expect(
        buildConcealedChunkText(
          normalized,
          fraction: 1,
          seed: seed,
          peekedTokens: const {0},
        ),
        'Alpha, ____!',
      );
    });
  });

  group('mistake JSON and feedback helpers', () {
    test('round-trips mistakes with and without heard text', () {
      const mistakes = <SavedWordMistake>[
        (tokenIndex: 2, heard: 'wrong'),
        (tokenIndex: 5, heard: null),
      ];
      final encoded = encodeMistakesJson(mistakes);
      expect(decodeMistakesJson(encoded), mistakes);
    });

    test('decodeMistakesJson handles null, empty, invalid, and non-list', () {
      expect(decodeMistakesJson(null), isEmpty);
      expect(decodeMistakesJson(''), isEmpty);
      expect(decodeMistakesJson('{bad json'), isEmpty);
      expect(decodeMistakesJson('{"t": 1}'), isEmpty);
      expect(decodeMistakesJson('[{"t": "not-int"}]'), isEmpty);
    });

    test('buildChunkMistakeFeedback maps poem indices to local indices', () {
      final feedback = buildChunkMistakeFeedback(
        startToken: 10,
        endToken: 13,
        mistakes: const [
          (tokenIndex: 11, heard: 'heard'),
          (tokenIndex: 12, heard: null),
        ],
      );
      expect(feedback, [
        (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
        (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'heard'),
        (tokenIndex: 2, verdict: WordVerdict.wrong, heard: null),
      ]);
    });
  });

  group('extractChunkContext', () {
    test('returns empty window for empty poem', () {
      final window = extractChunkContext(
        normalizeRecitationText('   '),
        startToken: 0,
        endToken: 1,
        beforeCount: 2,
        afterCount: 2,
      );
      expect(window.beforeStanzas, isEmpty);
      expect(window.afterStanzas, isEmpty);
      expect(window.totalBefore, 0);
      expect(window.totalAfter, 0);
      expect(window.hasMoreBefore, isFalse);
      expect(window.hasMoreAfter, isFalse);
    });

    test('returns zero totals for single-stanza poem', () {
      final normalized = normalizeRecitationText('Only one stanza here');
      final chunks = splitPoemIntoChunks(normalized);
      final window = extractChunkContext(
        normalized,
        startToken: chunks.single.startToken,
        endToken: chunks.single.endToken,
        beforeCount: 1,
        afterCount: 1,
      );
      expect(window.beforeStanzas, isEmpty);
      expect(window.afterStanzas, isEmpty);
      expect(window.totalBefore, 0);
      expect(window.totalAfter, 0);
      expect(window.hasMoreBefore, isFalse);
      expect(window.hasMoreAfter, isFalse);
    });

    test('extracts ordered stanzas and clamps counts on 4-stanza poem', () {
      const body =
          'Stanza one line\n\n'
          'Stanza two line\n\n'
          'Stanza three line\n\n'
          'Stanza four line';
      final normalized = normalizeRecitationText(body);
      final chunks = splitPoemIntoChunks(normalized);
      final third = chunks[2];

      final collapsed = extractChunkContext(
        normalized,
        startToken: third.startToken,
        endToken: third.endToken,
      );
      expect(collapsed.beforeStanzas, isEmpty);
      expect(collapsed.afterStanzas, isEmpty);
      expect(collapsed.totalBefore, 2);
      expect(collapsed.totalAfter, 1);
      expect(collapsed.hasMoreBefore, isTrue);
      expect(collapsed.hasMoreAfter, isTrue);

      final oneEach = extractChunkContext(
        normalized,
        startToken: third.startToken,
        endToken: third.endToken,
        beforeCount: 1,
        afterCount: 1,
      );
      expect(oneEach.beforeStanzas, ['Stanza two line']);
      expect(oneEach.afterStanzas, ['Stanza four line']);
      expect(oneEach.hasMoreBefore, isTrue);
      expect(oneEach.hasMoreAfter, isFalse);

      final expandedClamped = extractChunkContext(
        normalized,
        startToken: third.startToken,
        endToken: third.endToken,
        beforeCount: 5,
        afterCount: 5,
      );
      expect(expandedClamped.beforeStanzas, [
        'Stanza one line',
        'Stanza two line',
      ]);
      expect(expandedClamped.afterStanzas, ['Stanza four line']);
      expect(expandedClamped.hasMoreBefore, isFalse);
      expect(expandedClamped.hasMoreAfter, isFalse);
    });

    test('omits before on first stanza and after on last stanza', () {
      const body = 'First stanza\n\nSecond stanza\n\nThird stanza';
      final normalized = normalizeRecitationText(body);
      final chunks = splitPoemIntoChunks(normalized);

      final firstWindow = extractChunkContext(
        normalized,
        startToken: chunks.first.startToken,
        endToken: chunks.first.endToken,
        beforeCount: 1,
        afterCount: 1,
      );
      expect(firstWindow.totalBefore, 0);
      expect(firstWindow.totalAfter, 2);
      expect(firstWindow.beforeStanzas, isEmpty);
      expect(firstWindow.afterStanzas, ['Second stanza']);

      final lastWindow = extractChunkContext(
        normalized,
        startToken: chunks.last.startToken,
        endToken: chunks.last.endToken,
        beforeCount: 1,
        afterCount: 1,
      );
      expect(lastWindow.totalBefore, 2);
      expect(lastWindow.totalAfter, 0);
      expect(lastWindow.beforeStanzas, ['Second stanza']);
      expect(lastWindow.afterStanzas, isEmpty);
    });

    test('never overlaps current chunk for non-exact token spans', () {
      const body =
          'Alpha beta\n\n'
          'Gamma delta\n\n'
          'Epsilon zeta\n\n'
          'Eta theta';
      final normalized = normalizeRecitationText(body);
      // Span overlaps inside stanza 2 (tokens 2..3) and stanza 3 (tokens 4..5).
      final window = extractChunkContext(
        normalized,
        startToken: 3,
        endToken: 5,
        beforeCount: 2,
        afterCount: 2,
      );
      expect(window.beforeStanzas, ['Alpha beta']);
      expect(window.afterStanzas, ['Eta theta']);
      expect(window.totalBefore, 1);
      expect(window.totalAfter, 1);
    });

    test('treats unclear words as mastered without mistakes', () {
      final normalized = normalizeRecitationText('Там зелёный луг шумит');
      final evals = evaluateRecitationChunks(
        normalized: normalized,
        feedback: const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.unclear, heard: 'лук'),
          (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
        ],
      );
      expect(evals, hasLength(1));
      final eval = evals.first;
      expect(eval.status, StudyChunkStatus.mastered);
      expect(eval.correctWords, 3);
      expect(eval.unclearWords, 1);
      expect(eval.wrongWords, 0);
      expect(eval.mistakes, isEmpty);
      expect(eval.score, 1.0);
      expect(eval.wasAttempted, isTrue);
    });
  });
}
