import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../../tool/builder.dart';

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('StudyDatabase v4 migrations', () {
    test('migrates v3 database to v4 with FTS5 and triggers', () async {
      final raw = sqlite3.sqlite3.openInMemory()
        ..execute('''
          CREATE TABLE study_cards (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            poem_key TEXT NOT NULL UNIQUE,
            state INTEGER NOT NULL,
            step INTEGER NULL,
            stability REAL NULL,
            difficulty REAL NULL,
            due_millis INTEGER NOT NULL,
            last_review_millis INTEGER NULL
          );
        ''')
        ..execute('''
          CREATE TABLE study_review_logs (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            card_id INTEGER NOT NULL REFERENCES study_cards (id),
            rating INTEGER NOT NULL,
            review_millis INTEGER NOT NULL,
            review_duration_millis INTEGER NULL,
            UNIQUE (card_id, review_millis)
          );
        ''')
        ..execute('''
          CREATE TABLE study_chunks (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            poem_key TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            start_token INTEGER NOT NULL,
            end_token INTEGER NOT NULL,
            start_line INTEGER NOT NULL,
            end_line INTEGER NOT NULL,
            excerpt TEXT NOT NULL,
            status TEXT NOT NULL,
            wrong_words_count INTEGER NOT NULL DEFAULT 0,
            total_words_count INTEGER NOT NULL,
            last_score REAL NOT NULL DEFAULT 0,
            last_mistakes_json TEXT NULL,
            state INTEGER NOT NULL,
            step INTEGER NULL,
            stability REAL NULL,
            difficulty REAL NULL,
            due_millis INTEGER NOT NULL,
            last_review_millis INTEGER NULL,
            updated_at_millis INTEGER NOT NULL,
            UNIQUE (poem_key, start_token, end_token)
          );
        ''')
        ..execute('''
          CREATE TABLE recent_poems (
            poem_key TEXT NOT NULL PRIMARY KEY,
            poem_id INTEGER NOT NULL,
            title TEXT NOT NULL,
            author_names TEXT NOT NULL,
            language TEXT NOT NULL,
            last_opened_millis INTEGER NOT NULL
          );
        ''')
        ..execute('PRAGMA user_version = 3;');

      final db = StudyDatabase(NativeDatabase.opened(raw));
      addTearDown(db.close);

      final repo = StudyRepository(db);
      final poem = await repo.createUserPoem(
        title: 'Migrated poem',
        authorNames: 'Test Author',
        body: 'First line\nSecond line',
        language: 'en',
      );
      expect(isUserPoemKey(poem.poemKey), isTrue);
      expect(poem.id, lessThan(0));
      expect(await repo.userPoemCount(), 1);
    });
  });

  group('User poems CRUD, search, passages & FSRS preservation', () {
    late StudyDatabase studyDb;
    late StudyRepository study;
    late PoetryRepository poetry;

    setUp(() {
      studyDb = StudyDatabase(NativeDatabase.memory());
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi(
        const <String, AppDatabase>{},
        userPoemsDb: studyDb,
      );
    });

    tearDown(() async {
      await studyDb.close();
    });

    test(
      'supports FTS5 search, customOnly, authors, and free-mode passages',
      () async {
        final created = await study.createUserPoem(
          title: 'Зимний вечер',
          authorNames: 'Александр Пушкин',
          year: '1825',
          body:
              'Буря мглою небо кроет,\n'
              'Вихри снежные крутя;\n\n'
              'То, как зверь, она завоет,\n'
              'То заплачет, как дитя.',
          language: 'ru',
        );

        final byKey = await poetry.getPoemByKey(created.poemKey);
        expect(byKey?.title, 'Зимний вечер');
        expect(byKey?.year, '1825');
        expect(await poetry.getPoemById(created.id), isNotNull);
        expect(await poetry.languageForPoemKey(created.poemKey), 'ru');

        // FTS5 prefix + Cyrillic search
        final hits = await poetry.searchPoems('снежн', const ['ru', 'en']);
        expect(hits.map((p) => p.poemKey), [created.poemKey]);

        final customHits = await poetry.searchPoems(
          '',
          const ['ru'],
          customOnly: true,
        );
        expect(customHits.length, 1);

        final enOnly = await poetry.searchPoems(
          '',
          const ['en'],
          customOnly: true,
        );
        expect(enOnly, isEmpty);

        // Author search and author-scoped poem listing
        final authors = await poetry.searchAuthors('пушкин', const ['ru']);
        expect(authors.map((a) => a.author.name), contains('Александр Пушкин'));
        final byAuthor = await poetry.searchPoemsByAuthor(
          'Александр Пушкин',
          'зверь',
          const ['ru'],
        );
        expect(byAuthor.map((p) => p.poemKey), [created.poemKey]);

        // Free-mode recitation candidate passage discovery
        final candidates = await poetry.findCandidatePassages(
          const ['буря', 'мглою', 'небо', 'кроет'],
          language: 'ru',
        );
        expect(candidates, isNotEmpty);
        expect(candidates.first.poemKey, created.poemKey);
        expect(candidates.first.poemId, created.id);
      },
    );

    test(
      'detects duplicate content hash ignoring trailing whitespace',
      () async {
        final first = await study.createUserPoem(
          title: 'First',
          body: 'Alpha beta\nGamma delta',
          language: 'en',
        );
        final dup = await study.findDuplicateUserPoem(
          '\nAlpha beta   \r\nGamma delta\n\n',
        );
        expect(dup?.poemKey, first.poemKey);
        expect(
          await study.findDuplicateUserPoem(
            'Alpha beta\nGamma delta',
            excludePoemKey: first.poemKey,
          ),
          isNull,
        );
      },
    );

    test(
      'preserves FSRS chunk progress and remaps mistake tokens on edit',
      () async {
        const originalBody =
            'One two three four\n\n'
            'Chorus alpha beta\n\n'
            'Chorus alpha beta';
        final poem = await study.createUserPoem(
          title: 'Remap Test',
          body: originalBody,
          language: 'en',
        );

        final normalized = normalizeRecitationText(originalBody);
        final feedback = <WordFeedback>[
          for (var i = 0; i < normalized.tokens.length; i++)
            (
              tokenIndex: i,
              verdict: i == 5 ? WordVerdict.wrong : WordVerdict.correct,
              heard: i == 5 ? 'oops' : normalized.tokens[i].key,
            ),
        ];
        await study.recordRecitation(
          poemKey: poem.poemKey,
          normalizedText: normalized,
          feedback: feedback,
          now: DateTime.utc(2026),
        );

        // Edit: change first stanza (resets 1 studied chunk) and insert a new
        // 2-word stanza in front (shifts both chorus stanzas by +2 tokens!).
        const editedBody =
            'Intro line\n\n'
            'Changed one two three\n\n'
            'Chorus alpha beta\n\n'
            'Chorus alpha beta';
        final impact = await study.previewUserPoemEditImpact(
          poemKey: poem.poemKey,
          oldBody: originalBody,
          newBody: editedBody,
        );
        expect(impact.preservedChunks, 2);
        expect(impact.resetStudiedChunks, 1);
        expect(impact.addedChunks, 2);
        expect(impact.totalNewChunks, 4);

        await study.updateUserPoem(
          poemKey: poem.poemKey,
          title: 'Remap Test Updated',
          body: editedBody,
          language: 'en',
          now: DateTime.utc(2026, 1, 2),
        );

        final updatedChunks = await study.chunksForPoem(poem.poemKey);
        expect(updatedChunks.length, 4);
        // Both newly inserted / changed stanzas start unlearned
        expect(updatedChunks[0].status, StudyChunkStatus.unlearned.value);
        expect(updatedChunks[1].status, StudyChunkStatus.unlearned.value);
        // First chorus kept its mistake status & shifted tokenIndex 5 -> 6
        // (old startToken=4, new startToken=6 => delta=+2 => 5+2=7)
        expect(updatedChunks[2].status, StudyChunkStatus.mistake.value);
        final mistakes = decodeMistakesJson(updatedChunks[2].lastMistakesJson);
        expect(mistakes.length, 1);
        expect(mistakes.first.tokenIndex, 7);
        expect(mistakes.first.heard, 'oops');
        // Second chorus kept its mastered status independently (FIFO tie-break)
        expect(updatedChunks[3].status, StudyChunkStatus.mastered.value);
      },
    );

    test(
      'deleteUserPoem cascades through passages, FTS, study, and recents',
      () async {
        final poem = await study.createUserPoem(
          title: 'To Delete',
          body: 'Unique deleteable stanza words here',
          language: 'en',
        );
        await study.submitReview(
          poemKey: poem.poemKey,
          rating: fsrs.Rating.good,
        );
        await study.recordRecentPoem(
          poemKey: poem.poemKey,
          poemId: poem.id,
          title: poem.title,
          authorNames: poem.authorNames,
          language: poem.language,
        );

        await study.deleteUserPoem(poem.poemKey);

        expect(await poetry.getPoemByKey(poem.poemKey), isNull);
        expect(
          await poetry.searchPoems('deleteable', const [
            'en',
          ], customOnly: true),
          isEmpty,
        );
        expect(
          await poetry.findCandidatePassages(
            const ['unique', 'deleteable', 'stanza'],
            language: 'en',
          ),
          isEmpty,
        );
        expect(await study.isStudyingPoem(poem.poemKey), isFalse);
        expect(await study.chunksForPoem(poem.poemKey), isEmpty);
        expect(await study.reviewHistory(poem.poemKey), isEmpty);
        expect(await study.recentPoems(), isEmpty);
      },
    );

    test(
      'handles sourceUrl trimming, non-enrolled edits, listing, '
      'and unlearned removal',
      () async {
        final withUrl = await study.createUserPoem(
          title: 'With URL',
          body: 'First stanza here\n\nSecond stanza here',
          language: 'en',
          sourceUrl: '  https://example.com/work  ',
          addToStudy: false,
        );
        final blankUrl = await study.createUserPoem(
          title: 'Blank URL',
          body: 'Some body text',
          language: 'ru',
          sourceUrl: '   ',
          addToStudy: false,
        );
        final storedWithUrl = await (studyDb.select(
          studyDb.userPoems,
        )..where((t) => t.poemKey.equals(withUrl.poemKey))).getSingle();
        final storedBlankUrl = await (studyDb.select(
          studyDb.userPoems,
        )..where((t) => t.poemKey.equals(blankUrl.poemKey))).getSingle();
        expect(storedWithUrl.sourceUrl, 'https://example.com/work');
        expect(storedBlankUrl.sourceUrl, isNull);

        // Update non-enrolled poem with year (hasCard == false, no chunks).
        final updatedNonEnrolled = await study.updateUserPoem(
          poemKey: withUrl.poemKey,
          title: 'With URL Edited',
          year: ' 1920 ',
          body: 'Replaced body only',
          language: 'en',
        );
        expect(updatedNonEnrolled?.year, '1920');

        // getUserPoems with/without languages, userPoemCount with languages.
        final all = await study.getUserPoems();
        expect(all, hasLength(2));
        final ruOnly = await study.getUserPoems(languages: const ['ru']);
        expect(ruOnly.map((p) => p.poemKey), [blankUrl.poemKey]);
        expect(await study.userPoemCount(languages: const ['ru']), 1);

        // Removing an unlearned chunk (lastReviewMillis == null) must not count
        // it as reset studied progress.
        await study.addPoemToStudy(
          poemKey: blankUrl.poemKey,
          poemBody: 'First part\n\nSecond part',
          now: DateTime.utc(2026),
        );
        final unlearnedImpact = await study.previewUserPoemEditImpact(
          poemKey: blankUrl.poemKey,
          oldBody: 'First part\n\nSecond part',
          newBody: 'First part',
        );
        expect(unlearnedImpact.resetStudiedChunks, 0);
        expect(unlearnedImpact.preservedChunks, 1);
      },
    );

    test(
      'merges user and corpus search, passages, hashes, '
      'and SearchCubit customOnly',
      () async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        await seedDatabase(corpusDb, language: 'en');
        await buildPassages(corpusDb);
        await corpusDb.customStatement(
          'INSERT INTO passages_fts (rowid, search_text) '
          'SELECT id, search_text FROM poem_passages',
        );
        final raven = await (corpusDb.select(
          corpusDb.poems,
        )..limit(1)).getSingle();
        final ravenHash = computePoemContentHash(raven.body);
        await (corpusDb.update(
          corpusDb.poems,
        )..where((t) => t.id.equals(raven.id))).write(
          PoemsCompanion(contentHash: Value(ravenHash)),
        );

        final combinedRepo = PoetryRepository.multi(
          {'en': corpusDb},
          userPoemsDb: studyDb,
        );

        final userPoem = await study.createUserPoem(
          title: 'Midnight Echo',
          authorNames: 'User Author',
          body: 'Once upon a midnight dreary cat dog sun',
          language: 'en',
        );
        final secondUser = await study.createUserPoem(
          title: 'Other Custom',
          authorNames: 'Another Writer',
          body: 'Second custom work text here',
          language: 'en',
          addToStudy: false,
        );

        // Combined user + corpus search with pagination.
        final page0 = await combinedRepo.searchPoems(
          'midnight',
          const ['en'],
          limit: 1,
        );
        expect(page0, hasLength(1));
        expect(page0.first.poemKey, userPoem.poemKey);

        final allMatches = await combinedRepo.searchPoems(
          'midnight',
          const ['en'],
        );
        expect(allMatches.map((p) => p.poemKey), contains(userPoem.poemKey));
        expect(allMatches.map((p) => p.poemKey), contains(raven.poemKey));

        final emptyPage = await combinedRepo.searchPoems(
          'midnight',
          const ['en'],
          offset: 100,
        );
        expect(emptyPage, isEmpty);

        // Combined user + corpus passages.
        final combinedPassages = await combinedRepo.findCandidatePassages(
          const ['once', 'upon', 'midnight'],
        );
        expect(
          combinedPassages.map((p) => p.poemKey),
          contains(userPoem.poemKey),
        );
        expect(
          combinedPassages.map((p) => p.poemKey),
          contains(raven.poemKey),
        );

        // Short 3-letter words cover long3 fallback in user passage search.
        final shortPassages = await combinedRepo.findCandidatePassages(
          const ['cat', 'dog', 'sun'],
        );
        expect(
          shortPassages.map((p) => p.poemKey),
          contains(userPoem.poemKey),
        );

        // findPoemByContentHash across user and corpus DBs with excludePoemKey.
        final hashDupUser = await study.createUserPoem(
          title: 'Raven Copy',
          body: raven.body,
          language: 'en',
        );
        final foundCorpus = await combinedRepo.findPoemByContentHash(
          ravenHash,
          excludePoemKey: hashDupUser.poemKey,
        );
        expect(foundCorpus?.poemKey, raven.poemKey);
        final excludedBoth = await combinedRepo.findPoemByContentHash(
          ravenHash,
          excludePoemKey: raven.poemKey,
        );
        expect(excludedBoth?.poemKey, hashDupUser.poemKey);

        // SearchCubit with customOnly: true skips corpus study chunks/cards
        // and applies authorFilter to non-enrolled user poems.
        await study.submitReview(
          poemKey: raven.poemKey,
          rating: fsrs.Rating.good,
        );
        await study.addPoemToStudy(
          poemKey: raven.poemKey,
          poemBody: raven.body,
          now: DateTime.utc(2026),
        );
        final cubit = SearchCubit(combinedRepo, study: study);
        addTearDown(cubit.close);

        final loadedFuture = cubit.stream.firstWhere((s) => s is SearchLoaded);
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.all,
            source: PoemSourceFilter.my,
            author: 'Another Writer',
          ),
          immediate: true,
        );
        final loaded = await loadedFuture as SearchLoaded;
        expect(
          loaded.poems.map((p) => p.poemKey),
          [secondUser.poemKey],
        );
        expect(loaded.chunks, isEmpty);
        expect(loaded.studyPoems, isEmpty);
      },
    );
  });
}
