import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/device_diagnostics_info.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostic_report_builder.dart';

void main() {
  const device = DeviceDiagnosticsInfo(
    appVersion: '0.1.0+1',
    platform: 'android',
    osVersion: 'Android 14',
    deviceModel: 'Pixel 8',
    supportedAbis: <String>['arm64-v8a'],
    timeZoneId: 'Europe/Helsinki',
  );

  test(
    'builds plain-text report with zero transcripts and sanitized events',
    () {
      final report = buildDiagnosticReport(
        DiagnosticReportInput(
          device: device,
          activeLanguages: const <String>['en', 'ru'],
          installedModulesByLanguage: const <String, List<String>>{
            'ru': <String>[],
            'en': <String>['corpus', 'fts'],
          },
          selectedSpeechModelsByLanguage: const <String, String>{
            'ru': 'gigaam',
            'en': 'nemotron',
          },
          installedSpeechModels: const <String>['nemotron', 'silero-vad'],
          audioResult: const AudioDiagnosticResult(
            permissionGranted: true,
            captureDuration: Duration(milliseconds: 4000),
            peakLevel: 0.42,
            receivedBytes: 128000,
            declaredSampleRate: 48000,
            detectedSampleRate: 48000,
            wasResampled: true,
            speechModelInstalled: true,
            modelLoadMs: 320,
            transcribeMs: 180,
            speechDetected: true,
            ephemeralPreviewTranscript: 'TOP SECRET RECITED POEM',
          ),
          events: <DiagnosticEvent>[
            DiagnosticEvent(
              timestampUtc: DateTime.utc(2026, 12, 29, 15),
              category: DiagnosticCategory.audio,
              code: 'rate_changed',
              summary: 'path /data/user/0/app/a.bin',
              stackPreview: '#0 /home/alice/main.dart',
            ),
          ],
        ),
        generatedAtUtc: DateTime.utc(2026, 12, 29, 15, 30),
      );

      expect(report, contains('Mneme Diagnostic Report'));
      expect(report, contains('Generated: 2026-12-29T15:30:00.000Z'));
      expect(report, contains('Supported ABIs: arm64-v8a'));
      expect(report, contains('- en: corpus, fts'));
      expect(report, contains('- ru: none'));
      expect(report, contains('- en: nemotron'));
      expect(report, contains('- Declared sample rate: 48000 Hz'));
      expect(report, contains('- Was resampled: true'));
      expect(report, contains('- Error: none'));
      expect(report, contains('rate_changed: path <path>'));
      expect(report, contains('stack: #0 <path>'));
      expect(report, isNot(contains('TOP SECRET RECITED POEM')));
      expect(report, isNot(contains('/data/user/0')));
      expect(report, isNot(contains('/home/alice')));
    },
  );

  test(
    'formats empty configuration, null audio result, and error variants',
    () {
      final minimal = buildDiagnosticReport(
        const DiagnosticReportInput(
          device: DeviceDiagnosticsInfo(
            appVersion: '0.1.0+1',
            platform: 'linux',
            osVersion: 'unknown',
            deviceModel: 'unknown',
            timeZoneId: 'UTC',
          ),
        ),
        generatedAtUtc: DateTime.utc(2026, 12, 29),
      );
      expect(minimal, contains('- Supported ABIs: none'));
      expect(minimal, contains('- Active languages: none'));
      expect(minimal, contains('- Installed modules:\n  - none'));
      expect(minimal, contains('- Selected speech models:\n  - none'));
      expect(minimal, contains('- Installed speech models: none'));
      expect(minimal, contains('- Not run yet'));
      expect(minimal, contains('- No events recorded'));
      expect(minimal, isNot(contains('\nReminders\n')));

      final withReminders = buildDiagnosticReport(
        DiagnosticReportInput(
          device: device,
          reminderStatus: ReminderDiagnosticsSnapshot(
            enabled: true,
            hour: 9,
            minute: 5,
            weekdays: const <int>[7, 1, 3],
            osNotificationsEnabled: true,
            exactAlarmsAllowed: false,
            pendingCount: 2,
            nextScheduledAt: DateTime.utc(2027, 1, 3, 7, 5),
          ),
        ),
      );
      expect(withReminders, contains('\nReminders\n'));
      expect(withReminders, contains('- Enabled: true'));
      expect(withReminders, contains('- Time: 09:05'));
      expect(withReminders, contains('- Weekdays (1=Mon..7=Sun): 1, 3, 7'));
      expect(withReminders, contains('- OS notifications enabled: true'));
      expect(withReminders, contains('- Exact alarms allowed: false'));
      expect(withReminders, contains('- Pending OS notifications: 2'));
      expect(
        withReminders,
        contains('- Next scheduled: 2027-01-03T07:05:00.000Z'),
      );

      final withEmptyReminders = buildDiagnosticReport(
        const DiagnosticReportInput(
          device: device,
          reminderStatus: ReminderDiagnosticsSnapshot(
            enabled: false,
            hour: 20,
            minute: 0,
            weekdays: <int>[],
            osNotificationsEnabled: false,
            exactAlarmsAllowed: false,
          ),
        ),
      );
      expect(withEmptyReminders, contains('- Weekdays (1=Mon..7=Sun): none'));
      expect(withEmptyReminders, contains('- Pending OS notifications: n/a'));
      expect(withEmptyReminders, contains('- Next scheduled: none'));

      final codeOnly = buildDiagnosticReport(
        const DiagnosticReportInput(
          device: device,
          audioResult: AudioDiagnosticResult(
            permissionGranted: true,
            captureDuration: Duration.zero,
            peakLevel: 0,
            receivedBytes: 0,
            wasResampled: false,
            speechModelInstalled: false,
            speechDetected: false,
            errorCode: 'stream_failed',
          ),
        ),
      );
      expect(codeOnly, contains('- Declared sample rate: n/a'));
      expect(codeOnly, contains('- Model load: n/a'));
      expect(codeOnly, contains('- Error: stream_failed'));

      final withSummary = buildDiagnosticReport(
        const DiagnosticReportInput(
          device: device,
          audioResult: AudioDiagnosticResult(
            permissionGranted: true,
            captureDuration: Duration.zero,
            peakLevel: 0,
            receivedBytes: 0,
            wasResampled: false,
            speechModelInstalled: false,
            speechDetected: false,
            errorCode: 'stream_failed',
            errorSummary: 'device busy /home/x/y',
          ),
        ),
      );
      expect(
        withSummary,
        contains('- Error: stream_failed (device busy <path>)'),
      );
    },
  );

  test('builds encoded email and GitHub URIs with safe truncation', () {
    final longReport = List<String>.filled(
      400,
      'line of diagnostics',
    ).join('\n');

    final emailUri = buildDiagnosticEmailUri(longReport, maxBodyLength: 120);
    expect(emailUri.scheme, 'mailto');
    expect(emailUri.path, 'mneme-verse@proton.me');
    expect(emailUri.query, contains('subject=Mneme%20issue%20report'));
    expect(emailUri.query, isNot(contains('+')));
    final decodedBody = emailUri.queryParameters['body']!;
    expect(decodedBody.length, lessThanOrEqualTo(120));
    expect(decodedBody, endsWith('... (truncated)'));

    final shortEmail = buildDiagnosticEmailUri('hello', maxBodyLength: 0);
    expect(shortEmail.queryParameters['body'], '');
    final tinyEmail = buildDiagnosticEmailUri('hello world', maxBodyLength: 5);
    expect(tinyEmail.queryParameters['body'], 'hello');

    final ghUri = buildDiagnosticGitHubIssueUri(longReport, maxBodyLength: 160);
    expect(ghUri.scheme, 'https');
    expect(ghUri.host, 'github.com');
    expect(ghUri.path, '/mneme-verse/mneme/issues/new');
    final ghBody = ghUri.queryParameters['body']!;
    expect(ghBody, contains('```text'));
    expect(ghBody.length, lessThanOrEqualTo(160));
    expect(ghBody, contains('... (truncated)'));

    final tinyGh = buildDiagnosticGitHubIssueUri('abc', maxBodyLength: 10);
    expect(
      tinyGh.queryParameters['body'],
      'Please describe what happened:\n\n```text\n\n```',
    );
  });
}
