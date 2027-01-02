import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/reminders/study_reminder_planner.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Builds calm localized [StudyReminderStrings] from [l10n].
StudyReminderStrings studyReminderStringsFromL10n(AppLocalizations l10n) =>
    StudyReminderStrings(
      channelName: l10n.studyRemindersChannelName,
      channelDescription: l10n.studyRemindersChannelDesc,
      title: l10n.studyRemindersNotificationTitle,
      bodyWithPoem: l10n.studyRemindersBodyWithPoem,
      bodyNeutral: l10n.studyRemindersBodyNeutral,
    );

/// Returns localized short weekday labels ordered Monday..Sunday.
List<String> reminderWeekdayLabelsFromL10n(AppLocalizations l10n) => <String>[
  l10n.weekdayShortMon,
  l10n.weekdayShortTue,
  l10n.weekdayShortWed,
  l10n.weekdayShortThu,
  l10n.weekdayShortFri,
  l10n.weekdayShortSat,
  l10n.weekdayShortSun,
];

/// Concrete [StudyReminderDataSource] backed by [StudyRepository] and
/// [PoetryRepository].
///
/// Strictly avoids resolving titles for user-imported poems (`user:` keys).
class RepositoryStudyReminderDataSource implements StudyReminderDataSource {
  RepositoryStudyReminderDataSource({
    required this.study,
    required this.poetry,
  });

  final StudyRepository study;
  final PoetryRepository poetry;

  @override
  Future<List<StudyChunk>> loadChunks() => study.studyChunks();

  @override
  Future<List<StudyCard>> loadCards() => study.allStudyCards();

  @override
  Future<int> loadNewLearnedToday(DateTime now) async =>
      (await study.getStudyStats(now: now)).newLearnedToday;

  @override
  Future<String?> loadCorpusPoemTitle(String poemKey) async {
    if (isUserPoemKey(poemKey)) return null;
    final poem = await poetry.getPoemByKey(poemKey);
    return poem?.title;
  }
}
