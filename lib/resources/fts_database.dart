import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart';

/// Read-only query interface for an optional L2 `<lang>.fts.db` module.
///
/// Works identically on native IO (backed by `sqlite3` [CommonDatabase]) and
/// web (backed by drift's [QueryExecutor] over `WasmDatabase`).
abstract class FtsDatabase {
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]);

  Future<void> close();
}

/// [FtsDatabase] backed by a native or in-memory `sqlite3` [CommonDatabase].
class SqliteFtsDatabase implements FtsDatabase {
  SqliteFtsDatabase(this._db);

  final CommonDatabase _db;

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final result = _db.select(sql, params);
    return [
      for (final row in result) Map<String, Object?>.from(row),
    ];
  }

  @override
  Future<void> close() async {
    _db.close();
  }
}

/// [FtsDatabase] backed by a drift [QueryExecutor] (used on web WasmDatabase).
class ExecutorFtsDatabase implements FtsDatabase {
  ExecutorFtsDatabase(this._executor);

  final QueryExecutor _executor;
  var _opened = false;

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    if (!_opened) {
      await _executor.ensureOpen(_ReadOnlyExecutorUser());
      _opened = true;
    }
    return _executor.runSelect(sql, params);
  }

  @override
  Future<void> close() => _executor.close();
}

class _ReadOnlyExecutorUser extends QueryExecutorUser {
  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
