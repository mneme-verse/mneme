import 'dart:convert';
import 'dart:io';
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

    test('UrlImportException.toString returns message', () {
      expect(const UrlImportException('boom').toString(), 'boom');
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

    test(
      'extractWorkFromHtml decodes numeric/hex entities and title fallbacks',
      () {
        const htmlEntities = '''
        <html>
          <head><title>Sonnet 18 - Archive</title></head>
          <body>
            <h1>Sonnet 18</h1>
            <p>&#1040; &#x2014; &#0; &#99999999; &#x0; &#xFFFFFFF;</p>
          </body>
        </html>
      ''';
        final d1 = extractWorkFromHtml(
          htmlEntities,
          sourceUri: Uri.parse('https://example.com/sonnet-18'),
        );
        expect(d1.title, 'Sonnet 18');
        expect(d1.body, contains('А —'));
        expect(d1.body, contains('&#0;'));
        expect(d1.body, contains('&#99999999;'));
        expect(d1.body, contains('&#x0;'));
        expect(d1.body, contains('&#xFFFFFFF;'));

        const sepOnly =
            '<html><head><title>Only Title | Site</title></head> '
            '<body><p>Body line</p></body></html>';
        final d2 = extractWorkFromHtml(
          sepOnly,
          sourceUri: Uri.parse('https://example.com/only'),
        );
        expect(d2.title, 'Only Title');

        const noTitle = '<html><body><p>No title here</p></body></html>';
        final d3 = extractWorkFromHtml(
          noTitle,
          sourceUri: Uri.parse('https://example.com/works/sonnet-18'),
        );
        expect(d3.title, 'sonnet-18');

        final d4 = extractWorkFromHtml(
          noTitle,
          sourceUri: Uri.parse('https://example.com/'),
        );
        expect(d4.title, 'example.com');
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
      'fetchWorkFromUrl detects meta charset without header charset',
      () async {
        final comment = '<!-- ${'a' * 4200} -->';
        final bytes = Uint8List.fromList([
          ...ascii.encode(
            '<html><head><meta charset="windows-1251"><title>',
          ),
          0xD1, 0xF2, 0xE8, 0xF5, // Стих
          ...ascii.encode('</title></head><body>$comment<p>'),
          0xCC, 0xEE, 0xF0, 0xEE, 0xE7, // Мороз
          ...ascii.encode('</p></body></html>'),
        ]);
        final client = MockClient((request) async {
          return http.Response.bytes(
            bytes,
            200,
            headers: {'content-type': 'text/html'},
          );
        });
        final draft = await fetchWorkFromUrl(
          'https://example.ru/meta.html',
          client: client,
          isWeb: false,
        );
        expect(draft.title, 'Стих');
        expect(draft.body, 'Мороз');
      },
    );

    test(
      'fetchWorkFromUrl handles plain text, .md, and HTTP errors',
      () async {
        final mdClient = MockClient((request) async {
          return http.Response(
            '# Heading\n\nPoem line',
            200,
            headers: {'content-type': 'text/plain; charset=utf-8'},
          );
        });
        final d1 = await fetchWorkFromUrl(
          'https://example.com/',
          client: mdClient,
          isWeb: false,
        );
        expect(d1.title, 'Heading');
        expect(d1.body, 'Poem line');
        expect(d1.sourceUrl, 'https://example.com/');

        final d2 = await fetchWorkFromUrl(
          'https://example.com/notes/poem.md',
          client: mdClient,
          isWeb: false,
        );
        expect(d2.sourceUrl, 'https://example.com/notes/poem.md');

        final errClient = MockClient((request) async {
          return http.Response('Not found', 404);
        });
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/missing',
            client: errClient,
            isWeb: false,
          ),
          throwsA(
            isA<UrlImportException>().having(
              (e) => e.message,
              'message',
              contains('404'),
            ),
          ),
        );
      },
    );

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

    test(
      'fetchWorkFromUrl wraps non-web ClientException and generic errors',
      () async {
        final clientErr = MockClient((request) async {
          throw http.ClientException('network down');
        });
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/fail',
            client: clientErr,
            isWeb: false,
          ),
          throwsA(
            isA<UrlImportException>().having(
              (e) => e.message,
              'message',
              'network down',
            ),
          ),
        );

        final genericErr = MockClient((request) async {
          throw StateError('unexpected');
        });
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/fail',
            client: genericErr,
            isWeb: false,
          ),
          throwsA(
            isA<UrlImportException>().having(
              (e) => e.message,
              'message',
              contains('unexpected'),
            ),
          ),
        );
      },
    );

    test('fetchWorkFromUrl creates and closes default http.Client', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          '<html><head><title>Local</title></head>'
          '<body><p>Hello from server</p></body></html>',
        );
        await req.response.close();
      });

      final draft = await fetchWorkFromUrl(
        'http://127.0.0.1:${server.port}/poem',
        isWeb: false,
      );
      expect(draft.title, 'Local');
      expect(draft.body, 'Hello from server');
    });
  });
}
