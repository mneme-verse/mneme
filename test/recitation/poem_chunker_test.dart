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
      'keeps long stanzas intact without subdividing into 4-line chunks',
      () {
        final firstStanza = [
          for (var i = 1; i <= 14; i++) 'Line $i word here',
        ].join('\n');
        final secondStanza = [
          for (var i = 15; i <= 19; i++) 'Line $i word here',
        ].join('\n');
        final body = '$firstStanza\n\n$secondStanza';
        final chunks = splitPoemIntoChunks(normalizeRecitationText(body));

        expect(chunks, hasLength(2));
        expect((chunks[0].startLine, chunks[0].endLine), (0, 13));
        expect((chunks[1].startLine, chunks[1].endLine), (15, 19));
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
}
