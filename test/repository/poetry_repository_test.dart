import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';

class _FakeShardLoader implements CorpusShardLoader {
  _FakeShardLoader(this._handler);

  final Future<ShardPayload?> Function(String language, String shardId)
  _handler;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) => _handler(language, shardId);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase enDb;
  late AppDatabase ruDb;

  setUp(() async {
    enDb = AppDatabase(NativeDatabase.memory());
    ruDb = AppDatabase(NativeDatabase.memory());
    await enDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'The Raven',
        'author_names': 'Edgar Allan Poe',
        'body': 'Once upon a midnight dreary',
        'poemKey': 'en:raven',
        'language': 'en',
        'contentHash': 'a' * 64,
        'body_downloaded': 1,
        'popularity': 900,
      },
      {
        'id': 2,
        'title': 'Cloud Ode',
        'author_names': 'Emily Dickinson',
        'body': '',
        'first_line': 'Hope is the thing',
        'poemKey': 'en:cloud',
        'language': 'en',
        'contentHash': 'b' * 64,
        'body_downloaded': 0,
        'shard_id': 's0',
        'popularity': 500,
      },
    ]);
    await ruDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'Зимнее утро',
        'author_names': 'Александр Пушкин',
        'body': 'Мороз и солнце, день чудесный',
        'poemKey': 'ru:winter',
        'language': 'ru',
        'contentHash': 'c' * 64,
        'body_downloaded': 1,
        'popularity': 950,
      },
    ]);
  });

  tearDown(() async {
    await enDb.close();
    await ruDb.close();
  });

  test(
    'routes multi-language queries, ordering, and offlineOnly browse keys',
    () async {
      final repo = PoetryRepository.multi({'en': enDb, 'ru': ruDb});

      expect(
        (await repo.getPoemByKey('en:raven', language: 'en'))?.title,
        'The Raven',
      );
      expect(
        (await repo.getPoemByKey('ru:winter', language: 'ru'))?.title,
        'Зимнее утро',
      );

      final ordered = await repo.getPoemsByKeysOrdered(
        const ['ru:winter', 'en:raven'],
        const ['en', 'ru'],
      );
      expect(ordered.map((p) => p.poemKey).toList(), ['ru:winter', 'en:raven']);

      final allBrowse = await repo.getDefaultBrowseKeys(
        const ['en', 'ru'],
        limit: 10,
      );
      expect(
        allBrowse.keys,
        containsAll(['en:raven', 'en:cloud', 'ru:winter']),
      );

      final offlineBrowse = await repo.getDefaultBrowseKeys(
        const ['en', 'ru'],
        limit: 10,
        offlineOnly: true,
      );
      expect(offlineBrowse.keys, isNot(contains('en:cloud')));
      expect(offlineBrowse.keys, containsAll(['en:raven', 'ru:winter']));
    },
  );

  test(
    'ensurePoemBodyLoaded hydrates cloud poem and notifies stream',
    () async {
      final notified = <Set<String>>[];
      final repo = PoetryRepository.multi(
        {'en': enDb},
        shardLoader: _FakeShardLoader((_, _) async {
          return const ShardPayload(
            poemBodies: [
              (poemKey: 'en:cloud', body: 'Hope is the thing with feathers'),
            ],
            passages: [],
          );
        }),
      );
      final sub = repo.onPoemsDownloaded.listen(notified.add);
      addTearDown(sub.cancel);

      final before = await repo.getPoemByKey('en:cloud', language: 'en');
      expect(before!.bodyDownloaded, isFalse);

      final loaded = await repo.ensurePoemBodyLoaded(before, language: 'en');
      expect(loaded, isNotNull);
      expect(loaded!.bodyDownloaded, isTrue);
      expect(loaded.body, 'Hope is the thing with feathers');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notified.any((set) => set.contains('en:cloud')), isTrue);
    },
  );
}
