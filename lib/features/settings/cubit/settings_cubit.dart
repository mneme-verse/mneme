import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart'
    show onboardingLanguages;
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the legacy single selected speech model ID.
const selectedSpeechModelPrefKey = 'selected_model_id';

/// Returns the SharedPreferences key storing the selected speech model for
/// [language].
String selectedSpeechModelPrefKeyForLanguage(String language) =>
    'selected_model_id_$language';

/// SharedPreferences key for the active multi-select corpus languages.
const selectedLanguagesPrefKey = 'selected_languages';

/// Returns the SharedPreferences key storing the installed corpus data version
/// for [language].
String installedCorpusVersionPrefKeyForLanguage(String language) =>
    'installed_corpus_version_$language';

/// Mutable holder for the currently active speech recognition model ID(s).
class SelectedSpeechModel {
  SelectedSpeechModel([this.value, Map<String, String>? byLanguage])
    : byLanguage = byLanguage ?? <String, String>{};

  /// Legacy / primary active speech model identifier.
  String? value;

  /// Per-language selected speech model identifiers.
  final Map<String, String> byLanguage;

  /// Resolves the selected model id for [language], falling back to [value] or
  /// the language's default model.
  String forLanguage(String language) =>
      byLanguage[language] ?? value ?? speechModelIdForLanguage(language);

  /// Updates the selected model id for [language] and keeps [value] synced.
  void setForLanguage(String language, String modelId) {
    byLanguage[language] = modelId;
    value = modelId;
  }
}

/// One selectable speech model entry in [SettingsState].
class SpeechModelOption {
  const SpeechModelOption({
    required this.resource,
    required this.isInstalled,
  });

  final LockedResource resource;
  final bool isInstalled;
}

/// State of the Settings screen.
class SettingsState {
  const SettingsState({
    required this.language,
    required this.models,
    required this.selectedModelId,
    List<String>? languages,
    Map<String, List<SpeechModelOption>>? modelsByLanguage,
    Map<String, String>? selectedModelIdsByLanguage,
    this.isWeb = false,
    this.downloadingModelId,
    this.downloadingLanguage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
    this.manifest,
    this.embeddingModelInstalled = false,
    this.ftsInstalledByLanguage = const <String, bool>{},
    this.vectorsInstalledByLanguage = const <String, bool>{},
    this.poemDownloadStats = const <String, ({int downloaded, int total})>{},
    this.activeModuleId,
    this.moduleReceivedBytes = 0,
    this.moduleTotalBytes = 0,
    this.moduleError,
    this.installedLanguages = const <String, bool>{},
    this.installingLanguage,
    this.languageReceivedBytes = 0,
    this.languageTotalBytes = 0,
  }) : languages = languages ?? const <String>[],
       modelsByLanguage =
           modelsByLanguage ?? const <String, List<SpeechModelOption>>{},
       selectedModelIdsByLanguage =
           selectedModelIdsByLanguage ?? const <String, String>{};

  final String language;
  final List<String> languages;
  final List<SpeechModelOption> models;
  final String selectedModelId;
  final Map<String, List<SpeechModelOption>> modelsByLanguage;
  final Map<String, String> selectedModelIdsByLanguage;
  final bool isWeb;
  final String? downloadingModelId;
  final String? downloadingLanguage;
  final int receivedBytes;
  final int totalBytes;
  final Object? error;
  final CorpusManifest? manifest;
  final bool embeddingModelInstalled;
  final Map<String, bool> ftsInstalledByLanguage;
  final Map<String, bool> vectorsInstalledByLanguage;
  final Map<String, ({int downloaded, int total})> poemDownloadStats;
  final String? activeModuleId;
  final int moduleReceivedBytes;
  final int moduleTotalBytes;
  final Object? moduleError;
  final Map<String, bool> installedLanguages;
  final String? installingLanguage;
  final int languageReceivedBytes;
  final int languageTotalBytes;

  bool get isDownloading => downloadingModelId != null;

  /// Returns options for [lang], falling back to [models] for single-language
  /// callers.
  List<SpeechModelOption> optionsFor(String lang) =>
      modelsByLanguage[lang] ?? models;

  /// Returns selected model ID for [lang], falling back to [selectedModelId].
  String selectedIdFor(String lang) =>
      selectedModelIdsByLanguage[lang] ?? selectedModelId;

  SettingsState copyWith({
    List<String>? languages,
    List<SpeechModelOption>? models,
    String? selectedModelId,
    Map<String, List<SpeechModelOption>>? modelsByLanguage,
    Map<String, String>? selectedModelIdsByLanguage,
    String? downloadingModelId,
    String? downloadingLanguage,
    bool clearDownloading = false,
    int? receivedBytes,
    int? totalBytes,
    Object? error,
    bool clearError = false,
    CorpusManifest? manifest,
    bool? embeddingModelInstalled,
    Map<String, bool>? ftsInstalledByLanguage,
    Map<String, bool>? vectorsInstalledByLanguage,
    Map<String, ({int downloaded, int total})>? poemDownloadStats,
    String? activeModuleId,
    bool clearActiveModule = false,
    int? moduleReceivedBytes,
    int? moduleTotalBytes,
    Object? moduleError,
    bool clearModuleError = false,
    Map<String, bool>? installedLanguages,
    String? installingLanguage,
    bool clearInstallingLanguage = false,
    int? languageReceivedBytes,
    int? languageTotalBytes,
  }) {
    return SettingsState(
      language: language,
      languages: languages ?? this.languages,
      models: models ?? this.models,
      selectedModelId: selectedModelId ?? this.selectedModelId,
      modelsByLanguage: modelsByLanguage ?? this.modelsByLanguage,
      selectedModelIdsByLanguage:
          selectedModelIdsByLanguage ?? this.selectedModelIdsByLanguage,
      isWeb: isWeb,
      downloadingModelId: clearDownloading
          ? null
          : (downloadingModelId ?? this.downloadingModelId),
      downloadingLanguage: clearDownloading
          ? null
          : (downloadingLanguage ?? this.downloadingLanguage),
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      error: clearError ? null : (error ?? this.error),
      manifest: manifest ?? this.manifest,
      embeddingModelInstalled:
          embeddingModelInstalled ?? this.embeddingModelInstalled,
      ftsInstalledByLanguage:
          ftsInstalledByLanguage ?? this.ftsInstalledByLanguage,
      vectorsInstalledByLanguage:
          vectorsInstalledByLanguage ?? this.vectorsInstalledByLanguage,
      poemDownloadStats: poemDownloadStats ?? this.poemDownloadStats,
      activeModuleId: clearActiveModule
          ? null
          : (activeModuleId ?? this.activeModuleId),
      moduleReceivedBytes: moduleReceivedBytes ?? this.moduleReceivedBytes,
      moduleTotalBytes: moduleTotalBytes ?? this.moduleTotalBytes,
      moduleError: clearModuleError ? null : (moduleError ?? this.moduleError),
      installedLanguages: installedLanguages ?? this.installedLanguages,
      installingLanguage: clearInstallingLanguage
          ? null
          : (installingLanguage ?? this.installingLanguage),
      languageReceivedBytes:
          languageReceivedBytes ?? this.languageReceivedBytes,
      languageTotalBytes: languageTotalBytes ?? this.languageTotalBytes,
    );
  }
}

/// Resolves the persisted speech model ID for [language], checking the
/// per-language preference first and falling back to legacy keys and defaults.
String resolveSelectedSpeechModelId(
  SharedPreferences prefs,
  String language,
) {
  final available = availableSpeechModelsForLanguage(language);
  final perLang = prefs.getString(
    selectedSpeechModelPrefKeyForLanguage(language),
  );
  if (perLang != null && available.any((m) => m.id == perLang)) {
    return perLang;
  }
  final stored =
      prefs.getString(selectedSpeechModelPrefKey) ??
      prefs.getString('installed_model_id');
  if (stored != null && available.any((m) => m.id == stored)) {
    return stored;
  }
  return speechModelIdForLanguage(language);
}

/// Resolves persisted active languages, falling back to legacy single
/// `selected_language`.
List<String> resolveSelectedLanguages(SharedPreferences prefs) {
  final stored = prefs.getStringList(selectedLanguagesPrefKey);
  if (stored != null && stored.isNotEmpty) {
    return stored;
  }
  final legacy = prefs.getString('selected_language');
  if (legacy != null && legacy.isNotEmpty) {
    return <String>[legacy];
  }
  return const <String>[];
}

/// Manages speech recognition model selection, optional offline search
/// modules, and on-demand downloads.
class SettingsCubit extends Cubit<SettingsState> {
  SettingsCubit({
    required String language,
    required ResourceRepository resources,
    List<String>? languages,
    String? initialModelId,
    Map<String, String>? initialModelsByLanguage,
    this._prefs,
    this._onModelChanged,
    this._onLanguageModelChanged,
    this._manifestClient,
    this._poetry,
    this._semanticSearch,
    this._onFtsModuleChanged,
    bool isWeb = kIsWeb,
  }) : _language = language,
       _languages = List<String>.unmodifiable(languages ?? <String>[language]),
       _resources = resources,
       _isWeb = isWeb,
       super(
         SettingsState(
           language: language,
           languages: List<String>.unmodifiable(
             languages ?? <String>[language],
           ),
           isWeb: isWeb,
           models: _optionsForLanguage(resources, language, isWeb: isWeb),
           selectedModelId: isWeb
               ? russianSpeechModelId
               : (initialModelId ??
                     initialModelsByLanguage?[language] ??
                     speechModelIdForLanguage(language)),
           modelsByLanguage: {
             for (final lang
                 in ((languages != null && languages.isNotEmpty)
                     ? languages
                     : onboardingLanguages))
               lang: _optionsForLanguage(resources, lang, isWeb: isWeb),
           },
           selectedModelIdsByLanguage: {
             for (final lang
                 in ((languages != null && languages.isNotEmpty)
                     ? languages
                     : onboardingLanguages))
               lang: isWeb
                   ? russianSpeechModelId
                   : (initialModelsByLanguage?[lang] ??
                         (lang == language && initialModelId != null
                             ? initialModelId
                             : speechModelIdForLanguage(lang))),
           },
           installedLanguages: {
             for (final lang in onboardingLanguages)
               lang: (languages ?? <String>[language]).contains(lang),
           },
         ),
       );

  final String _language;
  List<String> _languages;
  final ResourceRepository _resources;
  final SharedPreferences? _prefs;
  final void Function(String modelId)? _onModelChanged;
  final void Function(String language, String modelId)? _onLanguageModelChanged;
  final CorpusManifestClient? _manifestClient;
  final PoetryRepository? _poetry;
  final SemanticSearchService? _semanticSearch;
  final Future<void> Function(String language)? _onFtsModuleChanged;
  final bool _isWeb;
  StreamSubscription<ResourceState>? _subscription;
  StreamSubscription<ResourceState>? _moduleSubscription;
  StreamSubscription<ResourceState>? _languageSubscription;
  var _canceled = false;
  var _moduleCanceled = false;
  List<String> _activeModuleItemIds = const <String>[];

  static List<SpeechModelOption> _optionsForLanguage(
    ResourceRepository resources,
    String language, {
    required bool isWeb,
  }) {
    if (isWeb) {
      return [
        SpeechModelOption(
          resource: speechModelById(russianSpeechModelId)!,
          isInstalled: true,
        ),
      ];
    }
    return [
      for (final model in availableSpeechModelsForLanguage(language))
        SpeechModelOption(
          resource: model,
          isInstalled: _isModelReady(resources, model.id),
        ),
    ];
  }

  static bool _isModelReady(
    ResourceRepository resources,
    String modelId,
  ) {
    if (!resources.isModelPresent(modelId)) return false;
    final vad = requiredVadModelFor(modelId);
    if (vad != null && !resources.isModelPresent(vad.id)) return false;
    return true;
  }

  Future<SharedPreferences> _resolvePrefs() async =>
      _prefs ?? SharedPreferences.getInstance();

  /// Updates the displayed list of active languages (for example after the
  /// user toggles a corpus language in Settings).
  void updateLanguages(List<String> languages) {
    if (languages.isEmpty) return;
    _languages = List<String>.unmodifiable(languages);
    final selectedMap = Map<String, String>.from(
      state.selectedModelIdsByLanguage,
    );
    for (final lang in _languages) {
      selectedMap.putIfAbsent(
        lang,
        () => _isWeb ? russianSpeechModelId : speechModelIdForLanguage(lang),
      );
    }
    emit(
      state.copyWith(
        languages: _languages,
        modelsByLanguage: _buildAllOptions(),
        selectedModelIdsByLanguage: selectedMap,
        installedLanguages: _buildInstalledLanguages(),
        ftsInstalledByLanguage: _buildFtsPresence(),
        vectorsInstalledByLanguage: _buildVectorPresence(),
      ),
    );
  }

  Map<String, bool> _buildInstalledLanguages() => {
    for (final lang in onboardingLanguages)
      lang: _resources.isLanguageInstalled(lang),
  };

  /// Installs or toggles [language], streaming live download progress into
  /// [SettingsState] and updating installed flags upon completion.
  Future<void> toggleLanguage(
    String language, {
    required bool enabled,
    required Future<void> Function(String language, {required bool enabled})
    onToggleLanguage,
  }) async {
    if (state.installingLanguage != null) return;
    final alreadyInstalled = _resources.isLanguageInstalled(language);
    final pack = state.manifest?.packs[language];
    final catalog = pack?.modules?.catalog;
    final expectedTotal = enabled && !alreadyInstalled
        ? (catalog?.sizeBytes ??
              pack?.sizeBytes ??
              fallbackCatalogPackBytes[language] ??
              0)
        : 0;

    _languageSubscription = _resources.states.listen((update) {
      if (isClosed || state.installingLanguage != language) return;
      if (update.id != '$language.catalog.db.gz' &&
          update.id != '$language.db.gz') {
        return;
      }
      emit(
        state.copyWith(
          languageReceivedBytes: update.receivedBytes,
          languageTotalBytes: update.totalBytes > 0
              ? update.totalBytes
              : state.languageTotalBytes,
        ),
      );
    });

    emit(
      state.copyWith(
        installingLanguage: language,
        languageReceivedBytes: 0,
        languageTotalBytes: expectedTotal,
      ),
    );

    try {
      await onToggleLanguage(language, enabled: enabled);
      if (isClosed) return;
      final next = List<String>.from(_languages);
      if (enabled && !next.contains(language)) next.add(language);
      if (!enabled) next.remove(language);
      _languages = List<String>.unmodifiable(next);
      final selectedMap = Map<String, String>.from(
        state.selectedModelIdsByLanguage,
      );
      for (final lang in _languages) {
        selectedMap.putIfAbsent(
          lang,
          () => _isWeb ? russianSpeechModelId : speechModelIdForLanguage(lang),
        );
      }
      emit(
        state.copyWith(
          languages: _languages,
          modelsByLanguage: _buildAllOptions(),
          selectedModelIdsByLanguage: selectedMap,
          installedLanguages: _buildInstalledLanguages(),
          ftsInstalledByLanguage: _buildFtsPresence(),
          vectorsInstalledByLanguage: _buildVectorPresence(),
          clearInstallingLanguage: true,
          languageReceivedBytes: 0,
          languageTotalBytes: 0,
        ),
      );
    } on InstallCanceledException {
      if (!isClosed) {
        emit(
          state.copyWith(
            installedLanguages: _buildInstalledLanguages(),
            clearInstallingLanguage: true,
            languageReceivedBytes: 0,
            languageTotalBytes: 0,
          ),
        );
      }
    } on Object {
      if (!isClosed) {
        emit(
          state.copyWith(
            installedLanguages: _buildInstalledLanguages(),
            clearInstallingLanguage: true,
            languageReceivedBytes: 0,
            languageTotalBytes: 0,
          ),
        );
      }
      rethrow;
    } finally {
      unawaited(_languageSubscription?.cancel());
      _languageSubscription = null;
    }
  }

  /// Cancels an in-flight corpus language download, if any.
  void cancelLanguageInstall() {
    final lang = state.installingLanguage;
    if (lang == null) return;
    _resources
      ..cancel('$lang.catalog.db.gz')
      ..cancel('$lang.db.gz');
  }

  Map<String, bool> _buildFtsPresence() => {
    for (final lang in _languages)
      lang: _resources.isModulePresent('$lang.fts.db.gz'),
  };

  Map<String, bool> _buildVectorPresence() => {
    for (final lang in _languages)
      lang: _resources.isModulePresent(vectorIndexFileFor(lang)),
  };

  String _embeddingModelId([CorpusManifest? manifest]) =>
      manifest?.embeddingModel?.file ?? defaultEmbeddingModelId;

  bool _isEmbeddingModelInstalled([CorpusManifest? manifest]) =>
      _resources.isModulePresent(
        _embeddingModelId(manifest ?? state.manifest),
        isModel: true,
      );

  Future<bool> _isModuleMatching(String id, String sha256) async {
    try {
      return await _resources.isModuleInstalled(id, sha256);
    } on Object catch (_) {
      return true;
    }
  }

  Future<void> _purgeStaleOfflineModules(CorpusManifest manifest) async {
    for (final lang in _languages) {
      final modules = manifest.packs[lang]?.modules;
      final ftsInfo = modules?.fts;
      final ftsId = '$lang.fts.db.gz';
      if (ftsInfo != null &&
          _resources.isModulePresent(ftsId) &&
          !await _isModuleMatching(ftsId, ftsInfo.sha256)) {
        await _resources.uninstallModule(ftsId);
        await _onFtsModuleChanged?.call(lang);
      }
      final vecInfo = modules?.vectors;
      final vecId = vectorIndexFileFor(lang);
      if (vecInfo != null &&
          _resources.isModulePresent(vecId) &&
          !await _isModuleMatching(vecId, vecInfo.sha256)) {
        await _resources.uninstallModule(vecId);
        _semanticSearch?.invalidate();
      }
    }
  }

  /// Loads the persisted selection, local module statuses, optional poem
  /// cache stats, and best-effort manifest metadata.
  Future<void> load() async {
    final prefs = await _resolvePrefs();
    if (isClosed) return;
    final selectedId = _isWeb
        ? russianSpeechModelId
        : resolveSelectedSpeechModelId(prefs, _language);
    final selectedMap = {
      for (final lang in _modelLanguages)
        lang: _isWeb
            ? russianSpeechModelId
            : resolveSelectedSpeechModelId(prefs, lang),
    };

    final stats = <String, ({int downloaded, int total})>{};
    final poetry = _poetry;
    if (poetry != null) {
      for (final lang in _languages) {
        try {
          stats[lang] = await poetry.downloadStats(language: lang);
        } on Object catch (_) {}
      }
    }
    if (isClosed) return;

    emit(
      state.copyWith(
        languages: _languages,
        models: _buildOptions(),
        selectedModelId: selectedId,
        modelsByLanguage: _buildAllOptions(),
        selectedModelIdsByLanguage: selectedMap,
        installedLanguages: _buildInstalledLanguages(),
        embeddingModelInstalled: _isEmbeddingModelInstalled(),
        ftsInstalledByLanguage: _buildFtsPresence(),
        vectorsInstalledByLanguage: _buildVectorPresence(),
        poemDownloadStats: Map.unmodifiable(stats),
        clearError: true,
      ),
    );

    final manifestClient = _manifestClient;
    if (manifestClient != null) {
      try {
        final manifest = await manifestClient.fetchManifest(retry: false);
        await _purgeStaleOfflineModules(manifest);
        if (!isClosed) {
          emit(
            state.copyWith(
              manifest: manifest,
              embeddingModelInstalled: _isEmbeddingModelInstalled(manifest),
              ftsInstalledByLanguage: _buildFtsPresence(),
              vectorsInstalledByLanguage: _buildVectorPresence(),
            ),
          );
        }
      } on Object catch (_) {
        // Offline or unreachable manifest: keep local module statuses.
      }
    }
  }

  Future<void> _installModuleBatch({
    required String activeKey,
    required List<({String id, String sha256, int sizeBytes, bool isModel})>
    items,
    Future<void> Function()? afterInstalled,
  }) async {
    final manifestClient = _manifestClient;
    if (manifestClient == null ||
        state.activeModuleId != null ||
        items.isEmpty) {
      return;
    }

    final totalBytes = items.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    var completedBytes = 0;
    _moduleCanceled = false;
    _activeModuleItemIds = [for (final item in items) item.id];

    _moduleSubscription = _resources.states.listen((update) {
      if (isClosed || state.activeModuleId != activeKey) return;
      emit(
        state.copyWith(
          moduleReceivedBytes: completedBytes + update.receivedBytes,
          moduleTotalBytes: totalBytes,
        ),
      );
    });

    emit(
      state.copyWith(
        activeModuleId: activeKey,
        moduleReceivedBytes: 0,
        moduleTotalBytes: totalBytes,
        clearModuleError: true,
      ),
    );

    try {
      for (final item in items) {
        await _resources.installModule(
          item.id,
          manifestClient.resourceUrl(item.id).toString(),
          item.sha256,
          sizeBytes: item.sizeBytes,
          isModel: item.isModel,
          fallbackUrl: manifestClient.fallbackResourceUrl(item.id)?.toString(),
        );
        if (_moduleCanceled) throw InstallCanceledException(item.id);
        completedBytes += item.sizeBytes;
      }
      if (afterInstalled != null) {
        await afterInstalled();
      }
      if (!isClosed) {
        emit(
          state.copyWith(
            embeddingModelInstalled: _isEmbeddingModelInstalled(),
            ftsInstalledByLanguage: _buildFtsPresence(),
            vectorsInstalledByLanguage: _buildVectorPresence(),
            clearActiveModule: true,
            moduleReceivedBytes: 0,
            moduleTotalBytes: 0,
            clearModuleError: true,
          ),
        );
      }
    } on InstallCanceledException {
      if (!isClosed) {
        emit(
          state.copyWith(
            embeddingModelInstalled: _isEmbeddingModelInstalled(),
            ftsInstalledByLanguage: _buildFtsPresence(),
            vectorsInstalledByLanguage: _buildVectorPresence(),
            clearActiveModule: true,
            moduleReceivedBytes: 0,
            moduleTotalBytes: 0,
            clearModuleError: true,
          ),
        );
      }
    } on Object catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            clearActiveModule: true,
            moduleReceivedBytes: 0,
            moduleTotalBytes: 0,
            moduleError: error,
          ),
        );
      }
    } finally {
      _activeModuleItemIds = const <String>[];
      await _moduleSubscription?.cancel();
      _moduleSubscription = null;
    }
  }

  /// Cancels an in-flight offline module download (FTS or Semantic Search).
  void cancelModuleDownload() {
    final ids = _activeModuleItemIds;
    if (ids.isEmpty) return;
    _moduleCanceled = true;
    ids.forEach(_resources.cancel);
  }

  /// Installs the shared embedding model (when missing) and the vector index
  /// for [language] as a single user-facing operation.
  Future<void> installSemanticSearch(String language) async {
    final embInfo = state.manifest?.embeddingModel;
    final vecInfo = state.manifest?.packs[language]?.modules?.vectors;
    final needModel = !_isEmbeddingModelInstalled();
    final vectorId = vectorIndexFileFor(language);
    final needVectors = needModel || !_resources.isModulePresent(vectorId);
    if ((needModel && embInfo == null) || (needVectors && vecInfo == null)) {
      return;
    }
    if (needModel) {
      final knownLanguages = <String>{...onboardingLanguages, ..._languages};
      for (final lang in knownLanguages) {
        final staleId = vectorIndexFileFor(lang);
        if (_resources.isModulePresent(staleId)) {
          await _resources.uninstallModule(staleId);
        }
      }
    }
    final items = <({String id, String sha256, int sizeBytes, bool isModel})>[
      if (needModel && embInfo != null)
        (
          id: embInfo.file,
          sha256: embInfo.sha256,
          sizeBytes: embInfo.sizeBytes,
          isModel: true,
        ),
      if (needVectors && vecInfo != null)
        (
          id: vecInfo.file,
          sha256: vecInfo.sha256,
          sizeBytes: vecInfo.sizeBytes,
          isModel: false,
        ),
    ];
    await _installModuleBatch(
      activeKey: 'semantic:$language',
      items: items,
      afterInstalled: () async {
        _semanticSearch?.invalidate();
        unawaited(_semanticSearch?.warmUp([language]));
      },
    );
  }

  /// Removes the vector index for [language] and automatically removes the
  /// shared embedding model when no other language vector index remains.
  Future<void> removeSemanticSearch(String language) async {
    await _resources.uninstallModule(vectorIndexFileFor(language));
    final knownLanguages = <String>{...onboardingLanguages, ..._languages};
    final anyVectorsRemain = knownLanguages.any(
      (lang) => _resources.isModulePresent(vectorIndexFileFor(lang)),
    );
    if (!anyVectorsRemain && _isEmbeddingModelInstalled()) {
      await _resources.uninstallModule(_embeddingModelId(), isModel: true);
    }
    _semanticSearch?.invalidate();
    if (!isClosed) {
      emit(
        state.copyWith(
          embeddingModelInstalled: _isEmbeddingModelInstalled(),
          vectorsInstalledByLanguage: _buildVectorPresence(),
          clearModuleError: true,
        ),
      );
    }
  }

  Future<void> installFtsModule(String language) async {
    final info = state.manifest?.packs[language]?.modules?.fts;
    if (info == null) return;
    await _installModuleBatch(
      activeKey: info.file,
      items: [
        (
          id: info.file,
          sha256: info.sha256,
          sizeBytes: info.sizeBytes,
          isModel: false,
        ),
      ],
      afterInstalled: () async => _onFtsModuleChanged?.call(language),
    );
  }

  Future<void> removeFtsModule(String language) async {
    await _resources.uninstallModule('$language.fts.db.gz');
    await _onFtsModuleChanged?.call(language);
    if (!isClosed) {
      emit(
        state.copyWith(
          ftsInstalledByLanguage: _buildFtsPresence(),
          clearModuleError: true,
        ),
      );
    }
  }

  /// Switches the active speech recognition model to [modelId] for [language]
  /// (defaults to the primary language), downloading if absent.
  Future<void> selectModel(String modelId, {String? language}) async {
    if (state.isDownloading || _isWeb) return;
    final targetLang = language ?? _language;
    final model = speechModelById(modelId);
    if (model == null) return;
    if (modelId == state.selectedIdFor(targetLang) &&
        _isModelReady(_resources, modelId)) {
      return;
    }

    _canceled = false;
    final vadModel = requiredVadModelFor(model.id);

    if (_isModelReady(_resources, model.id)) {
      await _persistSelection(targetLang, model);
      if (isClosed) return;
      final nextSelected = {
        ...state.selectedModelIdsByLanguage,
        targetLang: model.id,
      };
      emit(
        state.copyWith(
          models: _buildOptions(),
          selectedModelId: targetLang == _language
              ? model.id
              : state.selectedModelId,
          modelsByLanguage: _buildAllOptions(),
          selectedModelIdsByLanguage: nextSelected,
          clearError: true,
        ),
      );
      if (targetLang == _language) _onModelChanged?.call(model.id);
      _onLanguageModelChanged?.call(targetLang, model.id);
      return;
    }

    _subscription = _resources.states.listen((update) {
      if (isClosed || !state.isDownloading) return;
      if (update.id != model.id && update.id != vadModel?.id) return;
      emit(
        state.copyWith(
          receivedBytes: update.receivedBytes,
          totalBytes: update.totalBytes,
        ),
      );
    });

    emit(
      state.copyWith(
        downloadingModelId: model.id,
        downloadingLanguage: targetLang,
        receivedBytes: 0,
        totalBytes: model.sizeBytes,
        clearError: true,
      ),
    );

    try {
      await _resources.installSpeechModel(model);
      if (_canceled) throw InstallCanceledException(model.id);
      if (vadModel != null) {
        await _resources.installSpeechModel(vadModel);
        if (_canceled) throw InstallCanceledException(vadModel.id);
      }
      await _persistSelection(targetLang, model);
      if (isClosed) return;
      final nextSelected = {
        ...state.selectedModelIdsByLanguage,
        targetLang: model.id,
      };
      emit(
        state.copyWith(
          models: _buildOptions(),
          selectedModelId: targetLang == _language
              ? model.id
              : state.selectedModelId,
          modelsByLanguage: _buildAllOptions(),
          selectedModelIdsByLanguage: nextSelected,
          clearDownloading: true,
          receivedBytes: 0,
          totalBytes: 0,
          clearError: true,
        ),
      );
      if (targetLang == _language) _onModelChanged?.call(model.id);
      _onLanguageModelChanged?.call(targetLang, model.id);
    } on InstallCanceledException {
      if (!isClosed) {
        emit(
          state.copyWith(
            models: _buildOptions(),
            modelsByLanguage: _buildAllOptions(),
            clearDownloading: true,
            receivedBytes: 0,
            totalBytes: 0,
          ),
        );
      }
    } on Object catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            models: _buildOptions(),
            modelsByLanguage: _buildAllOptions(),
            clearDownloading: true,
            receivedBytes: 0,
            totalBytes: 0,
            error: error,
          ),
        );
      }
    } finally {
      await _subscription?.cancel();
      _subscription = null;
    }
  }

  /// Cancels an in-flight model download.
  void cancelDownload() {
    final activeId = state.downloadingModelId;
    if (activeId == null) return;
    _canceled = true;
    _resources.cancel(activeId);
    final vad = requiredVadModelFor(activeId);
    if (vad != null) {
      _resources.cancel(vad.id);
    }
  }

  /// Removes a downloaded speech recognition model that is not currently
  /// selected for any language, and cleans up its companion VAD model if no
  /// remaining installed speech model requires it.
  Future<void> deleteModel(String modelId) async {
    if (state.isDownloading || _isWeb) return;
    if (modelId == state.selectedModelId ||
        state.selectedModelIdsByLanguage.values.contains(modelId)) {
      return;
    }
    if (speechModelById(modelId) == null) return;
    if (!_resources.isModelPresent(modelId)) return;

    await _resources.uninstallModule(modelId, isModel: true);
    final vad = requiredVadModelFor(modelId);
    if (vad != null && _resources.isModelPresent(vad.id)) {
      final vadStillNeeded = lockedSpeechModels.any(
        (m) =>
            m.id != modelId &&
            _resources.isModelPresent(m.id) &&
            requiredVadModelFor(m.id)?.id == vad.id,
      );
      if (!vadStillNeeded) {
        await _resources.uninstallModule(vad.id, isModel: true);
      }
    }
    if (!isClosed) {
      emit(
        state.copyWith(
          models: _buildOptions(),
          modelsByLanguage: _buildAllOptions(),
          clearError: true,
        ),
      );
    }
  }

  Future<void> _persistSelection(String language, LockedResource model) async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      selectedSpeechModelPrefKeyForLanguage(language),
      model.id,
    );
    if (language == _language) {
      await prefs.setString(selectedSpeechModelPrefKey, model.id);
      await prefs.setString('installed_model_id', model.id);
      await prefs.setString('installed_model_sha256', model.sha256);
    }
    await prefs.setBool('speech_model_deferred', false);
  }

  List<String> get _modelLanguages =>
      _languages.isNotEmpty ? _languages : onboardingLanguages;

  List<SpeechModelOption> _buildOptions() =>
      _optionsForLanguage(_resources, _language, isWeb: _isWeb);

  Map<String, List<SpeechModelOption>> _buildAllOptions() => {
    for (final lang in _modelLanguages)
      lang: _optionsForLanguage(_resources, lang, isWeb: _isWeb),
  };

  @override
  Future<void> close() async {
    cancelDownload();
    cancelModuleDownload();
    cancelLanguageInstall();
    await _subscription?.cancel();
    await _moduleSubscription?.cancel();
    await _languageSubscription?.cancel();
    return super.close();
  }
}
