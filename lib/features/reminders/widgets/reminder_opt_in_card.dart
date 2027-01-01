import 'package:material_ui/material_ui.dart';

/// Compact non-modal Material 3 card offering optional study reminders.
class ReminderOptInCard extends StatelessWidget {
  const ReminderOptInCard({
    required this.title,
    required this.body,
    required this.enableLabel,
    required this.dismissLabel,
    required this.onEnable,
    required this.onDismiss,
    this.enabled = true,
    super.key,
  });

  final String title;
  final String body;
  final String enableLabel;
  final String dismissLabel;
  final VoidCallback onEnable;
  final VoidCallback onDismiss;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      key: const ValueKey('reminder-opt-in-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.notifications_none_outlined,
                  color: scheme.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              body,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              overflowSpacing: 8,
              children: [
                TextButton(
                  key: const ValueKey('reminder-opt-in-dismiss'),
                  onPressed: enabled ? onDismiss : null,
                  child: Text(dismissLabel),
                ),
                FilledButton.tonal(
                  key: const ValueKey('reminder-opt-in-enable'),
                  onPressed: enabled ? onEnable : null,
                  child: Text(enableLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
