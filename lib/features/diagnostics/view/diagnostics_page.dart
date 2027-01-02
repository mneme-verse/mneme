import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/device_diagnostics_info.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostic_report_builder.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/external_url_launcher.dart';

/// Localizable copy bundle for [DiagnosticsPage].
///
/// Ships with English defaults so callers can construct [DiagnosticsPage]
/// before wiring generated localization strings.
@immutable
class DiagnosticsStrings {
  /// Creates a diagnostics copy bundle.
  const DiagnosticsStrings({
    this.pageTitle = 'Diagnostics & Feedback',
    this.privacyBanner =
        'Private and local only. Nothing is sent automatically — you preview '
        'every report before choosing to email, copy, or file an issue.',
    this.statusTitle = 'System status',
    this.micPermissionLabel = 'Microphone permission',
    this.permissionNotChecked = 'Not checked yet',
    this.permissionGranted = 'Granted',
    this.permissionDenied = 'Denied',
    this.speechModelLabel = 'Speech model',
    this.speechModelNone = 'None installed',
    this.activeLanguagesLabel = 'Active languages',
    this.installedModulesLabel = 'Offline modules',
    this.deviceLabel = 'Device & OS',
    this.abisLabel = 'Supported ABIs',
    this.timeZoneLabel = 'Time zone',
    this.noneValue = 'none',
    this.micCheckTitle = 'Microphone & speech check',
    this.micCheckDescription =
        'Runs a brief local capture to verify microphone signal, sample rate, '
        'and optional speech model startup.',
    this.modelNotInstalledNote =
        'No speech model is installed for the active language. Running this '
        'check verifies your microphone signal only.',
    this.startCheckButton = 'Start check',
    this.stopCheckButton = 'Stop check',
    this.audioLevelLabel = 'Live input level',
    this.openSettingsButton = 'Open settings',
    this.openSettingsFailed = 'Could not open app settings on this device.',
    this.captureDurationLabel = 'Capture duration',
    this.peakLevelLabel = 'Peak signal',
    this.sampleRateLabel = 'Sample rate',
    this.resampledSuffix = 'resampled',
    this.modelLoadLabel = 'Model load time',
    this.transcribeTimeLabel = 'Transcribe time',
    this.speechDetectedLabel = 'Signal detected',
    this.yesValue = 'Yes',
    this.noValue = 'No',
    this.nearSilentWarning =
        'Audio signal was near silent. Check microphone muting, input '
        'distance, or system permissions and try again.',
    this.checkErrorLabel = 'Check error',
    this.ephemeralPreviewTitle = 'Preview transcript',
    this.ephemeralPreviewDisclaimer =
        'Shown on screen only — never included in logs or reports.',
    this.ephemeralPreviewEmpty = 'No speech text recognized during this check.',
    this.localLogTitle = 'Local technical log',
    this.clearLogButton = 'Clear log',
    this.logEmptyMessage = 'No technical events recorded on this device.',
    this.logStackLabel = 'Stack excerpt',
    this.logClearedSnackbar = 'Local technical log cleared.',
    this.reportTitle = 'Report a problem',
    this.reportPrivacyNote =
        'Review the technical summary below. No poem text, titles, audio, or '
        'spoken transcripts are ever added.',
    this.emailButton = 'Email',
    this.githubButton = 'GitHub Issue',
    this.copyReportButton = 'Copy report',
    this.copiedSnackbar = 'Diagnostic report copied to clipboard.',
    this.emailFallbackSnackbar =
        'Could not open an email app. Report copied to clipboard.',
    this.githubFallbackSnackbar =
        'Could not open GitHub in a browser. Report copied to clipboard.',
    this.reportEmailSubject = 'Mneme issue report',
    this.reportGitHubTitle = 'Issue report',
  });

  final String pageTitle;
  final String privacyBanner;
  final String statusTitle;
  final String micPermissionLabel;
  final String permissionNotChecked;
  final String permissionGranted;
  final String permissionDenied;
  final String speechModelLabel;
  final String speechModelNone;
  final String activeLanguagesLabel;
  final String installedModulesLabel;
  final String deviceLabel;
  final String abisLabel;
  final String timeZoneLabel;
  final String noneValue;
  final String micCheckTitle;
  final String micCheckDescription;
  final String modelNotInstalledNote;
  final String startCheckButton;
  final String stopCheckButton;
  final String audioLevelLabel;
  final String openSettingsButton;
  final String openSettingsFailed;
  final String captureDurationLabel;
  final String peakLevelLabel;
  final String sampleRateLabel;
  final String resampledSuffix;
  final String modelLoadLabel;
  final String transcribeTimeLabel;
  final String speechDetectedLabel;
  final String yesValue;
  final String noValue;
  final String nearSilentWarning;
  final String checkErrorLabel;
  final String ephemeralPreviewTitle;
  final String ephemeralPreviewDisclaimer;
  final String ephemeralPreviewEmpty;
  final String localLogTitle;
  final String clearLogButton;
  final String logEmptyMessage;
  final String logStackLabel;
  final String logClearedSnackbar;
  final String reportTitle;
  final String reportPrivacyNote;
  final String emailButton;
  final String githubButton;
  final String copyReportButton;
  final String copiedSnackbar;
  final String emailFallbackSnackbar;
  final String githubFallbackSnackbar;
  final String reportEmailSubject;
  final String reportGitHubTitle;
}

/// Privacy-first local diagnostics, microphone/speech check, technical log
/// viewer, and user-previewed feedback composer.
class DiagnosticsPage extends StatefulWidget {
  /// Creates the diagnostics page.
  const DiagnosticsPage({
    this.initialFocusReport = false,
    this.logStore,
    this.audioRunner,
    this.deviceInfo,
    this.loadDeviceInfo,
    this.loadReminderStatus,
    this.activeLanguages = const <String>[],
    this.installedModulesByLanguage = const <String, List<String>>{},
    this.selectedSpeechModelsByLanguage = const <String, String>{},
    this.installedSpeechModels = const <String>[],
    this.activeModelPath,
    this.activeVadModelPath,
    this.activeLanguage,
    this.onOpenExternalUrl,
    this.strings = const DiagnosticsStrings(),
    this.platform,
    this.isWeb = kIsWeb,
    super.key,
  });

  /// When `true`, scrolls the Report a Problem card into view after first
  /// frame.
  final bool initialFocusReport;

  /// Optional shared log store; creates and disposes a local store if omitted.
  final DiagnosticLogStore? logStore;

  /// Optional injected audio runner; lazily creates one with
  /// [RecordAudioInput] when omitted.
  final AudioDiagnosticsRunner? audioRunner;

  /// Optional preloaded device metadata (skips async loading when provided).
  final DeviceDiagnosticsInfo? deviceInfo;

  /// Optional loader override for device metadata.
  final Future<DeviceDiagnosticsInfo> Function()? loadDeviceInfo;

  /// Optional loader for non-identifying study reminder status (Android).
  final Future<ReminderDiagnosticsSnapshot?> Function()? loadReminderStatus;

  /// Currently enabled library languages.
  final List<String> activeLanguages;

  /// Installed offline corpus/search modules keyed by language code.
  final Map<String, List<String>> installedModulesByLanguage;

  /// Selected speech model IDs keyed by language code.
  final Map<String, String> selectedSpeechModelsByLanguage;

  /// Locally installed speech model IDs.
  final List<String> installedSpeechModels;

  /// Filesystem or web identifier for the active speech model, or `null` if
  /// none is installed for the active language.
  final String? activeModelPath;

  /// Optional path to the installed VAD model.
  final String? activeVadModelPath;

  /// Optional active language code passed to the speech engine.
  final String? activeLanguage;

  /// Optional external URL launcher override for email and GitHub issue links.
  final Future<bool> Function(String url)? onOpenExternalUrl;

  /// Copy bundle for all visible labels and messages.
  final DiagnosticsStrings strings;

  /// Optional target platform override for tests.
  final TargetPlatform? platform;

  /// Optional web platform flag override for tests.
  final bool isWeb;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  final GlobalKey _reportCardKey = GlobalKey();
  late final DiagnosticLogStore _logStore;
  late final bool _ownsLogStore;
  AudioDiagnosticsRunner? _audioRunner;
  StreamController<AudioFormatTelemetry>? _telemetryController;
  bool _ownsAudioRunner = false;
  DeviceDiagnosticsInfo? _deviceInfo;
  ReminderDiagnosticsSnapshot? _reminderStatus;
  AudioDiagnosticResult? _lastResult;
  bool _isRunningCheck = false;
  bool _logExpanded = false;

  @override
  void initState() {
    super.initState();
    final suppliedStore = widget.logStore;
    if (suppliedStore != null) {
      _logStore = suppliedStore;
      _ownsLogStore = false;
    } else {
      _logStore = DiagnosticLogStore();
      _ownsLogStore = true;
      unawaited(_logStore.load());
    }
    _logStore.addListener(_onLogChanged);

    final suppliedRunner = widget.audioRunner;
    if (suppliedRunner != null) {
      _audioRunner = suppliedRunner;
    }

    _deviceInfo = widget.deviceInfo;
    if (_deviceInfo == null || widget.loadReminderStatus != null) {
      unawaited(_loadDeviceInfo());
    }

    if (widget.initialFocusReport) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToReport());
    }
  }

  @override
  void dispose() {
    _logStore.removeListener(_onLogChanged);
    if (_ownsLogStore) {
      _logStore.dispose();
    }
    if (_ownsAudioRunner) {
      // coverage:ignore-start
      _audioRunner?.dispose();
      unawaited(_telemetryController?.close());
      // coverage:ignore-end
    }
    super.dispose();
  }

  void _onLogChanged() {
    if (mounted) setState(() {});
  }

  void _scrollToReport() {
    final reportContext = _reportCardKey.currentContext;
    if (!mounted || reportContext == null) return;
    Scrollable.ensureVisible(
      reportContext,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _loadDeviceInfo() async {
    var info = _deviceInfo;
    if (info == null) {
      final loader =
          widget.loadDeviceInfo ??
          () => loadDeviceDiagnosticsInfo(
            isWeb: widget.isWeb,
            platform: widget.platform,
          );
      info = await loader();
    }
    final reminderLoader = widget.loadReminderStatus;
    final reminderStatus = reminderLoader != null
        ? await reminderLoader()
        : _reminderStatus;
    if (!mounted) return;
    setState(() {
      _deviceInfo = info;
      _reminderStatus = reminderStatus;
    });
  }

  AudioDiagnosticsRunner _ensureAudioRunner() {
    final existing = _audioRunner;
    if (existing != null) return existing;
    // coverage:ignore-start
    final telemetryController =
        StreamController<AudioFormatTelemetry>.broadcast();
    _telemetryController = telemetryController;
    final created = AudioDiagnosticsRunner(
      audio: RecordAudioInput(
        onFormatTelemetry:
            ({
              required declaredSampleRate,
              required effectiveSampleRate,
              required numChannels,
            }) {
              if (!telemetryController.isClosed) {
                telemetryController.add(
                  AudioFormatTelemetry(
                    declaredSampleRate: declaredSampleRate,
                    effectiveSampleRate: effectiveSampleRate,
                    numChannels: numChannels,
                  ),
                );
              }
            },
      ),
      logStore: _logStore,
      formatTelemetry: telemetryController.stream,
    );
    _audioRunner = created;
    _ownsAudioRunner = true;
    return created;
    // coverage:ignore-end
  }

  DeviceDiagnosticsInfo _effectiveDeviceInfo() {
    return _deviceInfo ??
        DeviceDiagnosticsInfo(
          appVersion: resolveDefaultAppVersion(),
          platform: widget.isWeb
              ? 'web'
              : (widget.platform ?? defaultTargetPlatform).name,
          osVersion: 'unknown',
          deviceModel: 'unknown',
          timeZoneId: DateTime.now().timeZoneName,
        );
  }

  String _buildReportText() {
    return buildDiagnosticReport(
      DiagnosticReportInput(
        device: _effectiveDeviceInfo(),
        activeLanguages: widget.activeLanguages,
        installedModulesByLanguage: widget.installedModulesByLanguage,
        selectedSpeechModelsByLanguage: widget.selectedSpeechModelsByLanguage,
        installedSpeechModels: widget.installedSpeechModels,
        reminderStatus: _reminderStatus,
        audioResult: _lastResult,
        events: _logStore.entries,
      ),
    );
  }

  Future<void> _toggleMicCheck() async {
    if (_isRunningCheck) {
      _audioRunner?.stop();
      return;
    }
    final runner = _ensureAudioRunner();
    setState(() => _isRunningCheck = true);
    try {
      final result = await runner.run(
        modelPath: widget.activeModelPath,
        vadModelPath: widget.activeVadModelPath,
        language: widget.activeLanguage,
      );
      if (!mounted) return;
      setState(() => _lastResult = result);
    } finally {
      if (mounted) {
        setState(() => _isRunningCheck = false);
      }
    }
  }

  Future<void> _openSettings() async {
    final opened = await openSystemAppSettings(
      isWeb: widget.isWeb,
      platform: widget.platform,
    );
    if (!opened && mounted) {
      _showSnackBar(widget.strings.openSettingsFailed);
    }
  }

  Future<void> _clearLog() async {
    await _logStore.clear();
    if (!mounted) return;
    _showSnackBar(widget.strings.logClearedSnackbar);
  }

  Future<void> _copyReport(String reportText, {String? message}) async {
    await Clipboard.setData(ClipboardData(text: reportText));
    if (!mounted) return;
    _showSnackBar(message ?? widget.strings.copiedSnackbar);
  }

  Future<void> _sendEmail(String reportText) async {
    final uri = buildDiagnosticEmailUri(
      reportText,
      subject: widget.strings.reportEmailSubject,
    );
    final url = uri.toString();
    final opened = widget.onOpenExternalUrl != null
        ? await widget.onOpenExternalUrl!(url)
        : await _openMailtoFallback(url);
    if (!opened && mounted) {
      await _copyReport(
        reportText,
        message: widget.strings.emailFallbackSnackbar,
      );
    }
  }

  Future<bool> _openMailtoFallback(String url) async {
    if (widget.isWeb ||
        (widget.platform ?? defaultTargetPlatform) != TargetPlatform.android) {
      return false;
    }
    try {
      final opened = await defaultAppSettingsChannel.invokeMethod<bool>(
        'openExternalUrl',
        <String, Object?>{'url': url},
      );
      return opened ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> _openGitHubIssue(String reportText) async {
    final uri = buildDiagnosticGitHubIssueUri(
      reportText,
      title: widget.strings.reportGitHubTitle,
    );
    final launcher = widget.onOpenExternalUrl ?? openExternalUrl;
    final opened = await launcher(uri.toString());
    if (!opened && mounted) {
      await _copyReport(
        reportText,
        message: widget.strings.githubFallbackSnackbar,
      );
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _formatSampleRate(AudioDiagnosticResult result) {
    final declared = result.declaredSampleRate;
    final detected = result.detectedSampleRate?.round();
    if (result.wasResampled && declared != null && detected != null) {
      return '$declared Hz → $detected Hz (${widget.strings.resampledSuffix})';
    }
    final value = detected ?? declared;
    return value == null ? widget.strings.noneValue : '$value Hz';
  }

  String _formatModulesSummary() {
    if (widget.installedModulesByLanguage.isEmpty) {
      return widget.strings.noneValue;
    }
    final keys = widget.installedModulesByLanguage.keys.toList()..sort();
    return keys
        .map((lang) {
          final modules = widget.installedModulesByLanguage[lang] ?? const [];
          final label = modules.isEmpty
              ? widget.strings.noneValue
              : modules.join(', ');
          return '$lang: $label';
        })
        .join(' · ');
  }

  String _formatSpeechModelsSummary() {
    final selected = widget.selectedSpeechModelsByLanguage;
    final installed = widget.installedSpeechModels;
    if (selected.isEmpty && installed.isEmpty) {
      return widget.strings.speechModelNone;
    }
    final parts = <String>[];
    if (selected.isNotEmpty) {
      final keys = selected.keys.toList()..sort();
      parts.addAll(keys.map((lang) => '$lang: ${selected[lang]}'));
    }
    if (installed.isNotEmpty) {
      parts.add('(${installed.join(', ')})');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = MnemeSemanticColors.of(context);
    final reportText = _buildReportText();
    final device = _effectiveDeviceInfo();
    final events = _logStore.entries;
    final lastResult = _lastResult;

    return Scaffold(
      appBar: AppBar(title: Text(strings.pageTitle)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PrivacyBanner(text: strings.privacyBanner),
                const SizedBox(height: 16),
                _buildStatusCard(theme, scheme, device, lastResult),
                const SizedBox(height: 16),
                _buildMicCheckCard(theme, scheme, semantic, lastResult),
                const SizedBox(height: 16),
                _buildLogCard(theme, scheme, events),
                const SizedBox(height: 16),
                _buildReportCard(theme, scheme, reportText),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard(
    ThemeData theme,
    ColorScheme scheme,
    DeviceDiagnosticsInfo device,
    AudioDiagnosticResult? lastResult,
  ) {
    final strings = widget.strings;
    final permissionLabel = lastResult == null
        ? strings.permissionNotChecked
        : (lastResult.permissionGranted
              ? strings.permissionGranted
              : strings.permissionDenied);
    final abis = device.supportedAbis.isEmpty
        ? strings.noneValue
        : device.supportedAbis.join(', ');
    final languages = widget.activeLanguages.isEmpty
        ? strings.noneValue
        : widget.activeLanguages.join(', ');

    final osSummary =
        device.osVersion.toLowerCase().startsWith(device.platform.toLowerCase())
        ? device.osVersion
        : '${device.platform} ${device.osVersion}';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.monitor_heart_outlined,
              title: strings.statusTitle,
            ),
            const SizedBox(height: 12),
            _InfoRow(label: strings.micPermissionLabel, value: permissionLabel),
            _InfoRow(
              label: strings.speechModelLabel,
              value: _formatSpeechModelsSummary(),
            ),
            _InfoRow(label: strings.activeLanguagesLabel, value: languages),
            _InfoRow(
              label: strings.installedModulesLabel,
              value: _formatModulesSummary(),
            ),
            _InfoRow(
              label: strings.deviceLabel,
              value:
                  '${device.deviceModel} · $osSummary (${device.appVersion})',
            ),
            _InfoRow(label: strings.abisLabel, value: abis),
            _InfoRow(label: strings.timeZoneLabel, value: device.timeZoneId),
          ],
        ),
      ),
    );
  }

  Widget _buildMicCheckCard(
    ThemeData theme,
    ColorScheme scheme,
    MnemeSemanticColors semantic,
    AudioDiagnosticResult? result,
  ) {
    final strings = widget.strings;
    final hasModel =
        widget.activeModelPath != null &&
        widget.activeModelPath!.trim().isNotEmpty;
    final showOpenSettings =
        result != null &&
        !result.permissionGranted &&
        canOpenAppSettings(isWeb: widget.isWeb, platform: widget.platform);
    final showNearSilent =
        result != null &&
        result.permissionGranted &&
        !result.speechDetected &&
        result.errorCode == null;
    final runner = _audioRunner;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.mic_none_outlined,
              title: strings.micCheckTitle,
            ),
            const SizedBox(height: 8),
            Text(
              strings.micCheckDescription,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (!hasModel) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  strings.modelNotInstalledNote,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('diagnostics-run-mic-test'),
                  onPressed: _toggleMicCheck,
                  icon: Icon(_isRunningCheck ? Icons.stop : Icons.mic),
                  label: Text(
                    _isRunningCheck
                        ? strings.stopCheckButton
                        : strings.startCheckButton,
                  ),
                ),
                if (showOpenSettings)
                  OutlinedButton.icon(
                    key: const ValueKey('diagnostics-open-app-settings'),
                    onPressed: _openSettings,
                    icon: const Icon(Icons.settings_outlined),
                    label: Text(strings.openSettingsButton),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              strings.audioLevelLabel,
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            if (runner != null)
              ValueListenableBuilder<double>(
                valueListenable: runner.audioLevel,
                builder: (context, level, _) {
                  return LinearProgressIndicator(
                    key: const ValueKey('diagnostics-audio-meter'),
                    value: level.clamp(0.0, 1.0),
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(4),
                    semanticsLabel: strings.audioLevelLabel,
                  );
                },
              )
            else
              LinearProgressIndicator(
                key: const ValueKey('diagnostics-audio-meter'),
                value: 0,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
                semanticsLabel: strings.audioLevelLabel,
              ),
            if (result != null) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              _InfoRow(
                label: strings.micPermissionLabel,
                value: result.permissionGranted
                    ? strings.permissionGranted
                    : strings.permissionDenied,
              ),
              if (result.permissionGranted) ...[
                _InfoRow(
                  label: strings.captureDurationLabel,
                  value: '${result.captureDuration.inMilliseconds} ms',
                ),
                _InfoRow(
                  label: strings.peakLevelLabel,
                  value: '${(result.peakLevel * 100).round()}%',
                ),
                _InfoRow(
                  label: strings.sampleRateLabel,
                  value: _formatSampleRate(result),
                ),
                _InfoRow(
                  label: strings.speechDetectedLabel,
                  value: result.speechDetected
                      ? strings.yesValue
                      : strings.noValue,
                ),
                if (result.modelLoadMs != null)
                  _InfoRow(
                    label: strings.modelLoadLabel,
                    value: '${result.modelLoadMs} ms',
                  ),
                if (result.transcribeMs != null)
                  _InfoRow(
                    label: strings.transcribeTimeLabel,
                    value: '${result.transcribeMs} ms',
                  ),
              ],
              if (showNearSilent) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: semantic.warningContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.volume_off_outlined,
                        size: 18,
                        color: semantic.onWarningContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          strings.nearSilentWarning,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: semantic.onWarningContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (result.errorCode != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    result.errorSummary == null || result.errorSummary!.isEmpty
                        ? '${strings.checkErrorLabel}: ${result.errorCode}'
                        : '${strings.checkErrorLabel}: ${result.errorCode} — '
                              '${result.errorSummary}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
              if (result.speechModelInstalled && result.permissionGranted) ...[
                const SizedBox(height: 12),
                _EphemeralTranscriptCard(
                  title: strings.ephemeralPreviewTitle,
                  disclaimer: strings.ephemeralPreviewDisclaimer,
                  transcript:
                      result.ephemeralPreviewTranscript ??
                      strings.ephemeralPreviewEmpty,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLogCard(
    ThemeData theme,
    ColorScheme scheme,
    List<DiagnosticEvent> events,
  ) {
    final strings = widget.strings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _CardHeader(
                    icon: Icons.receipt_long_outlined,
                    title: strings.localLogTitle,
                  ),
                ),
                Chip(
                  label: Text(
                    '${events.length} / ${DiagnosticLogStore.maxEntries}',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  key: const ValueKey('diagnostics-clear-log'),
                  onPressed: events.isEmpty ? null : _clearLog,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(strings.clearLogButton),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (events.isEmpty)
              Text(
                strings.logEmptyMessage,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              ExpansionTile(
                initiallyExpanded: _logExpanded,
                onExpansionChanged: (expanded) {
                  setState(() => _logExpanded = expanded);
                },
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 4),
                title: Text(
                  '${events.length} event${events.length == 1 ? '' : 's'}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                children: [
                  for (var i = 0; i < events.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _LogEventTile(
                      event: events[i],
                      stackLabel: strings.logStackLabel,
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildReportCard(
    ThemeData theme,
    ColorScheme scheme,
    String reportText,
  ) {
    final strings = widget.strings;
    return Card(
      key: _reportCardKey,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.bug_report_outlined,
              title: strings.reportTitle,
            ),
            const SizedBox(height: 8),
            Text(
              strings.reportPrivacyNote,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 240),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  reportText,
                  key: const ValueKey('diagnostics-report-preview'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('diagnostics-send-email'),
                  onPressed: () => _sendEmail(reportText),
                  icon: const Icon(Icons.email_outlined),
                  label: Text(strings.emailButton),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('diagnostics-open-github'),
                  onPressed: () => _openGitHubIssue(reportText),
                  icon: const Icon(Icons.open_in_new),
                  label: Text(strings.githubButton),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('diagnostics-copy-report'),
                  onPressed: () => _copyReport(reportText),
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(strings.copyReportButton),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyBanner extends StatelessWidget {
  const _PrivacyBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.verified_user_outlined,
            size: 20,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CardHeader extends StatelessWidget {
  const _CardHeader({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Icon(icon, size: 20, color: scheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 148,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EphemeralTranscriptCard extends StatelessWidget {
  const _EphemeralTranscriptCard({
    required this.title,
    required this.disclaimer,
    required this.transcript,
  });

  final String title;
  final String disclaimer;
  final String transcript;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            disclaimer,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            transcript,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _LogEventTile extends StatelessWidget {
  const _LogEventTile({
    required this.event,
    required this.stackLabel,
  });

  final DiagnosticEvent event;
  final String stackLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${event.category.name} / ${event.code}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            event.timestampUtc.toUtc().toIso8601String(),
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            event.summary,
            style: theme.textTheme.bodySmall,
          ),
          if (event.stackPreview != null) ...[
            const SizedBox(height: 4),
            Text(
              '$stackLabel: ${event.stackPreview}',
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
