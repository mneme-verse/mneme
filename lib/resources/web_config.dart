import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';

/// Compile-time base URL for web corpus packs hosted on CORS-enabled storage
/// (such as Cloudflare R2). When empty on web, the app falls back to the
/// bundled demo seed corpus.
const webCorpusBaseUrl = String.fromEnvironment('MNEME_CORPUS_BASE_URL');

/// Compile-time base URL for the `sherpa-onnx` WebAssembly runtime assets
/// (`sherpa-onnx-wasm-main-asr.js`, `.wasm`, `sherpa-onnx-asr.js`,
/// `sherpa-onnx-online-stream.js`). Defaults to `sherpa/` relative to the app.
const webSherpaWasmBaseUrl = String.fromEnvironment(
  'MNEME_SHERPA_WASM_BASE_URL',
  defaultValue: 'sherpa/',
);

/// Compile-time base URL for streaming `sherpa-onnx` model directories hosted
/// on CORS-enabled storage (such as Cloudflare R2).
const webSherpaModelsBaseUrl = String.fromEnvironment(
  'MNEME_SHERPA_MODELS_BASE_URL',
);

/// Synthetic speech model descriptor used during web onboarding so browsers
/// never download the 750 MB native GGUF model meant for `transcribe.cpp`.
const webSpeechModelResource = LockedResource(
  id: 'sherpa-onnx-wasm-streaming',
  url: 'sherpa-onnx://wasm',
  sha256: '0000000000000000000000000000000000000000000000000000000000000000',
  sizeBytes: 1,
);

/// `sherpa-onnx` WASM model files and recognizer settings for one language.
class WebSherpaModelSpec {
  const WebSherpaModelSpec({
    required this.language,
    required this.id,
    required this.encoder,
    required this.decoder,
    required this.joiner,
    required this.tokens,
    this.mode = 'online',
    this.modelType = '',
    this.featureDim = 80,
  });

  final String language;
  final String id;
  final String encoder;
  final String decoder;
  final String joiner;
  final String tokens;

  /// Recognizer mode: `'online'` (streaming) or `'offline'` (buffered).
  final String mode;

  /// Upstream `sherpa-onnx` modelType (e.g. `'nemo_transducer'` for GigaAM).
  final String modelType;

  /// Mel filterbank dimension expected by the model (64 for GigaAM, 80 for
  /// Zipformer).
  final int featureDim;

  List<String> get files => [encoder, decoder, joiner, tokens];
}

const _gigaAmWebModelId =
    'sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28';

/// Supported ONNX models for browser recitation.
///
/// Both Russian and English use the bilingual MIT-licensed GigaAM v4 model
/// (`nemo_transducer`, offline with Silero VAD chunking).
const Map<String, WebSherpaModelSpec> webSherpaModels = {
  'ru': WebSherpaModelSpec(
    language: 'ru',
    id: _gigaAmWebModelId,
    encoder: 'encoder.int8.onnx',
    decoder: 'decoder.onnx',
    joiner: 'joiner.onnx',
    tokens: 'tokens.txt',
    mode: 'offline',
    modelType: 'nemo_transducer',
    featureDim: 64,
  ),
  'en': WebSherpaModelSpec(
    language: 'en',
    id: _gigaAmWebModelId,
    encoder: 'encoder.int8.onnx',
    decoder: 'decoder.onnx',
    joiner: 'joiner.onnx',
    tokens: 'tokens.txt',
    mode: 'offline',
    modelType: 'nemo_transducer',
    featureDim: 64,
  ),
};

/// Returns the web ASR model spec for [language], falling back to English
/// when the language has no dedicated model.
WebSherpaModelSpec webSherpaModelFor(String language) =>
    webSherpaModels[language] ?? webSherpaModels['en']!;

/// Ensures a non-empty base URL ends with `/` so [Uri.resolve] appends
/// children inside the directory instead of replacing the last segment.
Uri? normalizeBaseUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final withSlash = trimmed.endsWith('/') ? trimmed : '$trimmed/';
  return Uri.parse(withSlash);
}

final _corpusReleaseSegmentPattern = RegExp(r'^data-v\d');

/// Resolves the corpus `manifest.json` URL for the current platform.
///
/// On web, returns `null` when [configuredBaseUrl] is empty so the app enters
/// demo seed mode instead of requesting CORS-blocked GitHub Release assets.
///
/// When [configuredBaseUrl] points to a bucket root (no path segments) or a
/// versioned `data-v*` release directory, it resolves against the active
/// [corpusReleaseTag] so web builds track corpus version bumps without
/// drifting onto stale releases. Any other explicit path (such as a test
/// fixture directory) is used directly.
Uri? resolveCorpusManifestUrl({
  required bool isWeb,
  String configuredBaseUrl = webCorpusBaseUrl,
}) {
  final configured = normalizeBaseUrl(configuredBaseUrl);
  if (configured != null) {
    final segments = [
      for (final segment in configured.pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (segments.isEmpty) {
      return configured.resolve('$corpusReleaseTag/manifest.json');
    }
    if (_corpusReleaseSegmentPattern.hasMatch(segments.last)) {
      return configured.resolve('../$corpusReleaseTag/manifest.json');
    }
    return configured.resolve('manifest.json');
  }
  if (isWeb) return null;
  return corpusReleaseBase(corpusReleaseTag).resolve('manifest.json');
}

/// Resolves the dynamic `latest.json` pointer URL for the configured corpus
/// base URL, or `null` when unavailable (demo mode, default GitHub Releases,
/// or explicit non-versioned fixture paths like `/e2e-corpus`).
Uri? resolveCorpusLatestUrl({
  String configuredBaseUrl = webCorpusBaseUrl,
}) {
  final configured = normalizeBaseUrl(configuredBaseUrl);
  if (configured == null) return null;
  final segments = [
    for (final segment in configured.pathSegments)
      if (segment.isNotEmpty) segment,
  ];
  if (segments.isEmpty) {
    return configured.resolve('latest.json');
  }
  if (_corpusReleaseSegmentPattern.hasMatch(segments.last)) {
    return configured.resolve('../latest.json');
  }
  return null;
}

/// Resolves the base URL for `sherpa-onnx` model files on web.
///
/// Falls back to `<corpusBase>/sherpa-models/` when [modelsBaseUrl] is empty
/// and [corpusBaseUrl] is configured, or `null` when neither is configured.
Uri? resolveSherpaModelsBaseUrl({
  String modelsBaseUrl = webSherpaModelsBaseUrl,
  String corpusBaseUrl = webCorpusBaseUrl,
}) {
  final explicit = normalizeBaseUrl(modelsBaseUrl);
  if (explicit != null) return explicit;
  final corpus = normalizeBaseUrl(corpusBaseUrl);
  if (corpus != null) return corpus.resolve('sherpa-models/');
  return null;
}

/// Resolves the base URL for `sherpa-onnx` WASM runtime scripts.
Uri resolveSherpaWasmBaseUrl({
  String wasmBaseUrl = webSherpaWasmBaseUrl,
}) {
  return normalizeBaseUrl(wasmBaseUrl) ?? Uri.parse('sherpa/');
}

/// Resolves the model identifier passed to `RecitationDriver`.
///
/// On web, returns `sherpa-onnx:<lang>`. On native, delegates to
/// [nativeModelPath] for the installed model file path.
String resolveRecitationModelPath({
  required bool isWeb,
  required String Function() nativeModelPath,
  String? language,
  String? modelId,
}) {
  if (isWeb) {
    return 'sherpa-onnx:${language ?? 'en'}';
  }
  return nativeModelPath();
}
