import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/features/import/url_importer.dart';

void main() {
  group('url_importer', () {
    test('looksLikeHttpUrl validates single-line http(s) URLs', () {
      expect(looksLikeHttpUrl('https://example.com/poem'), isTrue);
      expect(looksLikeHttpUrl(' http://example.org/a/b?x=1 '), isTrue);
      expect(looksLikeHttpUrl('ftp://example.com/file'), isFalse);
      expect(looksLikeHttpUrl('not a url'), isFalse);
      expect(looksLikeHttpUrl('https://example.com\nsecond line'), isFalse);
      expect(looksLikeHttpUrl('https://'), isFalse);
    });

    test(
      'extractWorkFromHtml extracts meta, preserves breaks, strips noise',
      () {
        const html = '''
        <!doctype html>
        <html>
          <head>
            <title>The Raven | Poetry Archive</title>
            <meta property="og:title" content="The Raven">
            <meta name="author" content="Edgar Allan Poe">
            <style>.hidden { display: none; }</style>
            <script>console.log("ignore me");</script>
          </head>
          <body>
            <nav><a href="/">Home</a></nav>
            <article>
              <h1>The Raven</h1>
              <p>Once upon a midnight dreary,<br>
              while I pondered, weak and weary &amp; tired.</p>
              <p>Over many a quaint and curious volume of forgotten lore.</p>
            </article>
            <footer>Copyright notice</footer>
          </body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/raven'),
        );
        expect(draft.title, 'The Raven');
        expect(draft.author, 'Edgar Allan Poe');
        expect(draft.language, 'en');
        expect(draft.sourceUrl, 'https://example.com/raven');
        expect(
          draft.body,
          contains('while I pondered, weak and weary & tired.'),
        );
        expect(draft.body, contains('midnight dreary,\nwhile I pondered'));
        expect(draft.body, contains('tired.\n\nOver many'));
        expect(draft.body, isNot(contains('ignore me')));
        expect(draft.body, isNot(contains('Copyright notice')));
        expect(draft.body, isNot(contains('Home')));
      },
    );

    test('fetchWorkFromUrl decodes Windows-1251 HTML pages', () async {
      // "<title>Стих</title><p>Мороз</p>" with CP1251 Cyrillic bytes.
      final bytes = Uint8List.fromList([
        ...ascii.encode(
          '<html><head><meta charset="windows-1251"><title>',
        ),
        0xD1, 0xF2, 0xE8, 0xF5, // Стих
        ...ascii.encode('</title></head><body><p>'),
        0xCC, 0xEE, 0xF0, 0xEE, 0xE7, // Мороз
        ...ascii.encode('</p></body></html>'),
      ]);
      final client = MockClient((request) async {
        return http.Response.bytes(
          bytes,
          200,
          headers: {'content-type': 'text/html; charset=windows-1251'},
        );
      });
      final draft = await fetchWorkFromUrl(
        'https://example.ru/poem.html',
        client: client,
        isWeb: false,
      );
      expect(draft.title, 'Стих');
      expect(draft.body, 'Мороз');
      expect(draft.language, 'ru');
    });

    test(
      'fetchWorkFromUrl throws UrlImportCorsException on Web ClientException',
      () async {
        final client = MockClient((request) async {
          throw http.ClientException('XMLHttpRequest error.');
        });
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/blocked',
            client: client,
            isWeb: true,
          ),
          throwsA(isA<UrlImportCorsException>()),
        );
      },
    );
  });
}
