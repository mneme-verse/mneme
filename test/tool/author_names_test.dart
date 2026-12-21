import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../tool/author_names.dart';

void main() {
  group('normalizeAuthorName', () {
    test('flips single-comma catalog inversion for non-Hungarian corpora', () {
      expect(
        normalizeAuthorName('Wordsworth, William', 'en'),
        'William Wordsworth',
      );
      expect(
        normalizeAuthorName('Logau, Friedrich von', 'de'),
        'Friedrich von Logau',
      );
      expect(
        normalizeAuthorName('Ершов, Пётр Павлович', 'ru'),
        'Пётр Павлович Ершов',
      );
      expect(
        normalizeAuthorName('Vrchlický, Jaroslav', 'cs'),
        'Jaroslav Vrchlický',
      );
    });

    test('strips comma without flipping for Hungarian', () {
      expect(normalizeAuthorName('Petőfi, Sándor', 'hu'), 'Petőfi Sándor');
      expect(normalizeAuthorName('Juhász, Gyula', 'hu'), 'Juhász Gyula');
    });

    test('preserves generational and title suffixes', () {
      expect(
        normalizeAuthorName('Holmes, Jr.', 'en'),
        'Holmes, Jr.',
      );
      expect(
        normalizeAuthorName('Dumas, Sr.', 'en'),
        'Dumas, Sr.',
      );
      expect(
        normalizeAuthorName('Henry, III', 'en'),
        'Henry, III',
      );
      expect(
        normalizeAuthorName('Kollár, ml.', 'cs'),
        'Kollár, ml.',
      );
      expect(
        normalizeAuthorName('Cranach, d. Ä.', 'de'),
        'Cranach, d. Ä.',
      );
      expect(
        normalizeAuthorName('Плиний, старший', 'ru'),
        'Плиний, старший',
      );
    });

    test(
      'strips trailing parenthetical disambiguator and collapses spaces',
      () {
        expect(
          normalizeAuthorName('  Ершов,  Пётр Павлович  (поэт) ', 'ru'),
          'Пётр Павлович Ершов',
        );
        expect(
          normalizeAuthorName('Smith, John (poet)', 'en'),
          'John Smith',
        );
      },
    );

    test('leaves multi-comma strings and empty sides unchanged', () {
      expect(
        normalizeAuthorName('A, B, C', 'en'),
        'A, B, C',
      );
      expect(
        normalizeAuthorName('OnlyLeft,', 'en'),
        'OnlyLeft,',
      );
      expect(
        normalizeAuthorName(',OnlyRight', 'en'),
        ',OnlyRight',
      );
    });
  });

  group('localizeAnonymous', () {
    test('localizes explicit anonymous tokens per corpus language', () {
      expect(localizeAnonymous('[anonymous]', 'ru'), 'Неизвестный автор');
      expect(localizeAnonymous('[Anonymous]', 'en'), 'Anonymous');
      expect(localizeAnonymous('anonymous', 'de'), 'Unbekannt');
      expect(localizeAnonymous('neznámý', 'cs'), 'Neznámý');
      expect(localizeAnonymous('[anonymous]', 'hu'), 'Ismeretlen szerző');
      expect(localizeAnonymous('[anonymous]', 'no'), 'Ukjent');
      expect(localizeAnonymous('[anonymous]', 'pt'), 'Anônimo');
      expect(localizeAnonymous('[anonymous]', 'sl'), 'Neznani avtor');
      expect(localizeAnonymous('[anonymous]', 'xx'), 'Anonymous');
    });

    test('does not match non-anonymous bracketed entities', () {
      expect(localizeAnonymous('[gymnasialsamfundet "Fram"]', 'no'), isNull);
      expect(localizeAnonymous('Wordsworth, William', 'en'), isNull);
    });
  });

  group('hasExpectedScript', () {
    test('validates Russian expects Cyrillic without ASCII Latin', () {
      expect(hasExpectedScript('Александр Блок', 'ru'), isTrue);
      expect(hasExpectedScript('Blok A.A.', 'ru'), isFalse);
      expect(hasExpectedScript('Блок A.A.', 'ru'), isFalse);
    });

    test('validates Latin corpora expect Latin without Cyrillic', () {
      expect(hasExpectedScript('William Wordsworth', 'en'), isTrue);
      expect(hasExpectedScript('Srečko Kosovel', 'sl'), isTrue);
      expect(hasExpectedScript('Lars Brænden', 'no'), isTrue);
      expect(hasExpectedScript('Александр Блок', 'en'), isFalse);
    });
  });

  group('AuthorNameResolver', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('author_names_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('applies precedence overrides > snapshot > anonymous > fallback', () {
      const resolver = AuthorNameResolver(
        langCode: 'ru',
        snapshot: {
          'Author A': 'Снапшот А',
          'Author B': 'Снапшот Б',
        },
        overrides: {
          'Author A': 'Оверрайд А',
        },
      );

      expect(resolver.resolve('Author A'), 'Оверрайд А');
      expect(resolver.resolve('Author B'), 'Снапшот Б');
      expect(resolver.resolve('[anonymous]'), 'Неизвестный автор');
      expect(resolver.resolve('Last, First'), 'First Last');
    });

    test('loads JSON snapshot and overrides from disk', () {
      final snapshotDir = Directory(path.join(tempDir.path, 'snapshots'))
        ..createSync();
      File(path.join(snapshotDir.path, 'ru.json')).writeAsStringSync(
        json.encode({
          'Blok A.A.': {
            'name': 'Александр Александрович Блок',
            'source': 'wikidata',
            'wiki': 'Q164765',
          },
          'Fedorov B.M.': {
            'name': 'Fedorov B.M.',
            'source': 'fallback',
          },
        }),
      );
      final overridesFile = File(path.join(tempDir.path, 'overrides.json'))
        ..writeAsStringSync(
          json.encode({
            'ru': {
              'Fedorov B.M.': 'Борис Михайлович Фёдоров',
            },
          }),
        );

      final resolver = AuthorNameResolver.load(
        langCode: 'ru',
        snapshotDir: snapshotDir.path,
        overridesPath: overridesFile.path,
      );

      expect(
        resolver.resolve('Blok A.A.'),
        'Александр Александрович Блок',
      );
      expect(
        resolver.resolve('Fedorov B.M.'),
        'Борис Михайлович Фёдоров',
      );
    });

    test('returns graceful fallback when files do not exist', () {
      final resolver = AuthorNameResolver.load(
        langCode: 'en',
        snapshotDir: path.join(tempDir.path, 'missing_dir'),
        overridesPath: path.join(tempDir.path, 'missing.json'),
      );
      expect(resolver.resolve('Byron, George'), 'George Byron');
      expect(resolver.resolve('[anonymous]'), 'Anonymous');
    });
  });

  group('WikidataAuthorClient', () {
    test('uses correct language chains per corpus', () {
      expect(wikidataLanguagesFor('no'), ['nb', 'nn', 'no', 'mul']);
      expect(wikidataLanguagesFor('ru'), ['ru']);
      expect(wikidataLanguagesFor('cs'), ['cs', 'mul']);
      expect(wikidataSitelinksFor('no'), ['nowiki', 'nnwiki']);
      expect(wikidataSitelinksFor('ru'), ['ruwiki']);
    });

    test('batches more than 50 Q-IDs and retries HTTP 429', () async {
      final requests = <Uri>[];
      final delays = <Duration>[];
      var firstCall = true;

      final mockClient = MockClient((request) async {
        requests.add(request.url);
        if (firstCall) {
          firstCall = false;
          return http.Response(
            'rate limited',
            429,
            headers: {'retry-after': '2'},
          );
        }
        final ids = request.url.queryParameters['ids']!.split('|');
        final entities = <String, dynamic>{
          for (final id in ids)
            id: {
              'id': id,
              'labels': {
                'en': {'language': 'en', 'value': 'Author $id'},
              },
              'claims': {
                'P569': [
                  {
                    'mainsnak': {
                      'datavalue': {
                        'value': {'time': '+1850-01-01T00:00:00Z'},
                      },
                    },
                  },
                ],
                'P570': [
                  {
                    'mainsnak': {
                      'datavalue': {
                        'value': {'time': '+1910-05-05T00:00:00Z'},
                      },
                    },
                  },
                ],
              },
            },
        };
        return http.Response(json.encode({'entities': entities}), 200);
      });

      final client = WikidataAuthorClient(
        client: mockClient,
        wait: (d) async => delays.add(d),
        requestDelay: Duration.zero,
      );

      final qids = List.generate(55, (i) => 'Q${i + 1}');
      final entities = await client.fetchEntities(qids, 'en');

      expect(entities, hasLength(55));
      expect(entities['Q1']?.born, 1850);
      expect(entities['Q1']?.died, 1910);
      // 1 retried + 1 success for batch 1 + 1 success for batch 2.
      expect(requests, hasLength(3));
      expect(delays, [const Duration(seconds: 2)]);
    });

    test('resolves SPARQL VIAF queries', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.host, 'query.wikidata.org');
        return http.Response(
          json.encode({
            'results': {
              'bindings': [
                {
                  'viaf': {'value': '307419607'},
                  'item': {'value': 'http://www.wikidata.org/entity/Q706752'},
                },
              ],
            },
          }),
          200,
        );
      });

      final client = WikidataAuthorClient(
        client: mockClient,
        wait: (_) async {},
        requestDelay: Duration.zero,
      );
      final map = await client.resolveViafToQid(['307419607']);
      expect(map, {
        '307419607': ['Q706752'],
      });
    });
  });

  group('AuthorResolutionService', () {
    test(
      'handles mul fallback, no mul for ru, sitelinks, and QA checks',
      () async {
        final mockClient = MockClient((request) async {
          if (request.url.host == 'query.wikidata.org') {
            return http.Response(
              json.encode({
                'results': {
                  'bindings': [
                    {
                      'viaf': {'value': '111'},
                      'item': {'value': 'http://www.wikidata.org/entity/Q101'},
                    },
                    {
                      'viaf': {'value': '222'},
                      'item': {'value': 'http://www.wikidata.org/entity/Q202'},
                    },
                  ],
                },
              }),
              200,
            );
          }

          final ids = request.url.queryParameters['ids']!.split('|');
          final langs = request.url.queryParameters['languages']!;
          final entities = <String, dynamic>{};
          for (final id in ids) {
            switch (id) {
              case 'Q452084':
                entities[id] = {
                  'id': id,
                  'labels': {
                    if (langs.contains('mul'))
                      'mul': {
                        'language': 'mul',
                        'value': 'Karel Havlíček Borovský',
                      },
                  },
                };
              case 'Q10':
                entities[id] = {
                  'id': id,
                  'labels': {
                    'nb': {'language': 'nb', 'value': 'Lars Brænden'},
                  },
                };
              case 'Q20':
                entities[id] = {
                  'id': id,
                  'labels': <String, dynamic>{},
                  'sitelinks': {
                    'ruwiki': {'title': 'Иванов, Фёдор Фёдорович (поэт)'},
                  },
                };
              case 'Q101':
                entities[id] = {
                  'id': id,
                  'labels': {
                    'ru': {'language': 'ru', 'value': 'Вильгельм Кюхельбекер'},
                  },
                  'claims': {
                    'P569': [
                      {
                        'mainsnak': {
                          'datavalue': {
                            'value': {'time': '+1797-06-10T00:00:00Z'},
                          },
                        },
                      },
                    ],
                    'P570': [
                      {
                        'mainsnak': {
                          'datavalue': {
                            'value': {'time': '+1846-08-11T00:00:00Z'},
                          },
                        },
                      },
                    ],
                  },
                };
              case 'Q202':
                entities[id] = {
                  'id': id,
                  'labels': {
                    'ru': {'language': 'ru', 'value': 'Фёдоров, Василий'},
                  },
                  'claims': {
                    'P569': [
                      {
                        'mainsnak': {
                          'datavalue': {
                            'value': {'time': '+1750-01-01T00:00:00Z'},
                          },
                        },
                      },
                    ],
                  },
                };
              case 'Q999':
                entities[id] = {
                  'id': id,
                  'labels': {
                    'ru': {'language': 'ru', 'value': 'Михаил Магницкий'},
                  },
                };
            }
          }
          return http.Response.bytes(
            utf8.encode(json.encode({'entities': entities})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final client = WikidataAuthorClient(
          client: mockClient,
          wait: (_) async {},
          requestDelay: Duration.zero,
        );
        final service = AuthorResolutionService(client);

        final csResult = await service.resolveCorpus(
          langCode: 'cs',
          authors: const [
            PoeTreeAuthorRecord(
              rawName: 'Havlíček Borovský, Karel',
              wiki: 'Q452084',
            ),
          ],
        );
        expect(
          csResult.snapshot['Havlíček Borovský, Karel']?.name,
          'Karel Havlíček Borovský',
        );
        expect(
          csResult.snapshot['Havlíček Borovský, Karel']?.source,
          'wikidata',
        );

        final noResult = await service.resolveCorpus(
          langCode: 'no',
          authors: const [
            PoeTreeAuthorRecord(rawName: 'Brænden, Lars', wiki: 'Q10'),
          ],
        );
        expect(noResult.snapshot['Brænden, Lars']?.name, 'Lars Brænden');

        final ruResult = await service.resolveCorpus(
          langCode: 'ru',
          authors: const [
            PoeTreeAuthorRecord(rawName: '[anonymous]'),
            PoeTreeAuthorRecord(rawName: 'Ivanov F.F.', wiki: 'Q20'),
            PoeTreeAuthorRecord(
              rawName: 'Kjuhelbeker V.K.',
              viaf: '111',
              born: 1797,
              died: 1846,
            ),
            PoeTreeAuthorRecord(
              rawName: 'Fedorov B.M.',
              viaf: '222',
              born: 1794,
              died: 1875,
            ),
            PoeTreeAuthorRecord(rawName: 'NoId Latin'),
            PoeTreeAuthorRecord(rawName: 'Magnitskij M.L.', wiki: 'Q999'),
            PoeTreeAuthorRecord(rawName: 'Magnitskaja N.L.', wiki: 'Q999'),
          ],
        );

        expect(ruResult.snapshot['[anonymous]']?.name, 'Неизвестный автор');
        expect(ruResult.snapshot['[anonymous]']?.source, 'anonymous');
        expect(
          ruResult.snapshot['Ivanov F.F.']?.name,
          'Фёдор Фёдорович Иванов',
        );
        expect(ruResult.snapshot['Ivanov F.F.']?.source, 'wikidata_sitelink');
        expect(
          ruResult.snapshot['Kjuhelbeker V.K.']?.name,
          'Вильгельм Кюхельбекер',
        );
        expect(ruResult.snapshot['Kjuhelbeker V.K.']?.source, 'viaf_wikidata');
        expect(ruResult.snapshot['Fedorov B.M.']?.source, 'fallback');
        expect(ruResult.qa.viafYearMismatches, hasLength(1));
        expect(ruResult.qa.viafYearMismatches.first.rawName, 'Fedorov B.M.');
        expect(ruResult.qa.duplicateWikiIds.keys, ['Q999']);
        expect(
          ruResult.qa.wrongScript.map((s) => s.split(' -> ').first),
          containsAll(['Fedorov B.M.', 'NoId Latin']),
        );

        final clearedDupResult = await service.resolveCorpus(
          langCode: 'ru',
          authors: const [
            PoeTreeAuthorRecord(rawName: 'Magnitskij M.L.', wiki: 'Q999'),
            PoeTreeAuthorRecord(rawName: 'Magnitskaja N.L.', wiki: 'Q999'),
          ],
          overrides: const {
            'Magnitskaja N.L.': 'Наталья Леонтьевна Магницкая',
          },
        );
        expect(clearedDupResult.qa.duplicateWikiIds, isEmpty);
        expect(clearedDupResult.overriddenCount, 1);
      },
    );
  });
}
