import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reminders/widgets/reminder_opt_in_card.dart';

void main() {
  Widget buildSubject({
    required VoidCallback onEnable,
    required VoidCallback onDismiss,
    bool enabled = true,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: ReminderOptInCard(
            title: 'Gentle study reminders',
            body: 'Get a quiet notification when poems are due.',
            enableLabel: 'Enable',
            dismissLabel: 'Not now',
            onEnable: onEnable,
            onDismiss: onDismiss,
            enabled: enabled,
          ),
        ),
      ),
    );
  }

  testWidgets('renders text, keys, and invokes callbacks', (tester) async {
    var enableTaps = 0;
    var dismissTaps = 0;

    await tester.pumpWidget(
      buildSubject(
        onEnable: () => enableTaps++,
        onDismiss: () => dismissTaps++,
      ),
    );

    expect(find.byKey(const ValueKey('reminder-opt-in-card')), findsOneWidget);
    expect(find.text('Gentle study reminders'), findsOneWidget);
    expect(
      find.text('Get a quiet notification when poems are due.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('reminder-opt-in-enable')));
    await tester.tap(find.byKey(const ValueKey('reminder-opt-in-dismiss')));
    await tester.pump();

    expect(enableTaps, 1);
    expect(dismissTaps, 1);
  });

  testWidgets('disables action buttons when enabled is false', (tester) async {
    var enableTaps = 0;
    var dismissTaps = 0;

    await tester.pumpWidget(
      buildSubject(
        onEnable: () => enableTaps++,
        onDismiss: () => dismissTaps++,
        enabled: false,
      ),
    );

    final enableButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('reminder-opt-in-enable')),
    );
    final dismissButton = tester.widget<TextButton>(
      find.byKey(const ValueKey('reminder-opt-in-dismiss')),
    );

    expect(enableButton.onPressed, isNull);
    expect(dismissButton.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('reminder-opt-in-enable')));
    await tester.tap(find.byKey(const ValueKey('reminder-opt-in-dismiss')));
    expect(enableTaps, 0);
    expect(dismissTaps, 0);
  });
}
