import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';

class _ControlledShardLoader implements CorpusShardLoader {
  _ControlledShardLoader(this._handler);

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

  late AppDatabase corpusDb;
  late StudyDatabase studyDb;
  late StudyRepository study;

  setUp(() async {
    corpusDb = AppDatabase(NativeDatabase.memory());
    studyDb = StudyDatabase(NativeDatabase.memory());
    study = StudyRepository(studyDb);
    await corpusDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'Poem A',
        'author_names': 'Author A',
        'body': 'Alpha line one\nAlpha line two',
        'poemKey': 'en:a',
        'language': 'en',
        'contentHash': 'a' * 64,
        'body_downloaded': 1,
      },
      {
        'id': 2,
        'title': 'Poem B',
        'author_names': 'Author B',
        'body': 'Beta line one\nBeta line two',
        'poemKey': 'en:b',
        'language': 'en',
        'contentHash': 'b' * 64,
        'body_downloaded': 1,
      },
      {
        'id': 3,
        'title': 'Cloud Poem',
        'author_names': 'Author C',
        'body': '',
        'first_line': 'First cloud line',
        'poemKey': 'en:c',
        'language': 'en',
        'contentHash': 'c' * 64,
        'body_downloaded': 0,
        'shard_id': 's0',
      },
    ]);
  });

  tearDown(() async {
    await corpusDb.close();
    await studyDb.close();
  });

  test('switching poems during ReaderDownloading ignores stale load', () async {
    final gate = Completer<ShardPayload?>();
    final loader = _ControlledShardLoader((_, _) => gate.future);
    final poetry = PoetryRepository(
      corpusDb,
      language: 'en',
      shardLoader: loader,
    );
    final cubit = ReaderCubit(poetry, study);
    addTearDown(cubit.close);

    final firstLoad = cubit.load(3, poemKey: 'en:c', language: 'en');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(cubit.state, isA<ReaderDownloading>());

    await cubit.load(2, poemKey: 'en:b', language: 'en');
    expect(cubit.state, isA<ReaderLoaded>());
    expect((cubit.state as ReaderLoaded).poem.poemKey, 'en:b');

    gate.complete(
      const ShardPayload(
        poemBodies: [(poemKey: 'en:c', body: 'Loaded late')],
        passages: [],
      ),
    );
    await firstLoad;

    expect(cubit.state, isA<ReaderLoaded>());
    expect((cubit.state as ReaderLoaded).poem.poemKey, 'en:b');
  });

  test(
    'switching poems during ReaderLoading does not drop second tap',
    () async {
      final poetry = PoetryRepository(corpusDb, language: 'en');
      final cubit = ReaderCubit(poetry, study);
      addTearDown(cubit.close);

      final first = cubit.load(1, poemKey: 'en:a', language: 'en');
      expect(cubit.state, isA<ReaderLoading>());
      final second = cubit.load(2, poemKey: 'en:b', language: 'en');
      await Future.wait([first, second]);

      expect(cubit.state, isA<ReaderLoaded>());
      expect((cubit.state as ReaderLoaded).poem.poemKey, 'en:b');
    },
  );

  test('emits ReaderError when shard loader returns null body', () async {
    final loader = _ControlledShardLoader((_, _) async => null);
    final poetry = PoetryRepository(
      corpusDb,
      language: 'en',
      shardLoader: loader,
    );
    final cubit = ReaderCubit(poetry, study);
    addTearDown(cubit.close);

    await cubit.load(3, poemKey: 'en:c', language: 'en');
    expect(cubit.state, isA<ReaderError>());
  });

  test(
    'addToStudy, grade, and removeFromStudy update intervals and state',
    () async {
      final poetry = PoetryRepository(corpusDb, language: 'en');
      final cubit = ReaderCubit(poetry, study);
      addTearDown(cubit.close);

      await cubit.load(1, poemKey: 'en:a', language: 'en');
      expect(await cubit.addToStudy(), isTrue);
      final afterAdd = cubit.state as ReaderLoaded;
      expect(afterAdd.isInStudy, isTrue);
      expect(afterAdd.reviewIntervals, isNotEmpty);

      await cubit.grade(fsrs.Rating.good);
      final afterGrade = cubit.state as ReaderLoaded;
      expect(afterGrade.reviewIntervals, isNotEmpty);
      expect(
        afterGrade.reviewIntervals[fsrs.Rating.good],
        isNot(equals(afterAdd.reviewIntervals[fsrs.Rating.good])),
      );

      expect(await cubit.removeFromStudy(), isTrue);
      final afterRemove = cubit.state as ReaderLoaded;
      expect(afterRemove.isInStudy, isFalse);
      expect(afterRemove.reviewIntervals, isEmpty);
    },
  );
}
