import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/semantic_search_backend_types.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

Float32List _decodeVector(Map<String, Object?> entry, int dims) {
  final scale = (entry['s']! as num).toDouble();
  final raw = base64Decode(entry['v']! as String);
  final quantized = Int8List.view(raw.buffer, raw.offsetInBytes, raw.length);
  final vec = Float32List(dims);
  var normSq = 0.0;
  for (var i = 0; i < dims; i++) {
    final val = quantized[i] * scale;
    vec[i] = val;
    normSq += val * val;
  }
  if (normSq > 0) {
    final inv = 1.0 / math.sqrt(normSq);
    for (var i = 0; i < dims; i++) {
      vec[i] *= inv;
    }
  }
  return vec;
}

class _FixtureSemanticBackend implements SemanticSearchBackend {
  _FixtureSemanticBackend({
    required this.indexes,
    required this.queryVectors,
  });

  final Map<String, VectorIndex> indexes;
  final Map<String, Float32List> queryVectors;
  final List<String> receivedQueries = [];
  final List<int> receivedOversamples = [];

  @override
  Future<void> warmUp(List<String> languages) async {}

  @override
  Future<List<VectorSearchHit>> search(
    String query,
    List<String> languages, {
    required int limit,
    required int oversample,
    Set<String>? allowedPoemKeys,
  }) async {
    receivedQueries.add(query);
    receivedOversamples.add(oversample);
    final qv = queryVectors[query];
    if (qv == null) return const <VectorSearchHit>[];

    final bestByKey = <String, double>{};
    for (final lang in languages) {
      final index = indexes[lang];
      if (index == null) continue;
      final hits = index.search(
        qv,
        limit: limit,
        oversample: oversample,
        allowedPoemKeys: allowedPoemKeys,
      );
      for (final hit in hits) {
        final prev = bestByKey[hit.poemKey];
        if (prev == null || hit.score > prev) {
          bestByKey[hit.poemKey] = hit.score;
        }
      }
    }
    final merged = [
      for (final e in bestByKey.entries)
        VectorSearchHit(poemKey: e.key, score: e.value),
    ]..sort((a, b) => b.score.compareTo(a.score));
    return merged.length > limit ? merged.sublist(0, limit) : merged;
  }

  @override
  void invalidate({String? language}) {}

  @override
  void dispose() {}
}

Future<({AppDatabase db, SqliteFtsDatabase fts, VectorIndex index})>
_buildLangFixture(
  String lang,
  Map<String, Object?> langJson,
  int dims,
) async {
  final db = AppDatabase(NativeDatabase.memory());
  final ftsRaw = sqlite.sqlite3.openInMemory()
    ..execute(ftsModulePoemsFtsDdl)
    ..execute(
      'CREATE TABLE poems_index '
      '(poem_id INTEGER PRIMARY KEY, poem_key TEXT NOT NULL)',
    );

  final authors = (langJson['authors']! as List).cast<Map<String, Object?>>();
  final authorIdByName = <String, int>{};
  await db.batchInsertAuthors([
    for (var i = 0; i < authors.length; i++)
      () {
        final id = i + 1;
        final name = authors[i]['name']! as String;
        authorIdByName[name] = id;
        return <String, Object?>{
          'id': id,
          'name': name,
          'poem_count': authors[i]['poemCount'],
          'popularity': authors[i]['popularity'],
        };
      }(),
  ]);

  final poems = (langJson['poems']! as List).cast<Map<String, Object?>>();
  final poemRows = <Map<String, Object?>>[];
  final joinRows = <Map<String, Object?>>[];
  for (var i = 0; i < poems.length; i++) {
    final p = poems[i];
    final id = i + 1;
    final key = p['poemKey']! as String;
    final title = p['title']! as String;
    final authorNames = p['authorNames']! as String;
    final altTitles = p['altTitles'] as String?;
    final firstLine = p['firstLine'] as String?;
    final ftsBody = p['ftsBody'] as String? ?? '';

    poemRows.add({
      'id': id,
      'title': title,
      'author_names': authorNames,
      'body': '',
      'year': p['year'],
      'alt_titles': altTitles,
      'first_line': firstLine,
      'popularity': p['popularity'],
      'line_count': p['lineCount'],
      'shard_id': p['shardId'],
      'poemKey': key,
      'language': lang,
      'contentHash': p['contentHash'],
      'body_downloaded': 0,
    });
    for (final raw in authorNames.split(',')) {
      final aid = authorIdByName[raw.trim()];
      if (aid != null) {
        joinRows.add({'poem_id': id, 'author_id': aid});
      }
    }

    ftsRaw
      ..execute(
        'INSERT INTO poems_index(poem_id, poem_key) VALUES (?, ?)',
        [id, key],
      )
      ..execute(
        'INSERT INTO poems_fts(rowid, title, author_names, body, alt_titles, '
        'first_line) VALUES (?, ?, ?, ?, ?, ?)',
        [id, title, authorNames, ftsBody, altTitles ?? '', firstLine ?? ''],
      );
  }
  await db.batchInsertPoems(poemRows);
  await db.batchInsertPoemAuthors(joinRows);

  final rawVecs = (langJson['vectors']! as List).cast<Map<String, Object?>>();
  final encoded = VectorIndex.encode(
    entries: [
      for (final v in rawVecs)
        (poemKey: v['k']! as String, vector: _decodeVector(v, dims)),
    ],
    dims: dims,
  );
  return (
    db: db,
    fts: SqliteFtsDatabase(ftsRaw),
    index: VectorIndex.fromBytes(encoded),
  );
}

void main() {
  group('real data search matrix (public-domain fixture)', () {
    late AppDatabase ruDb;
    late AppDatabase enDb;
    late SqliteFtsDatabase ruFts;
    late SqliteFtsDatabase enFts;
    late StudyDatabase studyDb;
    late _FixtureSemanticBackend backendBoth;
    late _FixtureSemanticBackend backendRuOnly;
    late PoetryRepository repoL0;
    late PoetryRepository repoL2;
    late PoetryRepository repoL0Sem;
    late PoetryRepository repoL2Sem;
    late PoetryRepository repoRuL2SemEnL0;
    late PoetryRepository repoRuL0SemEnL2;

    setUpAll(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final fixtureFile = File('test/search/fixtures/real_search_fixture.json');
      final json =
          jsonDecode(fixtureFile.readAsStringSync()) as Map<String, Object?>;
      final dims = (json['dims']! as num).toInt();
      final langs = json['languages']! as Map<String, Object?>;
      final rawQueries = json['queryVectors']! as Map<String, Object?>;
      final queryVectors = {
        for (final e in rawQueries.entries)
          e.key: _decodeVector(e.value! as Map<String, Object?>, dims),
      };

      final ru = await _buildLangFixture(
        'ru',
        langs['ru']! as Map<String, Object?>,
        dims,
      );
      final en = await _buildLangFixture(
        'en',
        langs['en']! as Map<String, Object?>,
        dims,
      );
      ruDb = ru.db;
      enDb = en.db;
      ruFts = ru.fts;
      enFts = en.fts;

      studyDb = StudyDatabase(NativeDatabase.memory());
      final now = DateTime.now().millisecondsSinceEpoch;
      await studyDb
          .into(studyDb.userPoems)
          .insert(
            UserPoemsCompanion.insert(
              poemKey: 'user:custom-autumn',
              language: 'ru',
              title: 'Осень',
              authorNames: const Value('Мой Автор'),
              body: 'Листья падают в саду осеннем',
              contentHash: 'u' * 64,
              createdAtMillis: now,
              updatedAtMillis: now,
            ),
          );

      backendBoth = _FixtureSemanticBackend(
        indexes: {'ru': ru.index, 'en': en.index},
        queryVectors: queryVectors,
      );
      backendRuOnly = _FixtureSemanticBackend(
        indexes: {'ru': ru.index},
        queryVectors: queryVectors,
      );

      final semBoth = SemanticSearchService(
        isModulePresent: (id) =>
            id == defaultEmbeddingModelId ||
            id == vectorIndexFileFor('ru') ||
            id == vectorIndexFileFor('en'),
        readModuleBytes: (_) async => null,
        backend: backendBoth,
      );
      final semRuOnly = SemanticSearchService(
        isModulePresent: (id) =>
            id == defaultEmbeddingModelId || id == vectorIndexFileFor('ru'),
        readModuleBytes: (_) async => null,
        backend: backendRuOnly,
      );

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
        userPoemsDb: studyDb,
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
      await studyDb.close();
      await ruFts.close();
      await enFts.close();
      await ruDb.close();
      await enDb.close();
    });

    List<String> keysOf(SearchPoemsResult r) => [
      for (final p in r.poems) p.poemKey,
    ];

    test(
      'handles empty, whitespace, punctuation, FTS keywords, gibberish',
      () async {
        final nonResults = ['...', '"()*:^', '— – , . ! ?'];
        for (final q in nonResults) {
          for (final repo in [repoL0, repoL2, repoL0Sem, repoL2Sem]) {
            final res = await repo.searchPoemsWithConfidence(q, ['ru', 'en']);
            expect(res.poems, isEmpty, reason: '"$q" should return empty');
          }
        }
        final keywords = await repoL2Sem.searchPoemsWithConfidence(
          'AND OR NOT NEAR',
          ['ru', 'en'],
        );
        expect(keywords.poems, isEmpty);

        final empty = await repoL2Sem.searchPoemsWithConfidence('   ', [
          'ru',
          'en',
        ]);
        expect(empty.poems, isNotEmpty);

        for (final g in [
          'qwzxvplkjh mnbvcxz',
          'фывапролджэ йцукенгшщз',
          'xqzvjkplmn bcdgfh',
        ]) {
          for (final repo in [repoL0, repoL2, repoL0Sem, repoL2Sem]) {
            final res = await repo.searchPoemsWithConfidence(g, ['ru', 'en']);
            expect(res.poems, isEmpty, reason: 'gibberish "$g" matched');
          }
        }
      },
    );

    test(
      'handles 1-char, 2-char, 1-word popularity, and Russian е/ё',
      () async {
        for (final q in ['а', 'a', 'ум', 'to']) {
          final langs = RegExp('[а-я]', caseSensitive: false).hasMatch(q)
              ? const ['ru']
              : const ['en'];
          final res = await repoL2Sem.searchPoemsWithConfidence(q, langs);
          expect(res.poems, isNotEmpty, reason: '"$q" should match metadata');
        }

        // User poem ranks first for identical exact title "Осень", followed by
        // Lermontov (highest corpus popularity).
        final autumnHybrid = await repoL2Sem.searchPoemsWithConfidence(
          'осень',
          const ['ru'],
        );
        expect(autumnHybrid.poems.first.poemKey, 'user:custom-autumn');
        expect(autumnHybrid.poems[1].poemKey, 'poetree:ru:le1-0092');

        for (final repo in [repoL0, repoL2, repoL0Sem]) {
          final autumn = await repo.searchPoemsWithConfidence('осень', ['ru']);
          expect(autumn.poems.first.poemKey, 'poetree:ru:le1-0092');

          final love = await repo.searchPoemsWithConfidence('love', ['en']);
          expect(
            keysOf(love).take(3),
            contains('poetree:en:coleridge-complete---35'),
          );

          final birch = await repo.searchPoemsWithConfidence('береза', ['ru']);
          expect(birch.poems.first.poemKey, 'wikisource:ru:ws-32400');

          final birchYo = await repo.searchPoemsWithConfidence('берёза', [
            'ru',
          ]);
          expect(birchYo.poems.first.poemKey, 'wikisource:ru:ws-32400');

          final spruce = await repo.searchPoemsWithConfidence('елка', ['ru']);
          expect(spruce.poems.first.poemKey, 'wikisource:ru:ws-149250');
        }
      },
    );

    test(
      'lowercases ALL-CAPS queries and finds 2–25+ word & typo queries',
      () async {
        backendBoth.receivedQueries.clear();
        final raven = await repoL2Sem.searchPoemsWithConfidence('THE RAVEN', [
          'en',
        ]);
        expect(raven.poems.first.poemKey, 'poetree:en:poe-complete---1');
        expect(backendBoth.receivedQueries, contains('the raven'));
        expect(backendBoth.receivedOversamples.last, 500);

        final winter = await repoL2Sem.searchPoemsWithConfidence(
          'зимний вечер',
          [
            'ru',
          ],
        );
        expect(winter.poems.first.poemKey, 'poetree:ru:pu2-439');

        final sail = await repoL2Sem.searchPoemsWithConfidence(
          'белеет парус одинокий',
          const ['ru'],
        );
        expect(sail.poems.first.poemKey, 'poetree:ru:le2-062-');
        expect(sail.highConfidencePoem?.poemKey, 'poetree:ru:le2-062-');

        final kern = await repoL2Sem.searchPoemsWithConfidence(
          'я помню чудное мгновенье',
          const ['ru'],
        );
        expect(kern.poems.first.poemKey, 'poetree:ru:pu2-406');

        final prisoner = await repoL2.searchPoemsWithConfidence(
          'Сижу за решёткой в темнице сырой',
          const ['ru'],
        );
        expect(prisoner.poems.first.poemKey, 'poetree:ru:pu2-276');

        final prisonerTypo = await repoL2Sem.searchPoemsWithConfidence(
          'сижу за решоткой в темнице сырой',
          const ['ru'],
        );
        expect(prisonerTypo.poems.first.poemKey, 'poetree:ru:pu2-276');

        final lukomoryeTypo = await repoL2Sem.searchPoemsWithConfidence(
          'у лукоморья дуб зеленый златая цэпь',
          const ['ru'],
        );
        expect(lukomoryeTypo.poems.first.poemKey, 'poetree:ru:pu4-001');

        final longRu = await repoL2Sem.searchPoemsWithConfidence(
          'Я вас любил любовь еще быть может в душе моей угасла не совсем '
          'но пусть она вас больше не тревожит я не хочу печалить вас ничем',
          const ['ru'],
        );
        expect(longRu.poems.first.poemKey, 'poetree:ru:pu3-188');

        final longEn = await repoL2Sem.searchPoemsWithConfidence(
          'Hope is the thing with feathers that perches in the soul and sings '
          'the tune without the words and never stops at all',
          const ['en'],
        );
        expect(longEn.poems.first.poemKey, 'poetree:en:dickinson-poems2---6');
      },
    );

    test(
      'supports cross-lingual, multilingual, and asymmetric modes',
      () async {
        final enToRuSail = await repoL0Sem.searchPoemsWithConfidence(
          'white lonely sail in the sea',
          const ['ru'],
        );
        expect(keysOf(enToRuSail).take(5), contains('poetree:ru:le2-062-'));

        final enToRuLoved = await repoL0Sem.searchPoemsWithConfidence(
          'i loved you once',
          const ['ru'],
        );
        expect(keysOf(enToRuLoved).take(5), contains('poetree:ru:pu3-188'));

        final ruToEnLove = await repoL0Sem.searchPoemsWithConfidence(
          'как я люблю тебя',
          const ['en'],
        );
        expect(
          keysOf(ruToEnLove).take(5),
          contains('poetree:en:browning-sonnetsPortuguese---44'),
        );

        final asym1Ru = await repoRuL2SemEnL0.searchPoemsWithConfidence(
          'Сижу за решёткой в темнице сырой',
          const ['ru', 'en'],
        );
        expect(asym1Ru.poems.first.poemKey, 'poetree:ru:pu2-276');

        final asym1En = await repoRuL2SemEnL0.searchPoemsWithConfidence(
          'charge of the light brigade',
          const ['ru', 'en'],
        );
        expect(
          asym1En.poems.first.poemKey,
          'poetree:en:tennyson-beauties---15',
        );

        final asym2En = await repoRuL0SemEnL2.searchPoemsWithConfidence(
          'hope is the thing with feathers',
          const ['ru', 'en'],
        );
        expect(asym2En.poems.first.poemKey, 'poetree:en:dickinson-poems2---6');

        final asym2Ru = await repoRuL0SemEnL2.searchPoemsWithConfidence(
          'зимний вечер',
          const ['ru', 'en'],
        );
        expect(asym2Ru.poems.first.poemKey, 'poetree:ru:pu2-439');
      },
    );

    test('matches authors, guards false positives, runs scoped L2 FTS and '
        'SearchCubit', () async {
      final pushkin = await repoL2.searchAuthors('Пушкин Александр', ['ru']);
      expect(pushkin.first.author.name, 'Александр Сергеевич Пушкин');

      final poe = await repoL2.searchAuthors('Edgar Poe', ['en']);
      expect(poe.first.author.name, 'Edgar Allan Poe');

      final bronte = await repoL2.searchAuthors('Bronte', ['en']);
      expect(bronte, isNotEmpty);
      expect(bronte.first.author.name, contains('Brontë'));

      for (final fp in [
        ('how do i love thee', ['en']),
        ('hope is the thing with feathers', ['en']),
        ('twinkle twinkle little star', ['en']),
        ('песня о вещем олеге', ['ru']),
        ('бедный рыцарь', ['ru']),
        ('кони привередливые', ['ru']),
      ]) {
        expect(
          await repoL2.recognizeAuthorInQuery(fp.$1, fp.$2),
          isNull,
          reason: '"${fp.$1}" should not falsely match an author',
        );
      }

      final rec = await repoL2.recognizeAuthorInQuery(
        'стихи пушкина о море',
        const ['ru'],
      );
      expect(rec?.author.author.name, 'Александр Сергеевич Пушкин');

      final scoped = await repoL2Sem.searchPoemsByAuthorWithConfidence(
        'Александр Сергеевич Пушкин',
        'сижу за решёткой',
        const ['ru'],
      );
      expect(scoped.poems.first.poemKey, 'poetree:ru:pu2-276');

      final cubit = SearchCubit(repoL2Sem, debounce: Duration.zero);
      addTearDown(cubit.close);
      final loadedFuture = cubit.stream
          .where((s) => s is SearchLoaded)
          .cast<SearchLoaded>()
          .first;
      cubit.load(
        query: 'пушкин узник',
        activeLanguages: const ['ru', 'en'],
        filters: const PoemFilterState(),
        immediate: true,
      );
      final loaded = await loadedFuture;
      expect(loaded.poems.first.poemKey, 'poetree:ru:pu2-276');
      expect(loaded.semanticActive, isTrue);
    });
  });
}
