import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Forward-only WordPiece tokenizer matching HuggingFace `BertPreTokenizer`
/// behavior for static embedding lookup.
///
/// Unknown words and words longer than [maxInputCharsPerWord] are skipped
/// rather than emitting `[UNK]`, matching standard static embedding inference
/// (Model2Vec / `sentence-transformers` StaticEmbedding).
class WordPieceTokenizer {
  WordPieceTokenizer(
    Map<String, int> vocab, {
    this.lowercase = true,
    this.stripAccents = false,
    this.maxInputCharsPerWord = 100,
    this.unkTokenId,
  }) : _vocab = vocab;

  /// Builds a tokenizer from an ordered vocabulary list where token ID equals
  /// list index.
  factory WordPieceTokenizer.fromVocabList(
    List<String> tokens, {
    bool lowercase = true,
    bool stripAccents = false,
    int maxInputCharsPerWord = 100,
    int? unkTokenId,
  }) {
    final vocab = <String, int>{};
    for (var i = 0; i < tokens.length; i++) {
      vocab.putIfAbsent(tokens[i], () => i);
    }
    return WordPieceTokenizer(
      vocab,
      lowercase: lowercase,
      stripAccents: stripAccents,
      maxInputCharsPerWord: maxInputCharsPerWord,
      unkTokenId: unkTokenId,
    );
  }

  final Map<String, int> _vocab;
  final bool lowercase;
  final bool stripAccents;
  final int maxInputCharsPerWord;

  /// Optional token ID emitted for unknown or oversized words (used by BERT).
  /// When `null`, unsegmentable words are skipped (used by static embeddings).
  final int? unkTokenId;

  /// Number of entries in the tokenizer vocabulary.
  int get vocabSize => _vocab.length;

  /// Tokenizes [text] into vocabulary token IDs.
  List<int> tokenize(String text) {
    if (text.isEmpty) return const <int>[];
    final normalized = _normalize(text);
    final preTokens = _preTokenize(normalized);
    final ids = <int>[];
    for (final word in preTokens) {
      _encodeWord(word, ids);
    }
    return ids;
  }

  String _normalize(String text) {
    var result = lowercase ? text.toLowerCase() : text;
    if (stripAccents) {
      final decomposed = unorm.nfd(result);
      final buffer = StringBuffer();
      for (final rune in decomposed.runes) {
        if (!_isCombiningMark(rune)) {
          buffer.writeCharCode(rune);
        }
      }
      result = buffer.toString();
    }
    return result;
  }

  List<String> _preTokenize(String text) {
    final tokens = <String>[];
    final buffer = StringBuffer();

    void flush() {
      if (buffer.isNotEmpty) {
        tokens.add(buffer.toString());
        buffer.clear();
      }
    }

    for (final rune in text.runes) {
      if (_isWhitespace(rune) || _isControl(rune)) {
        flush();
      } else if (_isPunctuation(rune) || _isCjk(rune)) {
        flush();
        tokens.add(String.fromCharCode(rune));
      } else {
        buffer.writeCharCode(rune);
      }
    }
    flush();
    return tokens;
  }

  void _encodeWord(String word, List<int> out) {
    if (word.isEmpty) return;
    if (word.length > maxInputCharsPerWord) {
      if (unkTokenId != null) out.add(unkTokenId!);
      return;
    }
    final direct = _vocab[word];
    if (direct != null) {
      out.add(direct);
      return;
    }

    final subIds = <int>[];
    final runes = word.runes.toList(growable: false);
    var start = 0;
    while (start < runes.length) {
      var end = runes.length;
      int? found;
      while (start < end) {
        final slice = String.fromCharCodes(runes, start, end);
        final candidate = start == 0 ? slice : '##$slice';
        final id = _vocab[candidate];
        if (id != null) {
          found = id;
          break;
        }
        end--;
      }
      if (found == null) {
        if (unkTokenId != null) out.add(unkTokenId!);
        return;
      }
      subIds.add(found);
      start = end;
    }
    out.addAll(subIds);
  }

  static bool _isCombiningMark(int r) =>
      (r >= 0x0300 && r <= 0x036F) ||
      (r >= 0x1AB0 && r <= 0x1AFF) ||
      (r >= 0x1DC0 && r <= 0x1DFF) ||
      (r >= 0x20D0 && r <= 0x20FF) ||
      (r >= 0xFE20 && r <= 0xFE2F);

  static bool _isControl(int r) {
    if (r == 0x09 || r == 0x0A || r == 0x0D) return false;
    return r <= 0x1F || (r >= 0x7F && r <= 0x9F) || r == 0xFFFD || r == 0x00;
  }

  static bool _isWhitespace(int r) =>
      r == 0x20 ||
      r == 0x09 ||
      r == 0x0A ||
      r == 0x0D ||
      r == 0xA0 ||
      r == 0x1680 ||
      (r >= 0x2000 && r <= 0x200A) ||
      r == 0x2028 ||
      r == 0x2029 ||
      r == 0x202F ||
      r == 0x205F ||
      r == 0x3000;

  static final _unicodePunct = RegExp(r'^\p{P}$', unicode: true);

  static bool _isPunctuation(int r) {
    if ((r >= 33 && r <= 47) ||
        (r >= 58 && r <= 64) ||
        (r >= 91 && r <= 96) ||
        (r >= 123 && r <= 126)) {
      return true;
    }
    if (r < 128) return false;
    return _unicodePunct.hasMatch(String.fromCharCode(r));
  }

  static bool _isCjk(int r) =>
      (r >= 0x4E00 && r <= 0x9FFF) ||
      (r >= 0x3400 && r <= 0x4DBF) ||
      (r >= 0x20000 && r <= 0x2A6DF) ||
      (r >= 0x2A700 && r <= 0x2B73F) ||
      (r >= 0x2B740 && r <= 0x2B81F) ||
      (r >= 0x2B820 && r <= 0x2CEAF) ||
      (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0x2F800 && r <= 0x2FA1F);
}
