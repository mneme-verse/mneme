import 'package:flutter/foundation.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/device_diagnostics_info.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';

/// Non-identifying study reminder status included in diagnostic reports.
@immutable
class ReminderDiagnosticsSnapshot {
  /// Creates a reminder diagnostics snapshot.
  const ReminderDiagnosticsSnapshot({
    required this.enabled,
    required this.hour,
    required this.minute,
    required this.weekdays,
    required this.osNotificationsEnabled,
    required this.exactAlarmsAllowed,
    this.pendingCount,
    this.nextScheduledAt,
  });

  final bool enabled;
  final int hour;
  final int minute;
  final List<int> weekdays;
  final bool osNotificationsEnabled;
  final bool exactAlarmsAllowed;
  final int? pendingCount;
  final DateTime? nextScheduledAt;
}

/// Inputs used to assemble a user-previewed plain-text diagnostic report.
@immutable
class DiagnosticReportInput {
  /// Creates report input data.
  const DiagnosticReportInput({
    required this.device,
    this.activeLanguages = const <String>[],
    this.installedModulesByLanguage = const <String, List<String>>{},
    this.selectedSpeechModelsByLanguage = const <String, String>{},
    this.installedSpeechModels = const <String>[],
    this.reminderStatus,
    this.audioResult,
    this.events = const <DiagnosticEvent>[],
  });

  /// Non-identifying device and app version metadata.
  final DeviceDiagnosticsInfo device;

  /// Enabled library languages (e.g. `['en', 'ru']`).
  final List<String> activeLanguages;

  /// Installed offline corpus/search modules keyed by language code.
  final Map<String, List<String>> installedModulesByLanguage;

  /// Selected speech recognition model ID keyed by language code.
  final Map<String, String> selectedSpeechModelsByLanguage;

  /// Speech model IDs installed locally.
  final List<String> installedSpeechModels;

  /// Optional non-identifying study reminder scheduling status (Android).
  final ReminderDiagnosticsSnapshot? reminderStatus;

  /// Most recent microphone/speech check result, if run.
  final AudioDiagnosticResult? audioResult;

  /// Local technical events (newest first).
  final List<DiagnosticEvent> events;
}

/// Builds a plain-text technical diagnostic report containing zero poem text,
/// zero titles, zero user paths, and zero spoken transcripts.
String buildDiagnosticReport(
  DiagnosticReportInput input, {
  DateTime? generatedAtUtc,
}) {
  final timestamp = (generatedAtUtc ?? DateTime.now()).toUtc();
  final buffer = StringBuffer()
    ..writeln('Mneme Diagnostic Report')
    ..writeln('Generated: ${timestamp.toIso8601String()}')
    ..writeln(
      'Privacy: Technical diagnostics only. '
      'No poem text, titles, audio, or transcripts included.',
    )
    ..writeln()
    ..writeln('Device')
    ..writeln('- App version: ${input.device.appVersion}')
    ..writeln('- Platform: ${input.device.platform}')
    ..writeln('- OS version: ${input.device.osVersion}')
    ..writeln('- Device model: ${input.device.deviceModel}')
    ..writeln(
      '- Supported ABIs: '
      '${_joinOrNone(input.device.supportedAbis)}',
    )
    ..writeln('- Time zone: ${input.device.timeZoneId}')
    ..writeln()
    ..writeln('Configuration')
    ..writeln('- Active languages: ${_joinOrNone(input.activeLanguages)}')
    ..writeln('- Installed modules:');

  if (input.installedModulesByLanguage.isEmpty) {
    buffer.writeln('  - none');
  } else {
    final sortedKeys = input.installedModulesByLanguage.keys.toList()..sort();
    for (final lang in sortedKeys) {
      final modules = input.installedModulesByLanguage[lang] ?? const [];
      buffer.writeln('  - $lang: ${_joinOrNone(modules)}');
    }
  }

  buffer.writeln('- Selected speech models:');
  if (input.selectedSpeechModelsByLanguage.isEmpty) {
    buffer.writeln('  - none');
  } else {
    final sortedKeys = input.selectedSpeechModelsByLanguage.keys.toList()
      ..sort();
    for (final lang in sortedKeys) {
      final model = input.selectedSpeechModelsByLanguage[lang]!;
      buffer.writeln('  - $lang: $model');
    }
  }

  buffer.writeln(
    '- Installed speech models: ${_joinOrNone(input.installedSpeechModels)}',
  );

  final reminder = input.reminderStatus;
  if (reminder != null) {
    final hh = reminder.hour.toString().padLeft(2, '0');
    final mm = reminder.minute.toString().padLeft(2, '0');
    final sortedDays = reminder.weekdays.toList()..sort();
    buffer
      ..writeln()
      ..writeln('Reminders')
      ..writeln('- Enabled: ${reminder.enabled}')
      ..writeln('- Time: $hh:$mm')
      ..writeln(
        '- Weekdays (1=Mon..7=Sun): '
        '${sortedDays.isEmpty ? 'none' : sortedDays.join(', ')}',
      )
      ..writeln(
        '- OS notifications enabled: ${reminder.osNotificationsEnabled}',
      )
      ..writeln('- Exact alarms allowed: ${reminder.exactAlarmsAllowed}')
      ..writeln('- Pending OS notifications: ${reminder.pendingCount ?? 'n/a'}')
      ..writeln(
        '- Next scheduled: '
        '${reminder.nextScheduledAt?.toUtc().toIso8601String() ?? 'none'}',
      );
  }

  buffer
    ..writeln()
    ..writeln('Audio & Speech Check');

  final audioResult = input.audioResult;
  if (audioResult == null) {
    buffer.writeln('- Not run yet');
  } else {
    final metrics = audioResult.toSafeReportMetrics();
    buffer
      ..writeln('- Permission granted: ${metrics['permissionGranted']}')
      ..writeln('- Capture duration: ${metrics['captureDurationMs']} ms')
      ..writeln('- Peak level: ${metrics['peakLevel']}')
      ..writeln('- Received bytes: ${metrics['receivedBytes']}')
      ..writeln(
        '- Declared sample rate: ${_formatHz(metrics['declaredSampleRate'])}',
      )
      ..writeln(
        '- Detected sample rate: ${_formatHz(metrics['detectedSampleRate'])}',
      )
      ..writeln('- Was resampled: ${metrics['wasResampled']}')
      ..writeln('- Speech model installed: ${metrics['speechModelInstalled']}')
      ..writeln('- Model load: ${_formatMs(metrics['modelLoadMs'])}')
      ..writeln('- Transcribe: ${_formatMs(metrics['transcribeMs'])}')
      ..writeln('- Speech detected: ${metrics['speechDetected']}');
    final errorCode = metrics['errorCode'];
    final errorSummary = metrics['errorSummary'];
    if (errorCode == null) {
      buffer.writeln('- Error: none');
    } else {
      final sanitizedSummary = errorSummary is String
          ? sanitizeDiagnosticText(errorSummary)
          : '';
      buffer.writeln(
        sanitizedSummary.isEmpty
            ? '- Error: $errorCode'
            : '- Error: $errorCode ($sanitizedSummary)',
      );
    }
  }

  buffer
    ..writeln()
    ..writeln('Recent Technical Log (${input.events.length})');

  if (input.events.isEmpty) {
    buffer.writeln('- No events recorded');
  } else {
    for (final event in input.events) {
      final code = sanitizeDiagnosticText(event.code, maxLength: 64);
      final summary = sanitizeDiagnosticText(event.summary);
      buffer.writeln(
        '- [${event.timestampUtc.toUtc().toIso8601String()}] '
        '${event.category.name} / $code: $summary',
      );
      final stack = event.stackPreview;
      if (stack != null && stack.isNotEmpty) {
        final sanitizedStack = sanitizeDiagnosticText(stack, maxLength: 600);
        buffer.writeln('  stack: $sanitizedStack');
      }
    }
  }

  return buffer.toString().trimRight();
}

/// Builds a `mailto:` URI pre-filled with a truncated copy of [reportText].
Uri buildDiagnosticEmailUri(
  String reportText, {
  String to = 'mneme-verse@proton.me',
  String subject = 'Mneme issue report',
  int maxBodyLength = 4000,
}) {
  final body = _truncateBody(reportText, maxBodyLength);
  return Uri(
    scheme: 'mailto',
    path: to,
    query:
        'subject=${Uri.encodeComponent(subject)}'
        '&body=${Uri.encodeComponent(body)}',
  );
}

/// Builds a pre-filled GitHub new-issue URI containing [reportText] inside a
/// fenced code block.
Uri buildDiagnosticGitHubIssueUri(
  String reportText, {
  String repo = 'mneme-verse/mneme',
  String title = 'Issue report',
  int maxBodyLength = 5500,
}) {
  const header = 'Please describe what happened:\n\n```text\n';
  const footer = '\n```';
  final innerBudget = maxBodyLength - header.length - footer.length;
  final inner = innerBudget > 0 ? _truncateBody(reportText, innerBudget) : '';
  final body = '$header$inner$footer';
  return Uri(
    scheme: 'https',
    host: 'github.com',
    path: '/$repo/issues/new',
    query:
        'title=${Uri.encodeComponent(title)}'
        '&body=${Uri.encodeComponent(body)}',
  );
}

String _truncateBody(String text, int maxLength) {
  if (maxLength <= 0) return '';
  if (text.length <= maxLength) return text;
  const suffix = '\n... (truncated)';
  if (maxLength <= suffix.length) return text.substring(0, maxLength);
  return '${text.substring(0, maxLength - suffix.length).trimRight()}$suffix';
}

String _joinOrNone(List<String> values) =>
    values.isEmpty ? 'none' : values.join(', ');

String _formatHz(Object? value) => value == null ? 'n/a' : '$value Hz';

String _formatMs(Object? value) => value == null ? 'n/a' : '$value ms';
