import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Resolves the voice recognition language from the active filter, persisted
/// preference, or first active corpus language.
String resolveVoiceLanguage({
  required List<String> activeLanguages,
  String? filterLanguage,
  String? savedLanguage,
}) {
  if (filterLanguage != null && activeLanguages.contains(filterLanguage)) {
    return filterLanguage;
  }
  if (savedLanguage != null && activeLanguages.contains(savedLanguage)) {
    return savedLanguage;
  }
  return activeLanguages.first;
}

/// Resolves the speech model ID for [language] using an explicit override,
/// then an optional [SelectedSpeechModel] in [context].
String? resolveSpeechModelForVoice(
  BuildContext context, {
  required String language,
  String? overrideModelId,
}) {
  if (overrideModelId != null) return overrideModelId;
  try {
    final holder = context.read<SelectedSpeechModel>();
    return holder.byLanguage[language] ?? speechModelIdForLanguage(language);
  } on ProviderNotFoundException {
    return null;
  }
}

/// Returns the offline speech model and companion VAD model (if required) that
/// are not yet present in [resources] for [language] / [modelId].
List<LockedResource> missingSpeechModelsForLanguage(
  ResourceRepository resources, {
  required String language,
  String? modelId,
}) {
  final resolvedId = modelId ?? speechModelIdForLanguage(language);
  final model = speechModelById(resolvedId);
  final vad = requiredVadModelFor(resolvedId);
  return <LockedResource>[
    if (model != null && !resources.isModelPresent(model.id)) model,
    // coverage:ignore-start
    if (vad != null && !resources.isModelPresent(vad.id)) vad,
    // coverage:ignore-end
  ];
}

/// Returns the total download size in megabytes (rounded up, minimum 1 MB).
int totalDownloadSizeMb(List<LockedResource> resources) {
  final totalBytes = resources.fold<int>(
    0,
    (sum, item) => sum + item.sizeBytes,
  );
  if (totalBytes <= 0) return 0;
  const bytesPerMb = 1024 * 1024;
  return (totalBytes / bytesPerMb).ceil().clamp(1, 1 << 30);
}

/// Returns a localized display name for speech model [modelId].
String localizedSpeechModelName(AppLocalizations l10n, String modelId) {
  if (modelId == russianSpeechModelId) return l10n.modelGigaAmName;
  if (modelId == defaultSpeechModelId) return l10n.modelNemotronName;
  return modelId;
}

/// Asks the user to confirm downloading an offline speech model before voice
/// search begins fetching large files.
Future<bool> confirmSpeechModelDownload(
  BuildContext context, {
  required String modelName,
  required int sizeMb,
}) async {
  final l10n = context.l10n;
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const ValueKey('voice-download-confirm-dialog'),
      title: Text(l10n.downloadSpeechModelTitle),
      content: Text(l10n.downloadSpeechModelBody(modelName, sizeMb)),
      actions: [
        TextButton(
          key: const ValueKey('voice-download-cancel'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.voiceSearchCancel),
        ),
        FilledButton(
          key: const ValueKey('voice-download-confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.downloadSpeechModelAction),
        ),
      ],
    ),
  );
  return result ?? false;
}
