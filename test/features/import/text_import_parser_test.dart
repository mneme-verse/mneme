import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/import/text_import_parser.dart';

void main() {
  group('text_import_parser', () {
    test('decodes UTF-8 with BOM and normalizes CRLF', () {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('Привет\r\nмир\rстрофа'),
      ]);
      expect(decodeTextBytes(bytes), 'Привет\nмир\nстрофа');
    });

    test('falls back to Windows-1251 for legacy Cyrillic bytes', () {
      // "Привет" in Windows-1251:
      // П=0xCF, р=0xF0, и=0xE8, в=0xE2, е=0xE5, т=0xF2
      final cp1251 = Uint8List.fromList([0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]);
      expect(decodeTextBytes(cp1251), 'Привет');
      expect(
        decodeTextBytes(cp1251, charsetHint: 'windows-1251'),
        'Привет',
      );
    });

    test('extracts YAML frontmatter metadata and strips header', () {
      const md =
          '---\n'
          'title: "Зимнее утро"\n'
          "author: 'А. С. Пушкин'\n"
          'year: 1829\n'
          'language: ru\n'
          '---\n'
          '\n'
          'Мороз и солнце; день чудесный!\n'
          'Еще ты дремлешь, друг прелестный.';
      final draft = parseImportedTextFile(
        fileName: 'winter.md',
        bytes: Uint8List.fromList(utf8.encode(md)),
      );
      expect(draft.title, 'Зимнее утро');
      expect(draft.author, 'А. С. Пушкин');
      expect(draft.year, '1829');
      expect(draft.language, 'ru');
      expect(
        draft.body,
        'Мороз и солнце; день чудесный!\nЕще ты дремлешь, друг прелестный.',
      );
    });

    test('extracts leading markdown heading as title when no frontmatter', () {
      const md = '# The Road Not Taken\n\nTwo roads diverged in a yellow wood';
      final draft = parseImportedTextFile(
        fileName: 'ignored_name.md',
        bytes: Uint8List.fromList(utf8.encode(md)),
      );
      expect(draft.title, 'The Road Not Taken');
      expect(draft.language, 'en');
      expect(draft.body, 'Two roads diverged in a yellow wood');
    });

    test('falls back to cleaned filename for plain text without heading', () {
      const txt = 'Line one\nLine two';
      final draft = parseImportedTextFile(
        fileName: 'my_favorite_poem.txt',
        bytes: Uint8List.fromList(utf8.encode(txt)),
      );
      expect(draft.title, 'my favorite poem');
      expect(draft.body, 'Line one\nLine two');
      expect(draft.language, 'en');
    });
  });
}
