import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/corpus_body_carry_over.dart';
import 'package:mneme/db/database.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Map<String, Object?> _poem(
  int id,
  String key, {
  required String hash,
  String body = '',
  bool downloaded = false,
}) => {
  'id': id,
  'title': 'Poem $id',
  'author_names': 'Author',
  'body': body,
  'year': null,
  'alt_titles': null,
  'poemKey': key,
  'language': 'en',
  'contentHash': hash,
  'shard_id': 'a1',
  'body_downloaded': downloaded ? 1 : 0,
};

Future<void> _createCorpus(
  String path,
  List<Map<String, Object?>> poems, {
  List<Map<String, Object?>> passages = const [],
}) async {
  final db = AppDatabase(NativeDatabase(File(path)));
  try {
    await db.batchInsertPoems(poems);
    await db.batchInsertPassages(passages);
    await db.customStatement(
      'INSERT INTO passages_fts (rowid, search_text) '
      'SELECT id, search_text FROM poem_passages',
    );
  } finally {
    await db.close();
  }
}

void main() {
  late Directory tempDir;
  late String previousPath;
  late String stagedPath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('carry_over_test');
    previousPath = p.join(tempDir.path, 'en.db');
    stagedPath = p.join(tempDir.path, 'en.db.tmp');
  });

  tearDown(() => tempDir.deleteSync(recursive: true));

  test('carries unchanged downloaded bodies and passages into a new catalog '
      'and keeps FTS in sync', () async {
    await _createCorpus(
      previousPath,
      [
        _poem(1, 'en:1', hash: 'h1', body: 'Ocean waves', downloaded: true),
        _poem(2, 'en:2', hash: 'old', body: 'Old text', downloaded: true),
        _poem(3, 'en:3', hash: 'h3'),
      ],
      passages: [
        {
          'poem_id': 1,
          'start_token': 0,
          'end_token': 2,
          'search_text': 'ocean waves',
        },
      ],
    );
    // New release renumbers ids, changes en:2 and adds en:4.
    await _createCorpus(stagedPath, [
      _poem(10, 'en:1', hash: 'h1'),
      _poem(11, 'en:2', hash: 'new'),
      _poem(12, 'en:3', hash: 'h3'),
      _poem(13, 'en:4', hash: 'h4'),
    ]);

    final carried = carryOverDownloadedBodies(
      stagedPath: stagedPath,
      previousPath: previousPath,
    );
    expect(carried, 1);

    final db = sqlite3.open(stagedPath);
    addTearDown(db.close);
    final rows = {
      for (final r in db.select(
        'SELECT poem_key, body, body_downloaded FROM poems',
      ))
        r['poem_key'] as String: (r['body'], r['body_downloaded']),
    };
    expect(rows['en:1'], ('Ocean waves', 1));
    expect(rows['en:2'], ('', 0), reason: 'changed content is not reused');
    expect(rows['en:3'], ('', 0), reason: 'undownloaded stays undownloaded');
    expect(rows['en:4'], ('', 0));

    final ftsHit = db.select(
      'SELECT rowid FROM poems_fts WHERE poems_fts MATCH ?',
      ['body : "ocean"'],
    );
    expect(ftsHit.single['rowid'], 10);
    final passageHit = db.select(
      'SELECT p.poem_id, p.start_token, p.end_token FROM passages_fts '
      'JOIN poem_passages p ON p.id = passages_fts.rowid '
      'WHERE passages_fts MATCH ?',
      ['"waves"'],
    );
    expect(passageHit.single['poem_id'], 10);
    expect(passageHit.single['end_token'], 2);
  });

  test('returns 0 and keeps staged db when nothing matches', () async {
    await _createCorpus(previousPath, [_poem(1, 'en:1', hash: 'h1')]);
    await _createCorpus(stagedPath, [_poem(1, 'en:1', hash: 'h1')]);

    expect(
      carryOverDownloadedBodies(
        stagedPath: stagedPath,
        previousPath: previousPath,
      ),
      0,
    );
  });

  test('returns 0 when the previous database is not a corpus', () async {
    await _createCorpus(stagedPath, [_poem(1, 'en:1', hash: 'h1')]);
    sqlite3.open(previousPath)
      ..execute('CREATE TABLE unrelated (x)')
      ..close();

    expect(
      carryOverDownloadedBodies(
        stagedPath: stagedPath,
        previousPath: previousPath,
      ),
      0,
    );
  });

  test('returns 0 when the previous file is not a database', () async {
    await _createCorpus(stagedPath, [_poem(1, 'en:1', hash: 'h1')]);
    File(previousPath).writeAsStringSync('not a database');

    expect(
      carryOverDownloadedBodies(
        stagedPath: stagedPath,
        previousPath: previousPath,
      ),
      0,
    );
  });

  test('rolls back and returns 0 when copying fails midway', () async {
    await _createCorpus(previousPath, [
      _poem(1, 'en:1', hash: 'h1', body: 'Ocean waves', downloaded: true),
    ]);
    await _createCorpus(stagedPath, [_poem(1, 'en:1', hash: 'h1')]);
    sqlite3.open(stagedPath)
      ..execute(
        'CREATE TRIGGER fail_update BEFORE UPDATE ON poems '
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      )
      ..close();

    expect(
      carryOverDownloadedBodies(
        stagedPath: stagedPath,
        previousPath: previousPath,
      ),
      0,
    );
    final db = sqlite3.open(stagedPath);
    addTearDown(db.close);
    final row = db.select('SELECT body, body_downloaded FROM poems').single;
    expect(row['body'], '');
    expect(row['body_downloaded'], 0);
  });
}
