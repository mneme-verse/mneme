import 'package:mneme/db/database.dart';
import 'package:sqlite3/common.dart';

/// Platform-independent carry-over helper that copies unchanged downloaded
/// poem bodies (and passages, when present) from [previous] into [target].
///
/// Matches native `carryOverDownloadedBodies` semantics without requiring
/// `ATTACH DATABASE`, so it works across Drift Web (OPFS / IndexedDB) as well
/// as native connections. Merges in chunks of [chunkSize] poems to keep the
/// UI responsive. Returns the number of carried poems, or `0` on schema
/// mismatch / SQLite error.
Future<int> carryOverDownloadedBodiesBetweenDatabases({
  required AppDatabase target,
  required AppDatabase previous,
  int chunkSize = 200,
}) async {
  try {
    final prevCols = await _tableColumns(previous, 'poems');
    if (!prevCols.containsAll(const ['poem_key', 'content_hash', 'body'])) {
      return 0;
    }
    final targetCols = await _tableColumns(target, 'poems');
    if (!targetCols.containsAll(const [
      'poem_key',
      'content_hash',
      'body',
      'body_downloaded',
    ])) {
      return 0;
    }

    final neededRows = await target
        .customSelect(
          'SELECT poem_key, content_hash FROM poems WHERE body_downloaded = 0',
        )
        .get();
    if (neededRows.isEmpty) return 0;

    final neededByKey = <String, String>{
      for (final row in neededRows)
        row.read<String>('poem_key'): row.read<String>('content_hash'),
    };

    // Pre-v3 databases had no shards: every stored body was downloaded.
    final prevDownloadedClause = prevCols.contains('body_downloaded')
        ? 'body_downloaded = 1'
        : '1';
    final prevPoemRows = await previous
        .customSelect(
          'SELECT id, poem_key, content_hash, body FROM poems '
          "WHERE $prevDownloadedClause AND body != ''",
        )
        .get();

    final matchedBodies = <({String poemKey, String body})>[];
    final oldIdToPoemKey = <int, String>{};
    for (final row in prevPoemRows) {
      final poemKey = row.read<String>('poem_key');
      final contentHash = row.read<String>('content_hash');
      if (neededByKey[poemKey] != contentHash) continue;
      final body = row.read<String>('body');
      matchedBodies.add((poemKey: poemKey, body: body));
      oldIdToPoemKey[row.read<int>('id')] = poemKey;
    }
    if (matchedBodies.isEmpty) return 0;

    final copyPassages =
        (await _tableColumns(previous, 'poem_passages')).contains(
          'search_text',
        ) &&
        (await _tableColumns(target, 'poem_passages')).contains('search_text');

    final matchedPassages =
        <
          ({
            String poemKey,
            int startToken,
            int endToken,
            String searchText,
          })
        >[];
    if (copyPassages) {
      final passageRows = await previous
          .customSelect(
            'SELECT poem_id, start_token, end_token, search_text '
            'FROM poem_passages ORDER BY id',
          )
          .get();
      for (final row in passageRows) {
        final poemKey = oldIdToPoemKey[row.read<int>('poem_id')];
        if (poemKey == null) continue;
        matchedPassages.add((
          poemKey: poemKey,
          startToken: row.read<int>('start_token'),
          endToken: row.read<int>('end_token'),
          searchText: row.read<String>('search_text'),
        ));
      }
    }

    await target.mergeShardData(
      poemBodies: matchedBodies,
      passages: matchedPassages,
      includePassages: matchedPassages.isNotEmpty,
      chunkSize: chunkSize,
    );
    return matchedBodies.length;
  } on SqliteException {
    return 0;
  }
}

Future<Set<String>> _tableColumns(AppDatabase db, String table) async => {
  for (final row in await db.customSelect('PRAGMA table_info($table)').get())
    row.read<String>('name'),
};
