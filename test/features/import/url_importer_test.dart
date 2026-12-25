import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';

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
      'extractWorkFromHtml extracts meta, preserves breaks, strips noise and '
      'duplicate h1',
      () {
        const html = '''
        <!doctype html>
        <html>
          <head>
            <title>The Raven | Poetry Archive</title>
            <meta property="og:title" content="The Raven">
            <meta name="author" content="Edgar Allan Poe">
            <meta name="citation_publication_date" content="1845-01-29">
            <style>.hidden { display: none; }</style>
            <script>console.log("ignore me");</script>
          </head>
          <body>
            <nav><a href="/">Home</a></nav>
            <div role="banner">Site banner</div>
            <div hidden>Hidden secret</div>
            <div style="display: none">Css hidden</div>
            <div class="breadcrumb"><a href="/poems">Poems</a></div>
            <article>
              <h1>The Raven</h1>
              <p>Once upon a midnight dreary,<br>
              while I pondered, weak and weary &amp; tired.</p>
              <p>Over many a quaint and curious volume of forgotten lore.</p>
            </article>
            <div class="author-bio">Bio text to drop</div>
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
        expect(draft.year, '1845');
        expect(draft.language, 'en');
        expect(draft.sourceUrl, 'https://example.com/raven');
        expect(draft.body, isNot(startsWith('The Raven\n')));
        expect(
          draft.body,
          contains('while I pondered, weak and weary & tired.'),
        );
        expect(draft.body, contains('midnight dreary,\nwhile I pondered'));
        expect(draft.body, contains('tired.\n\nOver many'));
        expect(draft.body, isNot(contains('ignore me')));
        expect(draft.body, isNot(contains('Copyright notice')));
        expect(draft.body, isNot(contains('Site banner')));
        expect(draft.body, isNot(contains('Hidden secret')));
        expect(draft.body, isNot(contains('Css hidden')));
        expect(draft.body, isNot(contains('Bio text')));
        expect(draft.body, isNot(contains('Home')));
      },
    );

    test('extractWorkFromHtml handles title fallbacks and HTML5 entities', () {
      const htmlEntities = '''
        <html>
          <head><title>Sonnet 18 - Archive</title></head>
          <body>
            <h1>Sonnet 18</h1>
            <p>&#1040; &#x2014; &laquo;test&raquo;</p>
          </body>
        </html>
      ''';
      final d1 = extractWorkFromHtml(
        htmlEntities,
        sourceUri: Uri.parse('https://example.com/sonnet-18'),
      );
      expect(d1.title, 'Sonnet 18');
      expect(d1.body, contains('А — «test»'));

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
    });

    test('extractWorkFromHtml respects robots noarchive meta tag', () {
      const html = '''
        <html>
          <head><meta name="robots" content="index, noarchive"></head>
          <body><p>Protected text</p></body>
        </html>
      ''';
      expect(
        () => extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/protected'),
        ),
        throwsA(
          isA<UrlImportException>().having(
            (e) => e.message,
            'message',
            contains('archiving'),
          ),
        ),
      );
    });

    test(
      'extractWorkFromHtml extracts JSON-LD (@graph, list, authors, body)',
      () {
        const html = r'''
        <html>
          <head>
            <script type="application/ld+json">{ invalid json</script>
            <script type="application/ld+json">
              [
                {
                  "@graph": [
                    {
                      "@type": "Poem",
                      "headline": "Winter Morning",
                      "author": [
                        {"name": "A. Pushkin"},
                        "Translator"
                      ],
                      "datePublished": "1829-01-01",
                      "articleBody": "Frost and sun, a wondrous day!\nStill you doze, my lovely friend."
                    }
                  ]
                }
              ]
            </script>
          </head>
          <body><p>Fallback short</p></body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/winter'),
        );
        expect(draft.title, 'Winter Morning');
        expect(draft.author, 'A. Pushkin, Translator');
        expect(draft.year, '1829');
        expect(draft.body, contains('Frost and sun'));
        expect(draft.hiddenBlocks, isEmpty);
      },
    );

    test('extractWorkFromHtml extracts Microdata and line-per-div poetry', () {
      const html = '''
        <html>
          <body>
            <div class="wrapper-poem-container">
              <div itemprop="headline">Micro Poem</div>
              <meta itemprop="author" content="Micro Author">
              <time itemprop="datePublished" datetime="1912">1912</time>
              <div itemprop="text" class="poem">
                <div>First line of the poem</div>
                <div>Second line of the poem</div>
                <div>Third line of the poem</div>
                <div>Fourth line of the poem</div>
              </div>
            </div>
          </body>
        </html>
      ''';
      final draft = extractWorkFromHtml(
        html,
        sourceUri: Uri.parse('https://example.com/micro'),
      );
      expect(draft.title, 'Micro Poem');
      expect(draft.author, 'Micro Author');
      expect(draft.year, '1912');
      expect(
        draft.body,
        'First line of the poem\n'
        'Second line of the poem\n'
        'Third line of the poem\n'
        'Fourth line of the poem',
      );
    });

    test(
      'extractWorkFromHtml scores poetic container and keeps recoverable '
      'hidden edge blocks',
      () {
        const commentary =
            'This is a long editorial commentary paragraph about the poem and '
            'its literary context across the nineteenth century. Critics often '
            'note its musicality and imagery. Students study this passage for '
            'rhythm, metaphor, and historical background in modern literature '
            'classes everywhere today.';
        const html =
            '''
        <html>
          <head><title>Poem</title></head>
          <body>
            <main role="main">
              <p><a href="/a">Back</a> <a href="/b">Index</a></p>
              <p>Share</p>
              <p>First stanza line one here<br>
              First stanza line two here</p>
              <p>Second stanza line one here<br>
              Second stanza line two here</p>
              <p>Comments</p>
              <p>$commentary</p>
            </main>
            <div class="links">
              <p><a href="/1">Link one</a> <a href="/2">Link two</a></p>
            </div>
          </body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/poem'),
        );
        expect(draft.body, contains('First stanza line one here'));
        expect(draft.body, contains('Second stanza line two here'));
        expect(draft.body, isNot(contains('Share')));
        expect(draft.body, isNot(contains('Comments')));
        expect(draft.body, isNot(contains('editorial commentary')));
        expect(
          draft.hiddenBlocks.where(
            (b) => b.placement == HiddenBlockPlacement.top,
          ),
          hasLength(2),
        );
        expect(
          draft.hiddenBlocks.where(
            (b) => b.placement == HiddenBlockPlacement.bottom,
          ),
          hasLength(2),
        );
      },
    );

    test(
      'extractWorkFromHtml keeps all blocks when every block looks '
      'low confidence',
      () {
        const html = '''
        <html>
          <body>
            <article>
              <p><a href="/1">One</a></p>
              <p><a href="/2">Two</a></p>
            </article>
          </body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/links'),
        );
        expect(draft.body, 'One\n\nTwo');
        expect(draft.hiddenBlocks, isEmpty);
      },
    );

    test(
      'extractWorkFromHtml handles empty body and JSON-LD string author',
      () {
        const html = '''
        <html>
          <head>
            <script type="application/ld+json">
              {"name": "Solo", "author": "Solo Author", "dateCreated": "2020"}
            </script>
          </head>
          <body><div></div></body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/solo'),
        );
        expect(draft.title, 'Solo');
        expect(draft.author, 'Solo Author');
        expect(draft.year, '2020');
        expect(draft.body, isEmpty);
      },
    );

    test(
      'extractWorkFromHtml preserves nested wrapper and inline text before div',
      () {
        const html = '''
        <html>
          <body>
            <section>
              <div class="comments-wrapper">
                <article class="poem-body">
                  <div class="outer-wrap">
                    <div class="poem">
                      <div><span>Lead text</span><div>Second line</div></div>
                      <p>Kept line one<br>Kept line two</p>
                    </div>
                  </div>
                </article>
              </div>
            </section>
          </body>
        </html>
      ''';
        final draft = extractWorkFromHtml(
          html,
          sourceUri: Uri.parse('https://example.com/wrapped'),
        );
        expect(draft.body, contains('Lead text\nSecond line'));
        expect(draft.body, contains('Kept line one\nKept line two'));
      },
    );

    test('fetchWorkFromUrl decodes Windows-1251 HTML pages', () async {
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
      'fetchWorkFromUrl handles plain text, .md, 403/429, 404, and >2MB limit',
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

        final blockedClient = MockClient(
          (request) async => http.Response('Forbidden', 403),
        );
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/blocked',
            client: blockedClient,
            isWeb: false,
          ),
          throwsA(
            isA<UrlImportException>().having(
              (e) => e.message,
              'message',
              allOf(contains('403'), contains('Copy the text')),
            ),
          ),
        );

        final errClient = MockClient(
          (request) async => http.Response('Not found', 404),
        );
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

        final largeClient = MockClient(
          (request) async => http.Response.bytes(
            Uint8List(maxImportResponseBytes + 1),
            200,
            headers: {'content-type': 'text/html'},
          ),
        );
        await expectLater(
          fetchWorkFromUrl(
            'https://example.com/huge',
            client: largeClient,
            isWeb: false,
          ),
          throwsA(
            isA<UrlImportException>().having(
              (e) => e.message,
              'message',
              contains('too large'),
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
