import 'package:drift/drift.dart';
import 'package:mneme/db/study_tables.dart';

part 'study_database.g.dart';

/// Private study database: FSRS cards, review logs, and chunk progress.
///
/// Separate file from any downloadable corpus pack; keyed by stable poem
/// keys so history survives corpus replacement.
@DriftDatabase(tables: [StudyCards, StudyReviewLogs, StudyChunks, RecentPoems])
class StudyDatabase extends _$StudyDatabase {
  StudyDatabase(super.e);

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(studyChunks);
      }
      if (from < 3) {
        await m.createTable(recentPoems);
      }
    },
  );
}
