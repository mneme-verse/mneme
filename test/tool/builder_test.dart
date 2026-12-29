import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/corpus_shard_reader.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

// Import the builder tool file.
// Note: Since it's in tool/, we import it via relative path.
import '../../tool/author_names.dart';
import '../../tool/builder.dart';
import 'builder_test.mocks.dart';

@GenerateMocks([http.Client])
void main() {
  late MockClient mockClient;
  late Directory tempDir;

  setUp(() {
    mockClient = MockClient();
    tempDir = Directory.systemTemp.createTempSync('poetree_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('extractPoemData', () {
    test('extracts valid poem correctly', () {
      final json = {
        'title': 'Test Poem',
        'author': {'name': 'Test Author'},
        'body': [
          {'text': 'Line 1'},
          {'text': 'Line 2'},
        ],
        'year_created': 2024,
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['title'], 'Test Poem');
      expect(result['raw_authors'], ['Test Author']);
      expect(result['body'], 'Line 1\nLine 2');
      expect(result['year'], '2024');
    });

    test('accepts anonymous poems', () {
      final json = {
        'title': 'Anon Poem',
        'author': {'name': '[Anonymous]'},
        'body': [
          {'text': 'Body'},
        ],
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['title'], 'Anon Poem');
      expect(result['raw_authors'], ['[Anonymous]']);
    });

    test('handles list of authors', () {
      final json = {
        'title': 'Collab',
        'author': [
          {'name': 'A1'},
          {'name': 'A2'},
        ],
        'body': [
          {'text': 'Body'},
        ],
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['raw_authors'], ['A1', 'A2']);
    });

    test('handles missing optional fields', () {
      final json = {
        'title': 'Simple',
        'author': {'name': 'A'},
        'body': [
          {'text': 'B'},
        ],
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['year'], isNull);
      expect(result['alt_titles'], isNull);
    });

    test('skips poems without title', () {
      final json = {
        'author': {'name': 'A'},
        'body': [
          {'text': 'B'},
        ],
      };

      final result = extractPoemData(json, 'en');
      expect(result, isNull);
    });

    test('distinguishes id-less variants by title and body', () {
      Map<String, dynamic> poem(String title, String body) => {
        'title': title,
        'author': {'name': 'A'},
        'body': [
          {'text': body},
        ],
      };

      final first = extractPoemData(poem('Same', 'Body'), 'en');
      final variant = extractPoemData(poem('Same', 'Other body'), 'en');
      final twin = extractPoemData(poem('Same', 'Body'), 'en');

      expect(first, isNotNull);
      expect(variant, isNotNull);
      expect(first!['poemKey'], isNot(variant!['poemKey']));
      expect(twin!['poemKey'], first['poemKey']);
    });

    test('inserts blank lines between PoeTree stanza_id boundaries', () {
      final json = {
        'id': 'pu6-001-02',
        'title': 'Stanza Poem',
        'author': {'name': 'Author'},
        'body': [
          {'stanza_id': 0, 'text': 'Stanza one line one'},
          {'stanza_id': 0, 'text': 'Stanza one line two'},
          {'stanza_id': 1, 'text': 'Stanza two line one'},
          {'stanza_id': 1, 'text': 'Stanza two line two'},
          {'stanza_id': 1, 'text': 'Stanza two line three'},
          {'stanza_id': 2, 'text': 'Stanza three line one'},
        ],
      };

      final result = extractPoemData(json, 'ru');

      expect(result, isNotNull);
      expect(
        result!['body'],
        'Stanza one line one\n'
        'Stanza one line two\n\n'
        'Stanza two line one\n'
        'Stanza two line two\n'
        'Stanza two line three\n\n'
        'Stanza three line one',
      );
    });

    test('falls back to PoeTree REST API id_stanza key', () {
      final json = {
        'id': 42,
        'title': 'REST API Poem',
        'author': {'name': 'Author'},
        'body': [
          {'id_stanza': 1, 'text': 'First stanza'},
          {'id_stanza': 2, 'text': 'Second stanza'},
        ],
      };

      final result = extractPoemData(json, 'ru');

      expect(result, isNotNull);
      expect(result!['body'], 'First stanza\n\nSecond stanza');
    });

    test('does not duplicate blank lines already present between stanzas', () {
      final json = {
        'title': 'Spaced Poem',
        'author': {'name': 'Author'},
        'body': [
          {'stanza_id': 0, 'text': 'First'},
          {'stanza_id': 0, 'text': ''},
          {'stanza_id': 1, 'text': 'Second'},
          {'stanza_id': 2, 'text': ''},
          {'stanza_id': 2, 'text': 'Third'},
        ],
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['body'], 'First\n\nSecond\n\nThird');
    });

    test('keeps lines together when stanza_id is false, null, or omitted', () {
      final json = {
        'title': 'No Stanza IDs',
        'author': {'name': 'Author'},
        'body': [
          {'stanza_id': false, 'text': 'Line 1'},
          {'stanza_id': null, 'text': 'Line 2'},
          {'text': 'Line 3'},
          {'id_stanza': null, 'text': 'Line 4'},
        ],
      };

      final result = extractPoemData(json, 'en');

      expect(result, isNotNull);
      expect(result!['body'], 'Line 1\nLine 2\nLine 3\nLine 4');
    });

    test('defaults poemKey prefix to poetree when source_corpus is absent', () {
      final json = {
        'id': 'pu-123',
        'title': 'Classic',
        'author': {'name': 'Author'},
        'body': [
          {'text': 'Line 1'},
        ],
      };

      final result = extractPoemData(json, 'ru');

      expect(result, isNotNull);
      expect(result!['poemKey'], 'poetree:ru:pu-123');
    });

    test('uses source_corpus as poemKey prefix when provided', () {
      final json = {
        'id': 'ws-42',
        'source_corpus': 'wikisource',
        'title': 'Письмо матери',
        'author': {'name': 'Сергей Александрович Есенин'},
        'body': [
          {'stanza_id': 1, 'text': 'Ты жива ещё, моя старушка?'},
          {'stanza_id': 2, 'text': 'Пишут мне, что ты, тая тревогу,'},
        ],
      };

      final result = extractPoemData(json, 'ru');

      expect(result, isNotNull);
      expect(result!['poemKey'], 'wikisource:ru:ws-42');
      expect(result['raw_authors'], ['Сергей Александрович Есенин']);
      expect(
        result['body'],
        'Ты жива ещё, моя старушка?\n\nПишут мне, что ты, тая тревогу,',
      );
    });

    test('merges inline alt_titles with harvested titles without dupes', () {
      final json = {
        'id': 'ws-99',
        'source_corpus': 'wikisource',
        'title': 'З. Н. Гиппиус',
        'alt_titles': ['З. Н. Гиппиус (ранняя)', '  Дубль  ', ''],
        'author': {'name': 'Валерий Яковлевич Брюсов'},
        'body': [
          {'text': 'Твои стихи поют'},
        ],
      };

      final result = extractPoemData(json, 'ru', ['Дубль', 'Собранное']);

      expect(result, isNotNull);
      expect(jsonDecode(result!['alt_titles'] as String), [
        'З. Н. Гиппиус (ранняя)',
        'Дубль',
        'Собранное',
      ]);
    });

    test('resolves Cyrillic Wikisource author names without snapshot hit', () {
      const resolver = AuthorNameResolver(langCode: 'ru');

      expect(
        resolver.resolve('Сергей Александрович Есенин'),
        'Сергей Александрович Есенин',
      );
    });

    test('normalizes typography in title, body, and first_line', () {
      final consuela = extractPoemData({
        'id': 'ru-1',
        'title': '«Консуэла! -- Утешенье!..»',
        'author': {'name': 'Author'},
        'body': [
          {'text': 'Консуэла! -- Утешенье!..'},
          {'text': 'Вторая   строка...'},
        ],
      }, 'ru');
      expect(consuela, isNotNull);
      expect(consuela!['title'], 'Консуэла! — Утешенье!');
      expect(consuela['first_line'], isNull);
      expect(consuela['body'], 'Консуэла! — Утешенье!..\nВторая строка…');

      final window = extractPoemData({
        'id': 'ru-2',
        'title': '«...И снова подхожу к окну...»',
        'author': {'name': 'Author'},
        'body': [
          {'text': '...И снова подхожу к окну,'},
          {'text': 'Смотрю на небо -- тишина...'},
        ],
      }, 'ru');
      expect(window, isNotNull);
      expect(window!['title'], '…И снова подхожу к окну');
      expect(window['first_line'], isNull);
      expect(
        window['body'],
        '…И снова подхожу к окну,\nСмотрю на небо — тишина…',
      );

      final straightQuoted = extractPoemData({
        'id': 'ru-3',
        'title': '"Тоска" | "Но зачем же -- увы..."',
        'author': {'name': 'Author'},
        'body': [
          {'text': 'Но зачем же -- увы!'},
          {'text': 'Вторая строка'},
        ],
      }, 'ru');
      expect(straightQuoted, isNotNull);
      expect(straightQuoted!['title'], '«Тоска»');
      expect(straightQuoted['first_line'], 'Но зачем же — увы!');
    });

    test('normalizes and deduplicates alt_titles', () {
      final result = extractPoemData(
        {
          'id': 'ru-alt',
          'title': 'Стихотворение',
          'author': {'name': 'Author'},
          'body': [
            {'text': 'Строка -- раз'},
          ],
        },
        'ru',
        [
          'Вариант -- один...',
          'Вариант — один…',
          '  ',
          '\u200B',
          'Другой "вариант"',
        ],
      );

      expect(result, isNotNull);
      expect(jsonDecode(result!['alt_titles'] as String), [
        'Вариант — один…',
        'Другой «вариант»',
      ]);
    });

    test('drops posthumous source year_published fallback', () {
      final pushkin = extractPoemData({
        'id': 'plays-02',
        'title': 'Борис Годунов',
        'author': {'name': 'Пушкин', 'born': 1799, 'died': 1837},
        'body': [
          {'text': 'Line 1'},
        ],
        'source': {'year_published': 1937},
      }, 'ru');
      final kipling = extractPoemData({
        'id': 'kipling-1',
        'title': 'The Years Between',
        'author': {'name': 'Kipling', 'born': 1865, 'died': 1936},
        'body': [
          {'text': 'Line 1'},
        ],
        'source': {'year_published': 1959},
      }, 'en');

      expect(pushkin!['year'], isNull);
      expect(kipling!['year'], isNull);
    });

    test('keeps in-lifetime source year_published fallback', () {
      final keats = extractPoemData({
        'id': 'keats-1820',
        'title': 'Ode on a Grecian Urn',
        'author': {'name': 'Keats', 'born': 1795, 'died': 1821},
        'body': [
          {'text': 'Thou still unravish’d bride of quietness,'},
        ],
        'source': {'year_published': 1820},
      }, 'en');

      expect(keats!['year'], '1820');
    });

    test('drops posthumous year_created without falling back to published', () {
      final sonnet = extractPoemData({
        'id': 'ws-18',
        'title': 'Sonnet 18',
        'author': {'name': 'William Shakespeare', 'born': 1564, 'died': 1616},
        'body': [
          {'text': "Shall I compare thee to a summer's day?"},
        ],
        'year_created': 1923,
        'source': {'year_published': 1609},
      }, 'en');

      expect(sonnet!['year'], isNull);
    });

    test('drops pre-birth and under-age-5 year_created and keeps born + 5', () {
      Map<String, dynamic> poem(int yearCreated) => {
        'id': 'graves-$yearCreated',
        'title': 'Test',
        'author': {'name': 'C. L. Graves', 'born': 1856, 'died': 1944},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': yearCreated,
      };

      expect(extractPoemData(poem(1841), 'en')!['year'], isNull);
      expect(extractPoemData(poem(1860), 'en')!['year'], isNull);
      expect(extractPoemData(poem(1861), 'en')!['year'], '1861');
    });

    test('validates year_created ranges against author lifespan', () {
      final posthumous = extractPoemData({
        'id': 'zag-1',
        'title': 'Posthumous',
        'author': {'name': 'Zagorskij', 'born': 1804, 'died': 1824},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': [1825, 1830],
      }, 'ru');
      final preBirth = extractPoemData({
        'id': 'sob-1',
        'title': 'Pre-birth',
        'author': {'name': 'Sobolevskij', 'born': 1856, 'died': 1929},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': [1828, 1832],
      }, 'ru');
      final overlapping = extractPoemData({
        'id': 'mej-1',
        'title': 'Overlapping',
        'author': {'name': 'Mej', 'born': 1822, 'died': 1862},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': [1822, 1862],
      }, 'ru');

      expect(posthumous!['year'], isNull);
      expect(preBirth!['year'], isNull);
      expect(overlapping!['year'], '[1822,1862]');
    });

    test('parses string ISO born and died values', () {
      final poe = extractPoemData({
        'id': 'poe-1',
        'title': 'The Raven',
        'author': {
          'name': 'Edgar Allan Poe',
          'born': '1809-01-19',
          'died': '1849-10-07',
        },
        'body': [
          {'text': 'Once upon a midnight dreary'},
        ],
        'source': {'year_published': 1850},
      }, 'en');

      expect(poe!['year'], isNull);
    });

    test('ignores corrupted born > died lifespans and anonymous dates', () {
      final corrupted = extractPoemData({
        'id': 'shakh-1',
        'title': 'Corrupted Lifespan',
        'author': {'name': 'Shakhovskoy', 'born': 1877, 'died': 1846},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1832,
      }, 'ru');
      final anon = extractPoemData({
        'id': 'anon-1',
        'title': 'Anonymous Ballad',
        'author': {'name': 'Anonymous', 'born': 1759, 'died': 1796},
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1892,
      }, 'en');

      expect(corrupted!['year'], '1832');
      expect(anon!['year'], '1892');
    });

    test('uses minBorn/maxDied only when all non-anonymous authors dated', () {
      final bothDated = extractPoemData({
        'id': 'collab-1',
        'title': 'Both Dated',
        'author': [
          {'name': 'A1', 'born': 1800, 'died': 1850},
          {'name': 'A2', 'born': 1820, 'died': 1880},
        ],
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1870,
      }, 'en');
      final afterBoth = extractPoemData({
        'id': 'collab-2',
        'title': 'After Both',
        'author': [
          {'name': 'A1', 'born': 1800, 'died': 1850},
          {'name': 'A2', 'born': 1820, 'died': 1880},
        ],
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1881,
      }, 'en');
      final partiallyDated = extractPoemData({
        'id': 'collab-3',
        'title': 'Partially Dated',
        'author': [
          {'name': 'A1', 'born': 1800, 'died': 1850},
          {'name': 'A2'},
        ],
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1870,
      }, 'en');
      final withAnon = extractPoemData({
        'id': 'collab-4',
        'title': 'With Anonymous',
        'author': [
          {'name': 'A1', 'born': 1800, 'died': 1850},
          {'name': 'Anonymous', 'born': 1700, 'died': 1999},
        ],
        'body': [
          {'text': 'Line 1'},
        ],
        'year_created': 1860,
      }, 'en');

      expect(bothDated!['year'], '1870');
      expect(afterBoth!['year'], isNull);
      expect(partiallyDated!['year'], '1870');
      expect(withAnon!['year'], isNull);
    });
  });

  group('PoeTreeBuilder', () {
    test('downloadOrExtractCorpus downloads zip if not exists', () async {
      // Setup
      final builder = TestPoeTreeBuilder(
        client: mockClient,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      const zipUrl = 'https://zenodo.org/records/17414036/files/en.zip';

      when(mockClient.get(Uri.parse(zipUrl)))
          .thenAnswer((_) async => http.Response('zip-content', 200));

      // Execute
      await builder.downloadAndExtractCorpus(
        lang,
        'https://zenodo.org/records/17414036/files',
        tempDir,
      );

      // Verify
      verify(mockClient.get(Uri.parse(zipUrl))).called(1);
      expect(builder.extractedZips, hasLength(1));
      expect(builder.extractedZips.first, contains('en.zip'));

      // Verify zip file was written
      final zipFile = File(path.join(tempDir.path, 'en.zip'));
      expect(zipFile.existsSync(), isTrue);
      expect(zipFile.readAsStringSync(), 'zip-content');
    });

    test('download retries transient failures then succeeds', () async {
      final builder = TestPoeTreeBuilder(
        client: mockClient,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      const zipUrl = 'https://zenodo.org/records/17414036/files/en.zip';
      var calls = 0;
      when(mockClient.get(Uri.parse(zipUrl))).thenAnswer((_) async {
        calls++;
        if (calls == 1) return http.Response('try later', 504);
        return http.Response('zip-content', 200);
      });

      await builder.downloadAndExtractCorpus(
        lang,
        'https://zenodo.org/records/17414036/files',
        tempDir,
        waitForRetry: (_) async {},
      );

      expect(calls, 2);
      expect(builder.extractedZips, hasLength(1));
    });

    test('download gives up after repeated failures', () async {
      final builder = TestPoeTreeBuilder(
        client: mockClient,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      const zipUrl = 'https://zenodo.org/records/17414036/files/en.zip';
      var calls = 0;
      when(mockClient.get(Uri.parse(zipUrl))).thenAnswer((_) async {
        calls++;
        return http.Response('unavailable', 503);
      });

      final waits = <Duration>[];
      await builder.downloadAndExtractCorpus(
        lang,
        'https://zenodo.org/records/17414036/files',
        tempDir,
        waitForRetry: (delay) async => waits.add(delay),
      );

      expect(calls, 8);
      expect(waits.map((wait) => wait.inSeconds), [
        30,
        60,
        90,
        120,
        150,
        180,
        210,
      ]);
      expect(builder.extractedZips, isEmpty);
      expect(File(path.join(tempDir.path, 'en.zip')).existsSync(), isFalse);
    });

    test('downloadOrExtractCorpus skips download if zip exists', () async {
      // Setup
      final builder = TestPoeTreeBuilder(
        client: mockClient,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      File(path.join(tempDir.path, 'en.zip'))
          .writeAsStringSync('existing-content');

      // Execute
      await builder.downloadAndExtractCorpus(
        lang,
        'https://zenodo.org/records/17414036/files',
        tempDir,
      );

      // Verify
      verifyNever(mockClient.get(any));
      expect(builder.extractedZips, hasLength(1));
    });

    test(
      'downloadAndExtractCorpus restores from R2 hit without Zenodo',
      () async {
        final cache = FakeCorpusArchiveCache(
          stored: {poetreeCacheKey('en'): utf8.encode('cached-zip')},
        );
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
        );

        await builder.downloadAndExtractCorpus('en', zenodoBaseUrl, tempDir);

        verifyNever(mockClient.get(any));
        expect(cache.downloadedKeys, [
          poetreeCacheKey('en'),
          wikisourceCacheKey('en'),
        ]);
        expect(cache.uploadedKeys, isEmpty);
        expect(builder.extractedZips, hasLength(1));
        expect(
          File(path.join(tempDir.path, 'en.zip')).readAsStringSync(),
          'cached-zip',
        );
      },
    );

    test(
      'downloadAndExtractCorpus writes through to R2 on cache miss',
      () async {
        final cache = FakeCorpusArchiveCache();
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
        );
        const zipUrl = '$zenodoBaseUrl/en.zip';
        when(mockClient.get(Uri.parse(zipUrl)))
            .thenAnswer((_) async => http.Response('fresh-zip', 200));

        await builder.downloadAndExtractCorpus('en', zenodoBaseUrl, tempDir);

        verify(mockClient.get(Uri.parse(zipUrl))).called(1);
        expect(cache.downloadedKeys, [
          poetreeCacheKey('en'),
          wikisourceCacheKey('en'),
        ]);
        expect(cache.uploadedKeys, [poetreeCacheKey('en')]);
        expect(utf8.decode(cache.stored[poetreeCacheKey('en')]!), 'fresh-zip');
        expect(builder.extractedZips, hasLength(1));
      },
    );

    test(
      'downloadAndExtractCorpus falls back to Zenodo when R2 read throws',
      () async {
        final cache = FakeCorpusArchiveCache(
          downloadError: Exception('R2 down'),
        );
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
        );
        const zipUrl = '$zenodoBaseUrl/en.zip';
        when(mockClient.get(Uri.parse(zipUrl)))
            .thenAnswer((_) async => http.Response('zenodo-zip', 200));

        await builder.downloadAndExtractCorpus('en', zenodoBaseUrl, tempDir);

        verify(mockClient.get(Uri.parse(zipUrl))).called(1);
        expect(builder.extractedZips, hasLength(1));
        expect(
          File(path.join(tempDir.path, 'en.zip')).readAsStringSync(),
          'zenodo-zip',
        );
      },
    );

    test(
      'downloadAndExtractCorpus ignores R2 upload failure after download',
      () async {
        final cache = FakeCorpusArchiveCache(
          uploadError: Exception('R2 write failed'),
        );
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
        );
        const zipUrl = '$zenodoBaseUrl/en.zip';
        when(mockClient.get(Uri.parse(zipUrl)))
            .thenAnswer((_) async => http.Response('zenodo-zip', 200));

        await builder.downloadAndExtractCorpus('en', zenodoBaseUrl, tempDir);

        verify(mockClient.get(Uri.parse(zipUrl))).called(1);
        expect(builder.extractedZips, hasLength(1));
        expect(File(path.join(tempDir.path, 'en.zip')).existsSync(), isTrue);
      },
    );

    test(
      'downloadAndExtractCorpus re-fetches and re-uploads corrupt R2 zip',
      () async {
        final cache = FakeCorpusArchiveCache(
          stored: {poetreeCacheKey('en'): utf8.encode('corrupt-bytes')},
        );
        var extractCalls = 0;
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
          onExtract: (zipPath) async {
            extractCalls++;
            if (extractCalls == 1) {
              throw const FormatException('bad zip');
            }
          },
        );
        const zipUrl = '$zenodoBaseUrl/en.zip';
        when(mockClient.get(Uri.parse(zipUrl)))
            .thenAnswer((_) async => http.Response('good-zip', 200));

        await builder.downloadAndExtractCorpus('en', zenodoBaseUrl, tempDir);

        verify(mockClient.get(Uri.parse(zipUrl))).called(1);
        expect(extractCalls, 2);
        expect(cache.uploadedKeys, [poetreeCacheKey('en')]);
        expect(utf8.decode(cache.stored[poetreeCacheKey('en')]!), 'good-zip');
      },
    );

    test(
      'warmR2Cache skips existing keys and uploads missing archives',
      () async {
        final cache = FakeCorpusArchiveCache(
          stored: {poetreeCacheKey('no'): utf8.encode('already-there')},
        );
        final builder = TestPoeTreeBuilder(
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
        );
        final downloadedUrls = <String>[];

        await builder.warmR2Cache(
          tempDir,
          ['no', 'sl'],
          cleanZipAfter: true,
          waitForRetry: (_) async {},
          archiveDownloader: (url, dest) async {
            downloadedUrls.add(url);
            await dest.writeAsString('sl-zip');
            return true;
          },
          zipValidator: (_) => true,
        );

        expect(downloadedUrls, ['$zenodoBaseUrl/sl.zip']);
        expect(cache.uploadedKeys, [poetreeCacheKey('sl')]);
        expect(utf8.decode(cache.stored[poetreeCacheKey('sl')]!), 'sl-zip');
        expect(File(path.join(tempDir.path, 'sl.zip')).existsSync(), isFalse);
      },
    );

    test(
      'downloadAndExtractCorpus overlays cached Russian Wikisource archive',
      () async {
        final cache = FakeCorpusArchiveCache(
          stored: {
            poetreeCacheKey('ru'): utf8.encode('poetree-ru-zip'),
            wikisourceCacheKey('ru'): utf8.encode('wikisource-ru-zip'),
          },
        );
        final extractedZips = <String>[];
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
          zipExtractor: (zipPath, outDir) async {
            extractedZips.add(path.basename(zipPath));
            final ruDir = Directory(path.join(outDir, 'ru'))
              ..createSync(recursive: true);
            if (path.basename(zipPath).startsWith('wikisource_')) {
              File(path.join(ruDir.path, 'ws_1.json')).writeAsStringSync('{}');
            } else {
              File(path.join(ruDir.path, 'p_1.json')).writeAsStringSync('{}');
            }
          },
        );

        await builder.downloadAndExtractCorpus(
          'ru',
          'http://example.com',
          tempDir,
        );

        expect(cache.downloadedKeys, [
          poetreeCacheKey('ru'),
          wikisourceCacheKey('ru'),
        ]);
        expect(extractedZips, ['ru.zip', 'wikisource_ru.zip']);
        expect(
          File(path.join(tempDir.path, 'ru', 'ws_1.json')).existsSync(),
          isTrue,
        );
      },
    );

    test(
      'downloadAndExtractCorpus ignores missing Russian Wikisource overlay',
      () async {
        final cache = FakeCorpusArchiveCache(
          stored: {poetreeCacheKey('ru'): utf8.encode('poetree-ru-zip')},
        );
        final extractedZips = <String>[];
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          client: mockClient,
          dbOutputDir: tempDir.path,
          archiveCache: cache,
          zipExtractor: (zipPath, outDir) async {
            extractedZips.add(path.basename(zipPath));
            Directory(path.join(outDir, 'ru')).createSync(recursive: true);
            File(path.join(outDir, 'ru', 'p_1.json')).writeAsStringSync('{}');
          },
        );

        await builder.downloadAndExtractCorpus(
          'ru',
          'http://example.com',
          tempDir,
        );

        expect(cache.downloadedKeys, [
          poetreeCacheKey('ru'),
          wikisourceCacheKey('ru'),
        ]);
        expect(extractedZips, ['ru.zip']);
      },
    );

    test('builds database from json files', () async {
      // Setup
      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      final langDir = Directory(path.join(tempDir.path, lang))..createSync();

      // Create a mock poem JSON
      File(path.join(langDir.path, 'poem1.json')).writeAsStringSync(
        jsonEncode({
          'id': 1,
          'title': 'Test Poem',
          'author': {'name': 'Author'},
          'body': [
            {'text': 'Line 1'},
          ],
          'year_created': 2024,
          'duplicate': false,
        }),
      );

      // Execute
      await builder.buildDatabase(tempDir, [lang], {});

      // Verify
      final dbFile = File(path.join(tempDir.path, 'en.db'));
      expect(dbFile.existsSync(), isTrue);

      // Verify DB content
      final db = AppDatabase(NativeDatabase(dbFile));

      // Verify Poems
      final count = await db.poems.count().getSingle();
      expect(count, 1);

      final poem = await db.poems.select().getSingle();
      expect(poem.title, 'Test Poem');
      expect(poem.body, 'Line 1');
      expect(poem.authorNames, 'Author'); // Check denormalized name

      // Verify Authors
      final authors = await db.authors.select().get();
      expect(authors.length, 1);
      expect(authors.first.name, 'Author');
      expect(authors.first.poemCount, 1);

      // Verify PoemAuthors
      final poemAuthors = await db.poemAuthors.select().get();
      expect(poemAuthors.length, 1);
      expect(poemAuthors.first.poemId, poem.id);
      expect(poemAuthors.first.authorId, authors.first.id);

      await db.close();
    });

    test(
      'persists normalized typography into poems, poems_fts, and passages',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          minPoemsForStanzaCheck: 1,
        );
        const lang = 'ru';
        final langDir = Directory(path.join(tempDir.path, lang))..createSync();

        File(path.join(langDir.path, 'poem1.json')).writeAsStringSync(
          jsonEncode({
            'id': 'ru-typo-1',
            'title': '«Осенний вечер -- тишина...»',
            'author': {'name': 'Author'},
            'body': [
              {'stanza_id': 0, 'text': 'Листва кружится -- тишина...'},
              {'stanza_id': 1, 'text': '-- "Смотри, как светят звезды?.."'},
            ],
          }),
        );

        await builder.buildDatabase(tempDir, [lang], {});

        final dbFile = File(path.join(tempDir.path, 'ru.db'));
        final db = AppDatabase(NativeDatabase(dbFile));
        addTearDown(db.close);

        final poem = await db.poems.select().getSingle();
        expect(poem.title, '«Осенний вечер — тишина…»');
        expect(poem.firstLine, 'Листва кружится — тишина…');
        expect(
          poem.body,
          'Листва кружится — тишина…\n\n— «Смотри, как светят звезды?..»',
        );

        final ftsRows = await db
            .customSelect(
              'SELECT title, body, first_line FROM poems_fts '
              'WHERE poems_fts MATCH ?',
              variables: [drift.Variable.withString('тишина')],
            )
            .get();
        expect(ftsRows, hasLength(1));
        expect(
          ftsRows.single.read<String>('title'),
          '«Осенний вечер — тишина…»',
        );
        expect(
          ftsRows.single.read<String>('first_line'),
          'Листва кружится — тишина…',
        );
        expect(
          ftsRows.single.read<String>('body'),
          'Листва кружится — тишина…\n\n— «Смотри, как светят звезды?..»',
        );

        final passageRows = await db
            .customSelect('SELECT search_text FROM poem_passages')
            .get();
        expect(passageRows, hasLength(1));
        expect(
          passageRows.single.read<String>('search_text'),
          'листва кружится тишина смотри как светят звезды',
        );
      },
    );

    test('builds database correctly handling multiple authors', () async {
      // Setup
      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
      );
      const lang = 'en';
      final langDir = Directory(path.join(tempDir.path, lang))..createSync();

      // Poem 1: Two authors
      File(path.join(langDir.path, 'poem1.json')).writeAsStringSync(
        jsonEncode({
          'id': 1,
          'title': 'Collaborative Poem',
          'author': [
            {'name': 'Author One'},
            {'name': 'Author Two'},
          ],
          'body': [
            {'text': 'Body'},
          ],
          'year_created': 2024,
        }),
      );

      // Poem 2: One of the authors from Poem 1
      File(path.join(langDir.path, 'poem2.json')).writeAsStringSync(
        jsonEncode({
          'id': 2,
          'title': 'Solo Poem',
          'author': {'name': 'Author One'},
          'body': [
            {'text': 'Body'},
          ],
          'year_created': 2025,
        }),
      );

      // Execute
      await builder.buildDatabase(tempDir, [lang], {});

      final db = AppDatabase(
        NativeDatabase(File(path.join(tempDir.path, 'en.db'))),
      );

      // Verify Authors
      final authors = await db.authors.select().get();
      expect(authors.length, 2);

      final authorOne = authors.firstWhere((a) => a.name == 'Author One');
      final authorTwo = authors.firstWhere((a) => a.name == 'Author Two');

      expect(authorOne.poemCount, 2);
      expect(authorTwo.poemCount, 1);

      // Verify Poems
      final poem1 =
          await (db.poems.select()
                ..where((t) => t.title.equals('Collaborative Poem')))
              .getSingle();
      expect(poem1.authorNames, 'Author One, Author Two');

      final poem2 =
          await (db.poems.select()..where((t) => t.title.equals('Solo Poem')))
              .getSingle();
      expect(poem2.authorNames, 'Author One');

      // Verify Junction Table
      final links1 =
          await (db.poemAuthors.select()
                ..where((t) => t.poemId.equals(poem1.id)))
              .get();
      expect(links1.length, 2);
      expect(
        links1.map((l) => l.authorId),
        containsAll([authorOne.id, authorTwo.id]),
      );

      final links2 =
          await (db.poemAuthors.select()
                ..where((t) => t.poemId.equals(poem2.id)))
              .get();
      expect(links2.length, 1);
      expect(links2.first.authorId, authorOne.id);

      await db.close();
    });

    test('resolves authors via snapshot and overrides, merges variants, '
        'deduplicates per poem, and indexes FTS', () async {
      final snapshotDir = Directory(path.join(tempDir.path, 'author_names'))
        ..createSync();
      File(path.join(snapshotDir.path, 'ru.json')).writeAsStringSync(
        jsonEncode({
          'Sadovskoj B. A.': {
            'name': 'Борис Александрович Садовской',
            'source': 'wikidata',
            'wiki': 'Q4404810',
          },
          'Sadovskoj B.A.': {
            'name': 'Борис Александрович Садовской',
            'source': 'wikidata',
            'wiki': 'Q4404810',
          },
          'Fedorov B.M.': {'name': 'Wrong Name', 'source': 'fallback'},
        }),
      );
      final overridesFile =
          File(path.join(tempDir.path, 'author_overrides.json'))
            ..writeAsStringSync(
              jsonEncode({
                'ru': {'Fedorov B.M.': 'Борис Михайлович Фёдоров'},
              }),
            );

      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        authorNamesDir: snapshotDir.path,
        authorOverridesPath: overridesFile.path,
      );
      const lang = 'ru';
      final langDir = Directory(path.join(tempDir.path, lang))..createSync();

      // Both raw variants resolve to the same author on one poem.
      File(path.join(langDir.path, 'p1.json')).writeAsStringSync(
        jsonEncode({
          'id': 1,
          'title': 'Стихотворение 1',
          'author': [
            {'name': 'Sadovskoj B. A.'},
            {'name': 'Sadovskoj B.A.'},
          ],
          'body': [
            {'text': 'Строка 1'},
          ],
        }),
      );
      // Second poem by the second raw variant should merge count.
      File(path.join(langDir.path, 'p2.json')).writeAsStringSync(
        jsonEncode({
          'id': 2,
          'title': 'Стихотворение 2',
          'author': {'name': 'Sadovskoj B.A.'},
          'body': [
            {'text': 'Строка 2'},
          ],
        }),
      );
      // Override beats snapshot.
      File(path.join(langDir.path, 'p3.json')).writeAsStringSync(
        jsonEncode({
          'id': 3,
          'title': 'Стихотворение 3',
          'author': {'name': 'Fedorov B.M.'},
          'body': [
            {'text': 'Строка 3'},
          ],
        }),
      );
      // Anonymous marker is localized.
      File(path.join(langDir.path, 'p4.json')).writeAsStringSync(
        jsonEncode({
          'id': 4,
          'title': 'Стихотворение 4',
          'author': {'name': '[anonymous]'},
          'body': [
            {'text': 'Строка 4'},
          ],
        }),
      );

      await builder.buildDatabase(tempDir, [lang], {});

      final db = AppDatabase(
        NativeDatabase(File(path.join(tempDir.path, 'ru.db'))),
      );

      final authors = await db.authors.select().get();
      expect(authors, hasLength(3));
      final sadovskoj = authors.firstWhere(
        (a) => a.name == 'Борис Александрович Садовской',
      );
      final fedorov = authors.firstWhere(
        (a) => a.name == 'Борис Михайлович Фёдоров',
      );
      final anon = authors.firstWhere((a) => a.name == 'Неизвестный автор');
      expect(sadovskoj.poemCount, 2);
      expect(fedorov.poemCount, 1);
      expect(anon.poemCount, 1);

      final p1 =
          await (db.poems.select()
                ..where((t) => t.title.equals('Стихотворение 1')))
              .getSingle();
      expect(p1.authorNames, 'Борис Александрович Садовской');

      final p1Links =
          await (db.poemAuthors.select()..where((t) => t.poemId.equals(p1.id)))
              .get();
      expect(p1Links, hasLength(1));

      final ftsRows = await db
          .customSelect(
            'SELECT rowid FROM poems_fts WHERE poems_fts MATCH ?',
            variables: [drift.Variable.withString('Садовской')],
          )
          .get();
      expect(ftsRows, hasLength(2));

      await db.close();
    });

    test(
      'buildDatabase fails and removes db when corpus has zero stanza breaks',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          minPoemsForStanzaCheck: 2,
        );
        const lang = 'ru';
        final langDir = Directory(path.join(tempDir.path, lang))..createSync();

        for (var i = 1; i <= 2; i++) {
          File(path.join(langDir.path, 'p$i.json')).writeAsStringSync(
            jsonEncode({
              'id': 'flat-$i',
              'title': 'Poem $i',
              'author': {'name': 'Author'},
              'body': [
                {'stanza_id': 0, 'text': 'Line one'},
                {'stanza_id': 0, 'text': 'Line two'},
              ],
            }),
          );
        }

        await expectLater(
          builder.buildDatabase(tempDir, [lang], {}),
          throwsA(isA<StateError>()),
        );
        expect(File(path.join(tempDir.path, 'ru.db')).existsSync(), isFalse);
      },
    );

    test('buildDatabase succeeds when stanza_id breaks are present', () async {
      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        minPoemsForStanzaCheck: 2,
      );
      const lang = 'ru';
      final langDir = Directory(path.join(tempDir.path, lang))..createSync();

      File(path.join(langDir.path, 'p1.json')).writeAsStringSync(
        jsonEncode({
          'id': 'pu6-001-02',
          'title': 'Onegin',
          'author': {'name': 'Pushkin'},
          'body': [
            {'stanza_id': 0, 'text': 'First stanza line'},
            {'stanza_id': 1, 'text': 'Second stanza line'},
          ],
        }),
      );
      File(path.join(langDir.path, 'p2.json')).writeAsStringSync(
        jsonEncode({
          'id': 'single',
          'title': 'Short Poem',
          'author': {'name': 'Pushkin'},
          'body': [
            {'stanza_id': 0, 'text': 'Only stanza line'},
          ],
        }),
      );

      await builder.buildDatabase(tempDir, [lang], {});

      final dbFile = File(path.join(tempDir.path, 'ru.db'));
      expect(dbFile.existsSync(), isTrue);
      expect(PoeTreeBuilder.readCorpusBuildMarker(dbFile), isNotNull);

      final db = AppDatabase(NativeDatabase(dbFile));
      final onegin =
          await (db.poems.select()
                ..where((t) => t.poemKey.equals('poetree:ru:pu6-001-02')))
              .getSingle();
      expect(onegin.body, 'First stanza line\n\nSecond stanza line');
      await db.close();
    });

    test('generateManifest creates manifest with license', () async {
      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
      );
      // Create a dummy .db.gz file so generateManifest calculates hash/size and writes file
      File(path.join(tempDir.path, 'en.db.gz')).writeAsBytesSync([1, 2, 3]);

      await builder.generateManifest();

      final manifestFile = File(path.join(tempDir.path, 'manifest.json'));
      expect(manifestFile.existsSync(), isTrue);

      final content = manifestFile.readAsStringSync();
      final json = jsonDecode(content) as Map<String, dynamic>;

      expect(json.containsKey('license'), isFalse);
      // Check for language entry and name
      expect(json.containsKey('en'), isTrue);
      final enEntry = json['en'] as Map<String, dynamic>;
      expect(enEntry['name'], 'English');

      expect(enEntry.containsKey('license'), isTrue);
      final licenseParam = enEntry['license'] as Map<String, dynamic>;
      expect(licenseParam['text'], contains('CC BY-SA 4.0'));
      expect(licenseParam['text'], contains('10.5281/zenodo.17414036'));
      expect(
        licenseParam['url'],
        'https://creativecommons.org/licenses/by-sa/4.0/',
      );
    });

    test(
      'generateManifest reads uncompressed_size from sibling .db file',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
        );
        File(path.join(tempDir.path, 'en.db'))
            .writeAsBytesSync(List<int>.filled(10, 42));
        File(path.join(tempDir.path, 'en.db.gz')).writeAsBytesSync([1, 2, 3]);

        await builder.generateManifest();

        final manifestFile = File(path.join(tempDir.path, 'manifest.json'));
        final json =
            jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
        final enEntry = json['en'] as Map<String, dynamic>;

        expect(enEntry['size'], 3);
        expect(enEntry['uncompressed_size'], 10);
      },
    );

    test(
      'buildDatabases and generateManifest record Russian Wikisource license',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          authorNamesDir: path.join(tempDir.path, 'missing_snapshots'),
          authorOverridesPath: path.join(
            tempDir.path,
            'missing_overrides.json',
          ),
        );
        final langDir = Directory(path.join(tempDir.path, 'ru'))..createSync();
        File(path.join(langDir.path, 'ws_42.json')).writeAsStringSync(
          jsonEncode({
            'id': 'ws-42',
            'source_corpus': 'wikisource',
            'title': 'Берёза',
            'author': {'name': 'Сергей Александрович Есенин'},
            'body': [
              {'text': 'Белая берёза'},
              {'text': 'Под моим окном'},
            ],
          }),
        );

        await builder.buildDatabase(tempDir, ['ru'], const {});
        await builder.compressDatabases(['ru']);
        await builder.generateManifest();

        final ruDb = File(path.join(tempDir.path, 'ru.db'));
        expect(
          PoeTreeBuilder.readCorpusLicense(ruDb),
          'CC BY-SA 4.0 / PoeTree & Russian Wikisource',
        );

        final manifestFile = File(path.join(tempDir.path, 'manifest.json'));
        final json =
            jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
        final ruEntry = json['ru'] as Map<String, dynamic>;
        final licenseObj = ruEntry['license'] as Map<String, dynamic>;
        expect(licenseObj['text'], contains('Russian Wikisource'));
        expect(licenseObj['text'], contains('Wikimedia Foundation'));
        expect(
          licenseObj['url'],
          'https://creativecommons.org/licenses/by-sa/4.0/',
        );
      },
    );

    test(
      'buildDatabases and generateManifest record English Wikisource license',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          authorNamesDir: path.join(tempDir.path, 'missing_snapshots'),
          authorOverridesPath: path.join(
            tempDir.path,
            'missing_overrides.json',
          ),
        );
        final langDir = Directory(path.join(tempDir.path, 'en'))..createSync();
        File(path.join(langDir.path, 'ws_608877.json')).writeAsStringSync(
          jsonEncode({
            'id': 'ws-608877',
            'source_corpus': 'wikisource',
            'title': 'The Raven',
            'author': {'name': 'Edgar Allan Poe'},
            'body': [
              {'text': 'Once upon a midnight dreary'},
              {'text': 'While I pondered, weak and weary'},
            ],
          }),
        );

        await builder.buildDatabase(tempDir, ['en'], const {});
        await builder.compressDatabases(['en']);
        await builder.generateManifest();

        final enDb = File(path.join(tempDir.path, 'en.db'));
        expect(
          PoeTreeBuilder.readCorpusLicense(enDb),
          'CC BY-SA 4.0 / PoeTree & English Wikisource',
        );

        final manifestFile = File(path.join(tempDir.path, 'manifest.json'));
        final json =
            jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
        final enEntry = json['en'] as Map<String, dynamic>;
        final licenseObj = enEntry['license'] as Map<String, dynamic>;
        expect(licenseObj['text'], contains('English Wikisource'));
        expect(licenseObj['text'], contains('Wikimedia Foundation'));
        expect(
          licenseObj['url'],
          'https://creativecommons.org/licenses/by-sa/4.0/',
        );
      },
    );

    test('readCorpusLicense returns null for missing or corrupt db', () {
      expect(
        PoeTreeBuilder.readCorpusLicense(
          File(path.join(tempDir.path, 'does_not_exist.db')),
        ),
        isNull,
      );
      final corrupt = File(path.join(tempDir.path, 'corrupt.db'))
        ..writeAsStringSync('not a sqlite database');
      expect(PoeTreeBuilder.readCorpusLicense(corrupt), isNull);
    });

    test('compressDatabases only compresses selected languages', () async {
      // Track which files were compressed
      final compressedFiles = <String>[];

      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        compressor: (filePath) async {
          compressedFiles.add(path.basename(filePath));
        },
      );

      // Create multiple .db files
      File(path.join(tempDir.path, 'en.db')).writeAsBytesSync([1, 2, 3, 4]);
      File(path.join(tempDir.path, 'ru.db')).writeAsBytesSync([5, 6, 7, 8]);
      File(path.join(tempDir.path, 'fr.db')).writeAsBytesSync([9, 10, 11, 12]);

      // Compress only English database
      await builder.compressDatabases(['en']);

      // Verify only en.db was compressed
      expect(compressedFiles, ['en.db']);
    });

    test('compressDatabases handles multiple selected languages', () async {
      // Track which files were compressed
      final compressedFiles = <String>[];

      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        compressor: (filePath) async {
          compressedFiles.add(path.basename(filePath));
        },
      );

      // Create multiple .db files
      File(path.join(tempDir.path, 'en.db')).writeAsBytesSync([1, 2, 3, 4]);
      File(path.join(tempDir.path, 'ru.db')).writeAsBytesSync([5, 6, 7, 8]);
      File(path.join(tempDir.path, 'fr.db')).writeAsBytesSync([9, 10, 11, 12]);

      // Compress English and Russian databases
      await builder.compressDatabases(['en', 'ru']);

      // Verify en.db and ru.db were compressed, but not fr.db
      expect(compressedFiles.length, 2);
      expect(compressedFiles, containsAll(['en.db', 'ru.db']));
      expect(compressedFiles, isNot(contains('fr.db')));
    });

    test('compressDatabases skips if .zst exists', () async {
      // Track which files were compressed
      final compressedFiles = <String>[];

      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        compressor: (filePath) async {
          compressedFiles.add(path.basename(filePath));
        },
      );

      // Create .db and .db.zst files
      File(path.join(tempDir.path, 'en.db')).writeAsBytesSync([1, 2, 3, 4]);
      File(path.join(tempDir.path, 'en.db.zst')).writeAsBytesSync([5, 6, 7, 8]);

      // Attempt compression
      await builder.compressDatabases(['en']);

      // Verify no compression happened
      expect(compressedFiles, isEmpty);

      // Verify .db file is unchanged
      final dbContent = File(path.join(tempDir.path, 'en.db'))
          .readAsBytesSync();
      expect(dbContent, [1, 2, 3, 4]);
    });

    test('compressDatabases runs if .gz does not exist', () async {
      // Track which files were compressed
      final compressedFiles = <String>[];

      final builder = PoeTreeBuilder(
        resolvePoeTreeIds: false,
        dbOutputDir: tempDir.path,
        compressor: (filePath) async {
          compressedFiles.add(path.basename(filePath));
        },
      );

      // Create .db file only
      File(path.join(tempDir.path, 'en.db')).writeAsBytesSync([1, 2, 3, 4]);

      // Ensure .gz does not exist
      final gzFile = File(path.join(tempDir.path, 'en.db.gz'));
      if (gzFile.existsSync()) {
        gzFile.deleteSync();
      }

      // Attempt compression
      await builder.compressDatabases(['en']);

      // Verify compression happened
      expect(compressedFiles, ['en.db']);
    });
  });

  group('readCorpusBuildMarker', () {
    test('requires the completion marker', () {
      expect(
        PoeTreeBuilder.readCorpusBuildMarker(
          File('${tempDir.path}/missing.db'),
        ),
        isNull,
      );

      final partial = File('${tempDir.path}/partial.db');
      sqlite3.open(partial.path)
        ..execute('CREATE TABLE metadata (key TEXT, value TEXT);')
        ..execute("INSERT INTO metadata VALUES ('license', 'x');")
        ..close();
      expect(PoeTreeBuilder.readCorpusBuildMarker(partial), isNull);

      sqlite3.open(partial.path)
        ..execute("INSERT INTO metadata VALUES ('builder_complete', '1.0+2');")
        ..close();
      expect(PoeTreeBuilder.readCorpusBuildMarker(partial), '1.0+2');
    });

    test(
      'buildModularArtifacts generates catalog, shards, fts, and v4 manifest',
      () async {
        final popDir = Directory(path.join(tempDir.path, 'pop'))..createSync();
        File(path.join(popDir.path, 'en.json')).writeAsStringSync(
          jsonEncode({
            'authors': {'Sailor': 4200},
            'poems': {'poetree:en:m1': 1234},
          }),
        );
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          popularityDir: popDir.path,
          compressor: (filePath) async {
            final src = File(filePath);
            File(path.setExtension(filePath, '.db.gz'))
                .writeAsBytesSync(GZipCodec().encode(src.readAsBytesSync()));
          },
          minPoemsForStanzaCheck: 1,
        );
        const lang = 'en';
        final langDir = Directory(path.join(tempDir.path, lang))..createSync();
        File(path.join(langDir.path, 'p1.json')).writeAsStringSync(
          jsonEncode({
            'id': 'm1',
            'title': 'Sea Song',
            'author': {'name': 'Sailor'},
            'body': [
              {'stanza_id': 0, 'text': 'Waves roll across the deep blue sea'},
              {'stanza_id': 1, 'text': 'Wind carries every memory home'},
            ],
          }),
        );

        await builder.buildDatabase(tempDir, [lang], {});
        await builder.compressDatabases([lang]);
        await builder.buildModularArtifacts([lang], majorAuthorThreshold: 1);
        await builder.generateManifest();

        expect(
          File(path.join(tempDir.path, 'en.catalog.db.gz')).existsSync(),
          isTrue,
        );
        expect(
          File(path.join(tempDir.path, 'en.fts.db.gz')).existsSync(),
          isTrue,
        );
        final manifestJson = jsonDecode(
          File(path.join(tempDir.path, 'manifest.json')).readAsStringSync(),
        ) as Map<String, dynamic>;
        final en = manifestJson['en'] as Map<String, dynamic>;
        expect(en['schema_version'], corpusSchemaVersion);
        final modules = en['modules'] as Map<String, dynamic>;
        expect(modules['catalog'], isNotNull);
        expect(modules['fts'], isNotNull);
        final shards = modules['shards'] as Map<String, dynamic>;
        expect(shards, hasLength(1));

        // Round-trip: open catalog, read shard payload, merge into catalog.
        final catalogDb = AppDatabase(
          NativeDatabase(File(path.join(tempDir.path, 'en.catalog.db'))),
        );
        addTearDown(catalogDb.close);
        final before = (await catalogDb.select(catalogDb.poems).get()).single;
        final catalogAuthor =
            (await catalogDb.select(catalogDb.authors).get()).single;
        expect(before.bodyDownloaded, isFalse);
        expect(before.body, isEmpty);
        expect(before.popularity, 1234);
        expect(catalogAuthor.popularity, 4200);
        expect(before.firstLine, 'Waves roll across the deep blue sea');
        expect(before.lineCount, 2);

        // Verify L2 standalone FTS contains 5-column poems_fts with first_line.
        final ftsProbe = sqlite3.open(
          path.join(tempDir.path, 'en.fts.db'),
          mode: OpenMode.readOnly,
        );
        try {
          final ftsCols = ftsProbe
              .select('PRAGMA table_info(poems_fts)')
              .map((r) => r['name'] as String)
              .toList();
          expect(ftsCols, contains('first_line'));
          final idxRow = ftsProbe
              .select('SELECT first_line FROM poems_index WHERE poem_id = 1')
              .single;
          expect(idxRow['first_line'], 'Waves roll across the deep blue sea');

          // Contentless: no stored copy of poem or passage text.
          final tables = ftsProbe
              .select("SELECT name FROM sqlite_schema WHERE type = 'table'")
              .map((r) => r['name'] as String)
              .toSet();
          expect(tables, isNot(contains('poems_fts_content')));
          final passageCols = ftsProbe
              .select('PRAGMA table_info(poem_passages)')
              .map((r) => r['name'] as String)
              .toList();
          expect(passageCols, isNot(contains('search_text')));
          expect(
            passageCols,
            containsAll(['poem_id', 'poem_key', 'start_token', 'end_token']),
          );

          // The client's lexical, phrase and passage queries still resolve.
          final hit = ftsProbe.select(
            'SELECT pi.poem_key, bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0) '
            'AS s FROM poems_fts '
            'JOIN poems_index pi ON pi.poem_id = poems_fts.rowid '
            'WHERE poems_fts MATCH ?',
            ['"wav"*'],
          );
          expect(hit.single['poem_key'], isNotNull);
          final phrase = ftsProbe.select(
            'SELECT rowid FROM poems_fts WHERE poems_fts MATCH ?',
            ['body : "deep blue sea"'],
          );
          expect(phrase, hasLength(1));
          final passageHits = ftsProbe.select(
            'WITH hits AS (SELECT rowid, rank FROM passages_fts '
            'WHERE passages_fts MATCH ? ORDER BY rank LIMIT 5) '
            'SELECT p.poem_key, p.start_token, p.end_token FROM hits '
            'JOIN poem_passages p ON p.id = hits.rowid',
            ['"memory"'],
          );
          expect(passageHits, isNotEmpty);
        } finally {
          ftsProbe.close();
        }

        final shardEntry = shards.values.first as Map<String, dynamic>;
        final shardGz = File(
          path.join(tempDir.path, shardEntry['file'] as String),
        ).readAsBytesSync();
        final shardBytes = Uint8List.fromList(GZipCodec().decode(shardGz));
        final shardTmp = File(path.join(tempDir.path, 'probe_shard.db'))
          ..writeAsBytesSync(shardBytes);
        final shardProbe = sqlite3.open(shardTmp.path, mode: OpenMode.readOnly);
        try {
          final shardTables = shardProbe
              .select("SELECT name FROM sqlite_schema WHERE type = 'table'")
              .map((r) => r['name'] as String)
              .toSet();
          expect(shardTables, contains('shard_poems'));
          expect(shardTables, isNot(contains('shard_passages')));
        } finally {
          shardProbe.close();
        }
        final payload = await readShardPayloadBytes(
          shardBytes,
          shardKey: 'en_test',
        );
        expect(payload.passages, isNotEmpty);
        await catalogDb.mergeShardData(
          poemBodies: payload.poemBodies,
          passages: payload.passages,
        );

        final after = (await catalogDb.select(catalogDb.poems).get()).single;
        expect(after.bodyDownloaded, isTrue);
        expect(after.body, contains('Waves roll across the deep blue sea'));
        expect(after.firstLine, 'Waves roll across the deep blue sea');
        expect(after.lineCount, 2);
      },
    );

    test(
      'buildModularArtifacts backfills line_count when source DB lacks column',
      () async {
        const lang = 'en';
        final legacyDbPath = path.join(tempDir.path, '$lang.db');
        sqlite3.open(legacyDbPath)
          ..execute('''
            CREATE TABLE poems (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              author_names TEXT NOT NULL,
              body TEXT NOT NULL,
              year TEXT,
              alt_titles TEXT,
              poem_key TEXT NOT NULL UNIQUE,
              language TEXT NOT NULL,
              content_hash TEXT NOT NULL,
              first_line TEXT
            )
          ''')
          ..execute('''
            CREATE TABLE authors (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL,
              poem_count INTEGER NOT NULL DEFAULT 0
            )
          ''')
          ..execute('''
            CREATE TABLE poem_authors (
              poem_id INTEGER NOT NULL,
              author_id INTEGER NOT NULL,
              PRIMARY KEY (poem_id, author_id)
            )
          ''')
          ..execute('''
            CREATE TABLE metadata (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''')
          ..execute('''
            CREATE TABLE poem_passages (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              poem_id INTEGER NOT NULL,
              start_token INTEGER NOT NULL,
              end_token INTEGER NOT NULL,
              search_text TEXT NOT NULL
            )
          ''')
          ..execute(
            'INSERT INTO authors (id, name, poem_count) '
            "VALUES (1, 'Legacy Poet', 1)",
          )
          ..execute(
            'INSERT INTO poems (id, title, author_names, body, poem_key, '
            "language, content_hash, first_line) VALUES (1, 'Legacy', "
            "'Legacy Poet', 'First line\n\nSecond line\nThird line', "
            "'poetree:en:legacy1', 'en', '${'a' * 64}', 'First line')",
          )
          ..execute('INSERT INTO poem_authors VALUES (1, 1)')
          ..close();

        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          compressor: (filePath) async {
            final src = File(filePath);
            File(path.setExtension(filePath, '.db.gz'))
                .writeAsBytesSync(GZipCodec().encode(src.readAsBytesSync()));
          },
          minPoemsForStanzaCheck: 1,
        );
        await builder.buildModularArtifacts([lang], majorAuthorThreshold: 1);

        final catalogDb = AppDatabase(
          NativeDatabase(File(path.join(tempDir.path, 'en.catalog.db'))),
        );
        addTearDown(catalogDb.close);
        final row = (await catalogDb.select(catalogDb.poems).get()).single;
        expect(row.bodyDownloaded, isFalse);
        expect(row.lineCount, 3);
      },
    );

    test('extractPoemData captures positive integer id_ as poetree_id', () {
      final result = extractPoemData({
        'id': 'pu3-188',
        'id_': 39044,
        'title': 'Test Poem',
        'author': {'name': 'Pushkin'},
        'body': [
          {'text': 'Line 1'},
        ],
      }, 'ru');
      expect(result, isNotNull);
      expect(result!['poemKey'], 'poetree:ru:pu3-188');
      expect(result['poetree_id'], 39044);
      expect(result['line_count'], 1);
    });

    test('fetchPoeTreePoemIds maps JSON id to numeric id_ via API', () async {
      when(
        mockClient.get(
          Uri.https('poetree.org', '/api/sources', {'corpus': 'ru'}),
        ),
      ).thenAnswer(
        (_) async => http.Response(
          json.encode([
            {'id_': 152},
          ]),
          200,
        ),
      );
      when(
        mockClient.get(
          Uri.https('poetree.org', '/api/poems', {
            'corpus': 'ru',
            'id_source': '152',
          }),
        ),
      ).thenAnswer(
        (_) async => http.Response(
          json.encode([
            {'id': 'pu3-188', 'id_': 39044},
            {'id': 'ignored', 'id_': 0},
          ]),
          200,
        ),
      );

      final ids = await fetchPoeTreePoemIds('ru', client: mockClient);
      expect(ids, {'pu3-188': 39044});
    });

    test(
      'generateManifest emits catalog-primary .zst entry when no full pack '
      'exists',
      () async {
        final builder = PoeTreeBuilder(
          resolvePoeTreeIds: false,
          dbOutputDir: tempDir.path,
          minPoemsForStanzaCheck: 1,
        );
        const lang = 'ru';
        final langDir = Directory(path.join(tempDir.path, lang))..createSync();
        File(path.join(langDir.path, 'p1.json')).writeAsStringSync(
          jsonEncode({
            'id': 'm1',
            'title': 'Берёза',
            'author': {'name': 'Есенин'},
            'body': [
              {'stanza_id': 0, 'text': 'Белая берёза под моим окном'},
              {'stanza_id': 1, 'text': 'Принакрылась снегом, точно серебром'},
            ],
          }),
        );

        await builder.buildDatabase(tempDir, [lang], {});
        await builder.buildModularArtifacts([lang], majorAuthorThreshold: 1);
        await builder.generateManifest();

        final manifest = jsonDecode(
          File(path.join(tempDir.path, 'manifest.json')).readAsStringSync(),
        ) as Map<String, dynamic>;
        final ru = manifest['ru'] as Map<String, dynamic>;
        expect(ru['file'], 'ru.catalog.db.zst');
        expect(ru['schema_version'], corpusSchemaVersion);
        final modules = ru['modules'] as Map<String, dynamic>;
        expect(
          (modules['catalog'] as Map<String, dynamic>)['file'],
          'ru.catalog.db.zst',
        );
        expect(
          (modules['fts'] as Map<String, dynamic>)['file'],
          'ru.fts.db.zst',
        );
        final shards = modules['shards'] as Map<String, dynamic>;
        expect(shards, hasLength(1));
        expect(
          (shards.values.first as Map<String, dynamic>)['file'],
          endsWith('.db.zst'),
        );
      },
    );
  });
}

class TestPoeTreeBuilder extends PoeTreeBuilder {
  factory TestPoeTreeBuilder({
    http.Client? client,
    String? dbOutputDir,
    CorpusArchiveCache? archiveCache,
    Future<void> Function(String zipPath)? onExtract,
  }) {
    final extractedZips = <String>[];
    return TestPoeTreeBuilder._(
      extractedZips: extractedZips,
      zipExtractor: (zipPath, destPath) async {
        extractedZips.add(zipPath);
        if (onExtract != null) {
          await onExtract(zipPath);
        }
      },
      client: client,
      dbOutputDir: dbOutputDir ?? 'assets/database',
      archiveCache: archiveCache,
    );
  }

  TestPoeTreeBuilder._({
    required this.extractedZips,
    required super.zipExtractor,
    super.client,
    super.dbOutputDir,
    super.archiveCache,
  }) : super(resolvePoeTreeIds: false);

  final List<String> extractedZips;
}

class FakeCorpusArchiveCache implements CorpusArchiveCache {
  FakeCorpusArchiveCache({
    Map<String, List<int>>? stored,
    this.downloadError,
    this.uploadError,
  }) : stored = stored ?? <String, List<int>>{};

  final Map<String, List<int>> stored;
  final Exception? downloadError;
  final Exception? uploadError;
  final List<String> downloadedKeys = <String>[];
  final List<String> uploadedKeys = <String>[];

  @override
  Future<bool> download(String key, File destination) async {
    downloadedKeys.add(key);
    if (downloadError != null) {
      throw downloadError!;
    }
    final bytes = stored[key];
    if (bytes == null) return false;
    await destination.writeAsBytes(bytes);
    return true;
  }

  @override
  Future<bool> exists(String key) async => stored.containsKey(key);

  @override
  Future<void> upload(String key, File source) async {
    uploadedKeys.add(key);
    if (uploadError != null) {
      throw uploadError!;
    }
    stored[key] = await source.readAsBytes();
  }

  @override
  void close() {}
}
