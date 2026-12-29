/// Locked offline resource definitions.
///
/// `docs/model-lock.json` is the canonical record; the constants below
/// mirror it so the app can reference resources without asset loading.
/// `test/resources/resource_locks_test.dart` fails when the two drift
/// apart.
library;

/// An immutably pinned downloadable resource.
class LockedResource {
  const LockedResource({
    required this.id,
    required this.url,
    required this.sha256,
    required this.sizeBytes,
  });

  /// Stable identifier, e.g. `nemotron-3.5-asr-streaming-0.6b-q8_0`.
  final String id;

  /// Revision-pinned download URL. Never a moving `main` reference.
  final String url;

  /// Expected SHA-256 of the downloaded bytes.
  final String sha256;

  /// Expected size in bytes, used for progress and pre-install checks.
  final int sizeBytes;
}

/// Speech models locked in `docs/model-lock.json`.
const List<LockedResource> lockedSpeechModels = [
  LockedResource(
    id: 'gigaam-v4-e2e-rnnt-q8_0',
    url:
        'https://huggingface.co/handy-computer/gigaam-v4-e2e-rnnt-gguf/'
        'resolve/442d9ac7b0e71f6db48ad8021600a51bf48509c8/'
        'gigaam-v4-e2e-rnnt-Q8_0.gguf',
    sha256: 'debd6179b9948beba5c60c0944285e577f732610dd50dee1233884e4b46e3e29',
    sizeBytes: 255076352,
  ),
  LockedResource(
    id: 'nemotron-3.5-asr-streaming-0.6b-q8_0',
    url:
        'https://huggingface.co/handy-computer/'
        'nemotron-3.5-asr-streaming-0.6b-gguf/'
        'resolve/0221a878b3f4c3efd14e976702058fe998d41573/'
        'nemotron-3.5-asr-streaming-0.6b-Q8_0.gguf',
    sha256: 'b94545b313b3223fda7b2857a52681da813935c2127643d1e9ff0c23d988089c',
    sizeBytes: 751094240,
  ),
  sileroVadModel,
];

/// Locked Silero VAD v6.2 model for native streaming speech segmentation.
const LockedResource sileroVadModel = LockedResource(
  id: sileroVadModelId,
  url:
      'https://huggingface.co/handy-computer/silero-vad-v6.2-gguf/'
      'resolve/a9b2d61c20ae4ddf3644edb34969e8185a485448/'
      'silero-vad-v6.2-F32.gguf',
  sha256: '0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6',
  sizeBytes: 1241056,
);

/// Identifier for the locked Silero VAD v6.2 model.
const String sileroVadModelId = 'silero-vad-v6.2-f32';

/// Languages supported by GigaAM v4 (`ru` and `en`).
const Set<String> gigaAmLanguages = {'ru', 'en'};

/// The multilingual streaming model installed for languages without a
/// dedicated override.
const String defaultSpeechModelId = 'nemotron-3.5-asr-streaming-0.6b-q8_0';

/// The speech model installed for Russian (`ru`) and English (`en`).
const String russianSpeechModelId = 'gigaam-v4-e2e-rnnt-q8_0';

/// Language-specific speech model overrides; unlisted languages fall back
/// to [defaultSpeechModelId].
const Map<String, String> speechModelIdsByLanguage = {
  'ru': russianSpeechModelId,
  'en': russianSpeechModelId,
};

/// Returns the locked speech model identifier for [language].
String speechModelIdForLanguage(String language) =>
    speechModelIdsByLanguage[language] ?? defaultSpeechModelId;

/// Returns the locked speech model for [language].
LockedResource speechModelForLanguage(String language) {
  final id = speechModelIdForLanguage(language);
  return lockedSpeechModels.firstWhere((model) => model.id == id);
}

/// Returns the locked speech model matching [id], or `null` if unknown.
LockedResource? speechModelById(String id) {
  for (final model in lockedSpeechModels) {
    if (model.id == id) return model;
  }
  return null;
}

/// Returns the companion VAD model required by [modelId], if any.
///
/// GigaAM-v4 streams natively via `tool/cmake/patches/` (PR #313), so no
/// locked speech model currently requires companion Silero VAD segmentation.
LockedResource? requiredVadModelFor(String modelId) => null;

/// Returns all selectable speech recognition models for [language], with the
/// language's default model first.
List<LockedResource> availableSpeechModelsForLanguage(String language) {
  final primary = speechModelForLanguage(language);
  if (!gigaAmLanguages.contains(language)) return [primary];
  final alternateId = primary.id == russianSpeechModelId
      ? defaultSpeechModelId
      : russianSpeechModelId;
  return [primary, speechModelById(alternateId)!];
}

/// Speech model license notices that must ship with each download.
const Map<String, String> speechModelLicenseFiles = {
  'gigaam-v4-e2e-rnnt-q8_0': 'MIT',
  'nemotron-3.5-asr-streaming-0.6b-q8_0': 'OpenMDW-1.1',
  sileroVadModelId: 'Silero-VAD-MIT',
};
