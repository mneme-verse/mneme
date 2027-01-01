import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  final dataDir = Platform.environment['MNEME_REAL_DATA_DIR'];
  final hasRealData =
      dataDir != null && dataDir.isNotEmpty && Directory(dataDir).existsSync();

  group(
    'real corpus search (data-v1.0+17)',
    skip: hasRealData
        ? false
        : 'Set MNEME_REAL_DATA_DIR to an unpacked real data release directory',
    () {
      late AppDatabase ruDb;
      late AppDatabase enDb;
      late SqliteFtsDatabase ruFts;
      late SqliteFtsDatabase enFts;
      late SemanticSearchService semBoth;
      late SemanticSearchService semRuOnly;
      late PoetryRepository repoL0;
      late PoetryRepository repoL2;
      late PoetryRepository repoL0Sem;
      late PoetryRepository repoL2Sem;
      late PoetryRepository repoRuL2SemEnL0;
      late PoetryRepository repoRuL0SemEnL2;

      setUpAll(() async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final dir = dataDir!;
        ruDb = AppDatabase(
          NativeDatabase(
            File('$dir/ru.catalog.db'),
            setup: (raw) => raw.execute('PRAGMA query_only = ON'),
          ),
        );
        enDb = AppDatabase(
          NativeDatabase(
            File('$dir/en.catalog.db'),
            setup: (raw) => raw.execute('PRAGMA query_only = ON'),
          ),
        );
        ruFts = SqliteFtsDatabase(
          sqlite.sqlite3.open(
            '$dir/ru.fts.db',
            mode: sqlite.OpenMode.readOnly,
          ),
        );
        enFts = SqliteFtsDatabase(
          sqlite.sqlite3.open(
            '$dir/en.fts.db',
            mode: sqlite.OpenMode.readOnly,
          ),
        );

        final gunzippedCache = <String, Uint8List>{
          for (final id in [
            defaultEmbeddingModelId,
            vectorIndexFileFor('ru'),
            vectorIndexFileFor('en'),
          ])
            id: Uint8List.fromList(
              gzip.decode(File('$dir/$id').readAsBytesSync()),
            ),
        };

        Future<SemanticSearchService> makeSem(Set<String> langs) async {
          final allowed = <String>{
            defaultEmbeddingModelId,
            for (final lang in langs) vectorIndexFileFor(lang),
          };
          final service = SemanticSearchService(
            isModulePresent: _presentIn(dir, allowed),
            readModuleBytes: (id) async => gunzippedCache[id],
          );
          await service.search('warmup', langs.toList(), limit: 5);
          return service;
        }

        semBoth = await makeSem({'ru', 'en'});
        semRuOnly = await makeSem({'ru'});

        final sanity = await semBoth.search(
          'белеет парус одинокий',
          ['ru'],
          limit: 5,
        );
        expect(sanity, isNotEmpty, reason: 'semantic model failed to load');

        final dbs = {'ru': ruDb, 'en': enDb};
        repoL0 = PoetryRepository.multi(dbs);
        repoL2 = PoetryRepository.multi(
          dbs,
          ftsDatabases: {'ru': ruFts, 'en': enFts},
        );
        repoL0Sem = PoetryRepository.multi(dbs, semanticSearch: semBoth);
        repoL2Sem = PoetryRepository.multi(
          dbs,
          ftsDatabases: {'ru': ruFts, 'en': enFts},
          semanticSearch: semBoth,
        );
        repoRuL2SemEnL0 = PoetryRepository.multi(
          dbs,
          ftsDatabases: {'ru': ruFts},
          semanticSearch: semRuOnly,
        );
        repoRuL0SemEnL2 = PoetryRepository.multi(
          dbs,
          ftsDatabases: {'en': enFts},
          semanticSearch: semRuOnly,
        );
      });

      tearDownAll(() async {
        await ruFts.close();
        await enFts.close();
        await ruDb.close();
        await enDb.close();
      });

      Future<SearchPoemsResult> runTimed(
        String label,
        PoetryRepository repo,
        String query,
        List<String> langs, {
        int limit = 20,
        int? maxMs,
      }) async {
        final sw = Stopwatch()..start();
        final result = await repo.searchPoemsWithConfidence(
          query,
          langs,
          limit: limit,
        );
        sw.stop();
        final topStr = result.poems
            .take(3)
            .map((p) => '${p.poemKey}(${p.title})')
            .join(', ');
        final hc = result.highConfidencePoem;
        final hcStr = hc != null ? ' [HC=${hc.poemKey}]' : '';
        // Print per-query diagnostic rankings and timings for manual review.
        // ignore: avoid_print
        print(
          '[$label] "$query" (${langs.join(',')}) -> '
          '${result.poems.length} hits in ${sw.elapsedMilliseconds}ms; '
          'top=$topStr$hcStr',
        );
        if (maxMs != null) {
          expect(
            sw.elapsedMilliseconds,
            lessThan(maxMs),
            reason: '[$label] "$query" took ${sw.elapsedMilliseconds}ms',
          );
        }
        return result;
      }

      List<String> keysOf(SearchPoemsResult r) => [
        for (final p in r.poems) p.poemKey,
      ];

      test(
        'handles empty, whitespace, punctuation, and FTS keywords safely',
        () async {
          final weird = [
            '',
            '   ',
            '...',
            'AND OR NOT NEAR',
            '"()*:^',
            '— – , . ! ?',
          ];
          for (final q in weird) {
            for (final entry in [
              ('l0', repoL0),
              ('l2', repoL2),
              ('l0Sem', repoL0Sem),
              ('l2Sem', repoL2Sem),
            ]) {
              final res = await entry.$2.searchPoemsWithConfidence(
                q,
                ['ru', 'en'],
                limit: 10,
              );
              if (q.trim().isEmpty) {
                expect(res.poems, isNotEmpty, reason: 'empty browse [$q]');
              } else if (!q.contains('AND')) {
                expect(
                  res.poems,
                  isEmpty,
                  reason: '[${entry.$1}] "$q" should not crash or match junk',
                );
              }
            }
          }
        },
      );

      test('rejects gibberish with zero results across all modes', () async {
        final gibberish = [
          'qwzxvplkjh mnbvcxz',
          'фывапролджэ йцукенгшщз',
          'xqzvjkplmn bcdgfh',
        ];
        for (final q in gibberish) {
          for (final entry in [
            ('l0', repoL0),
            ('l2', repoL2),
            ('l0Sem', repoL0Sem),
            ('l2Sem', repoL2Sem),
          ]) {
            final res = await runTimed(entry.$1, entry.$2, q, ['ru', 'en']);
            expect(
              res.poems,
              isEmpty,
              reason: '[${entry.$1}] gibberish "$q" returned hits',
            );
          }
        }
      });

      test(
        'single-char and 2-char queries stay fast and return hits',
        () async {
          for (final pair in [
            ('а', ['ru']),
            ('a', ['en']),
            ('ум', ['ru']),
            ('to', ['en']),
          ]) {
            final l2Res = await runTimed(
              'l2',
              repoL2,
              pair.$1,
              pair.$2,
              maxMs: pair.$1.length == 1 ? 150 : 250,
            );
            expect(l2Res.poems, isNotEmpty);

            final l2SemRes = await runTimed(
              'l2Sem',
              repoL2Sem,
              pair.$1,
              pair.$2,
              maxMs: 250,
            );
            expect(l2SemRes.poems, isNotEmpty);
          }
        },
      );

      test('1-word popularity and Russian е/ё folding across modes', () async {
        for (final entry in [
          ('l0', repoL0),
          ('l2', repoL2),
          ('l2Sem', repoL2Sem),
        ]) {
          final maxMs = entry.$1 == 'l2Sem' ? 600 : 250;
          final autumn = await runTimed(
            entry.$1,
            entry.$2,
            'осень',
            ['ru'],
            maxMs: maxMs,
          );
          expect(
            keysOf(autumn).take(3),
            contains('poetree:ru:le1-0092'),
            reason: '[${entry.$1}] "осень" should rank Lermontov in top 3',
          );

          final love = await runTimed(
            entry.$1,
            entry.$2,
            'love',
            ['en'],
            maxMs: maxMs,
          );
          expect(
            keysOf(love).take(5),
            contains('poetree:en:coleridge-complete---35'),
            reason: '[${entry.$1}] "love" should rank Coleridge in top 5',
          );

          final birchFolded = await runTimed(
            entry.$1,
            entry.$2,
            'береза',
            ['ru'],
            maxMs: maxMs,
          );
          expect(
            keysOf(birchFolded).take(5),
            contains('wikisource:ru:ws-32400'),
            reason: '[${entry.$1}] "береза" should find Берёза',
          );

          final birchYo = await runTimed(
            entry.$1,
            entry.$2,
            'берёза',
            ['ru'],
            maxMs: maxMs,
          );
          expect(keysOf(birchYo).take(5), contains('wikisource:ru:ws-32400'));

          final treeFolded = await runTimed(
            entry.$1,
            entry.$2,
            'елка',
            ['ru'],
            maxMs: maxMs,
          );
          expect(
            keysOf(treeFolded).take(5),
            contains('wikisource:ru:ws-149250'),
            reason: '[${entry.$1}] "елка" should find Ёлка',
          );
        }
      });

      test('2-word, ALL-CAPS, and 3-5 word queries across L0/L2/Sem', () async {
        final winter = await runTimed('l2Sem', repoL2Sem, 'зимний вечер', [
          'ru',
        ], maxMs: 600);
        expect(keysOf(winter).take(3), contains('poetree:ru:pu2-439'));

        final road = await runTimed('l2Sem', repoL2Sem, 'road taken', [
          'en',
        ], maxMs: 600);
        expect(
          keysOf(road).take(3),
          contains('poetree:en:frost-mountainInterval---1'),
        );

        final raven = await runTimed('l2Sem', repoL2Sem, 'THE RAVEN', [
          'en',
        ], maxMs: 600);
        expect(
          raven.poems
              .take(5)
              .any((p) => p.title.toLowerCase().contains('raven')),
          isTrue,
        );

        final ravenSem = await runTimed('l0Sem', repoL0Sem, 'THE RAVEN', [
          'en',
        ], maxMs: 600);
        expect(
          ravenSem.poems
              .take(10)
              .any((p) => p.title.toLowerCase().contains('raven')),
          isTrue,
        );

        final sail = await runTimed(
          'l2Sem',
          repoL2Sem,
          'белеет парус одинокий',
          ['ru'],
          maxMs: 600,
        );
        expect(sail.poems.first.poemKey, 'poetree:ru:le2-062-');

        final sailSem = await runTimed(
          'l0Sem',
          repoL0Sem,
          'белеет парус одинокий',
          ['ru'],
          maxMs: 600,
        );
        expect(keysOf(sailSem).take(5), contains('poetree:ru:le2-062-'));

        final kern = await runTimed(
          'l2Sem',
          repoL2Sem,
          'я помню чудное мгновенье',
          ['ru'],
          maxMs: 600,
        );
        expect(
          kern.poems
              .take(5)
              .any(
                (p) =>
                    p.authorNames.contains('Пушкин') &&
                    (p.firstLine?.contains('мгновенье') ?? false),
              ),
          isTrue,
        );

        final loved = await runTimed('l2Sem', repoL2Sem, 'я вас любил', [
          'ru',
        ], maxMs: 600);
        expect(keysOf(loved).take(3), contains('poetree:ru:pu3-188'));

        final hope = await runTimed(
          'l2Sem',
          repoL2Sem,
          'hope is the thing with feathers',
          ['en'],
          maxMs: 600,
        );
        expect(hope.poems.first.poemKey, 'poetree:en:dickinson-poems2---6');

        final twinkle = await runTimed(
          'l2Sem',
          repoL2Sem,
          'twinkle twinkle little star',
          ['en'],
          maxMs: 600,
        );
        expect(twinkle.poems.first.poemKey, 'wikisource:en:ws-3857');

        final browning = await runTimed(
          'l2Sem',
          repoL2Sem,
          'how do i love thee',
          ['en'],
          maxMs: 600,
        );
        expect(
          keysOf(browning).take(3),
          contains('poetree:en:browning-sonnetsPortuguese---44'),
        );

        final charge = await runTimed(
          'l2Sem',
          repoL2Sem,
          'charge of the light brigade',
          ['en'],
          maxMs: 600,
        );
        expect(
          charge.poems.first.poemKey,
          'poetree:en:tennyson-beauties---15',
        );
      });

      test('6-12 word, 15-25+ word, and typo relaxed queries', () async {
        final prisoner = await runTimed(
          'l2',
          repoL2,
          'Сижу за решёткой в темнице сырой',
          ['ru'],
          maxMs: 300,
        );
        expect(keysOf(prisoner).take(3), contains('poetree:ru:pu2-276'));

        final prisonerSem = await runTimed(
          'l2Sem',
          repoL2Sem,
          'Сижу за решёткой в темнице сырой',
          ['ru'],
          maxMs: 600,
        );
        expect(keysOf(prisonerSem).take(3), contains('poetree:ru:pu2-276'));

        final prisonerTypo = await runTimed(
          'l2',
          repoL2,
          'сижу за решоткой в темнице сырой',
          ['ru'],
          maxMs: 500,
        );
        expect(keysOf(prisonerTypo).take(5), contains('poetree:ru:pu2-276'));

        final lukomorye = await runTimed(
          'l2',
          repoL2,
          'У лукоморья дуб зелёный златая цепь',
          ['ru'],
          maxMs: 300,
        );
        expect(keysOf(lukomorye).take(3), contains('poetree:ru:pu4-001'));

        final lukomoryeTypo = await runTimed(
          'l2Sem',
          repoL2Sem,
          'у лукоморья дуб зеленый златая цэпь',
          ['ru'],
          maxMs: 600,
        );
        expect(keysOf(lukomoryeTypo).take(5), contains('poetree:ru:pu4-001'));

        final longRu = await runTimed(
          'l2Sem',
          repoL2Sem,
          'Я вас любил любовь еще быть может в душе моей угасла не совсем '
              'но пусть она вас больше не тревожит '
              'я не хочу печалить вас ничем',
          ['ru'],
          maxMs: 800,
        );
        expect(keysOf(longRu).take(3), contains('poetree:ru:pu3-188'));

        final longEn = await runTimed(
          'l2Sem',
          repoL2Sem,
          'Hope is the thing with feathers that perches in the soul and sings '
              'the tune without the words and never stops at all',
          ['en'],
          maxMs: 800,
        );
        expect(
          keysOf(longEn).take(3),
          contains('poetree:en:dickinson-poems2---6'),
        );
      });

      test(
        'multilingual, cross-lingual, and asymmetric configurations',
        () async {
          final mixedRu = await runTimed(
            'l2Sem',
            repoL2Sem,
            'белеет парус одинокий',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(mixedRu.poems.first.poemKey, 'poetree:ru:le2-062-');

          final mixedEn = await runTimed(
            'l2Sem',
            repoL2Sem,
            'hope is the thing with feathers',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(
            mixedEn.poems.first.poemKey,
            'poetree:en:dickinson-poems2---6',
          );

          final enToRuSail = await runTimed(
            'l0Sem',
            repoL0Sem,
            'white lonely sail in the sea',
            ['ru'],
            maxMs: 600,
          );
          expect(keysOf(enToRuSail).take(5), contains('poetree:ru:le2-062-'));

          final enToRuLoved = await runTimed(
            'l0Sem',
            repoL0Sem,
            'i loved you once',
            ['ru'],
            maxMs: 600,
          );
          expect(keysOf(enToRuLoved).take(5), contains('poetree:ru:pu3-188'));

          final ruToEnLove = await runTimed(
            'l0Sem',
            repoL0Sem,
            'как я люблю тебя',
            ['en'],
            maxMs: 600,
          );
          expect(
            keysOf(ruToEnLove).take(5),
            contains('wikisource:en:ws-5006890'),
          );

          final ruToEnHope = await runTimed(
            'l0Sem',
            repoL0Sem,
            'надежда это вещь с перьями',
            ['en'],
            maxMs: 600,
          );
          expect(ruToEnHope.poems, isNotEmpty);

          final mixedEnToRu = await runTimed(
            'l2Sem',
            repoL2Sem,
            'i loved you once',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(mixedEnToRu.poems, isNotEmpty);
          expect(mixedEnToRu.poems.any((p) => p.language == 'ru'), isTrue);

          final mixedRuToEn = await runTimed(
            'l2Sem',
            repoL2Sem,
            'как я люблю тебя',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(mixedRuToEn.poems, isNotEmpty);
          expect(
            keysOf(mixedRuToEn).take(5),
            contains('wikisource:ru:ws-231036'),
          );

          final asym1Ru = await runTimed(
            'ruL2SemEnL0',
            repoRuL2SemEnL0,
            'Сижу за решёткой в темнице сырой',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(keysOf(asym1Ru).take(3), contains('poetree:ru:pu2-276'));

          final asym1En = await runTimed(
            'ruL2SemEnL0',
            repoRuL2SemEnL0,
            'road taken',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(
            keysOf(asym1En).take(5),
            contains('poetree:en:frost-mountainInterval---1'),
          );

          final asym2En = await runTimed(
            'ruL0SemEnL2',
            repoRuL0SemEnL2,
            'hope is the thing with feathers',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(
            keysOf(asym2En).take(3),
            contains('poetree:en:dickinson-poems2---6'),
          );

          final asym2Ru = await runTimed(
            'ruL0SemEnL2',
            repoRuL0SemEnL2,
            'зимний вечер',
            ['ru', 'en'],
            maxMs: 600,
          );
          expect(keysOf(asym2Ru).take(5), contains('poetree:ru:pu2-439'));
        },
      );

      test('author search, recognition guards, and scoped L2 FTS', () async {
        final authorCases = [
          ('Александр Пушкин', ['ru'], 'Пушкин'),
          ('Пушкин Александр', ['ru'], 'Пушкин'),
          ('Михаил Лермонтов', ['ru'], 'Лермонтов'),
          ('Есенин', ['ru'], 'Есенин'),
          ('Edgar Poe', ['en'], 'Poe'),
          ('Bronte', ['en'], 'Bront'),
        ];
        for (final c in authorCases) {
          final found = await repoL2.searchAuthors(c.$1, c.$2);
          final topAuthors = found.take(3).map((a) => a.author.name).join(', ');
          // Print author search hits for manual inspection of real corpus data.
          // ignore: avoid_print
          print('[author] "${c.$1}" -> $topAuthors');
          expect(found, isNotEmpty, reason: 'author "${c.$1}" not found');
          expect(
            normalizeForSearch(found.first.author.name),
            contains(normalizeForSearch(c.$3)),
            reason: 'author "${c.$1}" expected ${c.$3} first',
          );
        }

        final falsePositives = [
          ('how do i love thee', ['en']),
          ('i wandered lonely as a cloud', ['en']),
          ('stopping by woods on a snowy evening', ['en']),
          ('hope is the thing with feathers', ['en']),
          ('twinkle twinkle little star', ['en']),
          ('песня о вещем олеге', ['ru']),
          ('бедный рыцарь', ['ru']),
          ('кони привередливые', ['ru']),
        ];
        for (final fp in falsePositives) {
          final rec = await repoL2.recognizeAuthorInQuery(fp.$1, fp.$2);
          expect(
            rec,
            isNull,
            reason:
                '"${fp.$1}" falsely matched author ${rec?.author.author.name}',
          );
        }

        final pushkinPos = await repoL2.recognizeAuthorInQuery(
          'стихи пушкина о море',
          ['ru'],
        );
        expect(pushkinPos, isNotNull);
        expect(pushkinPos!.author.author.name, contains('Пушкин'));

        final pushkinScoped = await repoL2.searchPoemsByAuthorWithConfidence(
          pushkinPos.author.author.name,
          'сижу за решёткой',
          ['ru'],
        );
        expect(
          pushkinScoped.poems.take(3).map((p) => p.poemKey),
          contains('poetree:ru:pu2-276'),
        );
      });
    },
  );
}

bool Function(String id) _presentIn(String dir, Set<String> allowed) =>
    (id) => allowed.contains(id) && File('$dir/$id').existsSync();
