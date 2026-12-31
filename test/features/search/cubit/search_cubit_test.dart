import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';

class _InMemoryShardLoader implements CorpusShardLoader {
  _InMemoryShardLoader(this._bodies);

  final Map<String, String> _bodies;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    return ShardPayload(
      poemBodies: [
        for (final entry in _bodies.entries)
          (poemKey: entry.key, body: entry.value),
      ],
      passages: const [],
    );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase corpusDb;
  late StudyDatabase studyDb;
  late StudyRepository study;
  late PoetryRepository poetry;

  String longBody() =>
      List.generate(55, (i) => 'Line ${i + 1} of a long poem').join('\n');

  setUp(() async {
    corpusDb = AppDatabase(NativeDatabase.memory());
    studyDb = StudyDatabase(NativeDatabase.memory());
    study = StudyRepository(studyDb);
    final longText = longBody();
    await corpusDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'Short Poem',
        'author_names': 'Alice Poe',
        'body': 'One short line\nTwo short lines',
        'line_count': 2,
        'poemKey': 'en:short',
        'language': 'en',
        'contentHash': 'a' * 64,
        'body_downloaded': 1,
        'popularity': 900,
      },
      {
        'id': 2,
        'title': 'Long Poem',
        'author_names': 'Alice Poe',
        'body': longText,
        'line_count': 55,
        'poemKey': 'en:long',
        'language': 'en',
        'contentHash': 'b' * 64,
        'body_downloaded': 1,
        'popularity': 800,
      },
      {
        'id': 3,
        'title': 'Cloud Poem',
        'author_names': 'Bob Frost',
        'body': '',
        'first_line': 'First cloud line',
        'line_count': 4,
        'poemKey': 'en:cloud',
        'language': 'en',
        'contentHash': 'c' * 64,
        'body_downloaded': 0,
        'shard_id': 's0',
        'popularity': 700,
      },
    ]);
    poetry = PoetryRepository(
      corpusDb,
      language: 'en',
      shardLoader: _InMemoryShardLoader(const {
        'en:cloud': 'First cloud line\nSecond cloud line',
      }),
    );
  });

  tearDown(() async {
    await corpusDb.close();
    await studyDb.close();
  });

  test(
    'length filter applies to due chunk queue and whole-poem due items',
    () async {
      await study.addPoemToStudy(
        poemKey: 'en:short',
        poemBody: 'One short line\nTwo short lines',
      );
      await study.addPoemToStudy(
        poemKey: 'en:long',
        poemBody: longBody(),
      );
      // Also add a whole-poem due item without chunks directly via DB.
      await studyDb
          .into(studyDb.studyCards)
          .insert(
            StudyCardsCompanion.insert(
              poemKey: 'en:cloud',
              state: 1,
              dueMillis: DateTime.now()
                  .toUtc()
                  .subtract(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
            ),
          );

      final cubit = SearchCubit(poetry, study: study);
      addTearDown(cubit.close);

      cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(
          status: PoemStatusFilter.due,
          length: PoemLengthFilter.long,
        ),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final state = cubit.state as SearchLoaded;
      expect(state.studyGroups.map((g) => g.poemKey).toList(), ['en:long']);
      expect(state.poems.map((p) => p.poemKey).toList(), ['en:long']);
    },
  );

  test(
    'onPoemsDownloaded recomputes hasCloudPoems and reloads offlineOnly',
    () async {
      final cubit = SearchCubit(poetry, study: study);
      addTearDown(cubit.close);

      cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(offlineOnly: true),
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final before = cubit.state as SearchLoaded;
      expect(before.hasCloudPoems, isTrue);
      expect(before.poems.map((p) => p.poemKey), isNot(contains('en:cloud')));

      final cloudPoem = await poetry.getPoemByKey('en:cloud', language: 'en');
      await poetry.ensurePoemBodyLoaded(cloudPoem!, language: 'en');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final after = cubit.state as SearchLoaded;
      expect(after.hasCloudPoems, isFalse);
      expect(after.poems.map((p) => p.poemKey), contains('en:cloud'));
    },
  );

  test(
    'onPoemsDownloaded updates hasCloudPoems for off-page cloud poem',
    () async {
      final cubit = SearchCubit(poetry, study: study);
      addTearDown(cubit.close);

      cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(),
        poemLimit: 1,
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final before = cubit.state as SearchLoaded;
      expect(before.hasCloudPoems, isTrue);
      expect(before.poems.map((p) => p.poemKey), ['en:short']);

      final cloudPoem = await poetry.getPoemByKey('en:cloud', language: 'en');
      await poetry.ensurePoemBodyLoaded(cloudPoem!, language: 'en');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final after = cubit.state as SearchLoaded;
      expect(after.hasCloudPoems, isFalse);
    },
  );

  test(
    'loadMore deduplicates keys when browse results shift between pages',
    () async {
      final cubit = SearchCubit(poetry, study: study);
      addTearDown(cubit.close);

      cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.notStarted),
        poemLimit: 1,
        immediate: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final page1 = cubit.state as SearchLoaded;
      expect(page1.poems.map((p) => p.poemKey), ['en:short']);

      // Enroll en:long before loading page 2 so browse order shifts.
      await study.addPoemToStudy(poemKey: 'en:long', poemBody: longBody());
      cubit.loadMore();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final page2 = cubit.state as SearchLoaded;
      final keys = page2.poems.map((p) => p.poemKey).toList();
      expect(keys.toSet().length, keys.length);
      expect(keys, contains('en:cloud'));
    },
  );
}
