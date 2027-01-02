import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('poetry repository search branch coverage', () {
    test('covers user and corpus relaxed FTS fallback '
        'stages 1 and 2', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(studyDb.close);

      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Александр Пушкин', 'poem_count': 4},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Переопределение стиха',
          'author_names': 'Александр Пушкин',
          'body': 'альфа бета гамма дельта эпсилон дзета эта',
          'poemKey': 'ru:1',
          'language': 'ru',
          'contentHash': '1' * 64,
          'body_downloaded': 1,
        },
        {
          'id': 2,
          'title': 'Второй стих',
          'author_names': 'Александр Пушкин',
          'body': 'альфа бета прочее слово',
          'poemKey': 'ru:2',
          'language': 'ru',
          'contentHash': '2' * 64,
          'body_downloaded': 1,
        },
        {
          'id': 3,
          'title': 'Третий стих',
          'author_names': 'Александр Пушкин',
          'body': 'гамма дельта другое слово',
          'poemKey': 'ru:3',
          'language': 'ru',
          'contentHash': '3' * 64,
          'body_downloaded': 1,
        },
        {
          'id': 4,
          'title': 'Четвертый стих',
          'author_names': 'Александр Пушкин',
          'body': 'альфа гамма третье слово',
          'poemKey': 'ru:4',
          'language': 'ru',
          'contentHash': '4' * 64,
          'body_downloaded': 1,
        },
      ]);
      await db.batchInsertPoemAuthors([
        for (var i = 1; i <= 4; i++) {'poem_id': i, 'author_id': 1},
      ]);

      final now = DateTime.now().millisecondsSinceEpoch;
      for (final item in [
        ('user:1', 'Альфа и бета', 'альфа бета омега'),
        ('user:2', 'Альфа и гамма', 'альфа гамма тау'),
        ('user:3', 'Бета и гамма', 'бета гамма фи'),
      ]) {
        await studyDb
            .into(studyDb.userPoems)
            .insert(
              UserPoemsCompanion.insert(
                poemKey: item.$1,
                language: 'ru',
                title: item.$2,
                authorNames: const Value('Пушкин Александр'),
                body: item.$3,
                contentHash: item.$1.padRight(64, '0'),
                createdAtMillis: now,
                updatedAtMillis: now,
              ),
            );
      }

      final repo = PoetryRepository(db, userPoemsDb: studyDb);

      // > 4 'е' characters in a single token ('переопределение' has 6 'е's).
      final manyE = await repo.searchPoemsWithConfidence(
        'переопределение',
        const ['ru'],
      );
      expect(manyE.poems.first.poemKey, 'ru:1');

      // 3-token relaxed query (pairs only) + <3-char meaningful pool fallback.
      final threeShort = await repo.searchPoemsWithConfidence(
        'а б в',
        const ['ru'],
      );
      expect(threeShort.poems, isEmpty);

      // 4-token query hitting stage-2 pairs fallback when no triple matches.
      final fourStage2 = await repo.searchPoemsWithConfidence(
        'альфа бета кси омикрон',
        const ['ru'],
        limit: 2,
      );
      expect(fourStage2.poems, isNotEmpty);

      // 7-token query exercising pool.length > 6 truncation + stage-2 fallback.
      final sevenStage2 = await repo.searchPoemsWithConfidence(
        'альфа бета кси пси роу тау фиу',
        const ['ru'],
        limit: 2,
      );
      expect(sevenStage2.poems, isNotEmpty);

      // Author search and count with reordered tokens on both user and corpus.
      final authors = await repo.searchAuthors('Александр Пушкин', ['ru']);
      expect(authors.map((a) => a.author.name).toList(), [
        'Пушкин Александр',
        'Александр Пушкин',
      ]);
      expect(await repo.countSearchAuthors('Александр Пушкин', ['ru']), 2);

      // Scoped search without ftsDb exercises non-ftsDb path + sort + limit.
      final allPoems = await repo.getPoemsByAuthor('Александр Пушкин');
      final scoped = await repo.searchPoemsWithinCandidatesWithConfidence(
        allPoems,
        'альфа бета кси омикрон',
        const ['ru'],
        limit: 1,
      );
      expect(scoped.poems, hasLength(1));

      // Empty query in scoped search and punctuation-only query in global.
      expect(
        (await repo.searchPoemsWithinCandidatesWithConfidence(
          allPoems,
          '!!!',
          const ['ru'],
        )).poems,
        isEmpty,
      );
      expect(
        (await repo.searchPoemsWithConfidence('!!!', const ['ru'])).poems,
        isEmpty,
      );
    });

    test(
      'covers recognizeAuthorInQuery non-person skip and edge/cue guard',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Unknown Author', 'poem_count': 10},
          {'id': 2, 'name': 'Александр Сергеевич Пушкин', 'poem_count': 500},
        ]);
        final repo = PoetryRepository(db);

        // Non-person author skipped.
        expect(
          await repo.recognizeAuthorInQuery('unknown author verse', ['ru']),
          isNull,
        );
        // 5+ words, surname at index 0 -> accepted.
        final start = await repo.recognizeAuthorInQuery(
          'пушкин написал про зимний вечер',
          const ['ru'],
        );
        expect(start?.author.author.name, 'Александр Сергеевич Пушкин');
        // 5+ words, surname at last index -> accepted.
        final end = await repo.recognizeAuthorInQuery(
          'написал про зимний вечер пушкин',
          const ['ru'],
        );
        expect(end?.author.author.name, 'Александр Сергеевич Пушкин');
        // 5+ words, surname in middle with adjacent cue word -> accepted.
        final cue = await repo.recognizeAuthorInQuery(
          'красивые стихи пушкина про море',
          const ['ru'],
        );
        expect(cue?.author.author.name, 'Александр Сергеевич Пушкин');
        // 5+ words, surname in middle without cue word -> rejected.
        expect(
          await repo.recognizeAuthorInQuery(
            'один два пушкин четыре пять',
            const ['ru'],
          ),
          isNull,
        );
      },
    );

    test(
      'covers scoped L2 FTS sorting, truncation, and body phrase ё/е',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final ftsRaw = sqlite.sqlite3.openInMemory()
          ..execute(ftsModulePoemsFtsDdl)
          ..execute(
            'CREATE TABLE poems_index '
            '(poem_id INTEGER PRIMARY KEY, poem_key TEXT NOT NULL)',
          );
        addTearDown(db.close);
        addTearDown(ftsRaw.close);

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Автор', 'poem_count': 4},
        ]);
        final rows = [
          (1, 'ru:1', 'Решётка', 'сижу за решеткой в темнице сырой альфа бета'),
          (2, 'ru:2', 'Второй', 'альфа бета гамма'),
          (3, 'ru:3', 'Третий', 'гамма дельта'),
          (4, 'ru:4', 'Четвертый', 'альфа гамма дельта'),
        ];
        await db.batchInsertPoems([
          for (final r in rows)
            {
              'id': r.$1,
              'title': r.$3,
              'author_names': 'Автор',
              'body': '',
              'poemKey': r.$2,
              'language': 'ru',
              'contentHash': r.$1.toString().padLeft(64, '0'),
              'body_downloaded': 0,
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (final r in rows) {'poem_id': r.$1, 'author_id': 1},
        ]);
        for (final r in rows) {
          ftsRaw
            ..execute(
              'INSERT INTO poems_index(poem_id, poem_key) VALUES (?, ?)',
              [r.$1, r.$2],
            )
            ..execute(
              'INSERT INTO poems_fts(rowid, title, author_names, body, '
              'alt_titles, first_line) VALUES (?, ?, ?, ?, ?, ?)',
              [r.$1, r.$3, 'Автор', r.$4, '', ''],
            );
        }
        final fts = SqliteFtsDatabase(ftsRaw);
        final repo = PoetryRepository(db, ftsDatabases: {'ru': fts});
        final candidates = await repo.getPoemsByAuthor('Автор');

        // Body phrase match with ё/е difference and single-word early return.
        final phraseRes = await repo.searchPoemsWithinCandidatesWithConfidence(
          candidates,
          'за решёткой',
          const ['ru'],
        );
        expect(phraseRes.poems.first.poemKey, 'ru:1');

        final singleWordRes = await repo
            .searchPoemsWithinCandidatesWithConfidence(
              candidates,
              'альфа',
              const ['ru'],
            );
        expect(singleWordRes.poems, hasLength(3));

        // Scoped L2 FTS stage-2 fallback + truncation (limit = 1).
        final scopedRelaxed = await repo
            .searchPoemsWithinCandidatesWithConfidence(
              candidates,
              'альфа бета кси омикрон',
              const ['ru'],
              limit: 1,
            );
        expect(scopedRelaxed.poems, hasLength(1));

        // Offset > 0 skips metadata dual-pass merge and relaxed fallback.
        final paged = await repo.searchPoemsWithConfidence(
          'альфа',
          const ['ru'],
          limit: 1,
          offset: 1,
        );
        expect(paged.poems, hasLength(1));
      },
    );
  });
}
