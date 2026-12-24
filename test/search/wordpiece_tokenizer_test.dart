import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/wordpiece_tokenizer.dart';

void main() {
  group('WordPieceTokenizer', () {
    test('tokenizes lowercase words, punctuation, and subwords', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(
        ['hello', 'world', ',', 'play', '##ing', '!'],
      );
      expect(tokenizer.vocabSize, 6);
      expect(tokenizer.tokenize('Hello, playing world!'), [0, 2, 3, 4, 1, 5]);
    });

    test('skips unknown words and words exceeding maxInputCharsPerWord', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(
        ['cat', 'dog'],
        maxInputCharsPerWord: 5,
      );
      expect(tokenizer.tokenize('cat unknown superlongword dog'), [0, 1]);
    });

    test('emits unkTokenId for unknown and oversized words when set', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(
        ['[UNK]', 'cat', 'dog'],
        maxInputCharsPerWord: 5,
        unkTokenId: 0,
      );
      expect(tokenizer.tokenize('cat unknown superlongword dog'), [1, 0, 0, 2]);
    });

    test('strips accents when enabled', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(
        ['cafe', 'resume', 'и', 'еще'],
        stripAccents: true,
      );
      expect(tokenizer.tokenize('Café résumé'), [0, 1]);
    });

    test('preserves case when lowercase is false', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(
        ['Pushkin', 'pushkin'],
        lowercase: false,
      );
      expect(tokenizer.tokenize('Pushkin pushkin'), [0, 1]);
    });

    test('splits CJK runes into individual tokens', () {
      final tokenizer = WordPieceTokenizer.fromVocabList(['春', '夜']);
      expect(tokenizer.tokenize('春夜'), [0, 1]);
    });
  });
}
