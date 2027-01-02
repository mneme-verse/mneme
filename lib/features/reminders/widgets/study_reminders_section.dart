import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';

/// Reusable settings controls for local study reminders under
/// `Settings -> Study`.
class StudyRemindersSection extends StatelessWidget {
  const StudyRemindersSection({
    required this.title,
    required this.subtitle,
    required this.timeLabel,
    required this.daysLabel,
    required this.weekdayLabels,
    required this.permissionDeniedText,
    required this.openSettingsLabel,
    required this.atLeastOneDayHint,
    required this.config,
    required this.permissionDenied,
    required this.onToggle,
    required this.onPickTime,
    required this.onToggleWeekday,
    required this.onOpenSystemSettings,
    this.scheduleStatusText,
    this.exactAlarmsAllowed = true,
    this.exactAlarmHintText,
    this.exactAlarmButtonLabel,
    this.onRequestExactAlarms,
    this.testNotificationLabel,
    this.onSendTestNotification,
    super.key,
  }) : assert(
         weekdayLabels.length == 7,
         'weekdayLabels must contain 7 labels (Mon..Sun)',
       );

  final String title;
  final String subtitle;
  final String timeLabel;
  final String daysLabel;
  final List<String> weekdayLabels;
  final String permissionDeniedText;
  final String openSettingsLabel;
  final String atLeastOneDayHint;
  final StudyReminderConfig config;
  final bool permissionDenied;
  final ValueChanged<bool> onToggle;
  final VoidCallback onPickTime;
  final ValueChanged<int> onToggleWeekday;
  final VoidCallback onOpenSystemSettings;
  final String? scheduleStatusText;
  final bool exactAlarmsAllowed;
  final String? exactAlarmHintText;
  final String? exactAlarmButtonLabel;
  final VoidCallback? onRequestExactAlarms;
  final String? testNotificationLabel;
  final VoidCallback? onSendTestNotification;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final formattedTime = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay(hour: config.hour, minute: config.minute),
    );
    final showExactAlarmHint =
        config.enabled &&
        !exactAlarmsAllowed &&
        exactAlarmHintText != null &&
        exactAlarmButtonLabel != null &&
        onRequestExactAlarms != null;
    final showTestButton =
        config.enabled &&
        testNotificationLabel != null &&
        onSendTestNotification != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('settings-reminders-toggle'),
          value: config.enabled,
          onChanged: onToggle,
          title: Text(title),
          subtitle: Text(subtitle),
        ),
        if (config.enabled) ...[
          const Divider(height: 1),
          ListTile(
            key: const ValueKey('settings-reminders-time'),
            leading: const Icon(Icons.schedule_outlined),
            title: Text(timeLabel),
            trailing: Text(
              formattedTime,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            onTap: onPickTime,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  daysLabel,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < 7; i++)
                      FilterChip(
                        key: ValueKey('settings-reminders-day-${i + 1}'),
                        label: Text(weekdayLabels[i]),
                        selected: config.weekdays.contains(i + 1),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => onToggleWeekday(i + 1),
                      ),
                  ],
                ),
                if (config.weekdays.length <= 1) ...[
                  const SizedBox(height: 8),
                  Text(
                    atLeastOneDayHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (scheduleStatusText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    scheduleStatusText!,
                    key: const ValueKey('settings-reminders-status'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (showExactAlarmHint) ...[
                  const SizedBox(height: 12),
                  DecoratedBox(
                    key: const ValueKey('settings-reminders-exact-alarm-hint'),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            exactAlarmHintText!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            key: const ValueKey(
                              'settings-reminders-allow-exact',
                            ),
                            onPressed: onRequestExactAlarms,
                            icon: const Icon(Icons.alarm_on_outlined, size: 18),
                            label: Text(exactAlarmButtonLabel!),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (showTestButton) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const ValueKey('settings-reminders-test'),
                    onPressed: onSendTestNotification,
                    icon: const Icon(
                      Icons.notifications_active_outlined,
                      size: 18,
                    ),
                    label: Text(testNotificationLabel!),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (permissionDenied)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.notifications_off_outlined,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            permissionDeniedText,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('settings-reminders-open-settings'),
                      onPressed: onOpenSystemSettings,
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: Text(openSettingsLabel),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
