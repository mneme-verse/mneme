import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_planner.dart';

StudyChunk _chunk({
  required int id,
  required String poemKey,
  required DateTime dueAt,
  int chunkIndex = 0,
  String status = 'mastered',
  int? lastReviewMillis = 1,
}) {
  return StudyChunk(
    id: id,
    poemKey: poemKey,
    chunkIndex: chunkIndex,
    startToken: chunkIndex * 4,
    endToken: chunkIndex * 4 + 4,
    startLine: chunkIndex,
    endLine: chunkIndex,
    excerpt: 'Line',
    status: status,
    wrongWordsCount: 0,
    totalWordsCount: 4,
    lastScore: 1,
    state: 1,
    dueMillis: dueAt.millisecondsSinceEpoch,
    lastReviewMillis: lastReviewMillis,
    updatedAtMillis: dueAt.millisecondsSinceEpoch,
  );
}

StudyCard _card({
  required int id,
  required String poemKey,
  required DateTime dueAt,
}) {
  return StudyCard(
    id: id,
    poemKey: poemKey,
    state: 1,
    dueMillis: dueAt.millisecondsSinceEpoch,
  );
}

const _strings = StudyReminderStrings(
  channelName: 'Study reminders',
  channelDescription: 'Optional reminders when poems are due.',
  title: 'Time to practice',
  bodyWithPoem: _bodyWithPoem,
  bodyNeutral: _bodyNeutral,
);

String _bodyWithPoem(int count, String title) => '$count due ($title)';
String _bodyNeutral(int count) => '$count due';

void main() {
  final now = DateTime(2026, 12, 29, 10); // Tuesday (weekday == 2)

  group('planUpcomingReminders', () {
    test('returns empty when disabled or weekdays empty', () {
      final chunk = _chunk(id: 1, poemKey: 'ru:1', dueAt: now);

      expect(
        planUpcomingReminders(
          config: const StudyReminderConfig(),
          chunks: <StudyChunk>[chunk],
          wholePoemCards: const <StudyCard>[],
          corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Winter'},
          dailyNewChunkLimit: 3,
          newLearnedToday: 0,
          strings: _strings,
          now: now,
        ),
        isEmpty,
      );

      expect(
        planUpcomingReminders(
          config: const StudyReminderConfig(
            enabled: true,
            weekdays: <int>{},
          ),
          chunks: <StudyChunk>[chunk],
          wholePoemCards: const <StudyCard>[],
          corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Winter'},
          dailyNewChunkLimit: 3,
          newLearnedToday: 0,
          strings: _strings,
          now: now,
        ),
        isEmpty,
      );
    });

    test('enforces 5-second lead time, weekday filter, and 3-slot cap', () {
      final chunk = _chunk(id: 1, poemKey: 'ru:1', dueAt: now);

      // 4 seconds ahead is skipped (<= 5s lead time).
      final fourSecondsAhead = planUpcomingReminders(
        config: const StudyReminderConfig(
          enabled: true,
          hour: 10,
          minute: 1,
          weekdays: <int>{2},
        ),
        chunks: <StudyChunk>[chunk],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Winter'},
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: DateTime(2026, 12, 29, 10, 0, 56),
      );
      expect(fourSecondsAhead, hasLength(1));
      expect(
        fourSecondsAhead.single.scheduledAt,
        DateTime(2026, 12, 29 + 7, 10, 1),
      );

      // Exactly 1 minute ahead is eligible today.
      final oneMinAhead = planUpcomingReminders(
        config: const StudyReminderConfig(
          enabled: true,
          hour: 10,
          minute: 1,
          weekdays: <int>{2},
        ),
        chunks: <StudyChunk>[chunk],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Winter'},
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(oneMinAhead.map((r) => r.scheduledAt), <DateTime>[
        DateTime(2026, 12, 29, 10, 1),
        DateTime(2027, 1, 5, 10, 1),
      ]);

      // Two minutes ahead is eligible; caps at 3 slots across matching days.
      final capped = planUpcomingReminders(
        config: const StudyReminderConfig(
          enabled: true,
          hour: 10,
          minute: 2,
          weekdays: <int>{2, 4}, // Tue, Thu
        ),
        chunks: <StudyChunk>[chunk],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Winter'},
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now.toUtc(),
      );

      expect(
        capped.map((r) => r.id),
        studyReminderNotificationIds,
      );
      expect(capped.map((r) => r.scheduledAt), <DateTime>[
        DateTime(2026, 12, 29, 10, 2),
        DateTime(2026, 12, 31, 10, 2),
        DateTime(2027, 1, 5, 10, 2),
      ]);
      expect(
        capped.every((r) => r.payload == studyReminderPayloadOpenDue),
        true,
      );
      expect(capped.every((r) => r.title == 'Time to practice'), true);
      expect(capped.every((r) => r.body == '1 due (Winter)'), true);
    });

    test('scans up to 14 local calendar days and skips earlier empty days', () {
      final day13 = DateTime(2026, 12, 29 + 13, 19);
      final day14 = DateTime(2026, 12, 29 + 14, 19);

      final atDay13 = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[_chunk(id: 1, poemKey: 'ru:1', dueAt: day13)],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Autumn'},
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(atDay13, hasLength(1));
      expect(atDay13.single.scheduledAt, DateTime(2026, 12, 29 + 13, 20));
      expect(atDay13.single.id, 2101);

      final atDay14 = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[_chunk(id: 1, poemKey: 'ru:1', dueAt: day14)],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:1': 'Autumn'},
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(atDay14, isEmpty);
    });

    test('applies daily new-chunk pacing only to never-reviewed unlearned', () {
      final newChunks = <StudyChunk>[
        _chunk(
          id: 1,
          poemKey: 'ru:new',
          chunkIndex: 1,
          dueAt: now,
          status: 'unlearned',
          lastReviewMillis: null,
        ),
        _chunk(
          id: 2,
          poemKey: 'ru:new',
          dueAt: now,
          status: 'unlearned',
          lastReviewMillis: null,
        ),
        _chunk(
          id: 3,
          poemKey: 'ru:new',
          chunkIndex: 2,
          dueAt: now,
          status: 'unlearned',
          lastReviewMillis: null,
        ),
      ];
      final reviewedUnlearned = _chunk(
        id: 4,
        poemKey: 'ru:rev',
        dueAt: now,
        status: 'unlearned',
        lastReviewMillis: 100,
      );
      final mistakeNoReview = _chunk(
        id: 5,
        poemKey: 'ru:mis',
        dueAt: now,
        status: 'mistake',
        lastReviewMillis: null,
      );

      final planned = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[
          ...newChunks,
          reviewedUnlearned,
          mistakeNoReview,
        ],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{
          'ru:rev': 'Reviewed',
          'ru:mis': 'Mistake',
          'ru:new': 'New Poem',
        },
        dailyNewChunkLimit: 2,
        newLearnedToday: 2,
        strings: _strings,
        now: now,
      );

      // Day 0: 0 new chunks allowed + 2 non-new chunks = 2 due.
      expect(planned[0].body, '2 due (Mistake)');
      // Day 1 & 2: up to 2 new chunks allowed + 2 non-new chunks = 4 due.
      expect(planned[1].body, '4 due (Mistake)');
      expect(planned[2].body, '4 due (Mistake)');

      // Negative limit/learnedToday clamps cleanly to zero.
      final zeroBudget = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: newChunks,
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{'ru:new': 'New Poem'},
        dailyNewChunkLimit: -2,
        newLearnedToday: -5,
        strings: _strings,
        now: now,
      );
      expect(zeroBudget, isEmpty);
    });

    test('counts standalone cards without double-counting chunk poems', () {
      final chunk = _chunk(id: 1, poemKey: 'ru:chunked', dueAt: now);
      final duplicateCard = _card(id: 1, poemKey: 'ru:chunked', dueAt: now);
      final standaloneLate = _card(
        id: 2,
        poemKey: 'en:2',
        dueAt: now.add(const Duration(minutes: 10)),
      );
      final standaloneEarly = _card(id: 3, poemKey: 'en:1', dueAt: now);
      final standaloneTie = _card(id: 4, poemKey: 'en:0', dueAt: now);

      final planned = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[chunk],
        wholePoemCards: <StudyCard>[
          duplicateCard,
          standaloneLate,
          standaloneEarly,
          standaloneTie,
        ],
        corpusPoemTitlesByKey: const <String, String>{
          'en:0': 'Alpha',
          'en:1': 'Beta',
        },
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );

      // 1 chunk + 3 standalone cards (duplicate card excluded).
      expect(planned.first.body, '4 due (Alpha)');
    });

    test('never leaks user poem keys and falls back to neutral body', () {
      final userChunk = _chunk(
        id: 1,
        poemKey: 'user:secret123',
        dueAt: now.subtract(const Duration(hours: 2)),
      );
      final blankTitleChunk = _chunk(
        id: 2,
        poemKey: 'ru:blank',
        dueAt: now.subtract(const Duration(hours: 1)),
      );
      final validCorpusChunk = _chunk(
        id: 3,
        poemKey: 'ru:public',
        dueAt: now,
      );

      final withCorpusFallback = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[userChunk, blankTitleChunk, validCorpusChunk],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{
          'user:secret123': 'Private Draft',
          'ru:blank': '   ',
          'ru:public': '  Public Poem  ',
        },
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(withCorpusFallback.first.body, '3 due (Public Poem)');

      final userOnly = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: <StudyChunk>[userChunk],
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{
          'user:secret123': 'Private Draft',
        },
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(userOnly.first.body, '1 due');
    });

    test('sorts due chunks deterministically by due, key, then index', () {
      final chunks = <StudyChunk>[
        _chunk(id: 1, poemKey: 'ru:b', dueAt: now),
        _chunk(id: 2, poemKey: 'ru:a', chunkIndex: 1, dueAt: now),
        _chunk(id: 3, poemKey: 'ru:a', dueAt: now),
      ];

      final planned = planUpcomingReminders(
        config: const StudyReminderConfig(enabled: true),
        chunks: chunks,
        wholePoemCards: const <StudyCard>[],
        corpusPoemTitlesByKey: const <String, String>{
          'ru:a': 'First',
          'ru:b': 'Second',
        },
        dailyNewChunkLimit: 3,
        newLearnedToday: 0,
        strings: _strings,
        now: now,
      );
      expect(planned.first.body, '3 due (First)');
    });
  });

  group('PlannedStudyReminder', () {
    test('supports value equality and hashCode', () {
      final at = DateTime(2026, 12, 29, 20);
      final a = PlannedStudyReminder(
        id: 2101,
        scheduledAt: at,
        title: 'Title',
        body: 'Body',
      );
      final b = PlannedStudyReminder(
        id: 2101,
        scheduledAt: at,
        title: 'Title',
        body: 'Body',
      );

      expect(a, equals(a));
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(
          equals(
            PlannedStudyReminder(
              id: 2102,
              scheduledAt: at,
              title: 'Title',
              body: 'Body',
            ),
          ),
        ),
      );
      expect(
        a,
        isNot(
          equals(
            PlannedStudyReminder(
              id: 2101,
              scheduledAt: at.add(const Duration(minutes: 1)),
              title: 'Title',
              body: 'Body',
            ),
          ),
        ),
      );
      expect(
        a,
        isNot(
          equals(
            PlannedStudyReminder(
              id: 2101,
              scheduledAt: at,
              title: 'Other',
              body: 'Body',
            ),
          ),
        ),
      );
      expect(
        a,
        isNot(
          equals(
            PlannedStudyReminder(
              id: 2101,
              scheduledAt: at,
              title: 'Title',
              body: 'Other',
            ),
          ),
        ),
      );
      expect(
        a,
        isNot(
          equals(
            PlannedStudyReminder(
              id: 2101,
              scheduledAt: at,
              title: 'Title',
              body: 'Body',
              payload: 'other',
            ),
          ),
        ),
      );
    });
  });
}
