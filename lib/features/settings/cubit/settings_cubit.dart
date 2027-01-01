import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart'
    show onboardingLanguages;
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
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

/// Byte progress snapshot for one active offline module download.
class ModuleDownloadProgress {
  const ModuleDownloadProgress({
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.phase = ResourcePhase.downloading,
  });

  final int receivedBytes;
  final int totalBytes;
  final ResourcePhase phase;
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
    this.activeModules = const <String, ModuleDownloadProgress>{},
    this.moduleErrors = const <String, Object>{},
    this.installedLanguages = const <String, bool>{},
    this.installingLanguage,
    this.languagePhase = ResourcePhase.downloading,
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
  final Map<String, ModuleDownloadProgress> activeModules;
  final Map<String, Object> moduleErrors;
  final Map<String, bool> installedLanguages;
  final String? installingLanguage;
  final ResourcePhase languagePhase;
  final int languageReceivedBytes;
  final int languageTotalBytes;

  bool get isDownloading => downloadingModelId != null;

  String? get activeModuleId =>
      activeModules.isEmpty ? null : activeModules.keys.first;

  int get moduleReceivedBytes =>
      activeModules.isEmpty ? 0 : activeModules.values.first.receivedBytes;

  int get moduleTotalBytes =>
      activeModules.isEmpty ? 0 : activeModules.values.first.totalBytes;

  Object? get moduleError =>
      moduleErrors.isEmpty ? null : moduleErrors.values.last;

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
    Map<String, ModuleDownloadProgress>? activeModules,
    Map<String, Object>? moduleErrors,
    Map<String, bool>? installedLanguages,
    String? installingLanguage,
    bool clearInstallingLanguage = false,
    ResourcePhase? languagePhase,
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
      activeModules: activeModules ?? this.activeModules,
      moduleErrors: moduleErrors ?? this.moduleErrors,
      installedLanguages: installedLanguages ?? this.installedLanguages,
      installingLanguage: clearInstallingLanguage
          ? null
          : (installingLanguage ?? this.installingLanguage),
      languagePhase: languagePhase ?? this.languagePhase,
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
    this._downloadManager,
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
       ) {
    final manager = _downloadManager;
    if (manager != null) {
      _syncFromDownloadManager(manager.state);
      _downloadManagerSub = manager.stream.listen(_syncFromDownloadManager);
    }
  }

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
  final DownloadManagerCubit? _downloadManager;
  final bool _isWeb;
  StreamSubscription<ResourceState>? _subscription;
  StreamSubscription<ResourceState>? _languageSubscription;
  StreamSubscription<DownloadManagerState>? _downloadManagerSub;
  String? _lastFailedSpeechModelId;
  String? _lastFailedSpeechModelLanguage;
  var _canceled = false;
  final _activeModuleRuns = <String, _ModuleDownloadRun>{};

  /// True when a legacy monolithic `<lang>.db.gz` corpus pack (which embeds
  /// its own FTS index) is installed locally.
  bool hasLegacyFullCorpus(String language) =>
      _resources.isModulePresent('$language.db.gz');

  /// Last speech model ID that failed downloading via the manager (for retry).
  String? get lastFailedSpeechModelId => _lastFailedSpeechModelId;

  /// Language associated with [lastFailedSpeechModelId] (for retry).
  String? get lastFailedSpeechModelLanguage => _lastFailedSpeechModelLanguage;

  void _syncFromDownloadManager(DownloadManagerState dlState) {
    if (isClosed) return;
    final nextModules = <String, ModuleDownloadProgress>{};
    final nextModuleErrors = <String, Object>{};
    String? downloadingModelId;
    String? downloadingLanguage;
    var receivedBytes = 0;
    var totalBytes = 0;
    Object? speechError;
    String? installingLang;
    var langReceived = 0;
    var langTotal = 0;

    for (final task in dlState.tasks.values) {
      switch (task.kind) {
        case DownloadTaskKind.fts:
        case DownloadTaskKind.semantic:
          if (task.isActive) {
            nextModules[task.id] = ModuleDownloadProgress(
              receivedBytes: task.receivedBytes,
              totalBytes: task.totalBytes,
            );
          } else if (task.isFailed && task.error != null) {
            nextModuleErrors[task.id] = task.error!;
          }
        case DownloadTaskKind.speechModel:
          if (task.isActive && downloadingModelId == null) {
            downloadingModelId = task.modelId;
            downloadingLanguage = task.language;
            receivedBytes = task.receivedBytes;
            totalBytes = task.totalBytes;
          } else if (task.isFailed && task.error != null) {
            speechError = task.error;
            _lastFailedSpeechModelId = task.modelId;
            _lastFailedSpeechModelLanguage = task.language;
          }
        case DownloadTaskKind.languageCatalog:
          if (task.isActive && installingLang == null) {
            installingLang = task.language;
            langReceived = task.receivedBytes;
            langTotal = task.totalBytes;
          } else if (task.isFailed && task.error != null) {
            nextModuleErrors[task.id] = task.error!;
          }
        case DownloadTaskKind.authorPoems:
          break;
      }
    }

    emit(
      state.copyWith(
        models: _buildOptions(),
        modelsByLanguage: _buildAllOptions(),
        installedLanguages: _buildInstalledLanguages(),
        embeddingModelInstalled: _isEmbeddingModelInstalled(),
        ftsInstalledByLanguage: _buildFtsPresence(),
        vectorsInstalledByLanguage: _buildVectorPresence(),
        activeModules: nextModules,
        moduleErrors: nextModuleErrors,
        downloadingModelId: downloadingModelId,
        downloadingLanguage: downloadingLanguage,
        clearDownloading: downloadingModelId == null,
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
        error: speechError,
        clearError: speechError == null && state.error != null,
        installingLanguage: installingLang,
        clearInstallingLanguage: installingLang == null,
        languageReceivedBytes: langReceived,
        languageTotalBytes: langTotal,
      ),
    );
  }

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
    if (vad != null) {
      // coverage:ignore-start
      if (!resources.isModelPresent(vad.id)) return false;
      // coverage:ignore-end
    }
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
    final manager = _downloadManager;
    final alreadyInstalled = _resources.isLanguageInstalled(language);
    if (manager != null && enabled && !alreadyInstalled) {
      await manager.enqueueLanguageCatalog(
        language,
        onToggleLanguage: onToggleLanguage,
      );
      if (isClosed) return;
      final next = List<String>.from(_languages);
      if (_resources.isLanguageInstalled(language) &&
          !next.contains(language)) {
        next.add(language);
      }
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
        ),
      );
      return;
    }

    if (state.installingLanguage != null) return;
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
      if (update.phase != ResourcePhase.downloading &&
          update.phase != ResourcePhase.extracting &&
          update.phase != ResourcePhase.preparing) {
        return;
      }
      if (!isCorpusPackIdForLanguage(update.id, language)) {
        return;
      }
      final isPreparing = update.phase == ResourcePhase.preparing;
      final isExtracting = update.phase == ResourcePhase.extracting;
      emit(
        state.copyWith(
          languagePhase: update.phase,
          languageReceivedBytes: isPreparing ? 0 : update.receivedBytes,
          languageTotalBytes: isPreparing
              ? 0
              : (isExtracting
                    ? update.totalBytes
                    : (update.totalBytes > 0
                          ? update.totalBytes
                          : state.languageTotalBytes)),
        ),
      );
    });

    emit(
      state.copyWith(
        installingLanguage: language,
        languagePhase: ResourcePhase.downloading,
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
          languagePhase: ResourcePhase.downloading,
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
            languagePhase: ResourcePhase.downloading,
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
            languagePhase: ResourcePhase.downloading,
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
  void cancelLanguageInstall([String? language]) {
    final lang = language ?? state.installingLanguage;
    if (lang == null) return;
    final manager = _downloadManager;
    if (manager != null) {
      manager.cancelTask(DownloadManagerCubit.catalogTaskId(lang));
      return;
    }
    corpusPackCandidates(lang).forEach(_resources.cancel);
  }

  Map<String, bool> _buildFtsPresence() => {
    for (final lang in _languages)
      lang: ftsPackCandidates(lang).any(_resources.isModulePresent),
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
      var ftsRemoved = false;
      for (final ftsId in ftsPackCandidates(lang)) {
        if (ftsInfo != null &&
            _resources.isModulePresent(ftsId) &&
            (ftsId != ftsInfo.file ||
                !await _isModuleMatching(ftsId, ftsInfo.sha256))) {
          await _resources.uninstallModule(ftsId);
          ftsRemoved = true;
        }
      }
      if (ftsRemoved) {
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
        _activeModuleRuns.containsKey(activeKey) ||
        items.isEmpty) {
      return;
    }

    final totalBytes = items.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    final run = _ModuleDownloadRun(
      itemIds: [for (final item in items) item.id],
      currentItemId: items.first.id,
      totalBytes: totalBytes,
    );
    _activeModuleRuns[activeKey] = run;

    run.subscription = _resources.states.listen((update) {
      if (isClosed ||
          run.canceled ||
          !identical(_activeModuleRuns[activeKey], run) ||
          update.id != run.currentItemId) {
        return;
      }
      if (update.phase == ResourcePhase.extracting) {
        emit(
          state.copyWith(
            activeModules: {
              ...state.activeModules,
              activeKey: ModuleDownloadProgress(
                receivedBytes: update.receivedBytes,
                totalBytes: update.totalBytes,
                phase: ResourcePhase.extracting,
              ),
            },
          ),
        );
        return;
      }
      if (update.phase == ResourcePhase.preparing) {
        emit(
          state.copyWith(
            activeModules: {
              ...state.activeModules,
              activeKey: const ModuleDownloadProgress(
                phase: ResourcePhase.preparing,
              ),
            },
          ),
        );
        return;
      }
      if (update.phase != ResourcePhase.downloading) return;
      final rawReceived = run.completedBytes + update.receivedBytes;
      final received = totalBytes > 0
          ? rawReceived.clamp(0, totalBytes)
          : rawReceived;
      emit(
        state.copyWith(
          activeModules: {
            ...state.activeModules,
            activeKey: ModuleDownloadProgress(
              receivedBytes: received,
              totalBytes: totalBytes,
            ),
          },
        ),
      );
    });

    final initialErrors = Map<String, Object>.from(state.moduleErrors)
      ..remove(activeKey);
    emit(
      state.copyWith(
        activeModules: {
          ...state.activeModules,
          activeKey: ModuleDownloadProgress(totalBytes: totalBytes),
        },
        moduleErrors: initialErrors,
      ),
    );

    try {
      for (final item in items) {
        run.currentItemId = item.id;
        await _resources.installModule(
          item.id,
          manifestClient.resourceUrl(item.id).toString(),
          item.sha256,
          sizeBytes: item.sizeBytes,
          isModel: item.isModel,
          fallbackUrl: manifestClient.fallbackResourceUrl(item.id)?.toString(),
        );
        if (run.canceled) throw InstallCanceledException(item.id);
        run.completedBytes += item.sizeBytes;
        if (!isClosed && identical(_activeModuleRuns[activeKey], run)) {
          emit(
            state.copyWith(
              embeddingModelInstalled: _isEmbeddingModelInstalled(),
              activeModules: {
                ...state.activeModules,
                activeKey: ModuleDownloadProgress(
                  receivedBytes: run.completedBytes,
                  totalBytes: totalBytes,
                ),
              },
            ),
          );
        }
      }
      if (afterInstalled != null) {
        await afterInstalled();
      }
      if (!isClosed && identical(_activeModuleRuns[activeKey], run)) {
        _emitModuleFinished(activeKey, clearError: true);
      }
    } on InstallCanceledException {
      if (!isClosed && identical(_activeModuleRuns[activeKey], run)) {
        _emitModuleFinished(activeKey);
      }
    } on Object catch (error) {
      if (!isClosed && identical(_activeModuleRuns[activeKey], run)) {
        _emitModuleFinished(activeKey, error: error);
      }
    } finally {
      await run.subscription?.cancel();
      run.subscription = null;
      if (identical(_activeModuleRuns[activeKey], run)) {
        _activeModuleRuns.remove(activeKey);
      }
    }
  }

  void _emitModuleFinished(
    String activeKey, {
    Object? error,
    bool clearError = false,
  }) {
    final nextActive = Map<String, ModuleDownloadProgress>.from(
      state.activeModules,
    )..remove(activeKey);
    final nextErrors = Map<String, Object>.from(state.moduleErrors);
    if (error != null) {
      nextErrors[activeKey] = error;
    } else if (clearError) {
      nextErrors.remove(activeKey);
    }
    emit(
      state.copyWith(
        embeddingModelInstalled: _isEmbeddingModelInstalled(),
        ftsInstalledByLanguage: _buildFtsPresence(),
        vectorsInstalledByLanguage: _buildVectorPresence(),
        activeModules: nextActive,
        moduleErrors: nextErrors,
      ),
    );
  }

  /// Cancels an in-flight offline module download for [activeKey], or all
  /// active module downloads when [activeKey] is omitted.
  void cancelModuleDownload([String? activeKey]) {
    final manager = _downloadManager;
    if (manager != null) {
      if (activeKey != null) {
        manager.cancelTask(activeKey);
      } else {
        for (final task in manager.state.activeTasks) {
          if (task.kind == DownloadTaskKind.fts ||
              task.kind == DownloadTaskKind.semantic) {
            manager.cancelTask(task.id);
          }
        }
      }
      return;
    }
    final keys = activeKey != null
        ? <String>[if (_activeModuleRuns.containsKey(activeKey)) activeKey]
        : _activeModuleRuns.keys.toList();
    if (keys.isEmpty) return;

    final canceledRuns = <_ModuleDownloadRun>[];
    final nextActive = Map<String, ModuleDownloadProgress>.from(
      state.activeModules,
    );
    for (final key in keys) {
      final run = _activeModuleRuns.remove(key)!..canceled = true;
      unawaited(run.subscription?.cancel());
      run.subscription = null;
      canceledRuns.add(run);
      nextActive.remove(key);
    }

    final stillNeededIds = <String>{
      for (final run in _activeModuleRuns.values) ...run.itemIds,
    };
    for (final run in canceledRuns) {
      for (final resourceId in run.itemIds) {
        if (!stillNeededIds.contains(resourceId)) {
          _resources.cancel(resourceId);
        }
      }
    }

    if (!isClosed) {
      emit(
        state.copyWith(
          embeddingModelInstalled: _isEmbeddingModelInstalled(),
          ftsInstalledByLanguage: _buildFtsPresence(),
          vectorsInstalledByLanguage: _buildVectorPresence(),
          activeModules: nextActive,
        ),
      );
    }
  }

  /// Installs the shared embedding model (when missing) and the vector index
  /// for [language] as a single user-facing operation.
  Future<void> installSemanticSearch(String language) async {
    final manager = _downloadManager;
    if (manager != null) {
      await manager.enqueueSemantic(
        language,
        priority: DownloadPriority.urgent,
      );
      return;
    }
    final embInfo = state.manifest?.embeddingModel;
    final vecInfo = state.manifest?.packs[language]?.modules?.vectors;
    final needModel = !_isEmbeddingModelInstalled();
    final vectorId = vectorIndexFileFor(language);
    final needVectors = needModel || !_resources.isModulePresent(vectorId);
    if ((needModel && embInfo == null) || (needVectors && vecInfo == null)) {
      return;
    }
    final otherSemanticActive = _activeModuleRuns.keys.any(
      (k) => k.startsWith('semantic:'),
    );
    if (needModel && !otherSemanticActive) {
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
    _downloadManager?.cancelTask(
      DownloadManagerCubit.semanticTaskId(language),
    );
    await _resources.uninstallModule(vectorIndexFileFor(language));
    final knownLanguages = <String>{...onboardingLanguages, ..._languages};
    final anyVectorsRemain = knownLanguages.any(
      (lang) => _resources.isModulePresent(vectorIndexFileFor(lang)),
    );
    final anySemanticDownloading =
        _activeModuleRuns.keys.any((k) => k.startsWith('semantic:')) ||
        (_downloadManager?.state.activeTasks.any(
              (t) => t.kind == DownloadTaskKind.semantic,
            ) ??
            false);
    if (!anyVectorsRemain &&
        !anySemanticDownloading &&
        _isEmbeddingModelInstalled()) {
      await _resources.uninstallModule(_embeddingModelId(), isModel: true);
    }
    _semanticSearch?.invalidate();
    if (!isClosed) {
      final nextErrors = Map<String, Object>.from(state.moduleErrors)
        ..remove('semantic:$language');
      emit(
        state.copyWith(
          embeddingModelInstalled: _isEmbeddingModelInstalled(),
          vectorsInstalledByLanguage: _buildVectorPresence(),
          moduleErrors: nextErrors,
        ),
      );
    }
  }

  Future<void> installFtsModule(String language) async {
    final manager = _downloadManager;
    if (manager != null) {
      await manager.enqueueFts(language, priority: DownloadPriority.urgent);
      return;
    }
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
    _downloadManager?.cancelTask(DownloadManagerCubit.ftsTaskId(language));
    final candidates = ftsPackCandidates(language);
    for (final ftsId in candidates) {
      await _resources.uninstallModule(ftsId);
    }
    await _onFtsModuleChanged?.call(language);
    if (!isClosed) {
      final nextErrors = Map<String, Object>.from(state.moduleErrors);
      candidates.forEach(nextErrors.remove);
      emit(
        state.copyWith(
          ftsInstalledByLanguage: _buildFtsPresence(),
          moduleErrors: nextErrors,
        ),
      );
    }
  }

  /// Switches the active speech recognition model to [modelId] for [language]
  /// (defaults to the primary language), downloading if absent.
  Future<void> selectModel(String modelId, {String? language}) async {
    if (_isWeb) return;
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

    final manager = _downloadManager;
    if (manager != null) {
      final ok = await manager.enqueueSpeechModel(
        language: targetLang,
        modelId: model.id,
        priority: DownloadPriority.urgent,
      );
      if (!ok || isClosed) return;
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

    if (state.isDownloading) return;

    var activeDownloadId = model.id;
    _subscription = _resources.states.listen((update) {
      if (isClosed ||
          !state.isDownloading ||
          update.id != activeDownloadId ||
          update.phase != ResourcePhase.downloading) {
        return;
      }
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
        // coverage:ignore-start
        activeDownloadId = vadModel.id;
        await _resources.installSpeechModel(vadModel);
        if (_canceled) throw InstallCanceledException(vadModel.id);
        // coverage:ignore-end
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
      _lastFailedSpeechModelId = model.id;
      _lastFailedSpeechModelLanguage = targetLang;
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
    final manager = _downloadManager;
    if (manager != null) {
      manager.cancelTask(DownloadManagerCubit.speechModelTaskId(activeId));
      return;
    }
    _canceled = true;
    _resources.cancel(activeId);
    final vad = requiredVadModelFor(activeId);
    if (vad != null) {
      _resources.cancel(vad.id); // coverage:ignore-line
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
    if (vad != null) {
      // coverage:ignore-start
      if (_resources.isModelPresent(vad.id)) {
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
      // coverage:ignore-end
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
    await _downloadManagerSub?.cancel();
    if (_downloadManager == null) {
      cancelDownload();
      cancelModuleDownload();
      cancelLanguageInstall();
    }
    await _subscription?.cancel();
    await _languageSubscription?.cancel();
    return super.close();
  }
}

class _ModuleDownloadRun {
  _ModuleDownloadRun({
    required this.itemIds,
    required this.currentItemId,
    required this.totalBytes,
  });

  final List<String> itemIds;
  final int totalBytes;
  String currentItemId;
  int completedBytes = 0;
  bool canceled = false;
  // ignore: cancel_subscriptions -- canceled on settle, cancel, and close.
  StreamSubscription<ResourceState>? subscription;
}
