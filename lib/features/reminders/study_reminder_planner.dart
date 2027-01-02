import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';

/// Fixed notification IDs for the rolling 3-slot reminder window.
const List<int> studyReminderNotificationIds = <int>[2101, 2102, 2103];

/// Tap payload emitted when a reminder notification should open due items.
const String studyReminderPayloadOpenDue = 'open_due';

/// Maximum number of local calendar days ahead scanned for due items.
const int _scanDaysAhead = 14;

/// Minimum lead time required before scheduling a candidate reminder.
const Duration _minimumLeadTime = Duration(seconds: 5);

/// Localized text callbacks used when planning reminder notifications.
@immutable
class StudyReminderStrings {
  const StudyReminderStrings({
    required this.channelName,
    required this.channelDescription,
    required this.title,
    required this.bodyWithPoem,
    required this.bodyNeutral,
  });

  final String channelName;
  final String channelDescription;
  final String title;
  final String Function(int count, String title) bodyWithPoem;
  final String Function(int count) bodyNeutral;
}

/// A single concrete local notification ready to schedule on Android.
@immutable
class PlannedStudyReminder {
  const PlannedStudyReminder({
    required this.id,
    required this.scheduledAt,
    required this.title,
    required this.body,
    this.payload = studyReminderPayloadOpenDue,
  });

  final int id;
  final DateTime scheduledAt;
  final String title;
  final String body;
  final String payload;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlannedStudyReminder &&
            other.id == id &&
            other.scheduledAt == scheduledAt &&
            other.title == title &&
            other.body == body &&
            other.payload == payload;
  }

  @override
  int get hashCode => Object.hash(id, scheduledAt, title, body, payload);
}

/// Plans up to 3 upcoming study reminder notifications across the next 14
/// local calendar days.
///
/// Only includes days where at least one chunk or standalone whole-poem card
/// is due after applying daily new-chunk pacing. User-imported poem titles
/// (`user:*`) are never placed into notification text.
List<PlannedStudyReminder> planUpcomingReminders({
  required StudyReminderConfig config,
  required List<StudyChunk> chunks,
  required List<StudyCard> wholePoemCards,
  required Map<String, String> corpusPoemTitlesByKey,
  required int dailyNewChunkLimit,
  required int newLearnedToday,
  required StudyReminderStrings strings,
  required DateTime now,
}) {
  if (!config.enabled || config.weekdays.isEmpty) {
    return const <PlannedStudyReminder>[];
  }

  final localNow = now.isUtc ? now.toLocal() : now;
  final earliest = localNow.add(_minimumLeadTime);
  final effectiveLimit = max(0, dailyNewChunkLimit);
  final effectiveLearnedToday = max(0, newLearnedToday);

  final chunkPoemKeys = <String>{for (final chunk in chunks) chunk.poemKey};
  final reviewedChunks = <StudyChunk>[];
  final newChunks = <StudyChunk>[];
  for (final chunk in chunks) {
    if (chunk.lastReviewMillis == null && chunk.status == 'unlearned') {
      newChunks.add(chunk);
    } else {
      reviewedChunks.add(chunk);
    }
  }
  reviewedChunks.sort(_compareChunks);
  newChunks.sort(_compareChunks);

  final standaloneCards = <StudyCard>[
    for (final card in wholePoemCards)
      if (!chunkPoemKeys.contains(card.poemKey)) card,
  ]..sort(_compareCards);

  final planned = <PlannedStudyReminder>[];
  for (var offset = 0; offset < _scanDaysAhead; offset++) {
    if (planned.length >= studyReminderNotificationIds.length) break;

    final candidate = DateTime(
      localNow.year,
      localNow.month,
      localNow.day + offset,
      config.hour,
      config.minute,
    );
    if (!candidate.isAfter(earliest)) continue;
    if (!config.weekdays.contains(candidate.weekday)) continue;

    final candidateMs = candidate.millisecondsSinceEpoch;
    final dueReviewed = <StudyChunk>[
      for (final chunk in reviewedChunks)
        if (chunk.dueMillis <= candidateMs) chunk,
    ];
    final newBudget = offset == 0
        ? (effectiveLimit - effectiveLearnedToday).clamp(0, effectiveLimit)
        : effectiveLimit;
    final dueNew = <StudyChunk>[
      for (final chunk in newChunks)
        if (chunk.dueMillis <= candidateMs) chunk,
    ].take(newBudget).toList();
    final dueCards = <StudyCard>[
      for (final card in standaloneCards)
        if (card.dueMillis <= candidateMs) card,
    ];

    final dueCount = dueReviewed.length + dueNew.length + dueCards.length;
    if (dueCount == 0) continue;

    final corpusTitle = _pickCorpusPoemTitle(
      dueKeys: <String>[
        for (final chunk in dueReviewed) chunk.poemKey,
        for (final chunk in dueNew) chunk.poemKey,
        for (final card in dueCards) card.poemKey,
      ],
      corpusPoemTitlesByKey: corpusPoemTitlesByKey,
    );

    planned.add(
      PlannedStudyReminder(
        id: studyReminderNotificationIds[planned.length],
        scheduledAt: candidate,
        title: strings.title,
        body: corpusTitle != null
            ? strings.bodyWithPoem(dueCount, corpusTitle)
            : strings.bodyNeutral(dueCount),
      ),
    );
  }

  return planned;
}

int _compareChunks(StudyChunk a, StudyChunk b) {
  final byDue = a.dueMillis.compareTo(b.dueMillis);
  if (byDue != 0) return byDue;
  final byKey = a.poemKey.compareTo(b.poemKey);
  if (byKey != 0) return byKey;
  return a.chunkIndex.compareTo(b.chunkIndex);
}

int _compareCards(StudyCard a, StudyCard b) {
  final byDue = a.dueMillis.compareTo(b.dueMillis);
  if (byDue != 0) return byDue;
  return a.poemKey.compareTo(b.poemKey);
}

String? _pickCorpusPoemTitle({
  required List<String> dueKeys,
  required Map<String, String> corpusPoemTitlesByKey,
}) {
  for (final key in dueKeys) {
    if (isUserPoemKey(key)) continue;
    final title = corpusPoemTitlesByKey[key]?.trim();
    if (title != null && title.isNotEmpty) return title;
  }
  return null;
}
