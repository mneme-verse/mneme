import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/poem_block_editor.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';

StudyChunk _makeChunk({
  required int id,
  required int chunkIndex,
  required int startToken,
  required int endToken,
  required String status,
  int? lastReviewMillis,
}) {
  return StudyChunk(
    id: id,
    poemKey: 'user:test',
    chunkIndex: chunkIndex,
    startToken: startToken,
    endToken: endToken,
    startLine: 0,
    endLine: 0,
    excerpt: 'excerpt',
    status: status,
    wrongWordsCount: 0,
    totalWordsCount: endToken - startToken,
    lastScore: 0,
    state: 1,
    stability: 1,
    difficulty: 5,
    dueMillis: 0,
    lastReviewMillis: lastReviewMillis,
    updatedAtMillis: 0,
  );
}

void main() {
  group('poem_block_editor', () {
    test('splitBodyIntoBlocks and joinBlocksIntoBody normalize spacing', () {
      expect(splitBodyIntoBlocks('   \n  \r\n '), isEmpty);
      final blocks = splitBodyIntoBlocks(
        '  First\r\nline  \n \nSecond\n\n\nThird',
      );
      expect(blocks, ['  First\nline  ', 'Second', 'Third']);
      expect(
        joinBlocksIntoBody(['  First  ', '', '  \n ', 'Second']),
        '  First  \n\nSecond',
      );
    });

    test(
      'splitBlockText handles cursor, blank line, midpoint, and single line',
      () {
        expect(
          splitBlockText('Line 1\nLine 2\nLine 3', cursorOffset: 7),
          ['Line 1', 'Line 2\nLine 3'],
        );
        expect(
          splitBlockText('Part A\n\nPart B'),
          ['Part A', 'Part B'],
        );
        expect(
          splitBlockText('Line 1\nLine 2\nLine 3'),
          ['Line 1\nLine 2', 'Line 3'],
        );
        expect(splitBlockText('Only one line'), ['Only one line']);
        expect(canSplitBlock('Only one line'), isFalse);
        expect(canSplitBlock('Line 1\nLine 2'), isTrue);
        // Cursor at start/end falls back to midpoint.
        expect(splitBlockText('Line 1\nLine 2', cursorOffset: 0), [
          'Line 1',
          'Line 2',
        ]);
        // Cursor splitting inside whitespace only falls back cleanly.
        expect(
          splitBlockText('Line 1   ', cursorOffset: 7),
          ['Line 1   '],
        );
      },
    );

    test('list mutation helpers are immutable and accurate', () {
      const blocks = ['A', 'B', 'C', 'D'];
      expect(deleteBlockAt(blocks, 1), ['A', 'C', 'D']);
      expect(trimBlocksAbove(blocks, 2), ['C', 'D']);
      expect(trimBlocksBelow(blocks, 1), ['A', 'B']);
      expect(mergeBlockWithPrevious(blocks, 2), ['A', 'B\nC', 'D']);
      expect(mergeBlockWithNext(blocks, 0), ['A\nB', 'C', 'D']);
      expect(insertBlockAt(blocks, 2), ['A', 'B', '', 'C', 'D']);
      expect(insertBlockAt(blocks, 0, 'X'), ['X', 'A', 'B', 'C', 'D']);
    });

    test(
      'matchBlockChunkBadges maps mastered, mistake, learning, and null',
      () {
        const original =
            'Alpha beta\n\nGamma delta\n\nEpsilon zeta\n\nEta theta';
        final normalized = normalizeRecitationText(original);
        expect(
          matchBlockChunkBadges(
            existingChunks: const [],
            originalNormalized: normalized,
            blocks: const ['Alpha beta'],
          ),
          [null],
        );

        final chunks = [
          _makeChunk(
            id: 1,
            chunkIndex: 0,
            startToken: 0,
            endToken: 2,
            status: StudyChunkStatus.mastered.value,
            lastReviewMillis: 100,
          ),
          _makeChunk(
            id: 2,
            chunkIndex: 1,
            startToken: 2,
            endToken: 4,
            status: StudyChunkStatus.mistake.value,
            lastReviewMillis: 200,
          ),
          _makeChunk(
            id: 3,
            chunkIndex: 2,
            startToken: 4,
            endToken: 6,
            status: StudyChunkStatus.unlearned.value,
            lastReviewMillis: 300,
          ),
          _makeChunk(
            id: 4,
            chunkIndex: 3,
            startToken: 6,
            endToken: 8,
            status: StudyChunkStatus.unlearned.value,
          ),
          // Empty signature chunk should be safely skipped.
          _makeChunk(
            id: 5,
            chunkIndex: 4,
            startToken: 8,
            endToken: 8,
            status: StudyChunkStatus.mastered.value,
          ),
        ];

        final badges = matchBlockChunkBadges(
          existingChunks: chunks,
          originalNormalized: normalized,
          blocks: const [
            'Alpha beta',
            'Gamma delta',
            'Epsilon zeta',
            'Eta theta',
            'Changed block',
          ],
        );
        expect(badges, [
          BlockProgressBadge.mastered,
          BlockProgressBadge.mistake,
          BlockProgressBadge.learning,
          null,
          null,
        ]);
      },
    );
  });

  group('cleanImportedMetadata', () {
    test('returns draft untouched for empty body', () {
      const draft = ImportedWorkDraft(title: 'Title', body: '  \n  ');
      expect(cleanImportedMetadata(draft).body, '  \n  ');
    });

    test(
      'strips standalone duplicate title/author and extracts trailing year',
      () {
        const draft = ImportedWorkDraft(
          title: 'Зимнее утро',
          body:
              '«Зимнее утро»\n\n'
              'Автор: А. С. Пушкин\n\n'
              'Мороз и солнце; день чудесный!\n'
              'Еще ты дремлешь, друг прелестный.\n\n'
              '1829 г.',
        );
        final cleaned = cleanImportedMetadata(draft);
        expect(cleaned.title, 'Зимнее утро');
        expect(cleaned.author, 'А. С. Пушкин');
        expect(cleaned.year, '1829');
        expect(
          cleaned.body,
          'Мороз и солнце; день чудесный!\n'
          'Еще ты дремлешь, друг прелестный.',
        );
      },
    );

    test(
      'strips matching known author with prefix and year range on last line',
      () {
        const draft = ImportedWorkDraft(
          title: 'Poem',
          author: 'John Keats',
          body:
              'by John Keats\n\n'
              'First stanza line one\n'
              'First stanza line two\n'
              '(1819 - 1820)',
        );
        final cleaned = cleanImportedMetadata(draft);
        expect(cleaned.author, 'John Keats');
        expect(cleaned.year, '1819-1820');
        expect(
          cleaned.body,
          'First stanza line one\nFirst stanza line two',
        );
      },
    );

    test('never strips first line of a multi-line stanza matching title', () {
      const draft = ImportedWorkDraft(
        title: 'Я помню чудное мгновенье',
        body:
            'Я помню чудное мгновенье:\n'
            'Передо мной явилась ты\n\n'
            'Вторая строфа',
      );
      final cleaned = cleanImportedMetadata(draft);
      expect(
        cleaned.body,
        'Я помню чудное мгновенье:\nПередо мной явилась ты\n\nВторая строфа',
      );
    });

    test('does not strip trailing year when it is the only line', () {
      const draft = ImportedWorkDraft(title: 'Year', body: '1829');
      final cleaned = cleanImportedMetadata(draft);
      expect(cleaned.year, isEmpty);
      expect(cleaned.body, '1829');
    });

    test('handles author without prefix and keeps existing year', () {
      const draft = ImportedWorkDraft(
        title: 'Title',
        author: 'Pushkin',
        year: '1830',
        body: 'Pushkin\n\nStanza one\n\n1829',
      );
      final cleaned = cleanImportedMetadata(draft);
      expect(cleaned.year, '1830');
      expect(cleaned.body, 'Stanza one');
    });

    test(
      'handles blank line before trailing year in single remaining block',
      () {
        const draft = ImportedWorkDraft(
          title: 'Title',
          body: 'Line one\nLine two\n \n1829',
        );
        final cleaned = cleanImportedMetadata(draft);
        expect(cleaned.year, '1829');
        expect(cleaned.body, 'Line one\nLine two');
      },
    );

    test('HiddenImportBlock stores text and placement', () {
      const block = HiddenImportBlock(
        text: 'Epigraph',
        placement: HiddenBlockPlacement.top,
      );
      expect(block.text, 'Epigraph');
      expect(block.placement, HiddenBlockPlacement.top);
    });
  });
}
