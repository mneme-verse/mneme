import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/widgets/study_reminders_section.dart';

void main() {
  const weekdays = <String>['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  Widget buildSubject({
    required StudyReminderConfig config,
    bool permissionDenied = false,
    ValueChanged<bool>? onToggle,
    VoidCallback? onPickTime,
    ValueChanged<int>? onToggleWeekday,
    VoidCallback? onOpenSystemSettings,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StudyRemindersSection(
            title: 'Study reminders',
            subtitle: 'Notify when poems are due',
            timeLabel: 'Reminder time',
            daysLabel: 'Active days',
            weekdayLabels: weekdays,
            permissionDeniedText:
                'Notifications are disabled in system settings.',
            openSettingsLabel: 'Open settings',
            atLeastOneDayHint: 'Keep at least one day selected.',
            config: config,
            permissionDenied: permissionDenied,
            onToggle: onToggle ?? (_) {},
            onPickTime: onPickTime ?? () {},
            onToggleWeekday: onToggleWeekday ?? (_) {},
            onOpenSystemSettings: onOpenSystemSettings ?? () {},
          ),
        ),
      ),
    );
  }

  testWidgets('hides schedule controls when disabled and toggles on', (
    tester,
  ) async {
    bool? toggled;
    await tester.pumpWidget(
      buildSubject(
        config: const StudyReminderConfig(),
        onToggle: (value) => toggled = value,
      ),
    );

    expect(
      find.byKey(const ValueKey('settings-reminders-toggle')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('settings-reminders-time')), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-reminders-day-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('settings-reminders-open-settings')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('settings-reminders-toggle')));
    expect(toggled, isTrue);
  });

  testWidgets('shows time, weekday chips, and fires callbacks when enabled', (
    tester,
  ) async {
    var pickedTime = false;
    final toggledDays = <int>[];

    await tester.pumpWidget(
      buildSubject(
        config: const StudyReminderConfig(
          enabled: true,
          hour: 9,
          minute: 30,
          weekdays: <int>{1, 3, 5},
        ),
        onPickTime: () => pickedTime = true,
        onToggleWeekday: toggledDays.add,
      ),
    );

    expect(find.text('9:30 AM'), findsOneWidget);
    expect(find.text('Keep at least one day selected.'), findsNothing);

    for (var day = 1; day <= 7; day++) {
      final chip = tester.widget<FilterChip>(
        find.byKey(ValueKey('settings-reminders-day-$day')),
      );
      expect(chip.selected, <int>{1, 3, 5}.contains(day));
    }

    await tester.tap(find.byKey(const ValueKey('settings-reminders-time')));
    await tester.tap(find.byKey(const ValueKey('settings-reminders-day-3')));
    await tester.tap(find.byKey(const ValueKey('settings-reminders-day-7')));

    expect(pickedTime, isTrue);
    expect(toggledDays, <int>[3, 7]);
  });

  testWidgets('shows atLeastOneDayHint when one day or fewer selected', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        config: const StudyReminderConfig(
          enabled: true,
          weekdays: <int>{2},
        ),
      ),
    );

    expect(find.text('Keep at least one day selected.'), findsOneWidget);
  });

  testWidgets(
    'shows permission denied warning and opens system settings even when off',
    (tester) async {
      var opened = 0;

      await tester.pumpWidget(
        buildSubject(
          config: const StudyReminderConfig(),
          permissionDenied: true,
          onOpenSystemSettings: () => opened++,
        ),
      );

      expect(
        find.text('Notifications are disabled in system settings.'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-reminders-open-settings')),
      );
      expect(opened, 1);
    },
  );

  testWidgets(
    'shows status text, exact-alarm prompt, and test notification button',
    (tester) async {
      var requestedExact = 0;
      var sentTest = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StudyRemindersSection(
                title: 'Study reminders',
                subtitle: 'Notify when poems are due',
                timeLabel: 'Reminder time',
                daysLabel: 'Active days',
                weekdayLabels: weekdays,
                permissionDeniedText:
                    'Notifications are disabled in system settings.',
                openSettingsLabel: 'Open settings',
                atLeastOneDayHint: 'Keep at least one day selected.',
                config: const StudyReminderConfig(enabled: true),
                permissionDenied: false,
                scheduleStatusText: 'Next reminder: Jan 2, 8:00 PM',
                exactAlarmsAllowed: false,
                exactAlarmHintText:
                    'Allow exact reminders for timely delivery.',
                exactAlarmButtonLabel: 'Allow exact time',
                onRequestExactAlarms: () => requestedExact++,
                testNotificationLabel: 'Send test notification',
                onSendTestNotification: () => sentTest++,
                onToggle: (_) {},
                onPickTime: () {},
                onToggleWeekday: (_) {},
                onOpenSystemSettings: () {},
              ),
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('settings-reminders-status')),
        findsOneWidget,
      );
      expect(find.text('Next reminder: Jan 2, 8:00 PM'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-reminders-exact-alarm-hint')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-reminders-allow-exact')),
      );
      expect(requestedExact, 1);
      await tester.tap(find.byKey(const ValueKey('settings-reminders-test')));
      expect(sentTest, 1);
    },
  );
}
