import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reminders/study_reminder_l10n.dart';
import 'package:mneme/l10n/gen/app_localizations_en.dart';
import 'package:mneme/l10n/gen/app_localizations_ru.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  test('maps EN and RU reminder strings and weekday labels', () {
    final en = AppLocalizationsEn();
    final enStrings = studyReminderStringsFromL10n(en);
    expect(enStrings.channelName, en.studyRemindersChannelName);
    expect(enStrings.channelDescription, en.studyRemindersChannelDesc);
    expect(enStrings.title, en.studyRemindersNotificationTitle);
    expect(enStrings.bodyWithPoem(1, 'The Raven'), contains('The Raven'));
    expect(enStrings.bodyWithPoem(3, 'The Raven'), contains('3'));
    expect(enStrings.bodyNeutral(1), contains('1 stanza'));
    expect(enStrings.bodyNeutral(4), contains('4 stanzas'));
    expect(en.studyRemindersNextScheduled('Jan 2'), contains('Jan 2'));
    expect(en.studyRemindersNoneDue, isNotEmpty);
    expect(en.studyRemindersExactAlarmHint, isNotEmpty);
    expect(en.studyRemindersAllowExactButton, isNotEmpty);
    expect(en.studyRemindersTestButton, isNotEmpty);
    expect(en.studyRemindersTestBody, isNotEmpty);
    expect(en.studyRemindersTestSentSnack, isNotEmpty);
    expect(en.studyRemindersTestFailedSnack, isNotEmpty);
    expect(reminderWeekdayLabelsFromL10n(en), hasLength(7));

    final ru = AppLocalizationsRu();
    final ruStrings = studyReminderStringsFromL10n(ru);
    expect(ruStrings.bodyWithPoem(1, 'Ворон'), contains('Ворон'));
    expect(ruStrings.bodyWithPoem(2, 'Ворон'), contains('строфы'));
    expect(ruStrings.bodyWithPoem(5, 'Ворон'), contains('строф'));
    expect(ruStrings.bodyNeutral(3), contains('строфы'));
    expect(ru.studyRemindersNextScheduled('2 янв.'), contains('2 янв.'));
    expect(ru.studyRemindersNoneDue, isNotEmpty);
    expect(ru.studyRemindersExactAlarmHint, isNotEmpty);
    expect(ru.studyRemindersAllowExactButton, isNotEmpty);
    expect(ru.studyRemindersTestButton, isNotEmpty);
    expect(ru.studyRemindersTestBody, isNotEmpty);
    expect(ru.studyRemindersTestSentSnack, isNotEmpty);
    expect(ru.studyRemindersTestFailedSnack, isNotEmpty);
    expect(reminderWeekdayLabelsFromL10n(ru), [
      'Пн',
      'Вт',
      'Ср',
      'Чт',
      'Пт',
      'Сб',
      'Вс',
    ]);
  });

  test(
    'RepositoryStudyReminderDataSource loads study state and hides user titles',
    () async {
      final studyDb = StudyDatabase(NativeDatabase.memory());
      final corpusDb = AppDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      addTearDown(corpusDb.close);

      final study = StudyRepository(studyDb);
      final poetry = PoetryRepository(corpusDb, userPoemsDb: studyDb);

      await corpusDb
          .into(corpusDb.poems)
          .insert(
            PoemsCompanion.insert(
              poemKey: 'poetree:en:raven',
              title: 'The Raven',
              body: 'Once upon a midnight dreary',
              authorNames: 'Edgar Allan Poe',
              language: 'en',
              contentHash: '0' * 64,
            ),
          );
      await study.createUserPoem(
        title: 'Secret Draft',
        body: 'Private verse line one\nPrivate verse line two',
        language: 'en',
      );
      await study.addPoemToStudy(
        poemKey: 'poetree:en:raven',
        poemBody: 'Once upon a midnight dreary',
      );

      final userPoems = await study.getUserPoems();
      final userKey = userPoems.single.poemKey;

      final source = RepositoryStudyReminderDataSource(
        study: study,
        poetry: poetry,
      );

      final chunks = await source.loadChunks();
      expect(chunks, isNotEmpty);

      final cards = await source.loadCards();
      expect(cards.map((c) => c.poemKey), contains('poetree:en:raven'));

      expect(await source.loadNewLearnedToday(DateTime.now()), 0);
      expect(
        await source.loadCorpusPoemTitle('poetree:en:raven'),
        'The Raven',
      );
      expect(await source.loadCorpusPoemTitle('poetree:en:missing'), isNull);
      expect(await source.loadCorpusPoemTitle(userKey), isNull);
    },
  );
}
