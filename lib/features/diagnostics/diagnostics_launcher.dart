import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostic_report_builder.dart';
import 'package:mneme/features/diagnostics/view/diagnostics_page.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Builds localized [DiagnosticsStrings] from [l10n].
DiagnosticsStrings diagnosticsStringsFromL10n(AppLocalizations l10n) =>
    DiagnosticsStrings(
      pageTitle: l10n.diagnosticsPageTitle,
      privacyBanner: l10n.diagnosticsPrivacyBanner,
      statusTitle: l10n.diagnosticsStatusTitle,
      micPermissionLabel: l10n.diagnosticsMicPermissionLabel,
      permissionNotChecked: l10n.diagnosticsPermissionNotChecked,
      permissionGranted: l10n.diagnosticsPermissionGranted,
      permissionDenied: l10n.diagnosticsPermissionDenied,
      speechModelLabel: l10n.diagnosticsSpeechModelLabel,
      speechModelNone: l10n.diagnosticsSpeechModelNone,
      activeLanguagesLabel: l10n.diagnosticsActiveLanguagesLabel,
      installedModulesLabel: l10n.diagnosticsInstalledModulesLabel,
      deviceLabel: l10n.diagnosticsDeviceLabel,
      abisLabel: l10n.diagnosticsAbisLabel,
      timeZoneLabel: l10n.diagnosticsTimeZoneLabel,
      noneValue: l10n.diagnosticsNoneValue,
      micCheckTitle: l10n.diagnosticsMicCheckTitle,
      micCheckDescription: l10n.diagnosticsMicCheckDescription,
      modelNotInstalledNote: l10n.diagnosticsModelNotInstalledNote,
      startCheckButton: l10n.diagnosticsStartCheckButton,
      stopCheckButton: l10n.diagnosticsStopCheckButton,
      audioLevelLabel: l10n.diagnosticsAudioLevelLabel,
      openSettingsButton: l10n.openAppSettings,
      openSettingsFailed: l10n.diagnosticsOpenSettingsFailed,
      captureDurationLabel: l10n.diagnosticsCaptureDurationLabel,
      peakLevelLabel: l10n.diagnosticsPeakLevelLabel,
      sampleRateLabel: l10n.diagnosticsSampleRateLabel,
      resampledSuffix: l10n.diagnosticsResampledSuffix,
      modelLoadLabel: l10n.diagnosticsModelLoadLabel,
      transcribeTimeLabel: l10n.diagnosticsTranscribeTimeLabel,
      speechDetectedLabel: l10n.diagnosticsSpeechDetectedLabel,
      yesValue: l10n.diagnosticsYesValue,
      noValue: l10n.diagnosticsNoValue,
      nearSilentWarning: l10n.diagnosticsNearSilentWarning,
      checkErrorLabel: l10n.diagnosticsCheckErrorLabel,
      ephemeralPreviewTitle: l10n.diagnosticsEphemeralPreviewTitle,
      ephemeralPreviewDisclaimer: l10n.diagnosticsEphemeralPreviewDisclaimer,
      ephemeralPreviewEmpty: l10n.diagnosticsEphemeralPreviewEmpty,
      localLogTitle: l10n.diagnosticsLocalLogTitle,
      clearLogButton: l10n.diagnosticsClearLogButton,
      logEmptyMessage: l10n.diagnosticsLogEmptyMessage,
      logStackLabel: l10n.diagnosticsLogStackLabel,
      logClearedSnackbar: l10n.diagnosticsLogClearedSnackbar,
      reportTitle: l10n.diagnosticsReportTitle,
      reportPrivacyNote: l10n.diagnosticsReportPrivacyNote,
      emailButton: l10n.diagnosticsEmailButton,
      githubButton: l10n.diagnosticsGithubButton,
      copyReportButton: l10n.diagnosticsCopyReportButton,
      copiedSnackbar: l10n.diagnosticsCopiedSnackbar,
      emailFallbackSnackbar: l10n.diagnosticsEmailFallbackSnackbar,
      githubFallbackSnackbar: l10n.diagnosticsGithubFallbackSnackbar,
      reportEmailSubject: l10n.diagnosticsReportEmailSubject,
      reportGitHubTitle: l10n.diagnosticsReportGithubTitle,
    );

/// Non-listenable holder so [DiagnosticLogStore] can be exposed via
/// [RepositoryProvider] without triggering Provider's [Listenable] assertion.
class DiagnosticLogStoreRef {
  const DiagnosticLogStoreRef(this.store);

  /// The shared diagnostic log ring buffer.
  final DiagnosticLogStore store;
}

/// Reads an optional [DiagnosticLogStore] from [context].
DiagnosticLogStore? maybeReadDiagnosticLogStore(BuildContext context) {
  try {
    return context.read<DiagnosticLogStoreRef>().store;
  } on ProviderNotFoundException {
    return null;
  }
}

/// Builds a [MaterialPageRoute] for [DiagnosticsPage] populated from [context]
/// providers and optional metadata overrides.
Route<void> buildDiagnosticsRoute(
  BuildContext context, {
  bool initialFocusReport = false,
  List<String> activeLanguages = const <String>[],
  Map<String, List<String>> installedModulesByLanguage =
      const <String, List<String>>{},
  Map<String, String> selectedSpeechModelsByLanguage = const <String, String>{},
  List<String> installedSpeechModels = const <String>[],
  String? activeLanguage,
  String? activeModelId,
  AudioDiagnosticsRunner? audioRunner,
  Future<bool> Function(String url)? onOpenExternalUrl,
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) {
  final l10n = context.l10n;
  final logStore = maybeReadDiagnosticLogStore(context);
  ResourceRepository? resources;
  try {
    resources = context.read<ResourceRepository>();
  } on ProviderNotFoundException {
    resources = null;
  }
  SelectedSpeechModel? selectedModels;
  try {
    selectedModels = context.read<SelectedSpeechModel>();
  } on ProviderNotFoundException {
    selectedModels = null;
  }
  StudyReminderService? reminderService;
  try {
    reminderService = context.read<StudyReminderService>();
  } on ProviderNotFoundException {
    reminderService = null;
  }
  AppPreferencesCubit? prefsCubit;
  try {
    prefsCubit = context.read<AppPreferencesCubit>();
  } on ProviderNotFoundException {
    prefsCubit = null;
  }

  final effectiveLang = activeLanguage ?? activeLanguages.firstOrNull;
  final effectiveSelected = selectedSpeechModelsByLanguage.isNotEmpty
      ? selectedSpeechModelsByLanguage
      : (selectedModels != null
            ? Map<String, String>.from(selectedModels.byLanguage)
            : const <String, String>{});
  final modelId =
      activeModelId ??
      (effectiveLang != null ? effectiveSelected[effectiveLang] : null) ??
      selectedModels?.value;
  final resolvedModelPath = _resolveInstalledModelPath(
    resources,
    modelId,
    isWeb: isWeb,
  );
  final vadResource = modelId != null ? requiredVadModelFor(modelId) : null;
  final resolvedVadPath = _resolveInstalledModelPath(
    resources,
    vadResource?.id, // coverage:ignore-line
    isWeb: isWeb,
  );

  final canLoadReminders =
      canUseStudyReminders(isWeb: isWeb, platform: platform) &&
      reminderService != null &&
      prefsCubit != null;
  final loadReminderStatus = canLoadReminders
      ? () async {
          final service = reminderService!;
          final prefs = prefsCubit!;
          final cfg = prefs.state.studyReminders;
          final osEnabled = await service.areNotificationsEnabled();
          final exactAllowed = await service.canScheduleExactAlarms();
          final pending = await service.pendingNotificationCount();
          return ReminderDiagnosticsSnapshot(
            enabled: cfg.enabled,
            hour: cfg.hour,
            minute: cfg.minute,
            weekdays: cfg.weekdays.toList()..sort(),
            osNotificationsEnabled: osEnabled,
            exactAlarmsAllowed: exactAllowed,
            pendingCount: pending,
            nextScheduledAt: service.status.value.nextScheduledAt,
          );
        }
      : null;

  return MaterialPageRoute<void>(
    builder: (_) => DiagnosticsPage(
      initialFocusReport: initialFocusReport,
      logStore: logStore,
      audioRunner: audioRunner,
      loadReminderStatus: loadReminderStatus,
      activeLanguages: activeLanguages,
      installedModulesByLanguage: installedModulesByLanguage,
      selectedSpeechModelsByLanguage: effectiveSelected,
      installedSpeechModels: installedSpeechModels,
      activeModelPath: resolvedModelPath,
      activeVadModelPath: resolvedVadPath,
      activeLanguage: effectiveLang,
      onOpenExternalUrl: onOpenExternalUrl,
      strings: diagnosticsStringsFromL10n(l10n),
      isWeb: isWeb,
      platform: platform,
    ),
  );
}

String? _resolveInstalledModelPath(
  ResourceRepository? resources,
  String? modelId, {
  required bool isWeb,
}) {
  if (resources == null || modelId == null || modelId.isEmpty) return null;
  if (!resources.isModelPresent(modelId)) return null;
  return isWeb ? modelId : resources.modelFile(modelId).path;
}
