import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';

void main() {
  group('StudyReminderConfig', () {
    test('uses calm defaults', () {
      const config = StudyReminderConfig();

      expect(config.enabled, isFalse);
      expect(config.hour, 20);
      expect(config.minute, 0);
      expect(config.weekdays, StudyReminderConfig.defaultWeekdays);
      expect(config.weekdays, const <int>{1, 2, 3, 4, 5, 6, 7});
      expect(config.promptDismissed, isFalse);
    });

    test('round-trips via encodeJson and decodeJson deterministically', () {
      const config = StudyReminderConfig(
        enabled: true,
        hour: 9,
        minute: 30,
        weekdays: <int>{5, 1, 3},
        promptDismissed: true,
      );

      final json = config.toJson();
      expect(json['weekdays'], <int>[1, 3, 5]);

      final encoded = config.encodeJson();
      final decoded = StudyReminderConfig.decodeJson(encoded);

      expect(decoded, config);
      expect(decoded.hashCode, config.hashCode);
    });

    test('decodeJson falls back to defaults for null, empty, or invalid', () {
      const defaults = StudyReminderConfig();

      expect(StudyReminderConfig.decodeJson(null), defaults);
      expect(StudyReminderConfig.decodeJson(''), defaults);
      expect(StudyReminderConfig.decodeJson('{not json'), defaults);
      expect(StudyReminderConfig.decodeJson('[]'), defaults);
      expect(StudyReminderConfig.decodeJson('"text"'), defaults);
      expect(StudyReminderConfig.decodeJson('42'), defaults);
    });

    test('fromJson defensively handles bad types and out-of-range values', () {
      final parsed = StudyReminderConfig.fromJson(const <Object?, Object?>{
        'enabled': 'yes',
        'hour': 99,
        'minute': -4,
        'weekdays': <Object?>[6, 2, 0, 8, 'mon', null],
        'promptDismissed': 1,
      });

      expect(parsed.enabled, isFalse);
      expect(parsed.hour, 23);
      expect(parsed.minute, 0);
      expect(parsed.weekdays, const <int>{2, 6});
      expect(parsed.promptDismissed, isFalse);

      final lowerBound = StudyReminderConfig.fromJson(const <Object?, Object?>{
        'enabled': true,
        'hour': -5,
        'minute': 120,
        'weekdays': 'invalid',
        'promptDismissed': true,
      });

      expect(lowerBound.enabled, isTrue);
      expect(lowerBound.hour, 0);
      expect(lowerBound.minute, 59);
      expect(lowerBound.weekdays, StudyReminderConfig.defaultWeekdays);
      expect(lowerBound.promptDismissed, isTrue);

      final wrongTypes = StudyReminderConfig.fromJson(const <Object?, Object?>{
        'hour': 12.5,
        'minute': '15',
        'weekdays': <Object?>[0, 8, 'x'],
      });

      expect(wrongTypes.hour, StudyReminderConfig.defaultHour);
      expect(wrongTypes.minute, StudyReminderConfig.defaultMinute);
      expect(wrongTypes.weekdays, StudyReminderConfig.defaultWeekdays);
    });

    test('copyWith updates, clamps, and filters weekdays', () {
      const base = StudyReminderConfig();

      expect(base.copyWith(), base);

      final updated = base.copyWith(
        enabled: true,
        hour: 25,
        minute: -10,
        weekdays: <int>{0, 1, 7, 9},
        promptDismissed: true,
      );

      expect(updated.enabled, isTrue);
      expect(updated.hour, 23);
      expect(updated.minute, 0);
      expect(updated.weekdays, const <int>{1, 7});
      expect(updated.promptDismissed, isTrue);

      final emptyDays = updated.copyWith(weekdays: <int>{});
      expect(emptyDays.weekdays, isEmpty);
    });

    test('supports value equality and hashCode regardless of set order', () {
      const a = StudyReminderConfig(
        enabled: true,
        hour: 18,
        minute: 15,
        weekdays: <int>{1, 3, 5},
      );
      const b = StudyReminderConfig(
        enabled: true,
        hour: 18,
        minute: 15,
        weekdays: <int>{5, 3, 1},
      );

      expect(a, equals(a));
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(equals(a.copyWith(enabled: false))));
      expect(a, isNot(equals(a.copyWith(hour: 19))));
      expect(a, isNot(equals(a.copyWith(minute: 16))));
      expect(a, isNot(equals(a.copyWith(promptDismissed: true))));
      expect(a, isNot(equals(a.copyWith(weekdays: <int>{1, 3}))));
    });
  });

  group('canUseStudyReminders', () {
    test('returns true only on non-web Android', () {
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.android),
        isTrue,
      );
      expect(
        canUseStudyReminders(isWeb: true, platform: TargetPlatform.android),
        isFalse,
      );
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.iOS),
        isFalse,
      );
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.linux),
        isFalse,
      );
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.macOS),
        isFalse,
      );
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.windows),
        isFalse,
      );
      expect(
        canUseStudyReminders(isWeb: false, platform: TargetPlatform.fuchsia),
        isFalse,
      );
    });
  });
}
